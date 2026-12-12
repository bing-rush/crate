// Copyright (C) 2026 Christian Kierdorf
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import CrateCore

/// For trying the app out from a script, only with CRATE_HOME set: the
/// app then keeps everything under that folder (index, favorites, queue,
/// covers, ...) beside the real data, stays out of Now Playing and
/// leaves its own key in the defaults alone, carries out the lines written to `$CRATE_HOME/command` and
/// says twice a second in `$CRATE_HOME/state` what it shows and plays.
/// CRATE_VOLUME=0 keeps it silent, CRATE_BACKGROUND leaves the window
/// behind the others.
///
///   add <folder> | remove <n> | rescan | open <file> (as Finder does)
///   select <part of an album title> | select all|favorites|added|played|none
///   search <text> (empty clears) | reveal (the bar's cover)
///   play (the selection, as the toolbar does) | play <n> (row of the shown list)
///   next-up <n> | last-up <n> (Play Next, Play Last for that row)
///   toggle | next | previous | seek <seconds> | skip <seconds> | volume <0..1>
///   shuffle on|off | repeat off|all|one | favorite (the playing track)
///   upnext | lyrics | practice (each with on|off)
///   tempo <0.5..2> | key <semitones> | cents <n> | reset
///   loop <start> <end> | loop toggle | loop clear
///   passage <family> <place> (loops that place of the repeats found)
///   shot <file.png> | close (the window) | quit
@MainActor
final class Trial {
    /// The trial's folder; nil in a normal run.
    static let home: URL? = ProcessInfo.processInfo.environment["CRATE_HOME"]
        .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
    static let volume: Float? = ProcessInfo.processInfo.environment["CRATE_VOLUME"].flatMap(Float.init)
    static let staysBehind = home != nil && ProcessInfo.processInfo.environment["CRATE_BACKGROUND"] != nil

    private unowned let model: PlayerModel
    private let home: URL
    private var timer: Timer?
    /// Counts the commands carried out, so a script can wait for its own.
    private var done = 0

