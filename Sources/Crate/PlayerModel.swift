// Copyright (C) 2026 Christian Kierdorf
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import CrateCore
import Foundation

typealias PlayQueueRepeat = PlayQueue.RepeatMode

/// The one piece of UI state: a snapshot of the library for the views,
/// the queue, and the player. Everything the views call goes through
/// here; the views never touch `Library` or `AudioPlayer` directly.
@MainActor
final class PlayerModel: ObservableObject {
    // ObservableObject rather than @Observable: the app runs on macOS 12.
    @Published private(set) var folders: [URL] = []
    @Published private(set) var tracks: [Track] = []
    @Published private(set) var albums: [Album] = []
    @Published private(set) var queue = PlayQueue()
    @Published private(set) var isPlaying = false
    /// The position, kept in `clock` so that its ticks reach only the
    /// views that show it.
    private(set) var currentTime: TimeInterval {
        get { clock.time }
        set { if clock.time != newValue { clock.time = newValue } }
    }
    let clock = PlayClock()
    /// Cover of the album the current track belongs to, for the player bar.
    @Published private(set) var currentArtwork: CGImage?
    /// Bumped after a rescan, which may have found covers for albums
    /// that had none: the views' artwork tasks include it in their ids,
    /// so they ask again (the album ids stay the same).
    @Published private(set) var artworkGeneration = 0
    @Published private(set) var isScanning = false
    /// False until the saved library has been read; until then the views
    /// must not show the empty state as if there were no folder.
    @Published private(set) var isLoaded = false
    /// Files read so far and files to read, while a scan is in its reading
    /// phase; nil while it lists the folder.
    @Published private(set) var scanProgress: (read: Int, total: Int)?
    @Published private(set) var lastScan: Library.RescanSummary?
    @Published var lastError: String?
    /// A one-line result of something the user just did, shown in the
    /// footer until the next scan; nil most of the time.
    @Published private(set) var notice: String?
    /// Whether this copy of Crate is what Finder opens audio files with.
    @Published private(set) var opensAudioFiles = false
    @Published var selection: Selection?
    @Published var searchText = "" {
        didSet { updateSearch() }
    }
    /// Albums for the grid, narrowed by the search field.
    @Published private(set) var filteredAlbums: [Album] = []
    /// Every track in album order, narrowed by the search field.
    @Published private(set) var filteredTracks: [Track] = []
    /// The tracks marked with a heart. Saved in a file of their own, so
    /// a tap on a heart never rewrites the library's index.
    @Published private(set) var favorites = Favorites()
    /// The favorites in album order, narrowed by the search field.
    @Published private(set) var favoriteTracks: [Track] = []
    /// What was played, newest first; its own small file, like the
    /// favorites.
    @Published private(set) var history = History()
    /// The newest files of the library, narrowed by the search field.
    @Published private(set) var recentlyAddedTracks: [Track] = []
    /// The history's tracks, narrowed by the search field.
    @Published private(set) var recentlyPlayedTracks: [Track] = []
    /// `Track.recentlyAdded` of the whole library, computed with the grid.
    private var recentlyAdded: [Track] = []

    /// What the detail column shows: one album, every track, the
    /// favorites, or one of the recent lists.
    enum Selection: Hashable {
        case album(Album.ID)
        case allTracks
        case favorites
        case recentlyAdded
        case recentlyPlayed
    }

    /// Whether the player bar shows the Up Next popover. Held here so the
    /// Playback menu can toggle it.
    @Published var showsUpNext = false
    /// The current track's lyrics, from an .lrc beside it or its tags;
    /// nil while there are none. Looked up when the track loads.
    @Published private(set) var lyrics: Lyrics?
    /// Whether the detail column shows the lyrics pane; it appears only
    /// while the track has lyrics.
    @Published var showsLyrics = false

    /// How the current track is practised: tempo, key, tuning, loop.
    @Published private(set) var practice = PracticeSettings.neutral
    /// Where the next loop starts, between "Set Loop Start" and "Set Loop
    /// End" while there is no loop yet.
    @Published private(set) var loopStartMark: TimeInterval?
    /// The current track's outline; nil while it is read.
    @Published private(set) var waveform: Waveform?
    /// What the current track plays more than once, for the practice
    /// panel to offer as loops; empty while it is looked for, and for a
    /// track without repeats.
    @Published private(set) var repeats: [RepeatFamily] = []
    /// The rows the panel keeps room for: those of `repeats`, and
    /// while the next track's are looked for those of the last one.
    /// Emptied and filled again, the panel shrank and grew at every
    /// change of track, and everything above it with it.
    @Published private(set) var repeatsRoom = 0
    /// Whether the practice panel sits above the player bar. Closed until
    /// the sliders button opens it; the window keeps it across launches.
    /// The Practice menu works either way.
    @Published var showsPractice = Trial.home == nil && UserDefaults.standard.bool(forKey: "showsPractice") {
        didSet {
            // A trial run leaves the user's defaults alone.
            if Trial.home == nil { UserDefaults.standard.set(showsPractice, forKey: "showsPractice") }
            // The outline is read only for the open panel.
            if showsPractice, waveform == nil, let current {
                loadWaveform(for: current)
            } else if !showsPractice, waveform == nil {
                waveformTask?.cancel()
            }
            // The search runs for the open panel only: stopped when it
            // closes, taken up again when it opens.
            if !showsPractice {
                repeatsTask?.cancel()
            } else if waveform != nil, let current, repeatsID != current.id {
                loadRepeats(for: current)
            }
        }
    }
    @Published var volume: Float = 1 {
        didSet { player.volume = volume }
    }
    /// Hi-Fi Direct Mode (default ON): native CoreAudio sample-rate matching +
    /// bypass ReplayGain attenuation and software limiter.
    @Published var hiFiDirectMode: Bool = UserDefaults.standard.object(forKey: "hiFiDirectMode") as? Bool ?? true {
        didSet {
            if Trial.home == nil {
                UserDefaults.standard.set(hiFiDirectMode, forKey: "hiFiDirectMode")
            }
            player.hiFiDirectMode = hiFiDirectMode
            streamQuality = player.streamQuality
        }
    }
    /// Bass enhancement (0.0 = off, 1.0 = max). Defaults to 0.55 for punchy, deep bass.
    @Published var bassBoost: Double = UserDefaults.standard.object(forKey: "bassBoost") as? Double ?? 0.55 {
        didSet {
            let clamped = min(max(bassBoost, 0), 1)
            if clamped != bassBoost {
                bassBoost = clamped
                return
            }
            if Trial.home == nil {
                UserDefaults.standard.set(clamped, forKey: "bassBoost")
            }
            player.bassBoost = clamped
        }
    }
    /// Real-time codec, bit depth, sample rate, and direct-mode status.
    @Published private(set) var streamQuality: AudioStreamQuality?

