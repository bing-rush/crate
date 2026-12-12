// Copyright (C) 2026 Christian Kierdorf
// SPDX-License-Identifier: GPL-3.0-or-later

import CrateCore
import SwiftUI

/// Practising with a record: the track's outline with the loop on it,
/// and tempo, key and tuning. Above the player bar while the sliders
/// button has it open; every value is remembered for the file by the model.
struct PracticePanel: View {
    @EnvironmentObject private var model: PlayerModel

    var body: some View {
        VStack(spacing: 8) {
            WaveformView()
                .frame(height: 64)
            if model.repeatsRoom > 0 {
                RepeatsView()
                    .frame(height: CGFloat(model.repeatsRoom) * RepeatsView.rowHeight)
            }
            // Only the tempo slider gives way when the window is narrow.
            HStack(spacing: 16) {
                tempo
                key.fixedSize()
                tuning.fixedSize()
                Spacer(minLength: 0)
                skips.fixedSize()
                loop.fixedSize()
                Button { model.resetSound() } label: { Image(systemName: "arrow.counterclockwise") }
                    .buttonStyle(.borderless)
                    .disabled(!model.practice.changesSound)
                    .help("Back to the Recording's Tempo and Key (⌘0)")
            }
            .font(.callout)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .modifier(PlayerBarBackground())
    }

    private var tempo: some View {
        HStack(spacing: 6) {
            Text("Tempo").foregroundStyle(.secondary).fixedSize()
            StepButton(systemImage: "minus", help: "Slower (⌘↓)") { model.changeTempo(by: -1) }
                .disabled(model.practice.tempo <= PracticeSettings.tempoRange.lowerBound)
            Slider(
                value: Binding(get: { model.practice.tempo }, set: { model.setTempo($0) }),
                in: PracticeSettings.tempoRange
            )
            .frame(minWidth: 70, maxWidth: 160)
            StepButton(systemImage: "plus", help: "Faster (⌘↑)") { model.changeTempo(by: 1) }
                .disabled(model.practice.tempo >= PracticeSettings.tempoRange.upperBound)
            Text("\(Int((model.practice.tempo * 100).rounded())) %")
                .monospacedDigit()
                .fixedSize()
                .frame(width: 44, alignment: .trailing)
                .onTapGesture(count: 2) { model.setTempo(1) }
                .help("Double-click for 100 %")
        }
    }

    private var key: some View {
        HStack(spacing: 6) {
            Text("Key").foregroundStyle(.secondary)
            StepButton(systemImage: "minus", help: "Down a Semitone (⌥⌘↓)") { model.transpose(by: -1) }
                .disabled(model.practice.semitones <= PracticeSettings.semitoneRange.lowerBound)
            Text(signed(model.practice.semitones))
                .monospacedDigit()
                .frame(width: 28)
            StepButton(systemImage: "plus", help: "Up a Semitone (⌥⌘↑)") { model.transpose(by: 1) }
                .disabled(model.practice.semitones >= PracticeSettings.semitoneRange.upperBound)
        }
    }

    private var tuning: some View {
        HStack(spacing: 6) {
            Text("Tuning").foregroundStyle(.secondary)
            StepButton(systemImage: "minus", help: "Tune Down a Cent (⇧⌥⌘↓)") { model.tune(by: -1) }
                .disabled(model.practice.cents <= PracticeSettings.centRange.lowerBound)
            VStack(spacing: 0) {
                Text("\(signed(model.practice.cents)) ct").monospacedDigit()
                Text("A = \(model.practice.referencePitch, specifier: "%.1f") Hz")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .frame(width: 84)
            .onTapGesture(count: 2) { model.setCents(0) }
            .help("Double-click for A = 440 Hz")
            StepButton(systemImage: "plus", help: "Tune Up a Cent (⇧⌥⌘↑)") { model.tune(by: 1) }
                .disabled(model.practice.cents >= PracticeSettings.centRange.upperBound)
        }
    }

    /// Short jumps, a bar or two; inside a playing loop they stay in it.
    private var skips: some View {
        HStack(spacing: 6) {
            Button { model.skip(by: -Skip.practiceStep) } label: { Image(systemName: "gobackward.5") }
                .help("Back 5 Seconds (⇧⌥⌘←)")
            Button { model.skip(by: Skip.practiceStep) } label: { Image(systemName: "goforward.5") }
                .help("Forward 5 Seconds (⇧⌥⌘→)")
        }
        .buttonStyle(.borderless)
    }

    private var loop: some View {
        HStack(spacing: 6) {
            // The switch: blue while the loop plays, grey while it is
            // kept but off.
            Button { model.toggleLoop() } label: {
                Image(systemName: "repeat")
                    .foregroundStyle(model.practice.activeLoop != nil ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.borderless)
            .disabled(model.practice.loop == nil)
            .help(model.practice.loopOff ? "Turn the Loop On (⌘3)" : "Turn the Loop Off (⌘3)")
            Button { model.setLoopStart() } label: { Text("A").frame(minWidth: 12) }
                .help("Loop Starts Here (⌘1)")
            Button { model.setLoopEnd() } label: { Text("B").frame(minWidth: 12) }
                .help("Loop Ends Here (⌘2)")
            Group {
                if let loop = model.practice.loop {
                    Text("\(timeText(loop.start)) – \(timeText(loop.end))")
                        .foregroundStyle(model.practice.loopOff ? .secondary : .primary)
                } else if let mark = model.loopStartMark {
                    Text("\(timeText(mark)) – …")
                } else {
                    Text("No loop").foregroundStyle(.secondary)
                }
            }
            .monospacedDigit()
            .frame(minWidth: 96, alignment: .leading)
            Button { model.clearLoop() } label: { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .disabled(model.practice.loop == nil && model.loopStartMark == nil)
                .help("Clear the Loop (⌘⌫)")
        }
    }

    private func signed(_ value: Int) -> String {
        value > 0 ? "+\(value)" : value < 0 ? "−\(-value)" : "0"
    }
}

private struct StepButton: View {
    let systemImage: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage).frame(width: 14, height: 14)
        }
        .buttonStyle(.borderless)
        .help(help)
    }
}

/// The track's peaks, the loop as a band, the playhead as a line. A
/// click jumps there, a drag lays a new loop over what it covered.
struct WaveformView: View {
    @EnvironmentObject private var model: PlayerModel
    @EnvironmentObject private var clock: PlayClock
    /// The loop being dragged out, in seconds.
    @State private var dragged: (start: TimeInterval, end: TimeInterval)?

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let duration = max(model.duration, 0.001)
            Canvas { context, size in
                let mid = size.height / 2
                if let waveform = model.waveform {
                    drawLevels(waveform, in: &context, size: size, played: clock.time / duration)
                } else {
                    var line = Path()
                    line.move(to: CGPoint(x: 0, y: mid))
                    line.addLine(to: CGPoint(x: size.width, y: mid))
                    context.stroke(line, with: .color(.secondary.opacity(0.4)))
                }
                let band = dragged.map { (min($0.start, $0.end), max($0.start, $0.end)) }
                    ?? model.practice.loop.map { ($0.start, $0.end) }
                // A switched-off loop stays in view, grey.
                let tint: Color = dragged == nil && model.practice.loopOff ? .secondary : .accentColor
                if let (start, end) = band {
                    let rect = CGRect(
                        x: start / duration * size.width, y: 0,
                        width: max(1, (end - start) / duration * size.width), height: size.height)
                    context.fill(Path(rect), with: .color(tint.opacity(0.18)))
                    for x in [rect.minX, rect.maxX] {
                        context.fill(Path(CGRect(x: x - 0.5, y: 0, width: 1, height: size.height)),
                                     with: .color(tint.opacity(0.7)))
                    }
                }
                if let mark = model.loopStartMark {
                    let x = mark / duration * size.width
                    context.fill(Path(CGRect(x: x - 0.5, y: 0, width: 1, height: size.height)),
                                 with: .color(.accentColor.opacity(0.7)))
                }
                let x = clock.time / duration * size.width
                context.fill(Path(CGRect(x: x - 0.5, y: 0, width: 1, height: size.height)), with: .color(.primary.opacity(0.8)))
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard abs(value.translation.width) > 3 else { return }
                        dragged = (time(value.startLocation.x, width, duration), time(value.location.x, width, duration))
                    }
                    .onEnded { value in
                        if let dragged, let loop = PracticeLoop(start: dragged.start, end: dragged.end) {
                            model.setLoop(loop)
                        } else if dragged == nil {
                            model.seek(to: time(value.location.x, width, duration))
                        }
                        dragged = nil
                    }
            )
        }
        .help("Click to jump there, drag to loop a passage")
        .disabled(model.current == nil)
    }

    private func time(_ x: CGFloat, _ width: CGFloat, _ duration: TimeInterval) -> TimeInterval {
        min(max(Double(x / max(width, 1)), 0), 1) * duration
    }

    /// Bars of the slices' energy (RMS squared), scaled to the loudest
    /// slice. The RMS of a mastered song stays within a few dB, so bars
    /// of it are nearly level; its square spreads quiet and loud apart
    /// and keeps their order, and the shape of the song shows. The bars
    /// stand on one line, which reads easier than bars grown from the
    /// middle, with a pale reflection under it; what has played is in
    /// the accent colour, the bar under the playhead as far as it has.
    private func drawLevels(_ waveform: Waveform, in context: inout GraphicsContext, size: CGSize, played: Double) {
        let levels = waveform.levels
        guard !levels.isEmpty, size.width > 0 else { return }
        let pitch: CGFloat = 4, width: CGFloat = 3
        let columns = max(1, Int(size.width / pitch))
        let scale = 1 / waveform.maximumLevel
        let base = (size.height * 0.68).rounded()
        let playedX = CGFloat(played) * size.width
        let grey = Color.primary.opacity(0.26), accent = Color.accentColor
        for column in 0..<columns {
            let from = column * levels.count / columns
            let to = min(max(from + 1, (column + 1) * levels.count / columns), levels.count)
            let relative = (levels[from..<to].max() ?? 0) * scale
            let height = max(width, CGFloat(relative * relative) * (base - 1))
            let x = CGFloat(column) * pitch
            let share = min(max((playedX - x) / width, 0), 1)
            // Each bar filled by itself: many rounded bars in one path
            // came out with stray caps and run together on macOS 12.
            for (rect, strength) in [
                (CGRect(x: x, y: base - height, width: width, height: height), 1.0),
                (CGRect(x: x, y: base + 1, width: width, height: max(1.5, height * 0.42)), 0.38),
            ] {
                let bar = Path(roundedRect: rect, cornerRadius: width / 2)
                if share < 1 { context.fill(bar, with: .color(grey.opacity(strength))) }
                if share >= 1 {
                    context.fill(bar, with: .color(accent.opacity(strength)))
                } else if share > 0 {
                    var part = context
                    part.clip(to: Path(CGRect(x: rect.minX, y: rect.minY, width: rect.width * share, height: rect.height)))
                    part.fill(bar, with: .color(accent.opacity(strength)))
                }
            }
        }
    }
}