    init?(model: PlayerModel) {
        guard let home = Trial.home else { return nil }
        self.model = model
        self.home = home
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        if let volume = Trial.volume { model.volume = min(max(volume, 0), 1) }
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.look() }
        }
    }

    private func look() {
        let file = home.appendingPathComponent("command")
        if let text = try? String(contentsOf: file, encoding: .utf8) {
            try? FileManager.default.removeItem(at: file)
            for line in text.split(separator: "\n") {
                run(line.trimmingCharacters(in: .whitespaces))
                done += 1
            }
        }
        writeState()
    }

    private func writeState() {
        let track = model.current
        let practice = model.practice
        var lines = [
            "commands: \(done)",
            "loaded: \(model.isLoaded) scanning: \(model.isScanning)",
            "library: \(model.albums.count) albums, \(model.tracks.count) tracks, \(model.folders.count) folders",
            "status: \(model.statusText)",
            "error: \(model.lastError ?? "-")",
            "selection: \(selectionText) shown: \(shownTracks.count) tracks",
            "search: \(model.searchText.isEmpty ? "-" : model.searchText) -> \(model.filteredAlbums.count) albums, \(model.filteredTracks.count) tracks",
            "track: \(track.map { "\($0.title) | \($0.artist ?? "-") | \($0.album ?? "-")" } ?? "-")",
            "file: \(track?.url.path ?? "-")",
            "playing: \(model.isPlaying) position: \(String(format: "%.2f", model.currentTime)) of \(String(format: "%.2f", model.duration))",
            "gain: \(track.map { String(format: "%+.2f dB", model.gain(for: $0)) } ?? "-") volume: \(model.volume)",
            "queue: \(model.queue.count) entries, \(model.upcoming.count) upcoming, shuffle: \(model.queue.isShuffled) repeat: \(model.queue.repeatMode)",
            "favorite: \(track.map { model.isFavorite($0) } ?? false) favorites: \(model.favoriteTracks.count)",
            "lyrics: \(model.lyrics == nil ? "none" : "there") pane: \(model.showsLyrics) upnext: \(model.showsUpNext) practice: \(model.showsPractice)",
            "tempo: \(practice.tempo) key: \(practice.semitones) cents: \(practice.cents) loop: \(practice.loop.map { String(format: "%.2f-%.2f", $0.start, $0.end) } ?? "-") off: \(practice.loopOff)",
            "window: \(mainWindow.map { $0.isVisible ? "shown" : "hidden" } ?? "none")",
            "repeats: \(model.repeats.count) families, \(model.repeats.reduce(0) { $0 + $1.places.count }) places",
        ]
        lines += model.repeats.enumerated().map { index, family in
            "  repeat \(index): " + family.places.map { String(format: "%.2f-%.2f", $0.lowerBound, $0.upperBound) }.joined(separator: " ")
        }
        lines += model.upcoming.prefix(5).map { "  next: \($0.track.title)" }
        lines += shownTracks.prefix(5).enumerated().map { "  \($0.offset): \($0.element.title)" }
        try? (lines.joined(separator: "\n") + "\n")
            .write(to: home.appendingPathComponent("state"), atomically: true, encoding: .utf8)
    }

    private var selectionText: String {
        switch model.selection {
        case .album(let id): return "album \(model.albums.first { $0.id == id }?.title ?? "?")"
        case .allTracks: return "all"
        case .favorites: return "favorites"
        case .recentlyAdded: return "added"
        case .recentlyPlayed: return "played"
        case nil: return "-"
        }
    }

    /// The rows of the detail column, as the window lists them.
    private var shownTracks: [Track] {
        switch model.detail {
        case .album(let id): return model.albums.first { $0.id == id }?.tracks ?? []
        case .allTracks: return model.filteredTracks
        case .favorites: return model.favoriteTracks
        case .recentlyAdded: return model.recentlyAddedTracks
        case .recentlyPlayed: return model.recentlyPlayedTracks
        case nil: return []
        }
    }

    private func run(_ line: String) {
        let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
        let argument = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
        // "nan" and "inf" are numbers to the parser and a trap for what takes them.
        let numbers = argument.split(separator: " ").compactMap { Double($0) }.filter { $0.isFinite && abs($0) < 1e9 }
        let row = Int(argument).flatMap { shownTracks.indices.contains($0) ? $0 : nil }
        let model = model
        switch parts.first {
        case "add": Task { await model.addFolder(URL(fileURLWithPath: argument, isDirectory: true)) }
        case "remove":
            if let n = Int(argument), model.folders.indices.contains(n) {
                let folder = model.folders[n]
                Task { await model.removeFolder(folder) }
            }
        case "rescan": Task { await model.rescan() }
        case "open": Task { await model.open([URL(fileURLWithPath: argument)]) }
        case "select":
            switch argument {
            case "all": model.selection = .allTracks
            case "favorites": model.selection = .favorites
            case "added": model.selection = .recentlyAdded
            case "played": model.selection = .recentlyPlayed
            case "none": model.selection = nil
            default:
                if let album = model.albums.first(where: { $0.title.localizedCaseInsensitiveContains(argument) }) {
                    model.selection = .album(album.id)
                }
            }
        case "search": model.searchText = argument
        case "reveal": model.showCurrentAlbum()
        case "play":
            if argument.isEmpty {
                if case .album(let id) = model.detail, let album = model.albums.first(where: { $0.id == id }) {
                    model.play(album: album)
                } else if !shownTracks.isEmpty {
                    model.play(tracks: shownTracks)
                }
            } else if let row {
                if case .album(let id) = model.detail, let album = model.albums.first(where: { $0.id == id }) {
                    model.play(album: album, startingAt: row)
                } else {
                    model.play(tracks: shownTracks, startingAt: row)
                }
            }
        case "next-up": if let row { model.playNext([shownTracks[row]]) }
        case "last-up": if let row { model.playLater([shownTracks[row]]) }
        case "toggle": model.togglePlayPause()
        case "next": model.next()
        case "previous": model.previous()
        case "seek": if let seconds = numbers.first { model.seek(to: seconds) }
        case "skip": if let seconds = numbers.first { model.skip(by: seconds) }
        case "volume": if let value = numbers.first { model.volume = Float(min(max(value, 0), 1)) }
        case "shuffle": model.setShuffle(argument == "on")
        case "repeat":
            switch argument {
            case "all": model.setRepeat(.all)
            case "one": model.setRepeat(.one)
            default: model.setRepeat(.off)
            }
        case "favorite": model.toggleCurrentFavorite()
        case "upnext": model.showsUpNext = argument == "on"
        case "lyrics": model.showsLyrics = argument == "on"
        case "practice": model.showsPractice = argument == "on"
        case "tempo": if let value = numbers.first { model.setTempo(value) }
        case "key": if let value = numbers.first { model.transpose(by: Int(value) - model.practice.semitones) }
        case "cents": if let value = numbers.first { model.setCents(Int(value)) }
        case "reset": model.resetSound()
        case "loop":
            if argument == "toggle" {
                model.toggleLoop()
            } else if argument == "clear" {
                model.clearLoop()
            } else if numbers.count == 2 {
                model.setLoop(PracticeLoop(start: numbers[0], end: numbers[1]))
            }
        case "passage":
            if numbers.count == 2 { model.loopRepeat(family: Int(numbers[0]), place: Int(numbers[1])) }
        case "shot": shot(argument)
        case "close": mainWindow?.performClose(nil)
        case "quit": NSApp.terminate(nil)
        default: break
        }
    }

    private var mainWindow: NSWindow? {
        // Not by its title: that is the shown list's ("All Tracks").
        NSApp.windows.first { $0.canBecomeMain && !($0 is NSPanel) && $0.title != "Crate Help" }
    }

    /// The window as the app draws it, as a PNG: needs no leave to record
    /// the screen, and works where a screen capture shows the desktop
    /// only (over ssh) or another window (a covered one, another Space).
    /// An open popover (Up Next) goes into `<name>-popover.png` beside it.
    private func shot(_ path: String) {
        guard !path.isEmpty, let main = mainWindow else { return }
        let url = URL(fileURLWithPath: path)
        Trial.write(main.attachedSheet ?? main, to: url)
        if let popover = NSApp.windows.first(where: { $0.isVisible && String(describing: type(of: $0)).contains("Popover") }) {
            let name = url.deletingPathExtension().lastPathComponent + "-popover.png"
            Trial.write(popover, to: url.deletingLastPathComponent().appendingPathComponent(name))
        }
    }

    private static func write(_ window: NSWindow, to url: URL) {
        guard let view = window.contentView?.superview ?? window.contentView,
              let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else { return }
        view.cacheDisplay(in: view.bounds, to: image)
        try? image.representation(using: .png, properties: [:])?.write(to: url)
    }
}
