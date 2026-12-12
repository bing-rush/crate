// Copyright (C) 2026 Christian Kierdorf
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import Foundation

/// `AudioPlayer` on `AVAudioEngine` with one `AVAudioPlayerNode`. Its
/// reason to exist is gapless playback: the next file is scheduled on the
/// node right behind the current one, so the transition happens inside
/// the render thread, sample-accurate, instead of through a round trip to
/// the main thread the way `AVAudioPlayerBackend` does it.
///
/// Loudness: an `AVAudioUnitEQ` with no bands sits between the node and
/// the mixer and carries each file's gain in its `globalGain`, separate
/// from the user's volume on the mixer. On the gapless hand-over the gain
/// switches when the main thread learns the previous file has played
/// out, a few milliseconds after the fact; within an album the gain is
/// the album's and does not change, and between albums there is no
/// seamless join to protect. Behind the gain sits the limiter
/// (`LimiterUnit`): a measured gain may lift a file's peak over full
/// scale by `ReplayGain.limiterReach`, and the limiter takes that back
/// around the loudest samples. Everything else passes it unchanged,
/// 5 ms late.
///
/// Tempo and key: an `AVAudioUnitTimePitch` sits between the node and
/// the gain stage and is bypassed while both are neutral, so a track
/// nobody practises plays bit for bit as before. The node still renders
/// the file's own frames, only faster or slower, so its clock keeps
/// counting file time and every position below stays in file seconds.
///
/// Loop: the passage is scheduled as segments of its own, always one
/// pass ahead of the one playing; each pass that finishes queues the
/// next, so the jump from the end back to the start happens inside the
/// render thread like a gapless hand-over. While a loop runs nothing is
/// preloaded; the announced file is kept and scheduled once the loop
/// is gone.
///
/// Bookkeeping: the node's own clock (`playerTime`) counts rendered frames
/// since the last `stop()`; every `load` and `seek` stops the node, so a
/// segment's position is simply its start offset plus that clock. On the
/// gapless hand-over the clock keeps running, so the frames of the
/// finished file are added to a running offset instead. Completion
/// handlers carry a generation number; anything from a segment that was
/// stopped since is ignored.
@MainActor
public final class AVAudioEngineBackend: AudioPlayer {
    private struct Segment {
        let url: URL
        let file: AVAudioFile
        /// Seconds into the file where this segment starts.
        let offset: TimeInterval
        let generation: Int
        /// dB, see `AudioPlayer.load(_:gain:)`.
        let gain: Double
        let loop: PracticeLoop?

        var sampleRate: Double { file.processingFormat.sampleRate }
        var duration: TimeInterval { Double(file.length) / sampleRate }
        /// Whether playback from `offset` runs into the loop.
        var isLooping: Bool {
            guard let loop else { return false }
            return offset < loop.end
        }
        /// Where the first pass stops: the loop's end when playback runs
        /// into it, else the end of the file.
        var firstEnd: TimeInterval { isLooping ? min(loop!.end, duration) : duration }
        var remainingFrames: AVAudioFrameCount {
            frames(from: offset, to: firstEnd)
        }

        func frames(from start: TimeInterval, to end: TimeInterval) -> AVAudioFrameCount {
            let first = AVAudioFramePosition(start * sampleRate)
            let last = min(file.length, AVAudioFramePosition(end * sampleRate))
            return AVAudioFrameCount(max(0, last - first))
        }