/// What the track plays more than once, under its outline: a row for
/// each family of repeats, a block for each place it plays. A click on
/// a block loops that place.
struct RepeatsView: View {
    static let rowHeight: CGFloat = 16
    private static let tints: [Color] = [.orange, .green, .purple, .teal, .pink]

    @EnvironmentObject private var model: PlayerModel

    var body: some View {
        GeometryReader { geometry in
            let duration = max(model.duration, 0.001)
            Canvas { context, size in
                for (row, family) in model.repeats.enumerated() {
                    let tint = Self.tints[row % Self.tints.count]
                    for place in family.places {
                        let rect = CGRect(
                            x: place.lowerBound / duration * size.width, y: CGFloat(row) * Self.rowHeight + 2,
                            width: max(2, (place.upperBound - place.lowerBound) / duration * size.width - 1),
                            height: Self.rowHeight - 4)
                        // The place the loop is on stands out.
                        let looped = model.practice.loop.map {
                            abs($0.start - place.lowerBound) < 0.01 && abs($0.end - place.upperBound) < 0.01
                        } ?? false
                        context.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(tint.opacity(looped ? 1 : 0.55)))
                    }
                }
            }
            .contentShape(Rectangle())
            .gesture(
                // A tap that knows where it landed needs macOS 13; a drag
                // of no length does on 12.
                DragGesture(minimumDistance: 0).onEnded { value in
                    guard abs(value.translation.width) < 4, abs(value.translation.height) < 4 else { return }
                    let row = Int(value.location.y / Self.rowHeight)
                    guard model.repeats.indices.contains(row) else { return }
                    let time = Double(value.location.x / max(geometry.size.width, 1)) * duration
                    if let place = model.repeats[row].places.firstIndex(where: { $0.contains(time) }) {
                        model.loopRepeat(family: row, place: place)
                    }
                }
            )
        }
        .help("Passages that come again, one colour for each. Click one to loop it")
    }
}
