// Copyright (C) 2026 Christian Kierdorf
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Combine
import CrateCore
import SwiftUI

/// Manages Crate's macOS menu bar icon, dropdown control popover, and
/// minimizing/hiding the main window out of the Dock into the menu bar.
@MainActor
final class MenuBarController: NSObject {
    private let model: PlayerModel
    private let statusItem: NSStatusItem
    private let popover: NSPopover
    private var cancellables: Set<AnyCancellable> = []
    private let onShowMainWindow: () -> Void
    private let onHideMainWindow: () -> Void
    private let isMainWindowVisible: () -> Bool

    init(
        model: PlayerModel,
        onShowMainWindow: @escaping () -> Void,
        onHideMainWindow: @escaping () -> Void,
        isMainWindowVisible: @escaping () -> Bool
    ) {
        self.model = model
        self.onShowMainWindow = onShowMainWindow
        self.onHideMainWindow = onHideMainWindow
        self.isMainWindowVisible = isMainWindowVisible

        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.popover = NSPopover()
        super.init()

        configureStatusItem()
        configurePopover()
        observeModel()
    }

    private func configureStatusItem() {
        guard let button = statusItem.button else { return }
        button.target = self
        button.action = #selector(togglePopover(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        updateStatusButton()
    }

    private func configurePopover() {
        popover.behavior = .transient
        popover.animates = true
        let rootView = MenuBarPopoverView(
            onShowWindow: { [weak self] in
                self?.closePopover()
                self?.onShowMainWindow()
            },
            onHideWindow: { [weak self] in
                self?.closePopover()
                self?.onHideMainWindow()
            },
            onQuit: {
                NSApp.terminate(nil)
            },
            isWindowVisible: isMainWindowVisible
        )
        .environmentObject(model)
        .environmentObject(model.clock)

        let hosting = NSHostingController(rootView: rootView)
        popover.contentViewController = hosting
        popover.contentSize = NSSize(width: 330, height: 420)
    }

    private func observeModel() {
        model.$isPlaying
            .combineLatest(model.$queue)
            .receive(on: RunLoop.main)
            .sink { [weak self] _, _ in
                self?.updateStatusButton()
            }
            .store(in: &cancellables)
    }

    private func updateStatusButton() {
        guard let button = statusItem.button else { return }
        let symbolName = model.isPlaying ? "waveform" : "music.note"
        let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: "Crate")
        img?.isTemplate = true
        button.image = img
        button.imagePosition = .imageOnly

        if let track = model.current {
            let subtitle = [track.artist, track.album].compactMap { $0 }.joined(separator: " · ")
            button.toolTip = subtitle.isEmpty ? track.title : "\(track.title) — \(subtitle)"
        } else {
            button.toolTip = "Crate"
        }
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        if popover.isShown {
            closePopover()
        } else {
            showPopover()
        }
    }

    func showPopover() {
        guard let button = statusItem.button else { return }
        // Refresh content size & bring popover to front even in accessory mode.
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    func closePopover() {
        if popover.isShown {
            popover.performClose(nil)
        }
    }
}

/// Dropdown song info + playback control panel shown from the macOS menu bar.
struct MenuBarPopoverView: View {
    @EnvironmentObject private var model: PlayerModel
    @EnvironmentObject private var clock: PlayClock

    let onShowWindow: () -> Void
    let onHideWindow: () -> Void
    let onQuit: () -> Void
    let isWindowVisible: () -> Bool