        func with(offset: TimeInterval, generation: Int, loop: PracticeLoop?) -> Segment {
            Segment(url: url, file: file, offset: offset, generation: generation, gain: gain, loop: loop)
        }
    }

    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let timePitch = AVAudioUnitTimePitch()
    private let gainStage = AVAudioUnitEQ(numberOfBands: 0)
    /// 3-band audiophile bass boost EQ (60 Hz sub-bass shelf, 110 Hz punch,
    /// 280 Hz mud-cut). Bypassed when `bassBoost == 0`.
    private let bassEQ = AVAudioUnitEQ(numberOfBands: 3)
    /// Behind the gain: a measured gain may lift the peak over full
    /// scale by `ReplayGain.limiterReach`.
    private let limiter = LimiterUnit.makeNode()
    /// What the chain is connected with: the output device's rate.
    private var connectedFormat: AVAudioFormat?
    /// The format of the file the chain was connected for.
    private var connectedFileFormat: AVAudioFormat?
    private var current: Segment?
    private var next: Segment?
    /// What `preload` was last told, kept while a loop holds it back.
    private var announced: (url: URL, gain: Double)?
    /// Node-clock frames that belong to segments finished before `current`.
    private var framesBeforeCurrent: AVAudioFramePosition = 0
    private var generation = 0
    private var playing = false
    /// The position at the last pause: a paused node has no player time,
    /// so its clock would read as the segment's start.
    private var pausedPosition: TimeInterval?
    /// Set when `current` has played to its end and the node has moved on
    /// to `next`; only then does loading `next`'s URL mean a hand-over
    /// rather than a skip.
    private var currentFinished = false
    private var storedVolume: Float = 1
    /// Hi-Fi Direct Mode (default ON): native sample-rate switching + pure
    /// direct signal path (no ReplayGain attenuation or software limiter).
    public var hiFiDirectMode: Bool = true {
        didSet {
            guard hiFiDirectMode != oldValue, let current else { return }
            let pos = currentTime
            let wasPlaying = playing
            connectedFileFormat = nil
            try? connect(for: current.file, url: current.url)
            apply(gain: hiFiDirectMode ? 0 : current.gain)
            restart(current.with(offset: pos, generation: generation, loop: current.loop))
            if wasPlaying { play() }
        }
    }
    /// Bass boost intensity (0.0 = off, 1.0 = max). Defaults to 0.5 for rich punchy bass.
    public var bassBoost: Double = 0.5 {
        didSet {
            let clamped = min(max(bassBoost, 0), 1)
            if clamped != bassBoost {
                bassBoost = clamped
                return
            }
            let wasActive = oldValue > 0.001
            let isActive = clamped > 0.001
            applyBassBoost()
            if wasActive != isActive, let current {
                let pos = currentTime
                let wasPlaying = playing
                connectedFileFormat = nil
                try? connect(for: current.file, url: current.url)
                restart(current.with(offset: pos, generation: generation, loop: current.loop))
                if wasPlaying { play() }
            }
        }
    }
    public private(set) var streamQuality: AudioStreamQuality?
    /// Tracks whether the currently connected graph bypassed DSP nodes.
    private var connectedDirectChain = false
    private var connectedBassActive = false
    /// Prevents configuration-change callback from re-entering while we
    /// intentionally switch the hardware nominal sample rate.
    private var switchingSampleRate = false
    /// Only written in init and read in deinit, hence the unsafe opt-out.
    nonisolated(unsafe) private var configurationObserver: (any NSObjectProtocol)?

    public var onFinished: (@MainActor () -> Void)?