    private let library: Library
    private let player: any AudioPlayer
    private let artworkCache: ArtworkCache
    private let favoritesStore: any FavoritesStore
    private let historyStore: any HistoryStore
    private let playbackStore: any PlaybackStateStore
    private let loudnessAnalyzer: LoudnessAnalyzer
    private var analysisTask: Task<Void, Never>?
    /// The measured loudness of files without ReplayGain tags; grows
    /// while the analysis runs.
    private var loudness = Loudness()
    /// Files measured so far and files to measure, while the analysis
    /// runs; nil otherwise.
    @Published private(set) var analysisProgress: LoudnessAnalyzer.Progress?
    private let lyricsSource: any LyricsSource
    private let practiceStore: any PracticeStore
    private let bookmarksStore: any BookmarksStore
    /// Where each audiobook was left; set while it plays, written with
    /// the playback state.
    private var bookmarks = Bookmarks()
    private var savedBookmarks = Bookmarks()
    /// When the track playing was paused, for the rewind of an audiobook
    /// that plays on; nil once something else moved the playhead.
    private var pausedAt: Date?
    private var practiceBook = PracticeBook()
    /// Stores whose file could not be read at launch. Their in-memory
    /// value is empty, not the user's data, so they are never written
    /// back: one broken file must not take the others' contents along.
    private var unreadableStores: Set<Store> = []
    private enum Store { case favorites, history, practice, bookmarks }
    private var practiceSaveTask: Task<Void, Never>?
    private var waveformTask: Task<Void, Never>?
    private var repeatsTask: Task<Void, Never>?
    /// The track `repeats` was found for; nil while it is looked for
    /// or was not looked for at all.
    private var repeatsID: Track.ID?
    private var ticker: Timer?
    private var artworkTask: Task<Void, Never>?
    private var lyricsTask: Task<Void, Never>?
    private var searchIndex = SearchIndex(albums: [])
    private var searchTask: Task<Void, Never>?
    /// Set by `live()`; nil in tests and previews.
    var nowPlaying: NowPlaying?
    /// Set by `live()` in a trial run (CRATE_HOME); nil otherwise.
    private var trial: Trial?
    /// What the menu bar shows, published only when that changes.
    let menu = MenuState()

    init(
        library: Library, player: any AudioPlayer, artwork: ArtworkCache, favorites: any FavoritesStore,
        playback: any PlaybackStateStore, history: any HistoryStore, loudness: any LoudnessStore,
        practice: any PracticeStore, bookmarks: any BookmarksStore, lyrics: any LyricsSource = FileLyricsSource()
    ) {
        self.practiceStore = practice
        self.bookmarksStore = bookmarks
        self.library = library
        self.player = player
        self.artworkCache = artwork
        self.favoritesStore = favorites
        self.historyStore = history
        self.loudnessAnalyzer = LoudnessAnalyzer(store: loudness)
        self.playbackStore = playback
        self.lyricsSource = lyrics
        player.hiFiDirectMode = self.hiFiDirectMode
        player.bassBoost = self.bassBoost
        player.onFinished = { [weak self] in self?.trackFinished() }
        menu.follow(self)
    }

    /// The real thing: JSON index in Application Support, AVFoundation
    /// for tags and audio.
    static func live() -> PlayerModel {
        // A trial run (CRATE_HOME) keeps all of it in its own folder.
        func file(_ name: String, _ standard: () throws -> URL) -> URL {
            if let home = Trial.home { return home.appendingPathComponent(name) }
            return (try? standard()) ?? FileManager.default.temporaryDirectory.appendingPathComponent("crate-\(name)")
        }
        let library = Library(
            store: JSONLibraryStore(fileURL: file("library.json") { try JSONLibraryStore.defaultFileURL(appName: "Crate") }),
            metadataReader: AVFoundationMetadataReader())
        let artworkDirectory = Trial.home?.appendingPathComponent("Artwork", isDirectory: true)
            ?? (try? ArtworkCache.defaultDirectory(appName: "Crate"))
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("crate-artwork", isDirectory: true)
        let artwork = ArtworkCache(directory: artworkDirectory, reader: AVFoundationArtworkReader())
        let playbackDirectory = Trial.home
            ?? (try? JSONPlaybackStateStore.defaultDirectory(appName: "Crate"))
            ?? FileManager.default.temporaryDirectory
        let model = PlayerModel(
            library: library, player: AVAudioEngineBackend(), artwork: artwork,
            favorites: JSONFavoritesStore(
                fileURL: file("favorites.json") { try JSONFavoritesStore.defaultFileURL(appName: "Crate") }),
            playback: JSONPlaybackStateStore(directory: playbackDirectory),
            history: JSONHistoryStore(fileURL: file("history.json") { try JSONHistoryStore.defaultFileURL(appName: "Crate") }),
            loudness: JSONLoudnessStore(
                fileURL: file("loudness.json") { try JSONLoudnessStore.defaultFileURL(appName: "Crate") }),
            practice: JSONPracticeStore(
                fileURL: file("practice.json") { try JSONPracticeStore.defaultFileURL(appName: "Crate") }),
            bookmarks: JSONBookmarksStore(
                fileURL: file("bookmarks.json") { try JSONBookmarksStore.defaultFileURL(appName: "Crate") }))
        // A trial stays out of Now Playing: the media keys and the
        // Control Centre entry belong to whatever the user plays.
        if Trial.home == nil {
            model.nowPlaying = NowPlaying(model: model)
        }
        model.trial = Trial(model: model)
        return model
    }

    var current: Track? { queue.current }

    var selectedAlbum: Album? {
        guard case .album(let id) = selection else { return nil }
        return albums.first { $0.id == id }
    }

