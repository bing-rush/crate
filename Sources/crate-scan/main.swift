// Copyright (C) 2026 Christian Kierdorf
// SPDX-License-Identifier: GPL-3.0-or-later

// Developer tool: scans a folder with the real AVFoundation reader and
// prints what came out, so tag-reading gaps show up against a real
// collection instead of in bug reports. Not part of the app.
//
//   swift run crate-scan <folder> [--all] [--albums] [--concurrency N]
//   swift run crate-scan <folder> --lyrics [--concurrency N]
//   swift run crate-scan <folder> --loudness [--concurrency N]
//   swift run crate-scan <folder> --covers [--concurrency N]
//   swift run crate-scan <folder> --json [--concurrency N]
//   swift run crate-scan <folder | library.json> --parity <dir>   (see Parity.swift)
//   swift run crate-scan <folder | file | list.txt> --repeats [--concurrency N]
//
// Prints a summary and every track that is missing a field; --all prints
// every track, --albums the albums the grouping makes of them. --concurrency overrides how many files are read at once,
// for measuring a network share. --lyrics instead counts the files that
// carry lyrics: USLT/SYLT frames (MP3), the ©lyr atom (M4A), LYRICS or
// UNSYNCEDLYRICS comments (FLAC) and .lrc files next to the audio (same
// name, or in a "lyrics" subfolder); groundwork for showing them.
// --loudness measures every file with the BS.1770 meter and prints
// loudness, peak and ReplayGain, to compare with `ffmpeg -af ebur128`
// and to time the decoding. --covers prints, as JSON, the albums the app
// would show without a cover (no embedded picture in their first tracks,
// no image in the folder), with their tracks; scripts/covers.py reads it.
// --json prints every album that way, with all tags; scripts/tags.py
// reads it. --repeats prints what each track plays more than once
// (`Repeats`): per file the time it took and its families, each a list
// of start-end in seconds; a .txt names the files, one a line.

import AVFoundation
import CrateCore
import Foundation

let arguments = CommandLine.arguments.dropFirst()
guard let folderArgument = arguments.first(where: { !$0.hasPrefix("--") }) else {
    FileHandle.standardError.write(Data("usage: crate-scan <folder> [--all]\n".utf8))
    exit(2)
}
let printAll = arguments.contains("--all")
let printAlbums = arguments.contains("--albums")
let folder = URL(fileURLWithPath: folderArgument)
let concurrency = arguments.firstIndex(of: "--concurrency")
    .flatMap { index in arguments.indices.contains(index + 1) ? Int(arguments[index + 1]) : nil } ?? 4

struct NullStore: LibraryStore {
    func load() throws -> LibrarySnapshot? { nil }
    func save(_ snapshot: LibrarySnapshot) throws {}
}

