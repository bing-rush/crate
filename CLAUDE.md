# Crate

A FLOSS music player for macOS, written because the developer dislikes the
Music app. Named "Crate". GPL-3.0-or-later. The Mac app is Swift, SwiftUI,
AVFoundation, nothing cross-platform. Since 2026-10-10 there is also an
Android app in `android/` (Kotlin, Compose, Media3), decided by the
developer: same product, same album logic, no shared code; the two apps
never get a common framework. Do not reopen that either.

The product rule, inherited from the developer's other apps: **open it and
play**. No account, no cloud, no store, no settings screen. Defaults
instead of options and dialogs. Internal complexity is fine if the user
never sees it.

## Conversation and code

- The developer writes German; answer in German. Code, comments, commit
  messages and docs are English.
- Every Swift file starts with the two-line copyright/SPDX header (copy
  from any existing file).
- Commits end with the `Co-Authored-By: Claude ...` trailer. AI_POLICY.md
  explains that to readers; keep it true.
- Never state the developer's credentials in public-facing text.
- `.idea/` and other IDE files are never committed.

## Build, test, run

```sh
swift build                    # whole package
swift test                     # 213 tests, Swift Testing, needs Xcode (macro plugins); ~13 s, plays silence
swift run crate-scan <folder>  # tag-reader check against real files, prints gaps
swift run crate-scan <folder> --lyrics   # counts files with lyrics (USLT/SYLT, ©lyr, FLAC LYRICS, .lrc)
swift run crate-scan <folder> --loudness # BS.1770 loudness, peak and gain per file, with the speed
scripts/lyrics.py [--dry-run|--check|--replace] <folder>  # lyrics from lrclib.net, stamps checked/made with whisper.cpp
                               # (needs ffmpeg, brew's whisper-cpp and ~/.cache/whisper-cpp/ggml-large-v3-turbo.bin;
                               # about 35 s per file, writes lyrics/<name>.lrc|.txt next to the audio)
scripts/covers.py [--dry-run|--accept|--no-itunes] <folder>  # covers from MusicBrainz/Cover Art Archive, iTunes as
                               # fallback, checked against the track list; writes cover.jpg into the album folder
swift run crate-scan <folder> --covers   # JSON of the albums the app shows without a cover (covers.py reads it)
scripts/tags.py [--dry-run|--local|--no-itunes|--undo <journal>] <folder>  # tag gaps and broken values filled
                               # locally and from MusicBrainz/iTunes, journal in ~/.cache/crate-tags; mutagen in a venv there
swift run crate-scan <folder> --json     # every album with its tracks' tags as JSON (tags.py reads it)
swift run crate-scan <folder | file | list.txt> --repeats  # what each track plays more than once (Repeats)
scripts/sync.py [--copy] <source> <target>  # compare two copies of a collection (names Unicode-normalised:
                               # openrsync would duplicate folders with umlauts on SMB); --copy never deletes
scripts/parity.sh <folder | library.json> [dir]  # do the Swift and the Kotlin core make the same of these
                               # tracks? writes swift.txt and kotlin.txt and compares them with cmp
scripts/repeats-check.sh       # does repeats.c find what the Swift core finds? made tracks, the C under
                               # the sanitizers; CI runs it after the tests
scripts/bundle.sh              # release build -> build/Crate.app (ad-hoc signed)
scripts/dmg.sh --universal     # -> build/Crate-<version>.dmg, what a release ships
scripts/icon.sh                # redraw Packaging/AppIcon.icns, the README PNG and the Android icon
                               # layers (mipmaps + drawable/ic_launcher_monochrome.xml) from scripts/icon.swift
scripts/install.sh             # bundle + copy to /Applications + lsregister; quits a running Crate
open <file>                    # what Finder does: plays the file (its album if in the library)
open build/Crate.app           # run it; pkill -x Crate to stop
CRATE_HOME=/tmp/c CRATE_VOLUME=0 CRATE_BACKGROUND=1 .build/debug/Crate   # a trial run, see "Trial runs"
scripts/screenshot.sh          # PNG of the Crate window, then Read the file
                               # (captures the screen area: an overlapping window shows instead;
                               # `screencapture -l <CGWindowID>` captures the window itself, and
                               # a SwiftUI button can be pressed by title through accessibility (AXUIElement walk + AXPress, see the
                               # scratch `axpress` tool idea) when the window is on another Space or covered;
                               # `open -g -a <abs path to build/Crate.app> <file>` plays a library file in that build without
                               # bringing it forward; a bare `open <file>` goes to /Applications/Crate.app, even
                               # while a build/Crate.app is running, and then two Crates run)
```

No Xcode project. The app is a SwiftPM executable target; `scripts/bundle.sh`
is the whole packaging step. Xcode 27 is installed and `xcode-select`ed; the
Command Line Tools alone cannot build the SwiftUI target (no macro plugin).

Android, from `android/` (needs JDK 17+, Android SDK with platform 37;
`ANDROID_HOME` is set on this machine, Gradle 9.7 via the wrapper):

```sh
./gradlew :core:test             # 168 JVM tests, ~2 s
CRATE_MUSIC_DIRS=~/Music/Music/Media.localized ./gradlew :core:test --tests '*TagParserTest*' -i
                                 # also runs the MP3/MP4 parsers over real files (colon-separated dirs)
./gradlew :app:testDebugUnitTest # 12 JVM tests in the app module (GainProcessor, also through Media3's pipeline), ~10 s
./gradlew :app:assembleDebug     # -> app/build/outputs/apk/debug/app-debug.apk
./gradlew :app:lintDebug         # must stay at zero errors (CI runs it)
./gradlew :app:assembleRelease   # R8; unsigned without RELEASE_KEYSTORE_PATH etc.
~/Library/Android/sdk/emulator/emulator -avd Pixel_9a &   # Android 17 (API 37) image
adb install -r app/build/outputs/apk/debug/app-debug.apk
adb shell am start -n de.schliweb.crate/.MainActivity
adb exec-out screencap -p > shot.png   # then Read the file; adb shell input tap X Y
```

Screenshots and `osascript` need Screen Recording and Accessibility granted
to the terminal's host app; see the header of `scripts/screenshot.sh`.
Playback can be verified without a screen: start playback, then check
`model.isPlaying`-visible state via a screenshot, or run the app and
inspect `~/Library/Application Support/Crate/library.json` after a scan.

## Layout

```
Sources/CrateCore/    UI-free library: Track, Album, LibraryScanner,
                      MetadataReader (+AVFoundation impl), Library (actor),
                      LibraryStore (+JSON impl), PlayQueue, AudioPlayer
                      (+AVAudioPlayer impl), ID3v1Genres, Favorites
                      (+FavoritesStore, JSON impl), ReplayGain,
                      PlaybackState (+PlaybackStateStore, JSON impl),
                      Lyrics (+LyricsSource, FileLyricsSource), History
                      (+HistoryStore, JSON impl; Track.recentlyAdded),
                      Loudness (LoudnessMeter, LoudnessHistogram,
                      TrackLoudness, Loudness, LoudnessStore + JSON impl,
                      LoudnessAnalyzer; AVAudioFile decoding),
                      PracticeSettings (+PracticeBook, PracticeStore,
                      JSON impl), Waveform, Skip, Bookmarks
                      (+BookmarksStore, JSON impl), Limiter
                      (PeakLimiter, LimiterUnit), Repeats, NaturalOrder
                      (naturalCompare, the Kotlin one)
Sources/CrateDecoders/ C target: minimp3 and dr_flac behind crate_mp3_open/
                      crate_flac_open/crate_decoder_read, for the loudness
                      analysis; the two headers are included from
                      android/app/src/main/cpp (one copy in the repository)
Sources/Crate/        SwiftUI app: CrateApp, PlayerModel (@Observable,
                      the only UI state), ContentView (album grid + track
                      list + empty state), PlayerBar, PlayClock, Trial (CRATE_HOME)
Sources/crate-scan/   developer tool
Tests/CrateCoreTests/ Swift Testing; fakes for reader; real WAVs for AVFoundation
Packaging/Info.plist  bundle metadata for scripts/bundle.sh
```

Album grouping (`Album.group`) is folder-aware by design, not by option:
key = (folder, loosely compared album title), artist from what the
tracks agree on, "Various Artists" when they do not or when most tracks
carry the compilation flag without an album artist, untagged tracks
named after the folder. Albums sort by the tags' sort names (TSOP/TSO2/
TSOA, soar/soaa/soal, ARTISTSORT...) or, without them, by the name with
a leading "The" moved back; within an artist by year, then title,
unless the artist's titles form a numbered series (`Album.seriesNumbers`,
2026-11-01: a number counts under the word before it, a word with two
or more different numbers is a series word, abbreviations merge,
three numbered titles and two thirds of all): then by number, the
rest after it. The edition's year scrambled radio play series (episode
36 reissued after 98); checked on the real collection: five spoken-word
series and three "Vol." sets taken, no music artist. `LibrarySnapshot.currentVersion` is 2; an
older index sets `Library.needsRescan`, and the app's start triggers one
full re-read (every file, not only changed ones) with the grid up. Bump
the version whenever `Track` gains a tag field. Android: kotlinx leaves
default values out of the JSON, so `LibrarySnapshot.version` defaults
to 1 on read and the writer passes `CURRENT_VERSION` explicitly.
Loudness (version 3): `Track.trackGain`/`albumGain` in dB, already
limited by the tagged peak (`ReplayGain.limited`); ReplayGain from TXXX
(Mac: the item's `extraAttributes[.info]` names the frame), iTunes
freeform atoms and Vorbis comments, iTunes Sound Check (`iTunNORM`, COMM
frame or freeform atom) as the track gain when there is no ReplayGain.
A real collection may carry no ReplayGain at all but Sound Check in
part of its files (gains seen from -13.9 to +13.9 dB). Playback: album gain when `play(album:)` queued the album,
else the mean of the album's track gains (`ReplayGain.albumMean`, for
Sound Check, which knows no albums: one album's tracks spanned -2.8 to
+13.9 dB), else track gain; Mac through an `AVAudioUnitEQ` (`globalGain`, ±24 dB)
between player node and mixer, switched at the gapless hand-over;
Android through `GainProcessor` (16-bit PCM AudioProcessor in the sink)
fed from the media item's extras on each item transition, logged as
"gain: x dB for <title>". The processor must ignore an empty input:
the pipeline queues the shared EMPTY_BUFFER and replaceOutputBuffer(0)
returns that very object; copying it into itself threw and 0.6.0/0.6.1
could not play untagged files on Android (every verification had used
tagged files; test untagged ones too). The user's volume (Mac mixer, Android system)
is a separate stage. Test files with ReplayGain tags can be made with
ffmpeg (`-metadata replaygain_track_gain="-6.50 dB"`, TXXX) and
`metaflac --add-replay-gain`; ffmpeg's mp4 muxer drops them, so an M4A
needs the freeform atoms patched in by hand. `swift run crate-scan <folder> --albums` shows
the result for a real folder.
Design rules: everything with I/O sits behind a protocol so tests use
fakes. `Library` is an actor, `PlayQueue` a value type, views never touch
`Library` or `AudioPlayer` directly, only `PlayerModel`.

## Android layout

