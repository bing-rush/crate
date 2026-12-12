// Copyright (C) 2026 Christian Kierdorf
// SPDX-License-Identifier: GPL-3.0-or-later

import CrateCore
import SwiftUI

struct PlayerBar: View {
    @EnvironmentObject private var model: PlayerModel

    var body: some View {
        HStack(spacing: 16) {
            HStack(spacing: 8) {
                Button { model.previous() } label: { Image(systemName: "backward.fill") }
                // Audiobooks and long tracks: the jumps around Play.
                if model.offersSkips {
                    Button { model.skip(by: -Skip.back) } label: { Image(systemName: "gobackward.15") }
                        .help("Back 15 Seconds (⌥⌘←)")
                }
                Button { model.togglePlayPause() } label: {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title2)
                        .frame(width: 28)
                }
                if model.offersSkips {
                    Button { model.skip(by: Skip.forward) } label: { Image(systemName: "goforward.30") }
                        .help("Forward 30 Seconds (⌥⌘→)")
                }
                Button { model.next() } label: { Image(systemName: "forward.fill") }
            }
            .buttonStyle(.borderless)
            .disabled(model.current == nil)

            if model.current != nil {
                // The cover leads to its album, as in the Music app.
                ArtworkView(image: model.currentArtwork, cornerRadius: 4)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                    .onTapGesture { model.showCurrentAlbum() }
                    .help("Show Album")
            }

            VStack(spacing: 4) {
                if let track = model.current {
                    HStack(spacing: 6) {
                        Text(track.title).lineLimit(1)
                        if let q = model.streamQuality {
                            Button {
                                model.hiFiDirectMode.toggle()
                            } label: {
                                Text(q.badgeText)
                                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(
                                        Capsule().fill(
                                            q.directMode
                                                ? (q.isHiRes ? Color.orange.opacity(0.22) : Color.green.opacity(0.18))
                                                : Color.secondary.opacity(0.15)
                                        )
                                    )
                                    .foregroundStyle(
                                        q.directMode
                                            ? (q.isHiRes ? Color.orange : Color.green)
                                            : Color.secondary
                                    )
                            }
                            .buttonStyle(.plain)
                            .help(q.directMode ? "Hi-Fi 原声直通已开启（点击切换）" : "当前为响度均衡模式（点击开启 Hi-Fi 原声直通）")
                        }
                    }
                    Text([track.artist, track.album].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text("Nothing playing").foregroundStyle(.secondary)
                }
                SeekRow()
            }
            .frame(maxWidth: 520)

            if let track = model.current {
                HeartButton(isOn: model.isFavorite(track)) { model.toggleFavorite(track) }
                    .font(.title3)
            }
            // Lyrics: only while the track has some.
            if model.lyrics != nil {
                Button { model.showsLyrics.toggle() } label: {
                    Image(systemName: "text.quote")
                        .foregroundStyle(model.showsLyrics ? Color.accentColor : Color.secondary)
                }
                .buttonStyle(.borderless)
                .help(model.showsLyrics ? "Hide Lyrics (⌥⌘L)" : "Show Lyrics (⌥⌘L)")
            }

            Spacer()

            // Practice: tinted while the track plays other than recorded,
            // so a remembered 80 % never passes for the record.
            Button { model.showsPractice.toggle() } label: {
                Image(systemName: "slider.horizontal.3")
                    .foregroundStyle(model.showsPractice || model.practice.changesPlayback ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.borderless)
            .disabled(model.current == nil)
            .help(model.showsPractice ? "Hide Practice Panel (⌥⌘P)" : "Tempo, Key and Loop (⌥⌘P)")

            // Up Next: the icon with how many tracks follow; the popover
            // lists them.
            Button { model.showsUpNext.toggle() } label: {
                HStack(spacing: 4) {
                    Image(systemName: "list.bullet")
                    if !model.upcoming.isEmpty {
                        Text("\(model.upcoming.count)").font(.caption.monospacedDigit())
                    }
                }
                .foregroundStyle(model.showsUpNext ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.borderless)
            .disabled(model.queue.isEmpty)
            .help("Up Next (⌘U)")
            .popover(isPresented: $model.showsUpNext, arrowEdge: .top) {
                UpNextView().environmentObject(model)
            }

            HStack(spacing: 6) {
                Text("BASS")
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundStyle(model.bassBoost > 0.01 ? Color.accentColor : Color.secondary)
                Slider(value: $model.bassBoost, in: 0...1).frame(width: 72)
                    .help("低音增强：\(Int((model.bassBoost * 100).rounded()))%")
            }

            HStack(spacing: 6) {
                Image(systemName: "speaker.fill").foregroundStyle(.secondary)
                Slider(value: $model.volume, in: 0...1).frame(width: 90)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .modifier(PlayerBarBackground())
    }
}

/// The queue after the current track. Double-click plays an entry now,
/// the × on hover takes it out, Clear empties the list. What is playing
/// is not in it: the bar already shows that.
struct UpNextView: View {
    @EnvironmentObject private var model: PlayerModel
    @State private var selected: PlayQueue.Entry.ID?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Up Next").font(.headline)
                Spacer()
                Text(summary).font(.caption).foregroundStyle(.secondary)
                Button("Clear") { model.clearUpNext() }
                    .controlSize(.small)
                    .disabled(model.upcoming.isEmpty)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            Divider()
            if model.upcoming.isEmpty {
                Text(model.queue.repeatMode == .off ? "Nothing after this track." : "Repeats from the start.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(model.upcoming) { entry in
                        UpNextRow(entry: entry)
                            .contentShape(Rectangle())
                            .clicks { selected = entry.id } double: { model.play(entry: entry) }
                            .contextMenu {
                                Button("Play Now") { model.play(entry: entry) }
                                Button("Remove") { model.remove(entry: entry) }
                                Divider()
                                Button("Show in Finder") { model.showInFinder(entry.track) }
                            }
                            .rowSelected(selected == entry.id)
                    }
                }
                .listStyle(.inset)
            }
        }
        .frame(width: 380, height: 420)
    }

    private var summary: String {
        let entries = model.upcoming
        guard !entries.isEmpty else { return "" }
        let count = entries.count == 1 ? "1 track" : "\(entries.count) tracks"
        return "\(count) · \(lengthText(entries.reduce(0) { $0 + $1.track.duration }))"
    }
}

private struct UpNextRow: View {
    @EnvironmentObject private var model: PlayerModel
    let entry: PlayQueue.Entry
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading) {
                Text(entry.track.title).lineLimit(1)
                Text([entry.track.artist, entry.track.album].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Text(timeText(entry.track.duration)).monospacedDigit().foregroundStyle(.secondary)
            Button { model.remove(entry: entry) } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .opacity(hovering ? 1 : 0)
            .help("Remove from Up Next")
        }
        .padding(.vertical, 2)
        .onHover { hovering = $0 }
    }
}

/// The content colour, like the rest of the window: the bar material is
/// white in light mode but a blue-tinted grey in dark mode, beside the
/// neutral grid and lists. macOS 12 keeps the material: in the test VM an
/// opaque background let the seek slider vanish in dark mode, which is
/// most likely the VM's slider rendering (see CLAUDE.md), but real
/// hardware with 12 has not been checked.
struct PlayerBarBackground: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 13, *) {
            content.background(Color(nsColor: .textBackgroundColor))
        } else {
            content.background(.bar)
        }
    }
}

/// The position, the slider and the length. The one part of the bar that
/// follows the clock; the rest is drawn when the model changes.
private struct SeekRow: View {
    @EnvironmentObject private var model: PlayerModel
    @EnvironmentObject private var clock: PlayClock

    var body: some View {
        HStack(spacing: 8) {
            Text(timeText(clock.time))
            // Seeks live while dragged, writes the position once
            // when let go rather than on every step.
            Slider(
                value: Binding(get: { clock.time }, set: { model.seek(to: $0, save: false) }),
                in: 0...max(model.duration, 1),
                onEditingChanged: { editing in if !editing { model.savePlayback() } }
            )
            .disabled(model.current == nil)
            Text(timeText(model.duration))
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
    }
}