func describe(_ track: Track) -> String {
    func field(_ name: String, _ value: String?) -> String { "\(name)=\(value ?? "-")" }
    let number = [track.trackNumber.map(String.init), track.trackTotal.map(String.init)]
        .compactMap { $0 }.joined(separator: "/")
    let disc = [track.discNumber.map(String.init), track.discTotal.map(String.init)]
        .compactMap { $0 }.joined(separator: "/")
    return [
        track.url.lastPathComponent,
        field("title", track.title), field("artist", track.artist), field("albumArtist", track.albumArtist),
        field("album", track.album), field("track", number.nonEmpty), field("disc", disc.nonEmpty),
        field("year", track.year.map(String.init)), field("genre", track.genre),
        field("composer", track.composer), field("compilation", track.compilation ? "yes" : nil),
        field("artistSort", track.artistSort), field("albumSort", track.albumSort),
        field("trackGain", track.trackGain.map { String(format: "%.1f dB", $0) }),
        field("albumGain", track.albumGain.map { String(format: "%.1f dB", $0) }),
        String(format: "duration=%.1fs", track.duration),
    ].joined(separator: "  ")
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

/// Where a file's lyrics came from, if anywhere.
struct LyricsFinding: Sendable {
    enum Kind: String, CaseIterable, Sendable {
        case uslt = "USLT (MP3, plain)", sylt = "SYLT (MP3, timed)", lyr = "©lyr (M4A)", vorbis = "LYRICS (FLAC)"
        case lrc = ".lrc next to the file", lrcFolder = ".lrc in a lyrics/ subfolder"
        case txt = ".txt next to the file", txtFolder = ".txt in a lyrics/ subfolder"
    }
    var url: URL
    var kinds: [Kind]
    /// Whether the text carries [mm:ss] time stamps.
    var timed: Bool
}

/// Lyrics in a file's own tags.
func taggedLyrics(_ url: URL) async -> (kinds: [LyricsFinding.Kind], text: String?) {
    if url.pathExtension.lowercased() == "flac" {
        guard let flac = try? FLACMetadata.read(url) else { return ([], nil) }
        let text = flac.value("LYRICS") ?? flac.value("UNSYNCEDLYRICS") ?? flac.value("UNSYNCED LYRICS")
        return (text.map { _ in [.vorbis] } ?? [], text)
    }
    let asset = AVURLAsset(url: url)
    guard let items = try? await asset.load(.metadata) else { return ([], nil) }
    var kinds: [LyricsFinding.Kind] = []
    var text: String?
    for item in items {
        guard let identifier = item.identifier else { continue }
        let kind: LyricsFinding.Kind?
        switch identifier {
        case .id3MetadataUnsynchronizedLyric: kind = .uslt
        case .id3MetadataSynchronizedLyric: kind = .sylt
        case .iTunesMetadataLyrics: kind = .lyr
        default:
            // Ogg: a Vorbis comment, the key is its name.
            let name = (item.key as? String)?.uppercased() ?? ""
            kind = ["LYRICS", "UNSYNCEDLYRICS", "UNSYNCED LYRICS"].contains(name) ? .vorbis : nil
        }
        guard let kind, !kinds.contains(kind) else { continue }
        kinds.append(kind)
        if text == nil, let string = try? await item.load(.stringValue), !string.isEmpty { text = string }
    }
    return (kinds, text)
}

/// An .lrc with the file's name, next to it or in a lyrics/ subfolder.
func sidecar(_ url: URL) -> (kind: LyricsFinding.Kind, text: String)? {
    let base = url.deletingPathExtension().lastPathComponent
    let folder = url.deletingLastPathComponent()
    let candidates: [(LyricsFinding.Kind, URL)] = [(.lrc, folder.appendingPathComponent(base + ".lrc"))]
        + ["lyrics", "Lyrics"].map { (.lrcFolder, folder.appendingPathComponent($0).appendingPathComponent(base + ".lrc")) }
        + [(.txt, folder.appendingPathComponent(base + ".txt"))]
        + ["lyrics", "Lyrics"].map { (.txtFolder, folder.appendingPathComponent($0).appendingPathComponent(base + ".txt")) }
    for (kind, file) in candidates {
        guard let data = try? Data(contentsOf: file) else { continue }
        return (kind, String(decoding: data, as: UTF8.self))
    }
    return nil
}

/// "[mm:ss.xx]" as the LRC format has it, and "[mm:ss:xx]" as some
/// files in the wild have it.
let timeStamp = try! NSRegularExpression(pattern: "\\[\\d{1,2}:\\d{2}([.:]\\d{1,3})?\\]")

func countLyrics(in folder: URL, concurrency: Int) async throws {
    let started = Date()
    let files = try LibraryScanner().scan(folder).map(\.url).sorted { $0.path < $1.path }
    var findings: [LyricsFinding] = []
    var read = 0
    await withTaskGroup(of: LyricsFinding?.self) { group in
        var iterator = files.makeIterator()
        func enqueue() {
            guard let url = iterator.next() else { return }
            group.addTask {
                let tagged = await taggedLyrics(url)
                var kinds = tagged.kinds
                var text = tagged.text ?? ""
                if let side = sidecar(url) {
                    kinds.append(side.kind)
                    text += side.text
                }
                guard !kinds.isEmpty else { return nil }
                let timed = kinds.contains(.sylt) || timeStamp.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
                return LyricsFinding(url: url, kinds: kinds, timed: timed)
            }
        }
        for _ in 0..<max(1, concurrency) { enqueue() }
        for await finding in group {
            read += 1
            if read % 2000 == 0 { FileHandle.standardError.write(Data("\(read)/\(files.count)\n".utf8)) }
            if let finding { findings.append(finding) }
            enqueue()
        }
    }
    let elapsed = Date().timeIntervalSince(started)
    print("looked at \(files.count) files in \(String(format: "%.1f", elapsed))s")
    print("files with lyrics: \(findings.count) (\(findings.filter(\.timed).count) with time stamps)")
    for kind in LyricsFinding.Kind.allCases {
        let count = findings.filter { $0.kinds.contains(kind) }.count
        if count > 0 { print("  \(kind.rawValue): \(count)") }
    }
    var byExtension: [String: Int] = [:]
    for finding in findings { byExtension[finding.url.pathExtension.lowercased(), default: 0] += 1 }
    print("  by format: " + byExtension.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
    var folders: [String: Int] = [:]
    for finding in findings {
        folders[finding.url.deletingLastPathComponent().path.replacingOccurrences(of: folder.path, with: ""), default: 0] += 1
    }
    print("  in \(folders.count) folders")
    print()
    for (name, count) in folders.sorted(by: { $0.key < $1.key }) {
        print("\(count)\t\(name)")
    }
}

func findRepeats(in source: URL, concurrency: Int) async throws {
    let files: [URL]
    var isDirectory: ObjCBool = false
    FileManager.default.fileExists(atPath: source.path, isDirectory: &isDirectory)
    if isDirectory.boolValue {
        files = try LibraryScanner().scan(source).map(\.url).sorted { $0.path < $1.path }
    } else if source.pathExtension.lowercased() == "txt" {
        files = try String(contentsOf: source, encoding: .utf8).split(separator: "\n").map { URL(fileURLWithPath: String($0)) }
    } else {
        files = [source]
    }
    var lines = [String](repeating: "", count: files.count)
    await withTaskGroup(of: (Int, String).self) { group in
        var next = 0
        func enqueue() {
            guard next < files.count else { return }
            let index = next
            next += 1
            group.addTask {
                let t0 = Date()
                let families = (try? Repeats.read(files[index])) ?? []
                let text = families.map { family in
                    family.places.map { String(format: "%.2f-%.2f", $0.lowerBound, $0.upperBound) }.joined(separator: ",")
                }.joined(separator: "|")
                return (index, String(format: "%@\t%.2f\t%@", files[index].path, Date().timeIntervalSince(t0), text))
            }
        }
        for _ in 0..<max(1, concurrency) { enqueue() }
        for await (index, line) in group {
            lines[index] = line
            enqueue()
        }
    }
    for line in lines { print(line) }
}

func measureLoudness(in folder: URL, concurrency: Int) async throws {
    let started = Date()
    let files = try LibraryScanner().scan(folder).map(\.url).sorted { $0.path < $1.path }
    var seconds = 0.0
    await withTaskGroup(of: (URL, TrackLoudness?, Double, Double).self) { group in
        var iterator = files.makeIterator()
        func enqueue() {
            guard let url = iterator.next() else { return }
            group.addTask {
                let t0 = Date()
                let result = try? LoudnessMeter.measure(url)
                let length = (try? AVAudioFile(forReading: url)).map { Double($0.length) / $0.processingFormat.sampleRate } ?? 0
                return (url, result, Date().timeIntervalSince(t0), length)
            }
        }
        for _ in 0..<max(1, concurrency) { enqueue() }
        for await (url, result, took, length) in group {
            seconds += length
            if let result, let loudness = result.loudness {
                print(String(format: "%@  I=%.1f LUFS  peak=%.1f dBFS  gain=%+.1f dB  (%.0f s audio in %.1f s)",
                             url.lastPathComponent, loudness, 20 * log10(max(result.peak, 1e-9)), result.gain ?? 0, length, took))
            } else {
                print("\(url.lastPathComponent)  no result")
            }
            enqueue()
        }
    }
    let elapsed = Date().timeIntervalSince(started)
    print(String(format: "measured %d files, %.0f min of audio, in %.1f s (%.0fx realtime, %d in flight)",
                 files.count, seconds / 60, elapsed, seconds / max(elapsed, 0.001), concurrency))
}

/// Albums as JSON, with their tracks' tags. With `missingCoversOnly`,
/// only the albums without a cover, judged as `ArtworkCache` does: the
/// first three tracks' embedded pictures, then the folder's images.
func printAlbumsJSON(in folder: URL, concurrency: Int, missingCoversOnly: Bool) async throws {
    let library = Library(store: NullStore(), metadataReader: AVFoundationMetadataReader(), concurrency: concurrency)
    _ = try await library.addFolder(folder)
    let albums = Album.group(await library.tracks, roots: [folder])
    let reader = AVFoundationArtworkReader()
    var printed: [[String: Any]] = []
    for album in albums {
        if missingCoversOnly {
            var found = false
            for track in album.tracks.prefix(3) where (try? await reader.artwork(for: track.url)) != nil {
                found = true
                break
            }
            if found { continue }
        }
        printed.append([
            "folder": album.folder.path,
            "artist": album.artist,
            "title": album.title,
            "year": album.year as Any,
            "tracks": album.tracks.map { track -> [String: Any] in
                [
                    "file": track.url.path, "title": track.title, "artist": track.artist as Any,
                    "album": track.album as Any, "albumArtist": track.albumArtist as Any,
                    "track": track.trackNumber as Any, "trackTotal": track.trackTotal as Any,
                    "disc": track.discNumber as Any, "discTotal": track.discTotal as Any,
                    "year": track.year as Any, "genre": track.genre as Any, "compilation": track.compilation,
                    "duration": track.duration,
                ]
            },
        ])
    }
    let json = try JSONSerialization.data(withJSONObject: printed, options: [.prettyPrinted, .sortedKeys])
    FileHandle.standardOutput.write(json)
    let what = missingCoversOnly ? "albums without a cover" : "albums"
    FileHandle.standardError.write(Data("\(printed.count) of \(albums.count) \(what)\n".utf8))
}

// Below every declaration: a top-level constant such as `timeStamp` is
// initialised when the code reaches its line.
if let index = arguments.firstIndex(of: "--parity"), arguments.indices.contains(index + 1) {
    // The folder is the first argument; the directory follows the flag.
    try await Parity.run(
        source: folder, directory: URL(fileURLWithPath: arguments[index + 1]), concurrency: concurrency)
    exit(0)
}
if arguments.contains("--repeats") {
    try await findRepeats(in: folder, concurrency: concurrency)
    exit(0)
}
if arguments.contains("--loudness") {
    try await measureLoudness(in: folder, concurrency: concurrency)
    exit(0)
}
if arguments.contains("--covers") || arguments.contains("--json") {
    try await printAlbumsJSON(in: folder, concurrency: concurrency, missingCoversOnly: arguments.contains("--covers"))
    exit(0)
}
if arguments.contains("--lyrics") {
    try await countLyrics(in: folder, concurrency: concurrency)
    exit(0)
}

let started = Date()
let library = Library(store: NullStore(), metadataReader: AVFoundationMetadataReader(), concurrency: concurrency)
let summary = try await library.addFolder(folder)
let tracks = await library.tracks
let elapsed = Date().timeIntervalSince(started)

func count(_ keyPath: KeyPath<Track, String?>) -> Int { tracks.filter { $0[keyPath: keyPath] == nil }.count }
func count(_ keyPath: KeyPath<Track, Int?>) -> Int { tracks.filter { $0[keyPath: keyPath] == nil }.count }

print("scanned \(folder.path) in \(String(format: "%.1f", elapsed))s")
print("added \(summary.added), failed \(summary.failed)")
print("missing: artist \(count(\.artist)), album \(count(\.album)), albumArtist \(count(\.albumArtist)), " +
      "trackNumber \(count(\.trackNumber)), discNumber \(count(\.discNumber)), year \(count(\.year)), genre \(count(\.genre))")
print("title fell back to file name: \(tracks.filter { $0.title == $0.url.deletingPathExtension().lastPathComponent }.count)")
print("albums: \(await library.albums.count)")
print()
for track in tracks where printAll || track.artist == nil || track.album == nil || track.trackNumber == nil {
    print(describe(track))
}

if printAlbums {
    print("")
    for album in Album.group(tracks, roots: [folder]) {
        let folder = album.folder.path.replacingOccurrences(of: folder.path, with: "")
        print("\(album.artist) — \(album.title) (\(album.tracks.count))  \(folder)")
    }
}