```
android/core/   Kotlin/JVM, package de.schliweb.crate.core: Track (uri +
                path), Album.group (port of the Swift one, on "/"-joined
                document paths), Library (Mutex, incremental rescans),
                JsonLibraryStore (kotlinx.serialization), FileSource
                (+LocalFileSource for tests), MetadataReader, FlacMetadata,
                TagText/Id3v1Genres, FolderImages, SearchQuery, Formatting,
                Favorites (+JsonFavoritesStore), ReplayGain,
                PlaybackState (+JsonPlaybackStateStore), Lyrics
                (+LyricsSource; SafLyricsSource lives in the app),
                History (+JsonHistoryStore, recentlyAdded()), Loudness
                (meter, histogram, store, analyzer; MediaCodecAudio
                in the app decodes), WavAudio (PCM straight from a
                WAV), PracticeSettings, Waveform
                (+WaveformBuilder, FileWaveformCache), PeakLimiter,
                Repeats (parse, FileRepeatsCache; the search itself
                is the app's repeats.c)
android/app/    de.schliweb.crate: CrateApplication (owns Library and
                ArtworkCache), PlayerViewModel (the only UI state),
                MainActivity, ui/CrateScreen (grid + detail, two panes
                from 720 dp, else grid -> album page), ui/Theme,
                library/SafFileSource (DocumentsContract walk),
                library/AndroidMetadataReader (MediaMetadataRetriever,
                FLAC via FlacMetadata), library/ArtworkCache (+reader),
                library/NativeDecoders (Mp3Decoder = minimp3,
                FlacDecoder = dr_flac, NativeAnalysis = analysis.c,
                NativeRepeats = repeats.c, through JNI; src/main/cpp, libcrateaudio: the app's
                one piece of native code, NDK 28 + CMake),
                playback/PlaybackService (MediaSessionService + ExoPlayer,
                ArtworkBitmapLoader resolves crate://album/<key>)
```

Android tag reading: `Mp3Metadata` (ID3v2.2-2.4 with unsync, extended
header, ID3v1 tail, duration from Xing/VBRI or bitrate x size) and
`Mp4Metadata` (top-level atom walk, `moov` at either end, `mvhd`
duration, `ilst` items incl. binary trkn/disk/gnre and covr) read through
`ByteSource` (`ContentByteSource` = pread on the provider's descriptor;
`FileByteSource` in tests). `MediaMetadataRetriever` is the fallback and
handles Ogg/Opus/WAV. Why: in the emulator about 900 files took 10.3 s
through the retriever at 4 in flight, 3.6 s with the parsers, 2.6 s at 8
and 2.2 s at 16 in flight; the Pixel 7a managed only ~30 files/s with the
retriever. Verified against the retriever's output for the same
files: all durations equal, the only tag differences were the retriever's
bogus year 1904 for M4As with an invalid date tag. Real-file check: set
`CRATE_MUSIC_DIRS` (see above); every MP3/M4A/M4B must yield title and
duration. On the Pixel 7a, a few thousand files: full scan 26 s with the
parsers at 16 in flight (the retriever path took over two minutes); a
no-change rescan is the folder walk alone, 8.1 s sequential and 3.4 s
with 8 folder queries in flight (`SafFileSource.QUERIES_IN_FLIGHT`);
emulator with about 900 files: 610 ms to 277 ms. The scan is at the
document provider's limit (probe build on the Pixel 7a,
a few thousand files, full scan 15.6 s, of it the walk 3.7 s): opening a
document costs about 4 ms and the provider serves the opens one after
the other, so 4, 16, 32 and 64 files in flight took 20, 16, 15 and
15 s, and the tag reading itself is 3 s of slot time. A
ContentProviderClient kept open changed nothing; 16 or 32 folder
queries in flight left the walk at 3.7 s. With READ_MEDIA_AUDIO and
plain file paths the opens took a third (full scan about 10 s with MP3
and M4A direct), but walking the folders through java.io.File took
15 s (a FUSE stat per attribute); not adopted: a permission dialog
for five seconds of a first scan. Zero-byte files (an
interrupted copy leaves them) count as unreadable and are failed without
a round trip.
Android decisions: the track's `path` is built from document display
names starting at the tree's document id ("primary:Music/Artist/Album/
01.mp3"), so grouping works for any provider; `uri` is the content URI
that opens it. ExoPlayer's playlist is the queue (there is no PlayQueue
port): next/previous/shuffle/repeat/gapless come from Media3, and the
notification's buttons work without extra plumbing. Ogg and Opus are
scanned because Android plays them. `mipmap-anydpi` without `-v26` is
silently dropped by the resource merger; keep the `-v26` folder. Lint
needs `@androidx.annotation.OptIn(UnstableApi::class)`, not Kotlin's
`@OptIn`. Verified on the Pixel_9a emulator (Android 17): folder picker,
scan (M4A, MP3, tagged FLAC with cover, untagged FLAC with folder.jpg,
Ogg), grid, detail, playback, auto-advance, media notification with
cover colour, search, two-pane landscape, "open with" via VIEW intent,
restart with the saved library, and the R8 release build. On the
developer's Pixel 7a (Android 17, wireless adb): install, folder pick,
scan of the library, rescan, "open with" chooser. Not yet tested:
output switching, playback on the phone by ear.

## Linux prototype

`linux/` (in the repository since 2026-11-13): a Compose Desktop window
over GStreamer, Kotlin/JVM. Its own Gradle build, but `:core` is
`android/core`, compiled from the same sources with the same version
catalog (`linux/settings.gradle.kts`); the build output stays under
`linux/build`. A prototype: grid, album page, transport, volume, no
search, favorites, lyrics or practice yet.

```sh
cd linux
./gradlew :app:build           # compiles on the Mac too
./gradlew :app:run             # needs GStreamer 1.16+ (good, bad, libav) and JDK 17
./gradlew :app:run --args="/path/to/music"   # folders given are added to the library
../scripts/linux-packages.sh   # on Linux: .deb, .rpm, AppImage, tar.gz and jar -> linux/build/dist
```

```
linux/app/  de.schliweb.crate.linux: Main (GStreamer init, data in
            $XDG_DATA_HOME/crate, zenity or Swing folder dialog, GNOME's
            dark style), PlayerModel (the only UI state), CrateWindow
            (grid + album page + player bar), GstPlayer (playbin, gain
            as a volume element), LinuxMetadataReader (the core's
            parsers first, GStreamer's discoverer for the rest), Artwork
```

Packages (2026-11-13): Gradle makes the plain folder with its own
runtime of three modules (`createDistributable`, jpackage underneath,
the version read from android/gradle.properties) and the uber jar;
`scripts/linux-packages.sh` makes everything else from the folder: the
.deb and the .rpm by calling jpackage itself (`--app-image`), because
Compose's DSL has no field for dependencies and both name GStreamer
(the .rpm as alternatives, `(gstreamer1-plugins-good or
gstreamer-plugins-good)`, since Fedora and openSUSE name the packages
differently), a tar.gz, and an AppImage made with appimagetool (fetched
when not installed; run with APPIMAGE_EXTRACT_AND_RUN, so no FUSE). The
package's description, menu group and licence are therefore in the
script, not in build.gradle.kts. For the machine it runs on only;
`linux.yml` runs it on an x86_64 and an arm64 runner and keeps the files
as artifacts of the run; `release.yml` has the same two jobs (`linux`)
and attaches the ten files to the release (since 0.17.0, 2026-11-14;
the arm64 .deb of the release was installed and started in the Debian
VM, the amd64 one only inspected: fields and an x86-64 launcher). The app is "Crate" (menu
entry, launcher /opt/crate/bin/Crate), the package "crate". The window
class is set to `crate-Crate`, the id of jpackage's menu entry, through
a private field of AWT's X11 toolkit (`nameWindowClass` in Main.kt,
needs the `--add-opens` among the jvmArgs): AWT's own was
`java-lang-Thread`, and the dock showed a second, nameless icon.
Without GStreamer, or without its playbin, the app shows a window with
the install commands of four distributions and quits
(`showMissingGStreamer`; test it with `GST_PLUGIN_SYSTEM_PATH=/nonexistent
GST_REGISTRY=/tmp/none`). Verified on Debian 13 arm64: all five built,
the app started from the installed .deb, the tar.gz, the jar and the
AppImage. The .rpm was installed with dnf in a Fedora container and with
zypper in an openSUSE Tumbleweed one (podman in the Debian VM); both
pulled their GStreamer packages, and the app started from the Fedora
container on the VM's display. Not checked on an rpm desktop: the menu
entry (in the containers `xdg-desktop-menu` put it under
/usr/local/share/applications on Fedora and failed in openSUSE's %post,
exit 3, with no desktop installed there). The .deb's maintainer is the
address the developer gave for it (in the script). Open: the x86_64
packages CI builds were never started.

Clicks follow the Mac: `Modifier.clicks` in CrateWindow.kt runs the
click at once and takes a second one within the desktop's double-click
time (`awt.multiClickInterval`, else 500 ms) as the double click;
`combinedClickable` held the click back that long. A clicked track row
is marked. Verified with xdotool on Ubuntu 24.04 (X11) and started on
Debian 13, both arm64 VMs, with software rendering (Skiko finds no GL
context there and falls back). Debian 13 has no JDK 17 package; the
toolchain wants one (`org.gradle.java.installations.paths`). On a VM's VirtIO sound card PipeWire needs the
pro-audio profile, a large buffer and the capture node off, or
playback stutters: a VM matter, not the app's.

## Test material

- The Music app's media folder: a few M4A and MP3 files, tags verified
  correct.
- The developer's collection on a NAS (SMB share) and a copy of it on an
  external SSD; everything about it (hosts, paths, folders, contents) is
  in a notes file next to the test VM, not here. Measured over SMB with
  about 2,000 files: the directory walk alone takes 6-8 s, a cold tag
  read 20-120 ms per file; a full scan took 67 s cold and 32 s warm with
  4 reads in flight, 21 s with 16, 27 s with 32 (`swift run crate-scan
  <folder> --concurrency N`). Albums without any cover exist, verified
  down to the file bytes (no APIC/covr/PICTURE, no image in the folder).
  An MP4 with an ID3 tag glued in front and named .mp3 fails to read.
- Tag reading is verified for MP3, M4A and FLAC against those files. Known
  AVFoundation quirks are documented in `AVFoundationMetadataReader.swift`
  (TDAT read as a year; iTunes binary genre atom). FLAC does not go through
  AVFoundation at all: `FLACMetadata` parses STREAMINFO, VORBIS_COMMENT and
  PICTURE itself, because AVFoundation on macOS 12 returns no Vorbis
  comments (verified in the Monterey VM) and on 26 only under raw keys.

## Status

Done and committed: CrateCore with 92 tests; crate-scan; the app verified
end to end on screen (empty state, folder picker, grid, double-click,
transport, seek, volume, auto-advance, rescan); album artwork
(`ArtworkReader`/`ArtworkCache`, thumbnails under Application
Support/Crate/Artwork); Now Playing and media keys (`NowPlaying.swift` in
the app target); search and the All Tracks table; gapless playback
(`AVAudioEngineBackend`, the app's default; `AVAudioPlayerBackend` kept as
fallback); release tooling (`scripts/dmg.sh`, `release.yml`, PRIVACY.md,
THIRD-PARTY-NOTICES.md, CHANGELOG.md).