    public init() {
        engine.attach(node)
        engine.attach(timePitch)
        engine.attach(gainStage)
        engine.attach(bassEQ)
        engine.attach(limiter)
        timePitch.bypass = true
        configureBassEQ()
        applyBassBoost()
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.outputChanged() }
        }
    }

    deinit {
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
        }
    }

    public var isPlaying: Bool { playing }

    public var currentTime: TimeInterval {
        if let pausedPosition { return pausedPosition }
        guard let current else { return 0 }
        let elapsed = nodeSeconds(rate: current.sampleRate)
        if current.isLooping, let loop = current.loop {
            let first = current.firstEnd - current.offset
            if elapsed < first { return current.offset + elapsed }
            return loop.start + (elapsed - first).truncatingRemainder(dividingBy: loop.length)
        }
        return min(current.offset + elapsed, current.duration)
    }

    /// The loop in effect, nil when playback runs to the end.
    public var loop: PracticeLoop? { current?.loop }
    public var tempo: Double { Double(timePitch.rate) }
    /// Cents.
    public var pitch: Double { Double(timePitch.pitch) }
    public var isTimePitchBypassed: Bool { timePitch.bypass }

    public var duration: TimeInterval { current?.duration ?? 0 }

    /// The gain in effect for the file playing, in dB.
    public var currentGain: Double { Double(gainStage.globalGain) }

    public var volume: Float {
        get { storedVolume }
        set {
            storedVolume = min(max(newValue, 0), 1)
            engine.mainMixerNode.outputVolume = storedVolume
        }
    }

    public func load(_ url: URL, gain: Double) throws {
        if currentFinished, let next, next.url == url {
            // The gapless hand-over: this file is already playing.
            promoteNext()
            return
        }
        stopNode()
        // A file that fails to open leaves nothing loaded, so a later
        // play() is a no-op rather than "playing" a node with nothing
        // scheduled while the old file is still `current`.
        current = nil
        next = nil
        announced = nil
        let file = try AVAudioFile(forReading: url)
        current = Segment(url: url, file: file, offset: 0, generation: generation, gain: gain, loop: nil)
        next = nil
        announced = nil
        framesBeforeCurrent = 0
        currentFinished = false
        try connect(for: file, url: url)
        apply(gain: hiFiDirectMode ? 0 : gain)
        schedule(current!)
    }

    public func preload(_ url: URL?, gain: Double) {
        announced = url.map { ($0, gain) }
        guard let url, let current else {
            next = nil
            return
        }
        if next?.url == url { return }
        next = nil
        // A loop never reaches the end of the file; the next one waits.
        if current.isLooping { return }
        // Only a file in the current connection format can follow without
        // a stop; anything else goes through the normal onFinished/load path
        // and the backend reconnects then.
        guard let file = try? AVAudioFile(forReading: url),
              let connectedFileFormat, Self.compatible(file.processingFormat, connectedFileFormat) else { return }
        let segment = Segment(
            url: url, file: file, offset: 0, generation: current.generation, gain: gain, loop: nil)
        next = segment
        schedule(segment)
    }

    public func setTempo(_ tempo: Double, pitch cents: Double) {
        let wasBypassed = timePitch.bypass
        timePitch.rate = Float(tempo)
        timePitch.pitch = Float(cents)
        timePitch.bypass = tempo == 1 && cents == 0
        if hiFiDirectMode, wasBypassed != timePitch.bypass, let current {
            let pos = currentTime
            let wasPlaying = playing
            connectedFileFormat = nil
            try? connect(for: current.file, url: current.url)
            restart(current.with(offset: pos, generation: generation, loop: current.loop))
            if wasPlaying { play() }
        }
    }

    public func setLoop(_ loop: PracticeLoop?) {
        guard let segment = current, segment.loop != loop else { return }
        let position = currentTime
        var start = position
        if let loop, position >= loop.end || position >= segment.duration { start = loop.start }
        restart(segment.with(offset: start, generation: generation, loop: loop))
    }

    private func configureBassEQ() {
        // Band 0: Sub-bass low shelf at 60 Hz for deep warmth
        let sub = bassEQ.bands[0]
        sub.filterType = .lowShelf
        sub.frequency = 60
        sub.bandwidth = 0.7
        sub.bypass = false

        // Band 1: Mid-bass punch at 110 Hz for kick drum & bassline body
        let punch = bassEQ.bands[1]
        punch.filterType = .parametric
        punch.frequency = 110
        punch.bandwidth = 1.0
        punch.bypass = false

        // Band 2: Subtle low-mid clarity cut at 280 Hz to prevent muddiness
        let clarity = bassEQ.bands[2]
        clarity.filterType = .parametric
        clarity.frequency = 280
        clarity.bandwidth = 1.1
        clarity.bypass = false
    }

    private func applyBassBoost() {
        let amt = Float(min(max(bassBoost, 0), 1))
        if amt <= 0.001 {
            bassEQ.bypass = true
            bassEQ.bands[0].gain = 0
            bassEQ.bands[1].gain = 0
            bassEQ.bands[2].gain = 0
            bassEQ.globalGain = 0
            return
        }
        bassEQ.bypass = false
        // Up to +8.5 dB sub-bass, +5.0 dB kick punch, -2.0 dB mud cut
        bassEQ.bands[0].gain = 8.5 * amt
        bassEQ.bands[1].gain = 5.0 * amt
        bassEQ.bands[2].gain = -2.0 * amt
        // Gentle headroom compensation to keep peaks clean & distortion-free
        bassEQ.globalGain = -3.0 * amt
    }

    private func apply(gain: Double) {
        gainStage.globalGain = Float(min(max(gain, ReplayGain.range.lowerBound), ReplayGain.range.upperBound))
    }

    public func play() {
        guard current != nil else { return }
        do {
            if !engine.isRunning {
                engine.mainMixerNode.outputVolume = storedVolume
                try engine.start()
            }
            node.play()
            playing = true
            pausedPosition = nil
        } catch {
            playing = false
        }
    }

    public func pause() {
        if playing { pausedPosition = currentTime }
        node.pause()
        playing = false
    }

    public func stop() {
        stopNode()
        current = nil
        next = nil
        announced = nil
        framesBeforeCurrent = 0
        engine.stop()
    }

    public func seek(to time: TimeInterval) {
        guard let segment = current else { return }
        let offset = min(max(time, 0), segment.duration)
        restart(segment.with(offset: offset, generation: generation, loop: segment.loop))
    }

    /// Replaces the node's schedule with the segment, keeping the
    /// play state and the announced next file.
    private func restart(_ segment: Segment) {
        let wasPlaying = playing
        let following = announced
        stopNode()
        current = segment.with(offset: segment.offset, generation: generation, loop: segment.loop)
        next = nil
        framesBeforeCurrent = 0
        currentFinished = false
        schedule(current!)
        preload(following?.url, gain: following?.gain ?? 0)
        if wasPlaying { play() }
    }

    // MARK: - Internals

    private func stopNode() {
        pausedPosition = nil
        generation += 1
        node.stop()
        playing = false
    }

    private func connect(for file: AVAudioFile, url: URL? = nil) throws {
        let fileFormat = file.processingFormat
        let wantPureDirect = hiFiDirectMode && timePitch.bypass
        let wantBass = bassBoost > 0.001

        if hiFiDirectMode {
            switchingSampleRate = true
            _ = CoreAudioOutputDevice.matchSampleRate(to: fileFormat.sampleRate)
            // Keep guard briefly while HAL posts async configuration notifications.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.switchingSampleRate = false
            }
        }

        let halRate = CoreAudioOutputDevice.defaultOutputDeviceID().flatMap {
            CoreAudioOutputDevice.nominalSampleRate(deviceID: $0)
        } ?? 0
        let engineRate = engine.outputNode.outputFormat(forBus: 0).sampleRate
        let deviceRate = halRate > 0 ? halRate : (engineRate > 0 ? engineRate : fileFormat.sampleRate)

        let targetFormat = AVAudioFormat(
            standardFormatWithSampleRate: deviceRate,
            channels: fileFormat.channelCount) ?? fileFormat

        let sameGraph = connectedFileFormat.map { Self.compatible(fileFormat, $0) } == true
            && connectedFormat.map { Self.compatible(targetFormat, $0) } == true
            && connectedDirectChain == wantPureDirect
            && connectedBassActive == wantBass

        if let url {
            streamQuality = CoreAudioOutputDevice.inspectQuality(
                file: file, url: url, outputRate: deviceRate, directMode: hiFiDirectMode
            )
        }
        if sameGraph { return }

        let wasRunning = engine.isRunning
        engine.stop()
        engine.disconnectNodeOutput(node)
        engine.disconnectNodeOutput(timePitch)
        engine.disconnectNodeOutput(gainStage)
        engine.disconnectNodeOutput(bassEQ)
        engine.disconnectNodeOutput(limiter)

        if wantPureDirect {
            if wantBass {
                engine.connect(node, to: bassEQ, format: targetFormat)
                engine.connect(bassEQ, to: engine.mainMixerNode, format: targetFormat)
            } else {
                // Pure bit-transparent direct path: zero DSP nodes.
                engine.connect(node, to: engine.mainMixerNode, format: targetFormat)
            }
        } else if hiFiDirectMode {
            engine.connect(node, to: timePitch, format: targetFormat)
            if wantBass {
                engine.connect(timePitch, to: bassEQ, format: targetFormat)
                engine.connect(bassEQ, to: engine.mainMixerNode, format: targetFormat)
            } else {
                engine.connect(timePitch, to: engine.mainMixerNode, format: targetFormat)
            }
        } else {
            engine.connect(node, to: timePitch, format: targetFormat)
            engine.connect(timePitch, to: gainStage, format: targetFormat)
            if wantBass {
                engine.connect(gainStage, to: bassEQ, format: targetFormat)
                engine.connect(bassEQ, to: limiter, format: targetFormat)
            } else {
                engine.connect(gainStage, to: limiter, format: targetFormat)
            }
            engine.connect(limiter, to: engine.mainMixerNode, format: targetFormat)
        }

        // Enforce mastering-grade SRC & max render quality on output node.
        CoreAudioOutputDevice.applyMasteringQuality(to: engine.outputNode.audioUnit)

        connectedFormat = targetFormat
        connectedFileFormat = fileFormat
        connectedDirectChain = wantPureDirect
        connectedBassActive = wantBass
        engine.prepare()
        if wasRunning { try engine.start() }
    }

    static func compatible(_ a: AVAudioFormat, _ b: AVAudioFormat) -> Bool {
        a.sampleRate == b.sampleRate && a.channelCount == b.channelCount
    }

    private func schedule(_ segment: Segment) {
        let frames = segment.remainingFrames
        let generation = segment.generation
        let start = AVAudioFramePosition(segment.offset * segment.sampleRate)
        guard frames > 0 else {
            // Nothing left to play: report completion as if it had played.
            Task { @MainActor in self.segmentFinished(generation: generation, url: segment.url) }
            return
        }
        if segment.isLooping {
            node.scheduleSegment(
                segment.file, startingFrame: start, frameCount: frames, at: nil, completionCallbackType: .dataPlayedBack
            ) { [weak self] _ in
                Task { @MainActor in self?.passFinished(generation: generation) }
            }
            schedulePass(of: segment)
            return
        }
        node.scheduleSegment(
            segment.file, startingFrame: start, frameCount: frames, at: nil, completionCallbackType: .dataPlayedBack
        ) { [weak self] _ in
            Task { @MainActor in self?.segmentFinished(generation: generation, url: segment.url) }
        }
    }

    /// Queues one more round of the segment's loop behind what is
    /// scheduled.
    private func schedulePass(of segment: Segment) {
        guard let loop = segment.loop else { return }
        let frames = segment.frames(from: loop.start, to: loop.end)
        guard frames > 0 else { return }
        let generation = segment.generation
        node.scheduleSegment(
            segment.file, startingFrame: AVAudioFramePosition(loop.start * segment.sampleRate), frameCount: frames,
            at: nil, completionCallbackType: .dataPlayedBack
        ) { [weak self] _ in
            Task { @MainActor in self?.passFinished(generation: generation) }
        }
    }

    /// A pass of the loop (or the run-in to it) has played; the next one
    /// is already playing, so queue the one after it.
    private func passFinished(generation: Int) {
        guard let current, current.generation == generation, current.isLooping else { return }
        schedulePass(of: current)
    }

    private func segmentFinished(generation: Int, url: URL) {
        guard let current, current.generation == generation, current.url == url else { return }
        currentFinished = true
        if next == nil {
            playing = false
        }
        onFinished?()
    }

    /// Makes the preloaded segment current while the node keeps rendering.
    private func promoteNext() {
        guard let next, let current else { return }
        framesBeforeCurrent += AVAudioFramePosition(Double(current.remainingFrames) * nodeRate / current.sampleRate)
        self.current = next
        self.next = nil
        currentFinished = false
        apply(gain: hiFiDirectMode ? 0 : next.gain)
        let outRate = connectedFormat?.sampleRate ?? next.sampleRate
        streamQuality = CoreAudioOutputDevice.inspectQuality(
            file: next.file, url: next.url, outputRate: outRate, directMode: hiFiDirectMode
        )
    }

    private var nodeRate: Double {
        connectedFormat?.sampleRate ?? 44_100
    }

    /// Seconds the node has rendered for the current segment.
    private func nodeSeconds(rate: Double) -> TimeInterval {
        guard let nodeTime = node.lastRenderTime, let playerTime = node.playerTime(forNodeTime: nodeTime) else {
            return 0
        }
        let frames = max(0, playerTime.sampleTime - framesBeforeCurrent)
        return Double(frames) / playerTime.sampleRate
    }

    /// The output device changed (headphones in, Bluetooth out): the
    /// engine stops and forgets the node's clock. Resume at the same spot.
    private func outputChanged() {
        if switchingSampleRate { return }
        // The new device may run at another rate: also when nothing is
        // loaded now, or the next file of the old format would keep the
        // chain as it is.
        connectedFileFormat = nil
        guard let current else { return }
        let position = currentTime
        let wasPlaying = playing
        playing = false
        try? connect(for: current.file, url: current.url)
        restart(current.with(offset: position, generation: generation, loop: current.loop))
        if wasPlaying { play() }
    }
}