    /// What the detail column shows. Differs from `selection` while a
    /// search hides the selected album from the grid: then the search
    /// results take the detail, and the album returns with its tile.
    var detail: Selection? {
        guard case .album(let id) = selection else { return selection }
        if !SearchQuery(searchText).isEmpty, !filteredAlbums.contains(where: { $0.id == id }) {
            return .allTracks
        }
        return selection
    }

    /// One line for the sidebar footer: what the last scan did, otherwise
    /// the size of the library.
    var statusText: String {
        if let notice {
            return notice
        }
        if isScanning {
            if let scanProgress, scanProgress.total > 0 {
                return "Scanning… \(scanProgress.read.formatted()) of \(scanProgress.total.formatted()) files"
            }
            return "Scanning…"
        }
        if let analysisProgress {
            return "Measuring loudness… \(analysisProgress.done.formatted()) of \(analysisProgress.total.formatted()) files · \(librarySize)"
        }
        if let scan = lastScan {
            var parts: [String] = []
            if scan.added > 0 { parts.append("\(scan.added) added") }
            if scan.updated > 0 { parts.append("\(scan.updated) updated") }
            if scan.removed > 0 { parts.append("\(scan.removed) removed") }
            if scan.failed > 0 { parts.append("\(scan.failed) unreadable") }
            let change = parts.isEmpty ? "Nothing changed" : parts.joined(separator: ", ")
            return "\(change) · \(librarySize)"
        }
        return librarySize
    }

    private var librarySize: String {
        let tracks = tracks.count == 1 ? "1 track" : "\(tracks.count.formatted()) tracks"
        let folders = folders.count == 1 ? "1 folder" : "\(folders.count) folders"
        return "\(tracks) in \(folders)"
    }

    /// Stored rather than computed: every published change redraws the
    /// views, the playback clock four times a second, and filtering a
    /// large library on each redraw stalled typing. A search runs off the
    /// main actor; the field shows what was typed right away.
    private func updateSearch() {
        searchTask?.cancel()
        let query = SearchQuery(searchText)
        let index = searchIndex
        if query.isEmpty {
            filteredAlbums = index.albums
            filteredTracks = index.tracks
            listsChanged()
            return
        }
        searchTask = Task {
            let result = await Task.detached(priority: .userInitiated) { index.search(query) }.value
            guard !Task.isCancelled else { return }
            filteredAlbums = result.albums
            filteredTracks = result.tracks
            listsChanged()
        }
    }

    /// The three flat lists follow the search: each is its own order
    /// narrowed to the tracks the search left.
    private func listsChanged() {
        favoriteTracks = favorites.filter(filteredTracks)
        if SearchQuery(searchText).isEmpty {
            recentlyAddedTracks = recentlyAdded
            recentlyPlayedTracks = history.tracks(from: tracks)
        } else {
            let shown = Set(filteredTracks.map(\.id))
            recentlyAddedTracks = recentlyAdded.filter { shown.contains($0.id) }
            recentlyPlayedTracks = history.tracks(from: filteredTracks)
        }
    }

    // MARK: - History

    /// The id the history was last told about, so a track counts once
    /// per start, not once per pause and play.
    private var recordedID: String?

    /// Writes the file right away, like the favorites: a few kilobytes.
    private func recordPlay(_ track: Track) {
        guard recordedID != track.id else { return }
        recordedID = track.id
        history.record(track)
        listsChanged()
        saveHistory()
    }

    private func saveHistory() {
        guard !unreadableStores.contains(.history) else { return }
        try? historyStore.save(history)
    }

    /// The artist view: the search field takes "artist:Name" and the
    /// grid shows that artist's albums. The search field is the whole
    /// mechanism, so clearing it is the way back.
    func showAlbums(ofArtist artist: String) {
        searchText = SearchQuery.text(forArtist: artist)
    }

    /// Selects the album the current track belongs to, as the click on
    /// the cover in the player bar asks. A search that hides the album is
    /// cleared first, or the detail would keep showing the results.
    func showCurrentAlbum() {
        guard let track = current,
              let album = albums.first(where: { album in album.tracks.contains { $0.id == track.id } })
        else { return }
        if !SearchQuery(searchText).isEmpty, !filteredAlbums.contains(where: { $0.id == album.id }) {
            searchText = ""
        }
        selection = .album(album.id)
        revealCount += 1
    }

    /// Counts the calls to `showCurrentAlbum`, so the grid scrolls to the
    /// album even when it was already selected and only scrolled away.
    @Published private(set) var revealCount = 0

    // MARK: - Favorites

    func isFavorite(_ track: Track) -> Bool { favorites.contains(track) }

    /// Whether every track of the album has a heart.
    func isFavorite(_ album: Album) -> Bool { favorites.containsAll(album.tracks) }

    func toggleFavorite(_ track: Track) {
        favorites.toggle(track)
        favoritesChanged()
    }

    /// Hearts the whole album, or takes the hearts off all of it.
    func setFavorite(_ on: Bool, album: Album) {
        favorites.set(on, for: album.tracks)
        favoritesChanged()
    }

    /// The Playback menu's item, for the track that is playing.
    func toggleCurrentFavorite() {
        guard let current else { return }
        toggleFavorite(current)
    }

    // MARK: - Finder

    /// Reveals the track's file in Finder.
    func showInFinder(_ track: Track) {
        NSWorkspace.shared.activateFileViewerSelecting([track.url])
    }

    /// Reveals the album's folder in Finder.
    func showInFinder(album: Album) {
        NSWorkspace.shared.activateFileViewerSelecting([album.folder])
    }

    /// The Playback menu's item, for the track that is playing.
    func showCurrentInFinder() {
        guard let current else { return }
        showInFinder(current)
    }

    /// Writes the file right away, on the main actor: it is a few
    /// kilobytes in Application Support, and writing it in order is what
    /// matters after two quick taps.
    private func favoritesChanged() {
        listsChanged()
        guard !unreadableStores.contains(.favorites) else { return }
        do {
            try favoritesStore.save(favorites)
        } catch {
            lastError = "Could not save the favorites: \(error.localizedDescription)"
        }
    }

    // MARK: - Library

    private var startTask: Task<Void, Never>?