Trial runs (2026-11-30, after Wave's): with `CRATE_HOME` set the app
keeps everything under that folder (index, favorites, queue, practice,
`Artwork/`; the file names of Application Support), stays out of Now
Playing and does not touch its own key in the defaults (AppKit still
writes the window's and the split view's frames: into the domain
"Crate" for the binary started by its path, into the installed app's
when it is the bundle's binary), carries out the lines written to
`$CRATE_HOME/command` (`add <folder>`, `select <part of a title>`,
`play <row>`, `seek <s>`, `tempo`, `loop <a> <b>`, `upnext on`,
`shot <file.png>`, `quit`, ...: the list is the header of `Trial.swift`)
and writes twice a second to `$CRATE_HOME/state` what it shows and plays
(`commands: n` counts the lines carried out, to wait on).
`CRATE_VOLUME=0` keeps it silent, `CRATE_BACKGROUND` leaves the window
behind. The binary is started by its path (the debug build or the
bundle's `Contents/MacOS/Crate`), so it runs beside the installed Crate
and Launch Services sends it no files: `open <file>` in the command file
is Finder's open. `shot` writes the window as the app draws it
(`cacheDisplay`, no Screen Recording, a covered window or another Space
does not matter), an open popover into `<name>-popover.png`. The trial
calls the model, not the views: a click, a menu item or a context menu
is still checked with real events as below. Verified on macOS 27.2: a
folder added and measured, play, seek, Play Next, favorite, practice
panel with tempo and loop, Up Next, search, close, quit and the resume
after it, both shots; the real Application Support folder untouched.
In the Monterey VM (2026-12-01) the bundle's app was copied in and
started over ssh with `open -n --env CRATE_HOME=... --env CRATE_VOLUME=0
<Crate.app>`, driven through the command file there, the shots fetched
with scp: add, play, seek, lyrics, practice panel, shot, quit. Two
Crates may run in the guest (an older copy starts with the login), so
find the trial's process by its path.

UI driving without a human: `scripts/screenshot.sh` plus small CGEvent
helpers (click, scroll, media keys) compiled ad hoc with `swiftc`; the
folder picker is driven with Cmd+O, Cmd+Shift+G, path, Return, Return.
Control Center's Now Playing panel is not reachable via Accessibility; the
menu bar Now Playing icon on the main display is, by clicking it.
`.searchable` with `.sidebar` placement never rendered above the
ScrollView-based grid on macOS 26; the field sits in the toolbar instead.
Scan feedback is the footer line under the grid (`PlayerModel.statusText`);
while a search hides the selected album, the detail shows the search
results (`PlayerModel.detail`).
The NavigationSplitView must be the window's root from the first frame
and carry the toolbar items itself (`.toolbar`, `.searchable` on it in
ContentView): a split view that replaces the empty state later, or
toolbar items registered by a column whose content changes right away
(Finder launches the app with a file), come up without toolbar on
macOS 26. `ScrollViewReader` in the sidebar did not scroll reliably;
`.scrollPosition(id:)` does.
Minimum macOS is 12 (an older Intel MacBook has to run it), so:
`ObservableObject`, not `@Observable`; `NavigationView`, not
`NavigationSplitView`; `WindowGroup`, not `Window`; `List`, not `Table`
with a double-click action; `timeText`/`lengthText` in Formatting.swift,
not `Duration.formatted`; `ScrollViewReader`, not `scrollPosition`; the
one-argument `onChange`; `Task.sleep(nanoseconds:)`. The compiler enforces
this through `platforms: [.macOS(.v12)]`.
One window with a WindowGroup: the delegate claims the kAEOpenDocuments
Apple event in `applicationWillFinishLaunching`, before SwiftUI would open
a window per file; `handlesExternalEvents` alone did not stop that.
After Cmd+W the app keeps running; the Dock reopen opens `crate://main`
(CFBundleURLTypes in Info.plist), which the WindowGroup handles by
showing its window, since `openWindow` needs macOS 13. `pkill` is no
clean quit and makes the system restore stale windows; quit via
`osascript -e 'tell application "Crate" to quit'`.
Verified in a macOS 12.7.6 VM (arm64): launch, grid, covers,
playback, seek, next, search, All Tracks, Cmd+W and Dock reopen all work.
The universal 0.1.0 DMG was also installed and run on an Intel MacBook
with 12.7.6, so the x86_64 slice is verified on real hardware too.
The VM is a Tart VM named `monterey` on the external SSD; its
`TART_HOME`, the guest credentials and the helpers (`tools/vm.sh`
ip|ssh|scp with a key) are described in `tools/NOTES.md` inside that
`TART_HOME`, not in this repo. Start it with
`open -n ~/Applications/tart.app --args run monterey` (TART_HOME exported).
Tart's own window never shows up for automation; look at the guest through
Screen Sharing instead (`open vnc://<user>:<password>@<ip>`, the VNC
password was set with kickstart), then screencapture the "Screen Sharing"
window and click into it with the CGEvent helper. `screencapture` inside
the guest over SSH shows no app windows (no Screen Recording permission),
which once looked like "the app has no window" and was not.
The installed copy is /Applications/Crate.app, and the
default-app bindings for all audio types point there, set via
NSWorkspace.setDefaultApplication (Crate > Use Crate for Audio Files does
the same from inside the app, `DefaultApp.swift`). Launch Services binds
by bundle identifier and resolves it to the copy it prefers, so a rebuilt
build/Crate.app does not reach the double-click until scripts/install.sh
copies it over. Rebinding a type *away* from Crate by script fails with
userCanceledErr on macOS 26 (no dialog appears); testing the "not yet
default" path needs Get Info > Change All by hand.
Menus: `MenuCommands.swift`. The App holds the model in `@State`
without observing it, and the menus observe only `model.menu`, a
`MenuSnapshot` republished when what the menus show changes: observing
the whole model rebuilt the menu bar on every analysis progress step
and clock tick, and an open submenu was replaced under the pointer, so
real clicks in Remove Folder or Repeat did nothing (AXPress still
worked, so check menus with real mouse events; a closed SwiftUI menu
shows stale marks to Accessibility until it is opened).
Window look: both NavigationView columns carry `textBackgroundColor`;
the first column's default sidebar material ended 2 pt short of the
column under the toolbar (378 vs the divider at 380, measured on a
window capture), a NavigationView artefact NavigationSplitView (macOS
13) would not have. The toolbar over the detail column has its own
tinted material; `ClearToolbar` (macOS 13+) paints it opaque in
`textBackgroundColor` with `.toolbarBackground(.visible)`. Hidden
instead, the column divider (full window height in NSSplitView, only
the toolbar covers its top) showed through the title bar. In full
screen AppKit puts the toolbar in a window of its own that ignores
`toolbarBackground` (grey again, from x = 378); `TitlebarStyle` (an
NSView probe in the background) sets `titlebarAppearsTransparent` and
a `textBackgroundColor` window background, which keeps it white there.
Measured on window captures, windowed and full screen (the full-screen
window is the 1920x1200 one in the window list; toggle it through the
`AXFullScreen` attribute). macOS 12 has neither `toolbarBackground` nor
`scrollContentBackground`, so `TitlebarStyle` works on AppKit there:
the title bar view paints its own grey gradient (in full screen inside
the private NSToolbarFullScreenWindow; hiding its NSVisualEffectViews
or making that title bar transparent did not stop it), so a
`ContentFill` (opaque, `textBackgroundColor`, follows the appearance)
goes into NSTitlebarView below NSToolbarView, found by class name, in
the window half a second after launch, after leaving full screen and in
the toolbar window on entering it; that also covers the column divider
in the title bar. `ClearTableBackground` stops the lists' NSTableViews
from drawing their wallpaper-tinted dark background. The player bar
keeps `.bar` on 12, to be safe. VM artefact, not a Crate bug: after a
launch in dark mode the Monterey VM measures every slider knob as zero
(NSSliderCell.knobRect 0 x 0, so no knob and a zero intrinsic height;
SwiftUI then lays the slider out 0 pt high and it vanishes, or draws a
bare bar at the top of its frame). System Preferences' own sliders
(Sound) show the same in that VM, and a fresh NSSliderCell does too, so
do not "fix" sliders for it (an NSSlider replacement was tried and
dropped). Unchecked on real hardware with 12. Checked in the Monterey VM through
Screen Sharing (its window can be captured with `screencapture -l`;
over SSH System Events may not be scripted, and `defaults write -g
AppleInterfaceStyle` does not switch a running session, so the
appearance is switched by clicking in System Preferences > General
through the Screen Sharing window). The VM also showed an empty
section header (a blank row with a line) under the album header for
single-disc albums: the list uses sections only for several discs. Without the grey, the album header needs its
Divider above the list. A `.background` reaches under the toolbar unless
given `ignoresSafeAreaEdges: []` (the red error line reddened the title
bar). Not checked in the macOS 12 VM.
`AppleInterfaceStyle` per app (argument or defaults) is ignored on
macOS 26: dark mode is checked by switching the system (System Events,
appearance preferences, then back). In dark mode the inset lists' own
background and the `.bar` material are a blue-tinted grey (30,34,43)
beside the neutral content colour (28); the lists hide theirs
(`scrollContentBackground`, macOS 13+) and the player bar uses the
content colour. Window captures in this session: both modes, windowed
and full screen, error line included.
Testing gotcha: `tell application id "de.schliweb.crate" to activate`
launches /Applications/Crate.app when the build copy is not running
yet; bring a build copy forward through System Events' process.
Errors: the red line (`lastError`) is dismissed by a click or after
eight seconds (`task(id:)`), since some failures have no later success
that would clear them.
Clicks (Mac, 2026-11-13): `clicks(_:double:)` in ContentView.swift puts
the single click on a view as a simultaneous gesture beside
`onTapGesture(count: 2)`; as a second `onTapGesture` it waited for the
double-click time before a tile was selected. The single action also
runs on the first click of a double click, so it only selects. Track
rows and Up Next rows mark the clicked row with `rowSelected` (a
`listRowBackground` in the tiles' colour, state in the view), not a
native List selection: the accent-coloured speaker of the playing row
would vanish on it. A Button inside the row (heart, ×) takes its
clicks alone: neither the mark nor the double click fires. Verified
with real clicks on macOS 27 and in the Monterey VM. Mouse events
posted to the process alone (`CGEvent.postToPid`) do not reach a
background SwiftUI window; a test needs the pointer, and the window's
frame read right before each click (one went into the app behind).
Help: `HelpWindow.swift` replaces SwiftUI's default "Crate Help" item
(which otherwise shows "Help isn't available") with a plain NSWindow
holding one page of SwiftUI text, kept in a static and reused; no Apple
Help Book. The text is a Swift view, not a resource, because
scripts/bundle.sh copies only the binary. Verified on screen, incl.
Cmd+W and reopen. Android: "Help" in the overflow menu shows
`app/src/main/assets/HELP.md` through `ui/MarkdownDialog.kt` (the
privacy policy dialog, generalised); verified on the Pixel_9a emulator.
Now Playing: the `MPMediaItemArtwork` request handler in
`NowPlaying.update` must be a `@Sendable` closure. MediaPlayer calls it
on its own queue when it serialises the cover; a plain closure inherits
the method's main-actor isolation and the Swift 6 runtime check traps
(EXC_BREAKPOINT on "accessQueue", within a minute of playing a track
with a cover). Only the release DMGs crashed: the GitHub runner's Xcode
26.x (SDK 26.5) compiles the dynamic isolation check into that closure,
the local Xcode 27.0 (Swift 6.4) does not, so every local build passed
and a half-day bisect over local builds found nothing. Lesson, twice:
any closure handed to an Apple framework that may call it off the main
thread is `@Sendable`; and a Mac fix is verified on the DMG the workflow
built (download, mount, run, play), not only on a local build.
Finder integration: CFBundleDocumentTypes in Packaging/Info.plist,
`AppDelegate.application(_:open:)` in CrateApp.swift buffers URLs until the
model is attached, `PlayerModel.open(_:)` decides what to play.
Favorites (both apps): a set of track ids (paths) in `favorites.json`
next to the library index, deliberately not a field on `Track` (rebuilt
on every rescan) and not in the library snapshot (the developer's
`library.json` is 10.7 MB; a heart tap must not rewrite it). Ids of
files that are gone stay; only removing a folder prunes them. UI: heart
on rows (Mac: visible on hover or when set), album header (all tracks),
player bar, a Favorites tile after All Tracks (`Selection.favorites`;
Android's grid auto-select counts `LIBRARY_TILES` = 2), Mac menu
Playback > Add to Favorites ⌘L and row context menu. Verified on screen
on the Mac and on the Pixel_9a emulator incl. restart. Android also has
the heart in the media notification: `SharedFavorites` in the
application holds the one in-memory value (StateFlow) and writes the
file behind it; the view model mirrors it into Compose state, and
`PlaybackService` puts a `CommandButton` (ICON_HEART_FILLED/UNFILLED,
custom command `COMMAND_TOGGLE_FAVORITE`) into the session's media
button preferences, refreshed on every item transition and every
favorites change. Verified on the emulator both ways and across a
track skip.
Up Next (both apps): the queue after the current track, from
`PlayQueue.upcoming` (Mac, popover on the player bar, `UpNextView`,
`showsUpNext` on the model for ⌘U) or a walk over the controller's
timeline with `getNextWindowIndex(..., shuffleModeEnabled)` (Android,
`PlayerViewModel.upcoming`, `UpNextSheet`); the `RemotableTimeline` the
controller holds carries the shuffle order. Play Next / Play Last on
the row and tile context menus (Mac) and long-press menus (Android,
`QueueMenu`). Android shuffle lives in the ExoPlayer's `ShuffleOrder`,
which a controller cannot set: `PlaybackService` rewrites it when
shuffle turns on (current item first) and on the custom session command
`COMMAND_QUEUED_NEXT` (the items the view model just inserted go right
behind the current one). That command arrives before the insert itself,
because a controller's `addMediaItems` passes through the callback's
`onAddMediaItems` future, so the service waits for the playlist to
reach the length the controller reported (`KEY_TOTAL`). Verified on the
Pixel_9a emulator: sheet, tap, ×, Clear, Play Next with and without
shuffle; and on the Mac on screen.
Loudness analysis (both apps): `LoudnessMeter` is BS.1770-4 (the
K-filter biquads designed per sample rate as libebur128 does, 400 ms
blocks every 100 ms, -70 LUFS absolute gate, relative gate 10 LU under
the mean) with a `LoudnessHistogram` of 1 LU bins so an album can be
gated over all its tracks' blocks from the stored per-track data
(`TrackLoudness.albumGain`); gain = -16 LUFS (`ReplayGain.target`/`TARGET`, since 2026-11-01;
-18 played music 3 dB down at the median, too quiet on headphones;
-14 would need a limiter: the peak capped 42 % of the music, 85 % of
the spoken word; tags keep their -18, stored limited without the
peak) minus loudness, limited by
the sample peak (`ReplayGain.limited`; since the limiter a measured
gain may pass the peak by 3 dB, see "Limiter"). Checked against
`ffmpeg -af ebur128`: identical LUFS on MP3, M4A and FLAC; the peak
differs where ffmpeg's decoder exceeds full scale (AVFoundation clips
at 0 dBFS). `LoudnessAnalyzer` measures what `Loudness.needsMeasuring`
(no ReplayGain tags) and is not fresh (file modified since), two in
flight at utility priority, saves every ten files, cancellable;
`loudness.json` costs about 1 KB per file (about 49 bins on average,
fewer for music than for speech). Mac: `PlayerModel.startAnalysis` after
load and after every scan, cancelled by scans and folder removal,
footer "Measuring loudness… x of y"; about six files a second with two
in flight (125x realtime per thread), 150% CPU, so a large collection
took about an hour (before the own decoders, see below); `gain(for:)` prefers tags, then the
measurement (album gain only when the whole queued album is measured),
then Sound Check. Android: `MediaCodecLoudness` (MediaExtractor +
MediaCodec, 16-bit or float PCM to planar floats), the analyzer and
its job in the application (`CrateApplication.startAnalysis`, a
StateFlow of progress the view model mirrors), started after load and
after scans, cancelled before them; it runs as long as the process
does, so Back (which finishes the activity) does not stop it and
background playback keeps it going, while an idle app in the
background is frozen by the system until it is opened again (no
WorkManager, no background service); `mediaItems` applies the same
precedence. Each buffer costs a round trip to the codec process
(about 0.75 ms) and one MP3 frame is 26 ms of audio, so frame by
frame the decoder idles and a four-minute MP3 takes eight seconds
(30x realtime, with the CPU two thirds idle); on Android 15 and later
the platform decoders accept batches (`FEATURE_MultipleFrames`,
`queueInputBuffers`, `KEY_BUFFER_BATCH_MAX_OUTPUT_SIZE`, callback mode
only: "Large Frame audioconfig works only with async mode"), which
`decodeBatched` uses on a `HandlerThread`, 250x realtime, a four-minute
MP3 in under a second; older devices get the synchronous loop. The
Kotlin analyzer takes results as they finish (a Channel), not in
library order, which once kept the Pixel 7a's footer at "0 of n" for
minutes, and gives up a file that takes longer than it plays
(`minTimeoutMillis` floor two minutes); half the cores, two to four,
run at once. Each file logs one line under the tag `Loudness`.
Own readers: on the Pixel 7a the analysis managed about
one file a second, and a probe build showed where the time went with
four files at once: 52 % waiting for the decoder process, 26 % in the
extractor (a binder call per MP3 frame), 15 % the meter, 7 % waveform
and conversion. So MP3s go through minimp3 in the app's process
(`Mp3Decoder`, `mp3.c`: pread in pieces, not mmap, 16-bit output like
the platform's), FLACs through dr_flac (`FlacDecoder`, `flac.c`, a
64 KB read buffer) and WAVs through `WavAudio` in the core; M4A, Ogg
and whatever those give up on (`decodeFile` falls back) stay with
MediaCodec. A file named .mp3 that starts like an MP4, RIFF, Ogg or
FLAC is not tried, and a result not as long as the tags say (2 s or
5 %) is thrown away for the platform's: other bytes can pass for a few
frames. Measured there per slot: MP3 82x real time -> 428x, WAV 141x
-> 386x, FLAC 104x -> 350x (same values on every file compared), M4A and Ogg
stay near 50x; a mixed library 83 -> 252 files a minute with MP3 and
WAV, 319 with FLAC too; LUFS and peak equal to the platform's on every file compared (0.1 LU on
8 s test files, where the encoder delay counts). The one fallback in
the first run was a damaged MP3 that ffmpeg also reads only 40 s of. On
another damaged MP3 the platform's decoder turned the broken frames
into full-scale noise (peak 0.0 dBFS); minimp3 and ffmpeg both say
-5.9. Damaged MP3s are what the length check sends back to the
platform (a handful in a run, all with hundreds of ffmpeg errors), so
those keep the value they had before; not changed, the check is there
for wrong formats. FLAC through dr_flac: same LUFS and peak as the platform's on
the emulator's files. The
measurements are saved at most every 30 s (`saveIntervalMillis`), not
every ten files: each save writes the whole file. The footer counts
over the whole library (`LoudnessAnalyzer.measured`); counted from zero
per run it looked like starting over after every launch. Both also on
the Mac (`saveInterval`), where a save of a large library's file (20 MB) took
1.8 s in a debug build, on the actor, with no new file started
meanwhile: about as long as measuring the ten files before it. No background
service for the analysis: asked again and declined. Probe
builds for this: temporary `applicationId` and debug signing on the
release build type, `log.tag.<name>` properties as switches
(`Log.isLoggable`), `adb shell input keyevent KEYCODE_WAKEUP` every 20 s
against the phone's screen timeout.
Per-sample work in C: with the own decoders an MP3 spent
44 % of its time decoding, 36 % in the meter, 7.5 % each converting
to planar floats and in the waveform builder (WAV 40 % meter; an M4A
or Ogg costs about eight MP3s). `analysis.c`
(`NativeAnalysis`) now runs the K-filter, the energy per 100 ms step,
the peak and the outline's 10 ms blocks on the decoder's interleaved
buffer (`PcmTarget.addInterleaved`, taken by `MeasureTarget`; 16-bit
or float, also MediaCodec's buffers), and hands steps and blocks to
`LoudnessMeter.addSteps`/`notePeak` and `WaveformBuilder.addBlock`:
filter design (`filterCoefficients`), blocks, gates, histogram and the
slices stay in Kotlin, one BS.1770 logic. Built with
`-ffp-contract=off` and written operation for operation like
`KFilter.energy`, so loudness and peak are the Kotlin ones to the bit;
both stereo channels go through the filter in one loop (two dependent
chains side by side), which is the gain. Checked on the Mac (the C
file as a dylib under a scratch JVM test: several hundred runs over
real audio, 16-bit and float, one to six channels, odd chunkings) and
on the Pixel 7a with both paths fed the same buffers (MP3, FLAC, M4A,
Ogg, several hundred files): loudness, peak and outline equal in every
bit. WAVs of 16-bit PCM or 32-bit floats (`WavAudio.isPcm16`,
`isFloat32`) are what a decoder hands out, so `readWav` passes their
bytes on from a direct buffer, floats after
`NativeAnalysis.zeroNonFinite` (the Kotlin reader's NaN-to-silence);
other widths keep `WavAudio.read`. A collection's WAVs can all be
32-bit float behind a JUNK chunk (the first try took only 16-bit and
changed nothing; `od` over the headers on the phone showed why):
measured both ways per file, same bits, 10.0 -> 6.2 s per hour of
audio. Measured on the Pixel 7a by alternating the two paths file by
file in one run, the only fair way: per hour of MP3 audio everything
after decoding fell from 4.7 to 2.8 s, the file from 8.6 to 6.8 s
(decoding 3.9 s either way); on the Mac's JVM the same step went from
66 to 27 ms for a three-minute track. Two traps: a run right after
twenty minutes of load measured the unchanged decoder 25 % slower (a
warm phone), so runs of different builds an hour apart do not compare;
and the wake-up key event does not stop the Pixel from locking after
its screen timeout (60 s here), behind which the app runs on at a
fifth of the speed, so watch `mCurrentFocus` for `NotificationShade`
during a run.
The same on the Mac, where the split is another: Swift is
compiled and the buffers are planar floats already, but AVFoundation's
decoding was 80 % of an MP3's or FLAC's time (a 3:38 track: MP3 204 ms
decoding and 55 ms meter, FLAC 317 and 54; minimp3 80 ms, dr_flac
101 ms). So `LoudnessMeter.measure` tries `measureWithOwnDecoder`
first (`CrateDecoders`, by the file's name, 16-bit like Android,
converted with vDSP) and `measureWithAVFoundation` for the rest and
for whatever the own decoder returns nil for: no stream of its format
(the same checks as `mp3.c`), or a length 2 s or 5 % off what
AVAudioFile says. The meter's stereo loop filters both channels in one
loop (27 ms instead of 55, same bits; any other channel count keeps
the loop per channel). Release build, two in flight, a folder of
about 190 MP3s and FLACs: 30.7 s -> 13.8 s (1660x -> 3686x real time); the
x86_64 build under Rosetta prints the same values. Against AVFoundation
on several hundred files of the collection: FLAC equal (under
0.005 LU), MP3 within 0.1 LU, more than half over 0.005 (AVFoundation
drops the encoder delay, which moves the blocks), peaks equal. Found
on the way: AVAudioFile's length of an MP3 without a frame count is an
estimate, and where it is too long the last `read` throws
kAudioFileEndOfFileError; `measure` gave such files up as unmeasurable
(not rare: several in the one folder timed). That error
after some audio now ends the file. SwiftPM's release build compiles
the C at -O2; -O3 (an unsafe flag) made minimp3 10 % faster and was
left out. Not verified: the DMG the workflow builds.
Measured on the Pixel 7a (2026-10-15, release build compiled with
`speed`): frame by frame one file a minute (the signed 0.9.0, which is
why "it does not work"); batched, four at once, 86 files a minute over
MP3, FLAC and WAV, no failures, an MP3 in 1 to 1.5 s and a FLAC in
about 3 s (the platform's FLAC extractor decodes to PCM in the
extractor process, so its cost shows up as "extract"). Two traps in
measuring that: the Pixel 7a has `dalvik.vm.usejit=false`, and an
`adb install` leaves the app `run-from-apk`, so everything runs
interpreted (the meter took 30 s of a 32 s file) until
`adb shell cmd package compile -m speed -f <package>`; a Play or
sideloaded install compiles with `speed` by itself (`cmd package dump
<package>` shows the "Dexopt state"). And a debug build is six times
slower than the release build even when compiled. A second instance for
such experiments goes on the phone with a temporary `applicationId`
(`de.schliweb.crate.probe`, pick the folder again in the picker, uninstall
after); the user's install and its data stay untouched. Verified: the
same MP3 measures the same LUFS and peak on the Mac and the emulator,
batched and frame by frame alike.
Recent tiles (both apps): Recently Added is `Track.recentlyAdded` /
`recentlyAdded()` over the album-ordered tracks (newest modification
day first, the device's own days on both, album order within a day,
capped at 200), computed with
the grid on every refresh. Recently Played is `History` (ids newest
first, one per track, capped at 500) in `history.json` next to the
index; the Mac model records in `loadCurrent(autoplay:)` and on Play
(once per start, `recordedID`), Android's `PlaybackService` records
on item transitions and play while `playWhenReady` into the
process-wide `SharedHistory` the view model mirrors, so a restored,
paused playlist does not count. Both lists follow the search
(`listsChanged()` on the Mac); `Selection` has `.recentlyAdded` /
`.recentlyPlayed`, Android `LIBRARY_TILES` = 4. Scanning stays a
deliberate act: no folder watching, decided 2026-10-14. Verified on
both.
Artist view (both apps): no new navigation, a search. `SearchQuery`
takes "artist:Name" (`SearchQuery.artistPrefix`/`ARTIST_PREFIX`) and
then matches only the artist and album artist fields with the whole
phrase; `SearchIndex` keeps the folded artist fields apart for it. The
album header's artist name is a plain button (Mac) or clickable text
(Android) that sets the search text (`showAlbums(ofArtist:)`,
`showAlbumsOfArtist`); "Various Artists" is not clickable. Android's
screen watches the search text for the prefix to open the search bar
and, on a phone, return to the grid. Verified on both.
Lyrics (both apps): `Lyrics.parse` reads LRC (dot or colon
hundredths, several stamps per line, `[offset:]`, header tags dropped)
or plain text; `index(at:)`/`indexAt` gives the line being sung.
Looked up when a track starts, never at scan time (no Track field, no
index change): `FileLyricsSource` (Mac) and `SafLyricsSource`
(Android) try an `.lrc`, then a `.txt`, with the track's name beside it
or in a `lyrics/` subfolder, then the tags (Mac: FLACMetadata LYRICS,
AVFoundation USLT/©lyr; Android: FlacMetadata, `ParsedTags.lyrics`
from the MP3 USLT frame and the MP4 ©lyr atom). Android finds the
sidecar without a directory query by swapping the name in the
document id and opening it (`buildDocumentUriUsingTree` with the
track's own URI as the tree); on the storage provider the ids are
paths. UI: Mac pane beside the detail (`LyricsView`, `showsLyrics`,
⌥⌘L), Android `LyricsSheet`; the button exists only while
`lyrics != nil`. Counted first (`crate-scan --lyrics`, 2026-10-14):
few files had lyrics, of every kind (USLT, FLAC LYRICS, timed `.lrc`,
mostly in `lyrics/`), and some albums came with a plain `.txt` per
track, hence the `.txt` fallback. Whisper was first tried as the only
source and rejected: 23 to 55 % word error rate on sung vocals even
with the medium model and non-speech suppression, no verse-line
timing, while spoken word came out nearly perfect. Verified with a
timed `.lrc` on the Mac (pane, bold line moves) and on the emulator
(an MP3 and its `.lrc` under `/sdcard/Music`, sheet follows).
main.swift gotcha: a top-level `let` is initialised when execution
reaches its line, so the `--lyrics` branch runs below every
declaration.
Lyrics fetching (2026-10-16, `scripts/lyrics.py`, Python stdlib only):
text from lrclib.net (open database, no key; answers a third of all
requests with 503 whatever the pace, so retry after 0.7 s, no
back-off), stamps checked or made with whisper.cpp (brew, Metal) and
the large-v3-turbo ggml model: the known text is aligned to whisper's
DTW word times by a global Needleman-Wunsch over the two word
sequences (difflib's longest-block-first picked the wrong chorus), a
line's time is its first word's, stepped back at the track's word
rate when only a later word was heard, lines without heard words are
interpolated and count as unverified. An lrclib .lrc is "confirmed"
when 70 % of the checkable lines (at least five) lie within 1 s of the
aligned time after a constant offset (LRC stamps run 0.1 to 1.7 s
ahead of the singing by convention); plain text gets whisper's stamps
when 70 % of the lines were heard. Whisper findings: large-v3 is twice
as slow as turbo and hallucinates more; its language detection guesses
from the intro and transcribed a German song as Russian, so the
language comes from stop words in the lyrics text; `-sns -mc 0`
(suppress non-speech, no context between 30 s windows) is essential,
without it a quiet vocal gave a 4-minute loop of an invented caption
and nothing else; a looping phrase, seven words in a second or
three words on one instant are dropped as hallucinations unless the
lyrics repeat the phrase themselves (a refrain); the lyrics' opening
as `--prompt` is the fallback when under 30 % was heard (it hears more
but invents more). Existing lyrics files are judged the same way:
`--replace` swaps one that failed (an unrelated song filed under the
track's title) or a plain .txt for a confirmed .lrc. Verified on two
albums (confirmed and generated stamps, .txt upgraded, one wrong file
replaced); whisper's transcripts are cached in ~/.cache/crate-lyrics.
A full `--replace` run over a collection of about 2,000 files
(2026-10-16/17) took 5.5 hours under `caffeinate -i`; about a third
was not in the database, most found lyrics were confirmed, and some
existing files were replaced because the old .lrc matched under 30 %
of the audio while the new one matched nearly all of it. Traps
met on the way: urllib tries IPv6 first and waits the full timeout
when that route swallows SYNs (it did here, to Cloudflare), so the
script sorts IPv4 first (90 s per file became 18 s); whisper-cli
aborts (SIGABRT) on some files with `-dtw` plus `-mc 0`, and on some
once a `--prompt` is given, so both have fallbacks; a damaged AAC that
neither ffmpeg nor afconvert decodes just fails. `--time` was written
for lyrics that came as scanned PDFs: Vision OCR (a 40-line Swift tool,
scratch) read them, one song per page, the title line matched the file
names, and whisper stamped nearly all songs, dialect at 73 to 90 % of
the lines heard, the rest mostly at 100 %.
Cover fetching (2026-10-18, `scripts/covers.py`, Python stdlib only):
`crate-scan --covers` lists the albums the app shows without a cover
(ArtworkCache's rule: first three tracks' pictures, then the folder's
images) as JSON; the script searches MusicBrainz (1 request/s), fetches
up to six candidates' track lists and confirms one when 80 % of the
folder's tracks are found on it and at least half of the comparable
lengths agree within 5 s, or 70 % when at least eight tracks were found
and all their lengths agree (bonus tracks); releases with down to 70 %
of the folder's track count are candidates. Tracks pair by title, or by
position and length for "Track-01" placeholders and files without a
title tag (position from the track number, else the number in front of
the file name). The album title must reach 0.7 similarity (a short
title inside a long one counts only 0.7: a two-word title once matched
a podcast episode); a folder-name title loses "04_" and a trailing
year. Cover Art Archive front-1200, release group as fallback, iTunes
Search (lookup has track names and lengths, artwork URL scaled to
1200x1200bb; the artist check also accepts the artist inside the album
title, "(feat. Artist)") when MusicBrainz has no match or no image.
Writes cover.jpg/png into every folder holding the album's tracks
(the apps look next to the track; an album over CD1/CD2 subfolders once
got its cover in the folder above, where nothing finds it), never over
an existing one, never for a folder shared by two albums without a
cover. A single file as long as the whole release (an episode ripped as
one track) counts as that release, and a track far longer or shorter
than its namesake is not paired with it. Audiobooks: iTunes' audiobook
catalogue as the last resort, title and author only (0.9/0.8). Left
without a cover in practice: own compilations, bootlegs, broken tags,
releases with no image anywhere. Covers checked by eye after each run.
Tag repair (2026-10-18, `scripts/tags.py`): fills what is missing
and fixes what is provably broken, never restyles a good value.
Local: artist spellings unified (properly cased, small words lower
case inside, then the most common), "01 - " / "Artist - " in front of
titles removed, album artist where every track's artist tag agrees.
From the release confirmed as in covers.py (MusicBrainz, iTunes only
when MusicBrainz confirms nothing; `covers.pair` gives the track
pairing): year (MusicBrainz: the release group's first release),
album artist (iTunes: only when it is the album's artist), track/disc
numbers, missing album/artist, titles for placeholders, missing title
tags and values cut at 30 characters (28-30 chars and the release's
value begins with them). Track numbers come from a release only when
every track of the folder is on it and the number in front of the file
name does not disagree: a folder with bonus tracks has its own order.
Typographic quotes from MusicBrainz and iTunes' "(feat. ...)" become
plain: the apps' search folds case and accents, not ’. mutagen (in a
venv under ~/.cache/crate-tags, made on the first run, since
Homebrew's Python refuses global packages) writes in place; ID3 v2.3
stays v2.3 (the easy interface hides the version, so it is read from
the file); audio verified bit-identical by ffmpeg MD5 on MP3 and FLAC.
WAVs and MP4s named .mp3 (the apps go by the name and read no MP4
atoms there) are left alone. Spelling unification needs a second pass
after the first write (variants appear once MusicBrainz's spellings are
in); run until a dry run finds nothing.
Disc separators (both apps): `Album.discs` groups the sorted tracks
by `discNumber ?? 1`; the album page shows a "Disc n" line per disc
only when there is more than one (Mac: List sections with a
conditional header; Android: a header item per disc). Verified with a
two-disc album on both (CD1/CD2 folders under `/sdcard/Music` on the
emulator); `adb shell mkdir` does not quote, so paths there have no
spaces.
Resume on launch (both apps): `PlaybackState` (track ids in queue
order, asAlbum, cursor, position, shuffle, repeat) in two files next to
the index, `queue.json` written only when the ids change (All Tracks
is every id of the library) and `position.json` on every track or mode
change, pause, seek, quit and every ten seconds of playback. Mac:
`PlayerModel.savePlayback`/`restorePlayback`, the quit hook is
`AppDelegate.onTerminate`; restore loads and seeks the backend without
playing. Android: the view model saves from the controller's playlist
(never an empty one, which is what it sees before the restore) and
restores with `setMediaItems(items, index, position)` + `prepare()`,
which shows a paused media notification right away; the media items
come from `playback/MediaItems.kt`, shared with the service's
`onPlaybackResumption` (the system's resume after the process was
gone; written, not verified on a device). Verified: Mac quit and
relaunch at 1:15 of a track; Android force-stop at 0:15 came back at
0:09 (the last periodic save) and played on from there.

Practice (both apps, 2026-10-23): tempo, key, tuning and an A-B loop
per file, merged in from Practizer (`../practizer`, a copy of Crate
0.12.0 with the abandoned Java Practizer's core idea on top; archived
after the merge). Do not bring back the Java app's scope (markers, grid,
metronome, exercises, project files): it is why that app was never
finished. Hidden until asked for: Mac, the sliders button in the player
bar (`showsPractice`, kept in UserDefaults, ⌥⌘P) shows `PracticePanel`
above the bar; Android, the Tune icon opens `PracticeSheet`, the seek
slider stays in the bar. The button is tinted while the track has any
setting or loop, so a remembered 80 % never passes for the record.
`PracticeSettings` (Core, both): tempo 0.5...2.0, semitones -12...12,
cents -50...50, optional `PracticeLoop` (start < end, at least 0.2 s),
clamped on init and on decode; `loopOff` keeps A and B while the loop
does not play (the repeat symbol is its switch, added 2026-10-23 after
the developer took the plain indicator for a button; written to JSON
only when true, `activeLoop` is what the players get, a new loop is
always on); `PracticeBook` maps track id to settings
and drops neutral ones; `practice.json` next to the index, the same JSON
on both; Remove Folder prunes it. Mac `AVAudioEngineBackend`: node ->
`AVAudioUnitTimePitch` -> gain EQ -> mixer, time-pitch bypassed while
neutral; the node renders file frames, so its clock stays in file time
at any tempo. The loop is scheduled as segments (run-in to the loop's
end, then always one full pass queued ahead, `passFinished` queues the
next), sample-accurate; while looping `preload` only remembers the next
file (`announced`). `load` clears the loop, tempo stays across loads.
`PlayerModel.applyPractice` after every `player.load` (also on
restore), `updatePractice` the single write path (backend, Now Playing
rate, debounced save, also on quit). Menu "Practice": tempo ⌘↓/⌘↑, key
⌥⌘↓/⌥⌘↑, tuning ⇧⌥⌘↓/⇧⌥⌘↑, reset ⌘0, loop ⌘1/⌘2, loop off/on ⌘3, clear ⌘⌫; they work
with the panel closed. Arrows and digits on purpose: German keyboard,
and ⌃↑/⌃↓ are Mission Control. `Waveform` (vDSP on the Mac, 1000
slices): both apps draw RMS squared (energy) scaled to the loudest
slice, since a mastered record's peaks and even its RMS are nearly
level. Android: `PlaybackParameters(tempo, 2^(cents/1200))` and the loop
as a `PlayerMessage` at its end (a seek, so a short gap), applied by
`PlaybackService.applyPractice` from `SharedPractice` on item
transitions, timeline changes and book changes, so notification skips
get the right settings without the activity; only a loop just set on
the same item jumps back (`practisedId`), or the re-arm on the gapless
pre-roll undid a seek past the loop. `MediaCodecAudio` (was
`MediaCodecLoudness`) decodes into a `PcmTarget`, the meter or
`WaveformBuilder`; the loudness pass stores each file's outline in
`FileWaveformCache` (`cacheDir/waveforms`, about 2 KB a track), and the
view model reads it only while the sheet is open (`practiceShown`),
decoding with `waveformsReading` raised so the analysis waits. No cache
on the Mac: a 3:48 FLAC reads in 0.28 s. At the end of the queue the
last track is reloaded paused at 0 (it used to be unloaded). Verified
2026-10-23 on this Mac (button, panel, tint with the panel closed, a
seeded practice.json applied) and the Pixel_9a emulator (sheet decodes
the wave only when opened, tempo reaches the media session, icon
tinted); Practizer's own checks of 2026-10-21 cover the rest of the
Android controls. Not yet checked by hand on the Mac: dragging in the
wave, the shortcuts; by ear on either: pitch quality, Android's loop gap.

Jumps (both apps, 2026-10-29): `Skip` in the core (Swift and Kotlin)
holds the rules: back 15 s, forward 30 s, 5 s in the practice panel;
`isOffered` (an .m4b, a spoken-word genre folded and matched by part,
or 20 minutes and longer, no Track field) decides whether the player bar
shows the buttons; `target` keeps a jump inside a playing loop it starts
in (up to 1 s before B) and past the end goes on as if the track had
finished. Mac: buttons around Play, Playback menu ⌥⌘← ⌥⌘→ (every
track), Practice menu ⇧⌥⌘← ⇧⌥⌘→, and `skipBackward`/`skipForward` in
`NowPlaying` switched on only for offered tracks. Android: buttons on
either side of the seek slider (beside previous/next the title had no
room on a phone), drawn by `SkipIcon` (Material has no "replay 15");
the notification gets `ICON_SKIP_BACK_15`/`ICON_SKIP_FORWARD_30` player
command buttons (`COMMAND_SEEK_BACK/FORWARD`, increments set on the
ExoPlayer) in the back/forward slots, which replaces previous and next
there; those go through ExoPlayer's own seek, not `Skip.target`.
Verified on the Pixel_9a emulator (bar, notification both ways, 5 s in
a loop) and on this Mac (bar, menus, end of queue).
Bookmarks (both apps, 2026-10-29): where each audiobook was left,
`bookmarks.json` next to the index (same layout on both: track id ->
position and `saved`, seconds since 1970), only for `Skip.isOffered`
tracks, capped at 1000. A position under 5 s removes the mark (else the
last file of a finished book, reloaded at 0, became the album's newest
mark); one in the last 10 s does not resume, and `resumeIndex` then
picks the next file. Played to the end = `finish`. Applied only when
playback is started deliberately: `play(album:)` without an index
(tile, toolbar Play, context menu) starts at `resumeIndex`, any
`play(tracks:startingAt:)` (a row, Finder/"open with") at the file's
mark; Next, auto-advance and Up Next start files at 0. Mac: the model
sets the mark on every tick and in `savePlayback`, writes only when
changed, `loadCurrent(autoplay:at:)` seeks before playing. Android:
`PlaybackService` sets the marks (every 10 s while playing, on pause,
on seeks incl. the old item's position on a skip, `finish` on
AUTO_TRANSITION and STATE_ENDED, on destroy) into `SharedBookmarks`,
which ignores updates until loaded so an empty value never overwrites
the file; the view model passes the start position to
`setMediaItems`. Verified on the emulator (mark written, song between,
resumed at the mark, cleared when skipped past the end) and on this
Mac (same through Finder opens).
Rewind after a pause (both apps): `Skip.rewind` (under 5 s nothing,
under a minute 3 s, under an hour 10 s, else 20 s), only for offered
tracks, clamped by `Skip.target` (never out of a loop).
`Bookmarks.position` applies it by the time since the mark, and the
restore after a restart counts as paused since the mark (Mac:
`pausedAt` from `mark.saved`; Android: the PLAYLIST_CHANGED transition
while not playWhenReady). Mac: `pausedAt` set on pause, cleared by
seek and load, `rewindAfterPause` seeks before `player.play()`.
Android: `PlaybackService.pausedAtMillis` set when playWhenReady goes
false or playback is suppressed (a call), cleared by a SEEK
discontinuity, applied on `onIsPlayingChanged(true)` (a seek just after
resuming, so a few ms of audio can play first). Verified: emulator 8 s
pause -> 3 s back, 2 s pause -> none, +30 during the pause -> none,
force-stop and restart -> 3 s back; Mac 1:03 -> 1:00.
That check found an engine bug: a paused `AVAudioPlayerNode` has no
player time, so `AVAudioEngineBackend.currentTime` read as the
segment's start while paused (jumps and "A" while paused started from
0); `pausedPosition` now holds it, test
`pausedPositionStaysWherePlaybackStopped`.
Parity of the two cores (2026-11-30, after Wave's wave-scan and
CorpusCheck): `scripts/parity.sh` gives both the same tracks, read once
by the Mac (a folder scanned now, or a saved `library.json`, which is
only read) and written to `tracks.json`, and compares what each makes
of them: `crate-scan --parity <dir>` (`Sources/crate-scan/Parity.swift`)
writes `swift.txt`, the test `ParityCheck` in android/core (does nothing
without `CRATE_PARITY=<dir>`; run with `--rerun`, Gradle does not see
the variable) `kotlin.txt`. In them: the albums in grid order with
title, artist, year, genre, folder, sort keys and length, their discs
and track order, the gains (`albumMean`, `playbackGain` loose and in the
album), the tracks with jump buttons, Recently Added (by the machine's own days, as
both apps count them since 2026-11-30; Android counted UTC days before;
seen on the emulator in a zone ahead of UTC: a file of 0:30 came before one
of 23:30 the evening before, whose album sorts first), and the hits of a list of searches (a fixed
few, every album's `artist:` search and its title's first word) as
counts and a hash of the ids. The tag readers are not compared. A new
rule in one core belongs into both reports. First run, the developer's
index (some 19,000 tracks, some 300 albums) and the Music app's folder:
albums, tracks, discs, gains, jump buttons and Recently Added the same;
two differences in the order, both gone since.
One was a fault of the Mac: albums equal in artist, title and year (the
same record in two folders) came in the order of a Swift dictionary,
which is another one in every process, so such tiles changed places
from launch to launch (three runs of the report, three different
files). Both cores now end the comparison with the folder's path, code
point by code point (`folderPrecedes`, `compareFolders`); a test in
both, the Swift one fails without the change. Three runs the same since.
The other was the order of names: the Mac sorted them with
`localizedStandardCompare` (the system's collation, by its language),
Android with `naturalCompare` (folded, then by code unit), so
punctuation ranked differently ("-" before "(" on the Mac, after it on
Android). Decided by the developer: the Mac takes Android's.
`naturalCompare` in `Sources/CrateCore/NaturalOrder.swift` is the
Kotlin one step for step (NFD, marks removed, lowercased, ß as ss, ø æ
œ ł đ as their base letters, digit runs by value, UTF-16 units, the
plain comparison last), used for artists, titles, folders and track
titles in `Album.swift`; the Kotlin test of it is in the Swift tests
too. So the grid no longer follows the system's language, and not the
Finder's order where the two part. Since then both sources give "the
same" (56,806 lines for the index). On the Mac the change moved the one
pair of albums of that index and no track.
The clock (Mac, 2026-11-30, after Wave's `PlayClock`): the position is
not a published value of the model but of `model.clock` (`PlayClock`,
in the environment beside the model), which only `SeekRow` in the
player bar, `WaveformView` and `LyricsView` observe; `currentTime` on
the model reads and sets it. A view that shows the time takes the
clock, or it stands still. Published by the model, each of the four
ticks a second redrew everything that observes the model. Measured in
trial runs of the release build, silent, the window behind others, a
library of 67 tracks, `ps` over 20 s: playing 10.8 % of a core before
(1.0 % with the window closed, 0.4 % paused), 3.8 % after, 5.1 % with
the practice panel open. By `shot`, two taken four seconds apart: the
slider and its time, the panel's playhead and the lyrics' bold line all
moved on. In the Monterey VM (12.7.6, the bundle, a trial with three
tracks, the window in front): 7.0 % of a core playing with the lyrics
pane, 8.0 % with the practice panel, 2.4 % paused, and the two shots
22 s apart show slider, playhead and lyric line moved on; no figure
from before the change there. Not measured: a large library, an Intel
Mac.
Output rate (Mac, 2026-11-30; Wave had the same): the engine's chain
is connected at the output device's rate and the player node converts
the file (`connect(for:)`; `connectedFileFormat` still decides what may
follow gapless). Connected at the file's rate the mixer converted and
took a whole number of frames per render cycle (471 for 470.4), so
44.1 kHz on a 48 kHz output played 0.13 % fast. Measured with a
temporary test on the backend, silent, the wall time from a seek to
`onFinished` for 10 s and for 70 s before the end, the difference being
60 s of file: 59.90-59.93 s before (M4A and WAV at 44.1 kHz), 60.00 s
after, the 48 kHz copy 60.00 s either way (the first pair of a run
comes out 24 ms short at any rate: the test's warm-up). In a trial run
after the change: the gapless hand-over at the second it is due, 20.00 s
of file in 20.01 s, 10.00 s at tempo 0.5, the position inside a loop.
Not heard: every run was silent. Measured instead (2026-12-01), the
same chain rendered offline at 48 kHz from 44.1 kHz tones, connected
either way: the same figures for both, what is not the tone 98 to
102 dB under it at 997 Hz, 10 and 19 kHz, the 19 kHz tone 2.6 dB down
(the converter's filter, before as after). Offline neither way played
fast, so this says how the conversion sounds, not that the real-time
path is the same one. In the Monterey VM (output at 48 kHz), from the
state file's time and position twice a second over 95 s, a line fitted:
a 44.1 kHz WAV at 0.9996 of its speed, a 44.1 kHz M4A at 1.0000, the
48 kHz WAV at 0.9999 (the method is good for some 0.03 %; the fault
was 1.0013). Not tried: a device change while playing (`outputChanged`
reconnects for the new rate).
Ogg on the Mac (2026-12-01): macOS 27 reads Ogg Opus and Ogg Vorbis
by itself (AVAudioFile, AVURLAsset; the tags as Vorbis comments under
their raw keys, the cover out of METADATA_BLOCK_PICTURE as the common
artwork), so .ogg, .oga and .opus are scanned where the system lists
`org.xiph.ogg-audio` among the types its assets read
(`LibraryScanner.systemReadsOgg`); elsewhere they stay out as before,
and the Finder binding leaves the type out too. No decoder of the
app's own: Wave's Ogg reading for Monterey (its system decodes Opus but
reads no Ogg, and has no Vorbis at all) was not taken over. Lyrics
from a LYRICS comment. Checked with files made by ffmpeg (a cover put
in with mutagen), `crate-scan` and a silent trial run: tags, sort name,
ReplayGain, cover, lyrics, loudness, play, seek, the gapless hand-over
from one Opus file to the next and on to a Vorbis one, tempo and loop,
the end of the queue. Read from a seek against the whole file read
from its start: Opus is on the sample, with the first 0.15 to 0.2 s
slightly off (the decoder starts cold); Vorbis comes 896 frames
(19 ms) late at every place tried, exactly the samples from there on.
Both are the system's and left alone. Not tried: real files from an
encoder other than ffmpeg's, chained streams, R128 gain tags and the
Opus header's output gain (neither is read, on Android neither),
macOS 26, by ear; the system's decoding of two minutes of noise is
ffmpeg's to 134 dB under the signal for both codecs (of a Vorbis file
the system leaves out the first 128 frames). In the Monterey VM (12.7.6) a folder with the Ogg
album and three other files came in with three tracks: the Ogg files
stay out there.
Android: a gap in the sound leaves a line in the log (Media3's
`onAudioUnderrun`, as Wave has it): "audio underrun at x s: a buffer of
n ms, not filled for m ms", tag `Crate`. Seen on the Pixel_9a emulator
with the playing process stopped for four seconds (`run-as <package>
kill -STOP <pid>`, then `-CONT`; a debug build needs no root for it):
"a buffer of 500 ms, not filled for 4202 ms".
Limiter (both apps, 2026-12-01): a
measured gain may lift a file's peak over full scale by 3 dB
(`ReplayGain.limiterReach`, in `TrackLoudness.gain` and `albumGain`;
tags keep the peak as their bound), and `PeakLimiter` behind the gain
stage takes that back: the gain each sample needs to stay at full
scale, the least of it over 5 ms ahead, let up again with a time
constant of 150 ms (and by one step of a float a frame at least, so
that it reaches 1 again: without that it stood at 0.9998 for the rest
of the stream) and averaged over the 5 ms, one gain for all channels;
what stays under full scale comes out bit for bit, 5 ms late, also
after a peak once the gain is back. `LimiterUnit` is an
AUAudioUnit subclass registered in the process and made with
`AVAudioUnitEffect(audioComponentDescription:)`; its render block
holds a state object, not the unit, and allocates nothing. Why: counted
on the developer's collection, the peak alone kept 46 % of the spoken
word (some 19,000 files) under the -16 LUFS target and 12 % of the
music (some 3,400, measured with `crate-scan --loudness`; three in four
music files are turned down and never meet the limiter), 29 % and 7 %
by more than 1 dB. A limiter simulated on thirty held-back files of
each: the typical one (1.5 dB short) was held back by more than 1 dB
for under 1 % of the time, five dips a minute, none over 2.5 dB; the
worst (9 dB short) were pulled down by 10 dB several times a minute.
Hence the bound: with 3 dB, 4.2 % and 0.9 % stay more than 1 dB short,
and no dip passes 3 dB. The collection has no ReplayGain tags at all,
only Sound Check on some 900 files, which is 1 dB and more off the
measurement for six in ten and would clip a quarter of them as tagged;
the measurement wins over it anyway. Checked: tests of the limiter
alone and of the unit in an engine rendered offline; a silent trial run
with five such files (gains 3 dB over the peak's room or at the
target, no error); the release build playing through it at 3.8 % of a
core with the window open, as before, and 1.8 % with it closed (1.0
before). Heard by the developer on a radio play 9 dB short, before and
after ("I like it"; 3 dB louder, so not a comparison at one level). To
compare by ear the state before is built in a second worktree and both
are started as trial runs on copies of one `CRATE_HOME`. Not tried:
macOS 12.
Android: the Kotlin core has the same `PeakLimiter` (interleaved
floats, the ceiling in the samples' own unit) and `LIMITER_REACH`, and
`GainProcessor` runs every sample through it, at any gain. Full scale
there is 32768, so a file that reaches the most negative sample at
unity gain comes out untouched. The limiter's 5 ms are taken off each
stream's start and the frames still in it follow at its end, so a
stream comes out as long as it went in and two join without a gap; a
seek drops what the limiter held (`onFlush`). The end is the trap
(found by the review, see below): Media3's pipeline calls
`queueEndOfStream` on a processor on every pass while the one in front
of it has ended, and the sink tells the end while it may still hold
part of the last output. So `onQueueEndOfStream` only notes the end,
once, and the tail is made in `getOutput` when the base has nothing
left to give (`TrimmingAudioProcessor` does it so). The first version
wrote the tail in `onQueueEndOfStream`: behind another active
processor (trimming, for most MP3s and M4As) every call put out 5 ms
of silence, the stream never ended and the next track never started;
alone it wiped what the sink had not written yet and added 5 ms at
every join. The tests drive it through `AudioProcessingPipeline` as
the sink does. On the Pixel_9a emulator a made file of -44.5 LUFS with
peaks at -18.1 dBFS played at "gain: 21.1 dB", 3 dB over the peak's
room, with no underrun line; after the repair three MP3s of 12 s each
(LAME, so with trimming) played through, the hand-overs at 12 and
24 s. Not heard there, not on the Pixel 7a. The Linux prototype plays
by the tags alone and has no limiter.
Repeats (both apps, 2026-12-01): the practice panel shows
under the outline what the track plays more than once, a row for each
family of repeats and a block for each place it plays; a click loops
that place and jumps to it (`RepeatsView`, `PlayerModel.repeats`,
`loopRepeat`; read with the outline, for the open panel only, about
0.4 s a song; nothing stored). The developer's idea, for playing and
singing along: any passage that comes again, not only refrains.
`Repeats` in the core: the sound as one channel at 11 kHz, the strength
of the twelve pitch classes per quarter second (windows of 4096 every
256 samples, compressed, each cell of length one), every cell compared
with every other, the mean along each diagonal over 2 s, and a place
counts where that mean is among the best 3 % both its ends could be
laid on; runs of such places along a diagonal of 8 s and more are the
repeats (their ends cut back by `edge`: a window passes when only part
of it lies on the repeat), a run longer than its shift is cut into
rounds (a round under 8 s taken several times over until it is that
long: a riff of 2 s gave rows of tiny blocks that crowded the verses
out), and repeats about the same passage make a family, five a track
at most, those with the most places first. Tracks over 12 minutes are
left alone (the comparison grows with the square). All channels are
mixed before anything else (AVAudioConverter asked for one channel
takes the first and drops the rest; the first version, and every
figure measured with it, went by the left channel alone). A place that
lies mostly in digital silence is no repeat (silence is like nothing,
itself included, and a pause of ten seconds was a family of its own,
and the first), and a row whose best places hardly beat its middle one
(a held tone) passes nothing.
How it was found, all measured in scratch tools before anything was
built: Wave's way (frames byte for byte) finds nothing here, a refrain
is never the same bytes, and even the series intro an acoustic
fingerprint found in 12 of 14 episodes shares 9 frames at most. A
fingerprint after Haitsma and Kalker finds the same recording again
(series intros and credits, sure; in music 6 of 79 tracks). For what is
played again the harmony is compared. The yardstick: the collection's
timed lyrics, where lines that come again name the refrains (some 1,650
tracks, 300 to develop on, others held back), and a test against
chance that needs no lyrics: the same search with the track laid
against itself backwards, the same chords in the same amounts and
nothing a repeat of anything. With the pitch classes smoothed over
1.5 s and windows of 8 s (the first five designs) everything under
20 s was chance and only 30 s and more could be trusted, which is why
grouping, seams (Foote's novelty: no better than chance at the number
of seams it made) and templates all stayed near 50 % of the refrains.
Unsmoothed, in quarter seconds with a 2 s window, chance is 6 % of the
repeats of 8 to 12 s, 1 % of 12 to 16 s and nothing beyond; the timbre
as a second feature changed nothing, and a grid of bars is not needed
(the bar's length came out right for only 57 % of the play-alongs that
name their tempo; the strongest period of a play-along is a whole
number of bars in 103 of 105, 0.05 s off the bar line). As built and
repaired (see both reviews), on 150 held-back songs: 75 % of the
refrains' places lie inside a family (76 % for Android's C), three to
four families and ten places a track, a place 11 s, its start 1.4 s
off the lyric's line (58 % within 2 s), no place under 8 s and none
on another of its family. What the lyrics do not count:
verses and rounds that come again with other words. Checked: tests on
made-up cells and a made-up chord sequence in a file; a silent trial
run with a song, a play-along and a blues (families shown, `passage
<family> <place>` sets the loop and jumps, the shot shows rows, the
looped block and rounds one after the other). Not heard, not clicked
with a real pointer, not on macOS 12. The trial's command is `passage`
because `repeat` is the repeat mode.
Android: the search is `repeats.c` in libcrateaudio, the Swift one
step for step with a transform of its own (4096 points, radix 2; the
window and the scale are Accelerate's, because the compression of the
magnitudes depends on them), behind `NativeRepeats`; in C because the
comparison grows with the square of the length. `MediaCodecAudio.
repeats` decodes the file once more into a target that mixes to one
channel and hands it over (`addMono`); the C side brings it to 11 kHz
by dealing each sample out to the two output samples it lies between.
`Repeats.parse` and `FileRepeatsCache` (the app's cache, "PZR1", a
track without repeats kept as such) are in the Kotlin core,
`RepeatsBar` in the practice sheet, `loopRepeat` in the view model; the
search runs for the open sheet only and holds the loudness analysis
back like the outline's read. Checked on the Mac with the C file as a
command line tool (`-DCRATE_REPEATS_CLI`, PCM from ffmpeg on stdin): on
the very same samples it gives Swift's families place for place; with
its own resampling of 44.1 kHz stereo the families differ in detail on
most tracks (the bar a place has to reach is a quantile) and score the
same (76 % against Swift's 75 % on the 150 held-back songs); 0.4 s for
a song of 4:46. It takes no rate under 11025 Hz (dealing samples out
makes no more of them), and a search that fails for good (such a
rate, a track longer than its tags said) is kept as "no repeats", or
the whole file would be decoded again at every opening. Built with
`-ffp-contract=off` like analysis.c, so that every ABI sums alike.
Once `finish` runs it cannot be stopped (a second or two for the
longest track). On the Pixel_9a emulator: a play-along 2 families and
14 places in 0.65 s, a song 5 and 13 in 0.45 s, the rows in the sheet,
a tap on a round set the loop (1:46-2:37) and jumped into it, the
second opening answered from the cache, no underrun line. Not on the
Pixel 7a, not heard.
Review (2026-12-01, five agents over the fifteen commits since 0.18.0,
each finding checked before it was acted on): one fault that would
have stopped Android at every track's end (the limiter's tail, above;
the emulator check before it had never played to an end), the repeats
read from one channel, silence and held tones taken for repeats,
places under the 8 s the help promised, a limiter gain that never came
back to 1, the last track's repeats left in the Mac model with the
panel closed, more than 8 channels refused by the Mac's limiter unit
(now 64), Ogg FLAC listed without a length (now unreadable: an Ogg
file without a length is none), `naturalCompare` going in a circle
where digits of two scripts meet and parting from Kotlin at a final
sigma (both folds now map every script's digits to 0-9 and the final
sigma to sigma, scalar by scalar), the chain's format not forgotten on
an output change with nothing loaded, "nan" crashing a trial. All
repaired, with a test each where one could be written. Left as they
are: a family can chain passages that only overlap (seen on made-up
chords), the trial counts a command as done when it has only been
started (`add`, `rescan`), the Info.plist names the Ogg type on every
macOS, two albums of one folder with the same sort title still tie,
the parity check of the two cores is run by hand (since 2026-12-02 CI
runs `scripts/repeats-check.sh` and the app module's tests, the
release workflow the latter too; before, nothing but a device ran
repeats.c and no workflow the limiter's tests). Lessons: a check that never reaches the end of a track says
nothing about the end; a figure is only as good as the path the sound
took to it; a test that cannot fail is none.
Second review (2026-12-02, five agents over the seventeen commits
since 0.18.0, the findings checked before acting): nothing that stops
playback this time. Repaired: an Ogg file's length in the Mac's index
was the asset's guess from the file's first part (240 s came out as
62 s, and as 54 minutes; loops, resume and the jump buttons go by that
length), so an Ogg file's length is now `AVAudioFile`'s, and a file
that has none (Ogg FLAC, a chained file) is unreadable; a pause with
hiss or hum in it was a repeat of the next such pause (the silence
rule saw exact zeros only), so `chroma` leaves a cell at zero whose
energy between 80 and 2000 Hz is 45 dB under the loudest cell's
(`quiet`, `QUIET`; the songs tried give the same families as before);
Android kept every failed search as "no repeats" for good, now only
the two that are answers (a rate under 11025 Hz, a track that turned
out too long), and the cache's magic is "PZR2" and goes up with the
rules; `Repeats.parse` and the cache refuse a place that is none;
PRIVACY.md names the repeats cache and `bookmarks.json`. Then the
rest, in two rounds. Without a new measurement: a place ends with the
sound at the latest (the last cell reached up to 64 ms past it);
Android gives the search up when the sheet closes and takes it up
when it opens (`repeatsId`); the Mac's panel keeps the rows' room
while the next track's repeats are read (`repeatsRoom`; it shrank and
grew at every change of track); `parity.sh` gives both sides one
spelling of a path and the gains as whole numbers (it said "different"
for precomposed names and for gains that round on a tie; an index
made precomposed now comes out "the same"); `CRATE_BACKGROUND` counts
in a trial only; tests that could not fail are gone or repaired, and
the twelve minutes, the five families, a passage of nine seconds, a
place's end and the limiter's reset at a seek have one each, every
new one checked to fail without its rule. With a new measurement (the
lyric truth built again from the collection, 150 songs to develop on
and 150 held back; before: 67.1 and 75.4 %): a passage that stands
still is no repeat (`still`, `stands`: a held tone of 16 s and more
inside a moving track was a family; told apart by the share of the
shifts between 2 and 8 s at which a passage still passes, 4 in a
hundred for the songs' passages, 36 and more for a held tone; how
alike a passage is to itself 2 s on tells nothing, every passage of a
song is at 0.99) at no cost (67.3 and 75.4 %), and no place of a
family lies on another (the earlier one ends where the later begins,
or the later is left out; 162 and 83 such pairs in the two sets,
drawn over each other and half of them not to be clicked) for 0.9 and
0.1 points. Together 66.2 and 75.3 % in Swift, 76.0 % for the C on the
held-back songs, 3.5 families and 10.5 places a track, no overlap
left. A tolerance for ties at the bar was tried and left out: at 1e-6
it changes nothing, at 1e-4 it is a lower bar (more places, more of
them on each other). C and Swift give the same families on the very
same samples for 40 of 40 songs; one song seen where one place
differs, before these changes too. Left, known: a riff of the very
same samples played throughout still gives places of unequal length
(no longer on each other), and there C and Swift may part; on Android
a file is decoded to its end after the answer is fixed (stopping it
means throwing through the decoders' callbacks, not done without a
device); the gain on Android changes about half a second into the
next track on a gapless change (the buffer's length; read from
Media3's source, not seen on a device, and older than the limiter); on
the Mac a file at another rate than the output's is converted segment
by segment, which leaves 0.3 ms of ringing near 20 kHz at a gapless
join and at each pass of a loop (measured offline by the reviewer, not
heard), so "sample-accurate" holds for equal rates only; the
flat-row rule's share (`flat`) and some ten smaller rules have
no test. For the crash below the reviewer showed a mechanism without
the exception: with scroll bars always shown the grid's scroller takes
17 pt, the square tiles shrink and the content with them, and over a
band of 25 pt of height the layout has no consistent answer (a search
that leaves a few rows, the practice panel moving the height). To try:
System Settings > Appearance > Show scroll bars > Always, a search
with two or three rows, the window's height through the point where
the grid just fits. If that is it, the click change below does not
help; room always kept for the scroller would.
A crash not explained (Mac, 2026-12-02): the installed build aborted
twice within six minutes, each some 50 s after its start, with AppKit's
exception out of `_postWindowNeedsUpdateConstraints` (more update
passes than the window has views), asked for by a SwiftUI scroll view
(`ScrollViewCommitMutation.apply` during layout the first time,
`HostingScrollView.updateContext` under the pointer's hit test the
second); no frame of Crate's in either. The developer was playing a
track with a loop and the practice panel open, searched and clicked a
tile of the search. Not reproduced since, by the developer or in
trials with a copy of the data: the same track, loop and search, the
window at both sizes in question, real clicks on the tiles and typed
keys, the height swept point by point. The reports lack the
exception's text; started from a terminal with stderr kept
(`.../Contents/MacOS/Crate 2> file`) it would be there. Changed on
suspicion only: a clicked tile no longer makes the grid scroll to it
(`AlbumGrid.clicked`; it did, animated, against its own comment), a
selection from elsewhere still does. Whether that was it is not known.
The rows of repeats are 16 pt high on the Mac and 32 dp on Android
since that day (they were 9 and 14: too small to hit); five rows fit a
phone held upright, on its side the sheet scrolls.
The outline (both apps, 2026-12-02, after 0.19.0): bars 3 wide every
4, round ends, standing on a line at 68 % of the height with a
reflection of 42 % of their height under it at 38 % strength, the
playhead 1 pt, the bar under it coloured as far as it has played;
chosen by the developer from three variants shot side by side, light
and dark (dimming what lies outside the loop was dropped: in dark mode
the rest could hardly be read). On macOS 12 (seen in the Monterey VM
on the Tart window's capture; the developer saw faults on an Intel
MacBook of 2017; `shot` shows none of it, it is not what the screen
shows) the old outline, all bars as rounded rectangles in one path,
had stray caps on the tall bars and after some seconds of playing a
stretch run together into a block; plain rectangles in one path are
clean, and so is each rounded bar filled by itself, which is what is
drawn now (checked there after 50 s and after a seek). `screencapture
-l <id>` of Tart's own window works (the notes said it does not show
up for automation). And an outline that never came: `Waveform.read`
threw the whole file away when the last read failed, which it does
for an MP3 whose estimated length is a frame too long (one such file
named by the developer: 1152 frames); a failed read after some sound
now ends the file, as in the loudness measurement and the repeats.
Tempo per book (both apps): changing the tempo of an offered track sets
it on every offered track of its album (`PracticeBook.setTempo(_:
forBook:)` / `withTempo`), key, tuning and loop stay per file; reset
goes through the same path. Verified on the emulator with a two-file
book (practice.json gets both files, reset clears both).

**Open, in no fixed order:**

1. Released: v0.1.0 (DMG only), v0.2.0 (DMG + signed APK), v0.3.0 to
   v0.19.1 (DMG + APK + AAB; from 0.17.0 the Linux packages too) are published at github.com/egdels/crate,
   built by `release.yml`. 0.6.0 to 0.6.2 (all 2026-10-14) are
   withdrawn: Android could not play untagged files (0.6.0, 0.6.1) and
   the Mac DMG crashed on Now Playing (all three); 0.6.3 was the first
   good one, its DMG verified on this Mac by download and a two-minute
   play, and 0.7.0 (Up Next, notification heart, resume, disc lines)
   followed the same day, its DMG verified the same way (two minutes
   of play with a cover, no crash report) and its APK signed with the
   same certificate as 0.6.3; 0.8.0 (lyrics, artist view, recent
   tiles) the same evening, DMG and APK verified the same way; 0.9.0
   (loudness analysis) followed, verified the same way (the DMG's app
   ran the analysis at about 100% CPU while playing, no crash report). 0.10.0 (batched
   loudness decoding, .txt lyrics) on 2026-10-16: the signed 0.9.0 on
   the Pixel 7a was the frame-by-frame build, one file a minute.
   For the next version: bump `Packaging/Info.plist` (both
   CFBundleShortVersionString and CFBundleVersion) and
   `android/gradle.properties` (appVersion), add the Play changelog
   `android/fastlane/metadata/android/en-US/changelogs/<versionCode>.txt`, turn the CHANGELOG's
   Unreleased section into the version's, push `main` and the tag only
   (`git push origin main vX.Y.Z`, never `--all` or `--mirror`: local
   branches hold pre-release history that stays local).
2. Not yet verified by ear: the gapless transition is covered by a test on
   the node clock, not by listening. Output device switching mid-track is
   handled in code but untested.
3. Android release: `release.yml` builds and signs the APK next to the
   DMG on a `v*` tag, with the developer's shared Android release key
   from the repository secrets `KEYSTORE_BASE64`, `SIGNING_KEY_ALIAS`,
   `SIGNING_KEY_PASSWORD`, `SIGNING_STORE_PASSWORD` (same names as the
   other apps; the developer stores them in GitHub). The tag must match
   both `Packaging/Info.plist` and `appVersion` in
   `android/gradle.properties`; bump both. The Pixel 7a runs the debug
   build of 2026-10-14 (target 37, favorites, loudness), installed after
   uninstalling the release-signed 0.5.0; the next signed release APK
   needs an uninstall there again (different signature), then the folder
   has to be picked again. The workflow ran green for v0.2.0-rc2 and
   v0.2.0; the APK's certificate was verified with apksigner to be the
   shared release key (same digest as the other apps), not the debug key.
4. Play Store listing: texts and graphics (en-US only, the app's UI is
   English) live in
   `android/fastlane/metadata/android/`, built by `scripts/store-assets.sh`
   from `scripts/icon.swift --play` and raw emulator screenshots in
   `build/store/raw/` (framed with captions by
   `scripts/store-screenshot.swift`). `android/fastlane/metadata/README.md`
   has the capture recipe (status bar demo mode, lock screen) and the
   answers for the Play Console forms. The screenshots were taken on the
   Pixel_9a, MoveAPiece_Tablet7 and MoveAPiece_Tablet10 AVDs with a
   test library of albums with covers under `/sdcard/Music` (not in
   the repo). `PRIVACY.md` is written for
   Play's User Data policy (publisher, contact route, every permission
   explained, no third parties), and the Android overflow menu shows it
   in a dialog (Play wants the policy in the app too, as link or text,
   verified in the policy text). The build copies the file from the
   repository root into the assets (`CopyPrivacyPolicyTask` in
   app/build.gradle.kts); it is the only place the policy is maintained.
   `ui/MarkdownDialog.kt` renders the small Markdown subset it and
   HELP.md use (headings, paragraphs, bullets, inline code/bold/italic):
   no tables or link syntax in those files. `release.yml` attaches the signed AAB next
   to the APK (checked for a META-INF signature block: the bundle task
   names its output the same either way and jarsigner -verify exits 0
   for an unsigned file). There is no release keystore in this repo or
   its notes, and no local build path for the AAB: releases come from
   the workflow. The dialog is a plain `Dialog` with its own
   Surface, not an `AlertDialog`: the latter sizes its text slot to the
   content and showed four lines in landscape. Its open state is
   `rememberSaveable`, so rotating keeps it open. Verified in portrait
   and landscape, light and dark, on the Pixel_9a emulator. The v0.3.0
   workflow ran green; the AAB's signer is the same certificate as the
   v0.2.0 APK (verified with keytool -printcert -jarfile) and it carries
   assets/PRIVACY.md. The Play Console entry was started on 2026-10-10
   (app created as de.schliweb.crate, "Crate: Offline Music Player",
   automatic integrity protection off on purpose: it would add Play-only
   checks to a GPL app whose APK is also on GitHub).
