// Copyright (C) 2026 Christian Kierdorf
// SPDX-License-Identifier: GPL-3.0-or-later

import CrateCore
import Foundation

// `crate-scan <folder | library.json> --parity <dir>`: what the Swift core
// makes of a set of tracks, as text, for comparing with the Kotlin core's
// answer to the same tracks (`ParityCheck` in android/core's tests;
// scripts/parity.sh runs both and compares with cmp). The two cores share
// no code, only rules; this is where a rule ported differently shows.
//
// Writes `<dir>/tracks.json` (the tracks as read here, in a plain layout
// both sides read back, so the tag readers are not part of the comparison)
// and `<dir>/swift.txt`: the albums in grid order with their sort keys,
// discs and track order, the tracks that get the jump buttons, Recently
// Added, each album's gains and the results of a list of searches.

/// One track in the layout both sides read.
struct ParityTrack: Codable {
    var path: String
    var fileSize: Int64
    /// Milliseconds since 1970, as Android keeps it.
    var modified: Int64
    var title: String
    var artist, albumArtist, album: String?
    var trackNumber, trackTotal, discNumber, discTotal, year: Int?
    var genre, composer: String?
    var compilation: Bool
    var artistSort, albumArtistSort, albumSort: String?
    var trackGain, albumGain: Double?
    var duration: Double

    init(_ t: Track) {
        // As a file URL spells it (decomposed): `track` below makes one
        // of it, and the other side must be given the very same string,
        // or every path with an "ä" in one piece differs in the reports.
        path = URL(fileURLWithPath: t.url.path).path
        fileSize = t.fileSize
        modified = Int64((t.modified.timeIntervalSince1970 * 1000).rounded())
        title = t.title
        artist = t.artist; albumArtist = t.albumArtist; album = t.album
        trackNumber = t.trackNumber; trackTotal = t.trackTotal
        discNumber = t.discNumber; discTotal = t.discTotal; year = t.year
        genre = t.genre; composer = t.composer; compilation = t.compilation
        artistSort = t.artistSort; albumArtistSort = t.albumArtistSort; albumSort = t.albumSort
        trackGain = t.trackGain; albumGain = t.albumGain
        duration = t.duration
    }

    /// Back to a track, from exactly the values the other side gets.
    var track: Track {
        Track(
            url: URL(fileURLWithPath: path), fileSize: fileSize,
            modified: Date(timeIntervalSince1970: Double(modified) / 1000), title: title, artist: artist,
            albumArtist: albumArtist, album: album, trackNumber: trackNumber, trackTotal: trackTotal,
            discNumber: discNumber, discTotal: discTotal, year: year, genre: genre, composer: composer,
            compilation: compilation, artistSort: artistSort, albumArtistSort: albumArtistSort,
            albumSort: albumSort, trackGain: trackGain, albumGain: albumGain, duration: duration)
    }
}

struct ParityInput: Codable {
    var roots: [String]
    var tracks: [ParityTrack]
}

enum Parity {
    /// Tabs and line breaks would break the line format.
    static func clean(_ text: String?) -> String {
        guard let text else { return "-" }
        return text.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
    }

    static func fnv(_ text: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(format: "%016llx", hash)
    }

    /// In ten-thousandths of a dB, as a whole number rounded to the
    /// even one: "%.4f" rounds a tie one way here and another in Java.
    static func decibels(_ value: Double?) -> String {
        value.map { $0.isFinite ? String(Int64(($0 * 10_000).rounded(.toNearestOrEven))) : "?" } ?? "-"
    }

    /// The searches: a fixed few, then every album's artist as the artist
    /// view asks for it and the first word of its title.
    static func queries(_ albums: [Album]) -> [String] {
        var queries = ["the", "live", "vol 1", "é", "ö", "ss", "1999", "a b", "artist:Various Artists"]
        var seen = Set(queries)
        for album in albums {
            let word = album.title.split(separator: " ").first.map(String.init) ?? ""
            for query in [SearchQuery.text(forArtist: album.artist), word] where !query.isEmpty && seen.insert(query).inserted {
                queries.append(query)
            }
        }
        return queries
    }

    static func report(_ input: ParityInput) -> String {
        let tracks = input.tracks.map(\.track)
        let albums = Album.group(tracks, roots: input.roots.map { URL(fileURLWithPath: $0) })
        var lines: [String] = []
        for album in albums {
            let ms = Int64((album.duration * 1000).rounded())
            lines.append([
                "A", clean(album.title), clean(album.artist), album.year.map(String.init) ?? "-", clean(album.genre),
                album.folder.path, clean(album.sortArtist), clean(album.sortTitle), String(ms),
            ].joined(separator: "\t"))
            for disc in album.discs {
                lines.append("D\t\(disc.number)\t\(disc.tracks.count)")
                for track in disc.tracks { lines.append("T\t\(track.url.path)") }
            }
            let mean = ReplayGain.albumMean(album.tracks)
            lines.append("G\t\(decibels(mean))")
            for track in album.tracks {
                let loose = ReplayGain.playbackGain(track, asAlbum: false, albumMean: nil)
                let inAlbum = ReplayGain.playbackGain(track, asAlbum: true, albumMean: mean)
                lines.append("g\t\(decibels(loose))\t\(decibels(inAlbum))")
            }
        }
        let ordered = albums.flatMap(\.tracks)
        for track in ordered where Skip.isOffered(for: track) { lines.append("S\t\(track.url.path)") }
        // By this machine's days, as both apps count them.
        for track in Track.recentlyAdded(ordered) { lines.append("R\t\(track.url.path)") }
        let index = SearchIndex(albums: albums)
        for query in queries(albums) {
            let result = index.search(SearchQuery(query))
            let ids = result.albums.map(\.id).joined(separator: "\n") + "|" + result.tracks.map(\.id).joined(separator: "\n")
            lines.append("Q\t\(clean(query))\t\(result.albums.count)\t\(result.tracks.count)\t\(fnv(ids))")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// From a folder (scanned now) or a saved index (`library.json`).
    static func run(source: URL, directory: URL, concurrency: Int) async throws {
        var input: ParityInput
        if source.pathExtension == "json" {
            guard let snapshot = try JSONLibraryStore(fileURL: source).load() else {
                throw CocoaError(.fileReadNoSuchFile)
            }
            input = ParityInput(
                roots: snapshot.folders.map { URL(fileURLWithPath: $0.path).path }, tracks: snapshot.tracks.map(ParityTrack.init))
        } else {
            struct NoStore: LibraryStore {
                func load() throws -> LibrarySnapshot? { nil }
                func save(_ snapshot: LibrarySnapshot) throws {}
            }
            let library = Library(store: NoStore(), metadataReader: AVFoundationMetadataReader(), concurrency: concurrency)
            _ = try await library.addFolder(source)
            input = ParityInput(roots: [source.path], tracks: await library.tracks.map(ParityTrack.init))
        }
        input.tracks.sort { $0.path < $1.path }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        try encoder.encode(input).write(to: directory.appendingPathComponent("tracks.json"))
        // Read back, so both sides start from the file's values.
        let read = try JSONDecoder().decode(
            ParityInput.self, from: Data(contentsOf: directory.appendingPathComponent("tracks.json")))
        try report(read).write(to: directory.appendingPathComponent("swift.txt"), atomically: true, encoding: .utf8)
        FileHandle.standardError.write(Data("\(read.tracks.count) tracks -> \(directory.path)/swift.txt\n".utf8))
    }
}