    /// Loads the saved library once; later calls just wait for that.
    func start() async {
        if startTask == nil {
            startTask = Task {
                // Each file on its own: in one block, a broken favorites
                // file left practice and bookmarks unread, and their next
                // save overwrote the intact files with almost nothing.
                var errors: [String] = []
                do {
                    try await library.load()
                } catch {
                    errors.append("Could not load the library: \(error.localizedDescription)")
                }
                do {
                    favorites = try favoritesStore.load() ?? Favorites()
                } catch {
                    unreadableStores.insert(.favorites)
                    errors.append("Could not read the favorites: \(error.localizedDescription)")
                }
                do {
                    history = try historyStore.load() ?? History()
                } catch {
                    unreadableStores.insert(.history)
                    errors.append("Could not read the history: \(error.localizedDescription)")
                }
                do {
                    practiceBook = try practiceStore.load() ?? PracticeBook()
                } catch {
                    unreadableStores.insert(.practice)
                    errors.append("Could not read the practice settings: \(error.localizedDescription)")
                }
                do {
                    bookmarks = try bookmarksStore.load() ?? Bookmarks()
                    savedBookmarks = bookmarks
                } catch {
                    unreadableStores.insert(.bookmarks)
                    errors.append("Could not read the bookmarks: \(error.localizedDescription)")
                }
                lastError = errors.first
                await refresh()
                isLoaded = true
                opensAudioFiles = DefaultApp.opensAudioFiles
                loudness = await loudnessAnalyzer.load()
                restorePlayback()
                // An index from an older version lacks tags this one
                // reads: re-read the files once, with the grid already up
                // and the footer showing the progress.
                if await library.needsRescan {
                    await rescan()
                } else {
                    startAnalysis()
                }
            }
        }
        await startTask?.value
    }

    // MARK: - Default app

    /// Crate > Use Crate for Audio Files: binds every audio type to this
    /// copy of the app. Reported in the footer, not in a dialog.
    func makeDefaultForAudioFiles() async {
        let failed = await DefaultApp.claimAudioFiles()
        opensAudioFiles = DefaultApp.opensAudioFiles
        if failed.isEmpty {
            notice = "Finder now opens audio files with Crate"
            lastError = nil
        } else {
            lastError = "Could not register Crate for: \(failed.joined(separator: ", "))"
        }
    }

    /// What Finder hands over (double-click, drop on the Dock icon, Open
    /// With). Folders are added to the library. A file that is in the
    /// library plays with its album queued from that track; files from
    /// elsewhere play as given, in Finder's order, without touching the
    /// library.
    func open(_ urls: [URL]) async {
        await start()
        var folders: [URL] = []
        var files: [URL] = []
        for url in urls {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
                folders.append(url)
            } else {
                files.append(url)
            }
        }
        for folder in folders {
            await addFolder(folder)
        }
        guard !files.isEmpty else { return }