    var body: some View {
        VStack(spacing: 0) {
            // Current track header
            HStack(spacing: 12) {
                ArtworkView(image: model.currentArtwork, cornerRadius: 8)
                    .frame(width: 56, height: 56)

                VStack(alignment: .leading, spacing: 3) {
                    if let track = model.current {
                        Text(track.title)
                            .font(.headline)
                            .lineLimit(1)
                        Text([track.artist, track.album].compactMap { $0 }.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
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
                            .help(q.directMode ? "Hi-Fi 原声直通已开启（点击切换）" : "点击开启 Hi-Fi 原声直通")
                        }
                    } else {
                        Text("未在播放")
                            .font(.headline)
                            .foregroundStyle(.secondary)
                        Text("点击下方打开主窗口选择歌曲")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)

                if let track = model.current {
                    HeartButton(isOn: model.isFavorite(track)) {
                        model.toggleFavorite(track)
                    }
                    .font(.title3)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            .padding(.bottom, 10)

            // Seek slider
            VStack(spacing: 2) {
                Slider(
                    value: Binding(
                        get: { clock.time },
                        set: { model.seek(to: $0, save: false) }
                    ),
                    in: 0...max(model.duration, 1),
                    onEditingChanged: { editing in
                        if !editing { model.savePlayback() }
                    }
                )
                .disabled(model.current == nil)
                .controlSize(.small)

                HStack {
                    Text(timeText(clock.time))
                    Spacer()
                    Text(timeText(model.duration))
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 8)

            // Playback controls
            HStack(spacing: 22) {
                Button {
                    model.setShuffle(!model.queue.isShuffled)
                } label: {
                    Image(systemName: "shuffle")
                        .foregroundStyle(model.queue.isShuffled ? Color.accentColor : Color.secondary)
                }
                .help("随机播放")

                Button { model.previous() } label: {
                    Image(systemName: "backward.fill")
                        .font(.title3)
                }
                .disabled(model.current == nil)
                .help("上一首")

                Button { model.togglePlayPause() } label: {
                    Image(systemName: model.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 32))
                }
                .disabled(model.current == nil)
                .help(model.isPlaying ? "暂停" : "播放")

                Button { model.next() } label: {
                    Image(systemName: "forward.fill")
                        .font(.title3)
                }
                .disabled(model.current == nil)
                .help("下一首")

                Button {
                    cycleRepeatMode()
                } label: {
                    Image(systemName: repeatIcon)
                        .foregroundStyle(model.queue.repeatMode == .off ? Color.secondary : Color.accentColor)
                }
                .help("循环模式")
            }
            .buttonStyle(.borderless)
            .padding(.vertical, 6)

            // Volume & Bass bars
            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: model.volume <= 0.01 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 28, alignment: .leading)
                    Slider(value: $model.volume, in: 0...1)
                        .controlSize(.small)
                }
                HStack(spacing: 8) {
                    Text("BASS")
                        .font(.system(size: 9.5, weight: .bold, design: .rounded))
                        .foregroundStyle(model.bassBoost > 0.01 ? Color.accentColor : Color.secondary)
                        .frame(width: 28, alignment: .leading)
                    Slider(value: $model.bassBoost, in: 0...1)
                        .controlSize(.small)
                    Text("\(Int((model.bassBoost * 100).rounded()))%")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 30, alignment: .trailing)
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 10)

            Divider()

            // Upcoming / Track quick list
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("接下来播放")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if !model.upcoming.isEmpty {
                        Text("\(model.upcoming.count) 首")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)

                if model.upcoming.isEmpty {
                    Text(model.current == nil ? "播放队列为空" : "当前已是队列最后一首")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.vertical, 16)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(model.upcoming.prefix(30)) { entry in
                                Button {
                                    model.play(entry: entry)
                                } label: {
                                    HStack(spacing: 8) {
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(entry.track.title)
                                                .font(.callout)
                                                .lineLimit(1)
                                            if let artist = entry.track.artist, !artist.isEmpty {
                                                Text(artist)
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }
                                        }
                                        Spacer()
                                        Text(timeText(entry.track.duration))
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 4)
                        .padding(.bottom, 6)
                    }
                }
            }
            .frame(maxHeight: .infinity)

            Divider()

            // Footer actions
            HStack {
                if isWindowVisible() {
                    Button("隐藏到菜单栏") { onHideWindow() }
                        .controlSize(.small)
                } else {
                    Button("打开主窗口") { onShowWindow() }
                        .controlSize(.small)
                }
                Spacer()
                Button("退出") { onQuit() }
                    .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
        }
        .frame(width: 330, height: 420)
    }

    private var repeatIcon: String {
        switch model.queue.repeatMode {
        case .off: return "repeat"
        case .all: return "repeat"
        case .one: return "repeat.1"
        }
    }

    private func cycleRepeatMode() {
        switch model.queue.repeatMode {
        case .off: model.setRepeat(.all)
        case .all: model.setRepeat(.one)
        case .one: model.setRepeat(.off)
        }
    }
}