        if files.count == 1, let album = albums.first(where: { album in album.tracks.contains { $0.id == files[0].standardizedFileURL.path } }),
           let index = album.tracks.firstIndex(where: { $0.id == files[0].standardizedFileURL.path }) {
            play(album: album, startingAt: index)
            return
        }
        var tracks: [Track] = []
        var failed: [String] = []
        for file in files {
            if let known = self.tracks.first(where: { $0.id == file.standardizedFileURL.path }) {
                tracks.append(known)
            } else if let probed = try? await library.probe(file) {
                tracks.append(probed)
            } else {
                failed.append(file.lastPathComponent)
            }
        }
        if !tracks.isEmpty {
            play(tracks: tracks)
        }
        // After play: a successful load clears the error line.
        if !failed.isEmpty {
            lastError = "Cannot open \(failed.joined(separator: ", "))"
        }
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Add"
        panel.message = "Choose a folder with music. Subfolders are included."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await addFolder(url) }
    }

    func addFolder(_ url: URL) async {
        await scanning { try await self.library.addFolder(url, progress: self.progress) }
    }

    /// Forgets the folder and its tracks. Nothing on disk is touched; the
    /// folder can be added again any time. Queued tracks from it go too,
    /// and if the one playing was among them, playback stops.
    func removeFolder(_ url: URL) async {
        do {
            try await library.removeFolder(url)
        } catch {
            lastError = "Could not remove the folder: \(error.localizedDescription)"
            return
        }
        lastScan = nil
        favorites.removeAll(under: url)
        favoritesChanged()
        history.removeAll(under: url)
        saveHistory()
        practiceBook.removeAll(under: url)
        if !unreadableStores.contains(.practice) { try? practiceStore.save(practiceBook) }
        bookmarks.removeAll(under: url)
        saveBookmarks()
        analysisTask?.cancel()
        await loudnessAnalyzer.removeAll(under: url)
        loudness = await loudnessAnalyzer.load()
        let wasCurrent = current
        queue.removeAll { Library.isUnder($0.url, url) }
        if let wasCurrent, current?.id != wasCurrent.id {
            stop()
            // The cursor already moved on; nothing is loaded until the user
            // starts something, so the bar should not claim a track either.
            queue.clear()
        } else {
            preloadNext()
        }
        await refresh()
        // Cancelled above; on with the tracks that are left.
        startAnalysis()
    }

    func rescan() async {
        // A rescan is the moment to look again at albums that had no
        // cover last time.
        await artworkCache.forgetMissing()
        await scanning { try await self.library.rescan(progress: self.progress) }
        artworkGeneration += 1
        if let current { loadArtwork(for: current) }
    }

    private var progress: Library.Progress {
        { [weak self] read, total in Task { @MainActor in self?.scanProgress = (read, total) } }
    }

    /// Files the last scan could not read, for the File menu.
    var unreadableFiles: [URL] { lastScan?.failedFiles ?? [] }

    /// Selects the files the last scan could not read in Finder, so the
    /// user can see what they are and fix or delete them.
    func showUnreadableFilesInFinder() {
        guard !unreadableFiles.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(unreadableFiles)
    }

    /// Cached per album; the first call for an album reads its files.
    func artwork(for album: Album) async -> CGImage? {
        await artworkCache.thumbnail(for: album)
    }

    /// The scan running or queued last. A scan asked for while one runs
    /// (a folder picked or dropped on the Dock icon during the launch's
    /// re-read) waits for it instead of being dropped without a word.
    private var lastScanTask: Task<Void, Never>?

    private func scanning(_ work: @escaping @MainActor () async throws -> Library.RescanSummary) async {
        let previous = lastScanTask
        let task = Task { @MainActor in
            await previous?.value
            await self.performScan(work)
        }
        lastScanTask = task
        await task.value
    }

    private func performScan(_ work: @MainActor () async throws -> Library.RescanSummary) async {
        isScanning = true
        scanProgress = nil
        notice = nil
        // The analysis reads the same files: out of the way until the
        // scan is done, then on with whatever is new.
        analysisTask?.cancel()
        defer {
            isScanning = false
            scanProgress = nil
        }
        do {
            lastScan = try await work()
            lastError = nil
        } catch {
            lastError = "Scan failed: \(error.localizedDescription)"
        }
        await refresh()
        startAnalysis()
    }

    // MARK: - Loudness analysis

    /// Measures files without ReplayGain tags in the background, lowest
    /// priority, a few at a time; results arrive every half minute and
    /// the footer counts along, over the whole library. Cancelled by a scan or a folder removal and
    /// started again after, picking up where it was.
    private var analysisRun = 0

    private func startAnalysis() {
        analysisTask?.cancel()
        let tracks = self.tracks
        let analyzer = loudnessAnalyzer
        // A cancelled run's last report can arrive after the new run's
        // first one and blank the footer; reports carry their run.
        analysisRun += 1
        let run = analysisRun
        // Built here, where self is strong, so the closure owns its own
        // weak reference instead of capturing the task's.
        let report: @Sendable (LoudnessAnalyzer.Progress?, Loudness?) -> Void = { [weak self] progress, snapshot in
            Task { @MainActor in
                guard let self, self.analysisRun == run else { return }
                if let snapshot { self.loudness = snapshot }
                self.analysisProgress = progress
            }
        }
        analysisTask = Task(priority: .utility) {
            let pending = await analyzer.pending(in: tracks).count
            guard pending > 0 else { return }
            let measured = await analyzer.measured(in: tracks)
            report(LoudnessAnalyzer.Progress(done: measured, total: measured + pending), nil)
            let result = await analyzer.run(tracks: tracks) { progress, snapshot in report(progress, snapshot) }
            report(nil, result)
        }
    }

    private func refresh() async {
        // Read everything first and publish it in one go: setting folders
        // before the hop for the tracks could show an empty grid. Grouping
        // runs off the main actor; with tens of thousands of tracks it
        // would stall the window on a slow Mac.
        let folders = await library.folders
        let tracks = await library.tracks
        let (albums, index, recent) = await Task.detached(priority: .userInitiated) {
            let albums = Album.group(tracks, roots: folders)
            let index = SearchIndex(albums: albums)
            return (albums, index, Track.recentlyAdded(index.tracks))
        }.value
        self.albums = albums
        searchIndex = index
        recentlyAdded = recent
        self.tracks = tracks
        self.folders = folders
        updateSearch()
        switch selection {
        case .allTracks, .favorites, .recentlyAdded, .recentlyPlayed:
            break
        case .album(let id) where albums.contains(where: { $0.id == id }):
            break
        default:
            selection = albums.first.map { .album($0.id) }
        }
    }

    // MARK: - Playback

    /// Queues the album and starts at the given track; without one, an
    /// audiobook starts at the file heard last, else at the first.
    func play(album: Album, startingAt index: Int? = nil) {
        selection = .album(album.id)
        play(tracks: album.tracks, startingAt: index ?? bookmarks.resumeIndex(in: album.tracks) ?? 0, asAlbum: true)
    }

    /// Queues the given tracks and starts at the given one. `asAlbum`
    /// picks the album gain over the track gain, as ReplayGain intends
    /// for listening to a record as a whole.
    func play(tracks: [Track], startingAt index: Int = 0, asAlbum: Bool = false) {
        queue.replace(with: tracks, startingAt: index)
        setQueueAlbum(asAlbum ? tracks : nil)
        // An audiobook goes on where it was left.
        loadCurrent(autoplay: true, at: current.flatMap { bookmarks.position(for: $0) } ?? 0)
    }

    private var queueIsAlbum = false
    /// The tracks of the queued album. Only they get its album gain:
    /// a song added with Play Next or Play Last is levelled on its own,
    /// not with another record's gain and peak.
    private var queueAlbumIDs: Set<String> = []
    /// The mean of the queued album's track gains, for files that have
    /// only those (Sound Check); nil otherwise.
    private var queueAlbumMean: Double?
    /// The measured album gain of the queued album, when every track of
    /// it is measured; nil otherwise.
    private var queueAlbumGain: Double?

    /// The album the queue plays as a record, or nil for loose tracks.
    private func setQueueAlbum(_ tracks: [Track]?) {
        queueIsAlbum = tracks != nil
        queueAlbumIDs = Set((tracks ?? []).map(\.id))
        queueAlbumMean = tracks.flatMap { ReplayGain.albumMean($0) }
        queueAlbumGain = tracks.flatMap { loudness.albumGain(for: $0) }
    }

    // MARK: - Up Next

    /// What plays after the current track, in playback order.
    var upcoming: [PlayQueue.Entry] { queue.upcoming }

    /// Queues the tracks right after the one playing. With nothing
    /// playing, they start right away.
    func playNext(_ tracks: [Track]) {
        guard !tracks.isEmpty else { return }
        let wasEmpty = queue.isEmpty
        queue.playNext(tracks)
        queueGrew(from: wasEmpty)
    }

    /// Queues the tracks at the end. With nothing playing, they start
    /// right away.
    func playLater(_ tracks: [Track]) {
        guard !tracks.isEmpty else { return }
        let wasEmpty = queue.isEmpty
        queue.append(tracks)
        queueGrew(from: wasEmpty)
    }

    private func queueGrew(from wasEmpty: Bool) {
        if wasEmpty {
            // Tracks from anywhere: each is levelled on its own.
            setQueueAlbum(nil)
            loadCurrent(autoplay: true)
        } else {
            preloadNext()
        }
    }

    /// Plays the queued entry now. Entries between the one playing and
    /// it are skipped, as with Next.
    func play(entry: PlayQueue.Entry) {
        guard queue.jump(to: entry.id) != nil else { return }
        loadCurrent(autoplay: true)
    }

    /// Takes an upcoming entry out of the queue. The current entry is
    /// never in `upcoming`, so playback is not affected.
    func remove(entry: PlayQueue.Entry) {
        queue.remove(entry.id)
        preloadNext()
    }

    /// Empties the queue after the current track.
    func clearUpNext() {
        for entry in queue.upcoming {
            queue.remove(entry.id)
        }
        preloadNext()
    }

    /// The loudness correction to play the track with, in dB: the file's
    /// ReplayGain tags when it has them, else the measurement, else its
    /// Sound Check value, else nothing.
    func gain(for track: Track) -> Double {
        let inAlbum = queueIsAlbum && queueAlbumIDs.contains(track.id)
        if track.albumGain == nil, let measured = loudness.measurement(for: track) {
            if inAlbum, let queueAlbumGain { return queueAlbumGain }
            return measured.gain ?? 0
        }
        return ReplayGain.playbackGain(track, asAlbum: inAlbum, albumMean: inAlbum ? queueAlbumMean : nil)
    }

    private func preloadNext() {
        let next = queue.nextTrack
        player.preload(next?.url, gain: next.map(gain) ?? 0)
    }

    func togglePlayPause() {
        guard current != nil else { return }
        if isPlaying {
            player.pause()
            isPlaying = false
            pausedAt = Date()
            savePlayback()
        } else {
            // Nothing loaded (a file that failed, the queue's end after
            // a stop): load it again rather than claim to play silence.
            guard loadedID == current?.id else {
                loadCurrent(autoplay: true, at: currentTime)
                return
            }
            rewindAfterPause()
            player.play()
            isPlaying = true
            if let current { recordPlay(current) }
            // A restored queue was loaded without the clock running.
            startTicking()
        }
        syncNowPlaying()
    }

    /// The id of the track the backend holds; nil when nothing is loaded.
    private var loadedID: String?
    /// When the backend got the current file, and how many tracks in a
    /// row finished right after their load (`trackFinished`).
    private var loadedAt = Date.distantPast
    private var quickFinishes = 0

    /// Next as pressed: moves on even under repeat one. At the end of
    /// the queue, back to the top of the last track, paused and loaded,
    /// as when it plays to its end (a stop left the bar showing a track
    /// that Play could not start).
    func next() {
        guard queue.advance(byUser: true) != nil else {
            isPlaying = false
            loadCurrent(autoplay: false)
            return
        }
        loadCurrent(autoplay: isPlaying)
    }

    func previous() {
        // Like every player: early in a track, go back a track; later,
        // restart the one playing.
        if currentTime > 3 {
            player.seek(to: 0)
            currentTime = 0
            syncNowPlaying()
            return
        }
        queue.goBack()
        loadCurrent(autoplay: isPlaying)
    }

    /// `save: false` while the slider is dragged; it saves once at the
    /// end (`savePlayback`) instead of on every step.
    func seek(to time: TimeInterval, save: Bool = true) {
        pausedAt = nil
        player.seek(to: time)
        currentTime = player.currentTime
        syncNowPlaying()
        if save { savePlayback() }
    }

    /// Whether the player bar shows the jumps for the track playing.
    var offersSkips: Bool { current.map(Skip.isOffered) ?? false }

    /// Jumps by some seconds (negative: back), never out of a playing
    /// loop; past the end, on as if the track had finished.
    func skip(by seconds: TimeInterval) {
        guard current != nil else { return }
        switch Skip.target(from: player.currentTime, by: seconds, duration: duration, loop: practice.activeLoop) {
        case .position(let time):
            seek(to: time)
        case .nextTrack:
            if let current { bookmarks.finish(current) }
            if queue.hasNext { next() } else { trackFinished() }
        }
    }

    /// An audiobook that plays on after a pause goes back a little first,
    /// more the longer the pause (`Skip.rewind`); never out of a loop.
    private func rewindAfterPause() {
        defer { pausedAt = nil }
        guard let current, let pausedAt, Skip.isOffered(for: current) else { return }
        let back = Skip.rewind(afterPause: Date().timeIntervalSince(pausedAt))
        guard back > 0,
              case .position(let time) = Skip.target(
                from: player.currentTime, by: -back, duration: duration, loop: practice.activeLoop)
        else { return }
        player.seek(to: time)
        currentTime = player.currentTime
    }

    func setShuffle(_ on: Bool) {
        queue.setShuffle(on)
        preloadNext()
        savePlayback()
    }

    func setRepeat(_ mode: PlayQueue.RepeatMode) {
        queue.repeatMode = mode
        preloadNext()
        savePlayback()
    }

    var duration: TimeInterval {
        let reported = player.duration
        return reported > 0 ? reported : (current?.duration ?? 0)
    }

    /// `skipped` counts the broken files passed over in this call chain.
    private func loadCurrent(autoplay: Bool, at position: TimeInterval = 0, skipped: Int = 0) {
        guard let track = current else {
            stop()
            return
        }
        do {
            loadedID = nil
            try player.load(track.url, gain: gain(for: track))
            streamQuality = player.streamQuality
            loadedID = track.id
            loadedAt = Date()
            currentTime = 0
            pausedAt = nil
            lastError = nil
            applyPractice(for: track)
            if position > 0 {
                player.seek(to: position)
                currentTime = player.currentTime
            }
            loadArtwork(for: track)
            loadLyrics(for: track)
            if autoplay {
                player.play()
                isPlaying = true
                recordPlay(track)
            }
            startTicking()
            syncNowPlaying()
            // Gapless: the backend chains the next file behind this one.
            preloadNext()
            savePlayback()
        } catch {
            let message = "Cannot play \(track.url.lastPathComponent): \(error.localizedDescription)"
            lastError = message
            isPlaying = false
            // Skip the broken file rather than stall the queue, but each
            // entry once at most and never under repeat one: with the
            // share gone, repeat one or all recursed until the stack
            // overflowed. Nothing playable left: stopped, with the error.
            if queue.repeatMode != .one, skipped + 1 < queue.count, queue.advance() != nil {
                loadCurrent(autoplay: autoplay, skipped: skipped + 1)
            } else {
                stop()
            }
            // A later file that loaded cleared the line; the skip should
            // still say why.
            if lastError == nil { lastError = message }
        }
    }

    private func loadArtwork(for track: Track) {
        artworkTask?.cancel()
        guard let album = albums.first(where: { album in album.tracks.contains { $0.id == track.id } }) else {
            currentArtwork = nil
            return
        }
        artworkTask = Task { [weak self] in
            guard let self else { return }
            let image = await artworkCache.thumbnail(for: album)
            if !Task.isCancelled, current?.id == track.id {
                currentArtwork = image
                syncNowPlaying()
            }
        }
    }

    /// Off the main actor: a sidecar is one small read, tags may open
    /// the file. The pane keeps its toggle; it just has nothing to show
    /// for a track without lyrics.
    private func loadLyrics(for track: Track) {
        lyricsTask?.cancel()
        lyrics = nil
        let source = lyricsSource
        lyricsTask = Task { [weak self] in
            let found = await Task.detached(priority: .userInitiated) { await source.lyrics(for: track) }.value
            guard let self, !Task.isCancelled, current?.id == track.id else { return }
            lyrics = found
        }
    }

    private func trackFinished() {
        // A damaged file can open and still hold no audio: the backend
        // reports it finished at once, paused or not. Under Repeat All a
        // queue of such files bounced between them forever ("playing",
        // a third of a core), and a restored one did so from the launch.
        // A finish within half a second of the load counts as quick; one
        // while paused, or a whole queue of them in a row, stops there.
        let quick = Date().timeIntervalSince(loadedAt) < 0.5
        quickFinishes = quick ? quickFinishes + 1 : 0
        if quick, !isPlaying || quickFinishes >= max(queue.count, 1) {
            quickFinishes = 0
            isPlaying = false
            // Not loaded any more: Play loads it again instead of
            // starting a node with nothing scheduled.
            loadedID = nil
            if let current { lastError = "Cannot play \(current.url.lastPathComponent): it holds no audio" }
            syncNowPlaying()
            return
        }
        if let current { bookmarks.finish(current) }
        if queue.advance() != nil {
            loadCurrent(autoplay: true)
        } else {
            // The end of the queue: back to the top of the last track,
            // paused, with its settings and outline, so Play goes again.
            isPlaying = false
            loadCurrent(autoplay: false)
        }
    }

    private func stop() {
        player.stop()
        loadedID = nil
        isPlaying = false
        currentTime = 0
        currentArtwork = nil
        lyricsTask?.cancel()
        lyrics = nil
        waveformTask?.cancel()
        waveform = nil
        repeatsTask?.cancel()
        repeats = []
        repeatsID = nil
        repeatsRoom = 0
        practice = .neutral
        loopStartMark = nil
        ticker?.invalidate()
        ticker = nil
        syncNowPlaying()
        savePlayback()
    }

    private func syncNowPlaying() {
        nowPlaying?.update(
            track: current, artwork: currentArtwork, duration: duration, position: currentTime, isPlaying: isPlaying,
            tempo: practice.tempo)
    }

    private func startTicking() {
        guard ticker == nil else { return }
        ticker = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        guard isPlaying else { return }
        currentTime = player.currentTime
        if let current { bookmarks.set(current, at: currentTime) }
        if Date().timeIntervalSince(lastSave) >= 10 {
            savePlayback()
        }
    }

    // MARK: - Practice

    /// Puts the track's saved settings into effect, after `player.load`.
    private func applyPractice(for track: Track) {
        var settings = practiceBook[track.id]
        settings.loop = settings.loop?.clamped(to: track.duration > 0 ? track.duration : player.duration)
        practice = settings
        loopStartMark = nil
        player.setTempo(settings.tempo, pitch: settings.pitchCents)
        player.setLoop(settings.activeLoop)
        loadWaveform(for: track)
    }

    /// Only while the practice panel is open (it is the only view of
    /// the outline; opening it reads it): decoding every loaded file,
    /// hours of an audiobook over the network, cost for nothing. The read
    /// is cancelled with the task, so five quick Nexts stop four decodes.
    private func loadWaveform(for track: Track) {
        waveformTask?.cancel()
        waveform = nil
        // Another track: the last one's repeats are not this one's,
        // with the panel closed too.
        repeatsTask?.cancel()
        repeats = []
        repeatsID = nil
        guard showsPractice else {
            repeatsRoom = 0
            return
        }
        waveformTask = Task { [weak self] in
            let reading = Task.detached(priority: .userInitiated) { try Waveform.read(track.url) }
            let read = await withTaskCancellationHandler {
                try? await reading.value
            } onCancel: {
                reading.cancel()
            }
            guard let self, !Task.isCancelled, current?.id == track.id else { return }
            waveform = read
        }
        loadRepeats(for: track)
    }

    /// With the outline, and for the open panel only: what the track
    /// plays more than once (`Repeats`), about half a second for a song.
    private func loadRepeats(for track: Track) {
        repeatsTask?.cancel()
        repeats = []
        repeatsID = nil
        repeatsTask = Task { [weak self] in
            let reading = Task.detached(priority: .utility) { try Repeats.read(track.url) }
            let read = await withTaskCancellationHandler {
                try? await reading.value
            } onCancel: {
                reading.cancel()
            }
            guard let self, !Task.isCancelled, current?.id == track.id else { return }
            repeats = read ?? []
            repeatsRoom = repeats.count
            repeatsID = track.id
        }
    }

    /// Loops one place of a family of repeats.
    func loopRepeat(family: Int, place: Int) {
        guard repeats.indices.contains(family), repeats[family].places.indices.contains(place) else { return }
        let range = repeats[family].places[place]
        setLoop(PracticeLoop(start: range.lowerBound, end: range.upperBound))
        // Chosen to be heard: from its start, unless it is playing.
        if !range.contains(currentTime) { seek(to: range.lowerBound) }
    }

    /// The one way the settings change: into effect, onto the screen and,
    /// a moment later, into the file (a dragged slider sends dozens).
    private func updatePractice(_ change: (inout PracticeSettings) -> Void) {
        guard let track = current else { return }
        var settings = practice
        change(&settings)
        guard settings != practice else { return }
        let old = practice
        practice = settings
        practiceBook[track.id] = settings
        if settings.tempo != old.tempo, Skip.isOffered(for: track),
           let album = albums.first(where: { album in album.tracks.contains { $0.id == track.id } }) {
            // An audiobook's tempo is the book's: its other files follow.
            practiceBook.setTempo(settings.tempo, forBook: album.tracks)
        }
        if settings.tempo != old.tempo || settings.pitchCents != old.pitchCents {
            player.setTempo(settings.tempo, pitch: settings.pitchCents)
        }
        if settings.activeLoop != old.activeLoop {
            player.setLoop(settings.activeLoop)
            currentTime = player.currentTime
        }
        syncNowPlaying()
        practiceSaveTask?.cancel()
        practiceSaveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard let self, !Task.isCancelled else { return }
            savePractice()
        }
    }

    /// Also called on quit, so a change in the last half second stays.
    func savePractice() {
        practiceSaveTask?.cancel()
        guard !unreadableStores.contains(.practice) else { return }
        do {
            try practiceStore.save(practiceBook)
        } catch {
            lastError = "Could not save the practice settings: \(error.localizedDescription)"
        }
    }

    func setTempo(_ tempo: Double) {
        // Whole percents: a slider drag lands on 0.7300000001 otherwise.
        let rounded = (tempo * 100).rounded() / 100
        updatePractice { $0 = PracticeSettings(
            tempo: rounded, semitones: $0.semitones, cents: $0.cents, loop: $0.loop, loopOff: $0.loopOff) }
    }

    func changeTempo(by steps: Int) {
        setTempo(practice.tempo + Double(steps) * PracticeSettings.tempoStep)
    }

    func transpose(by semitones: Int) {
        updatePractice {
            $0 = PracticeSettings(
                tempo: $0.tempo, semitones: $0.semitones + semitones, cents: $0.cents, loop: $0.loop, loopOff: $0.loopOff)
        }
    }

    func setCents(_ cents: Int) {
        updatePractice {
            $0 = PracticeSettings(tempo: $0.tempo, semitones: $0.semitones, cents: cents, loop: $0.loop, loopOff: $0.loopOff)
        }
    }

    func tune(by cents: Int) { setCents(practice.cents + cents) }

    /// Tempo, key and tuning back to the recording; the loop stays.
    func resetSound() {
        updatePractice { $0.resetSound() }
    }

    /// "A": with a loop, moves its start here; without one, marks where
    /// the next one starts.
    func setLoopStart() {
        let now = player.currentTime
        if let loop = practice.loop, let moved = PracticeLoop(start: now, end: loop.end) {
            setLoop(moved)
        } else {
            loopStartMark = now
        }
    }

    /// "B": closes the loop from the mark (or the loop's start, or the
    /// top of the file) to here, and playback jumps back to its start.
    func setLoopEnd() {
        let now = player.currentTime
        let start = loopStartMark ?? practice.loop?.start ?? 0
        guard let loop = PracticeLoop(start: start, end: now) else { return }
        setLoop(loop)
    }

    /// A new or moved loop is always on.
    func setLoop(_ loop: PracticeLoop?) {
        loopStartMark = nil
        updatePractice {
            $0.loop = loop
            $0.loopOff = false
        }
    }

    /// Switches the loop off and on again, keeping A and B.
    func toggleLoop() {
        guard practice.loop != nil else { return }
        updatePractice { $0.loopOff.toggle() }
    }

    func clearLoop() {
        loopStartMark = nil
        updatePractice { $0.loop = nil }
    }

    // MARK: - Resume

    private var lastSave = Date.distantPast

    /// Writes down the queue, the cursor and the position, so the next
    /// launch comes up paused right here. Called on every change of
    /// track or mode, on pause, seek and quit, and every ten seconds of
    /// playback; the store rewrites the queue only when it changed.
    func savePlayback() {
        lastSave = Date()
        if let current { bookmarks.set(current, at: currentTime) }
        saveBookmarks()
        do {
            guard let currentEntry = queue.currentEntry,
                  let index = queue.entries.firstIndex(where: { $0.id == currentEntry.id }) else {
                try playbackStore.clear()
                return
            }
            try playbackStore.save(PlaybackState(
                trackIDs: queue.entries.map(\.track.id), asAlbum: queueIsAlbum, currentIndex: index,
                position: currentTime, isShuffled: queue.isShuffled, repeatMode: queue.repeatMode))
        } catch {
            // Nothing the user can act on; the next launch starts fresh.
        }
    }

    /// Writes `bookmarks.json` when a mark changed: songs alone leave it
    /// untouched.
    private func saveBookmarks() {
        guard bookmarks != savedBookmarks, !unreadableStores.contains(.bookmarks) else { return }
        do {
            try bookmarksStore.save(bookmarks)
            savedBookmarks = bookmarks
        } catch {
            // Nothing the user can act on; the next save tries again.
        }
    }

    /// Rebuilds the queue the last run left behind, loads its current
    /// track at the saved position and stays paused. Tracks that are no
    /// longer in the library are skipped; if the current one is gone,
    /// nothing is restored.
    private func restorePlayback() {
        guard current == nil, let state = try? playbackStore.load() else { return }
        let byID = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard let currentTrack = byID[state.trackIDs[state.currentIndex]] else { return }
        var restored: [Track] = []
        var index = 0
        for (offset, id) in state.trackIDs.enumerated() {
            guard let track = byID[id] else { continue }
            if offset == state.currentIndex { index = restored.count }
            restored.append(track)
        }
        queue.replace(with: restored, startingAt: index)
        queue.repeatMode = state.repeatMode
        if state.isShuffled { queue.setShuffle(true) }
        // The album the queue was started with is its first track's;
        // tracks queued after it from elsewhere are not part of it.
        if state.asAlbum, let first = restored.first,
           let album = albums.first(where: { album in album.tracks.contains { $0.id == first.id } }) {
            let ids = Set(album.tracks.map(\.id))
            setQueueAlbum(restored.filter { ids.contains($0.id) })
        } else {
            setQueueAlbum(state.asAlbum ? restored : nil)
        }
        do {
            try player.load(currentTrack.url, gain: gain(for: currentTrack))
            streamQuality = player.streamQuality
            loadedID = currentTrack.id
            loadedAt = Date()
        } catch {
            queue.clear()
            return
        }
        applyPractice(for: currentTrack)
        let position = min(state.position, currentTrack.duration)
        if position > 0 {
            player.seek(to: position)
        }
        currentTime = player.currentTime
        // Paused since the last run: Play rewinds an audiobook by that long.
        pausedAt = bookmarks.entries[currentTrack.id].map { Date(timeIntervalSince1970: $0.saved) }
        loadArtwork(for: currentTrack)
        loadLyrics(for: currentTrack)
        // The clock, the periodic save and the bookmark follow from here;
        // tick() does nothing while paused.
        startTicking()
        syncNowPlaying()
        preloadNext()
    }
}
