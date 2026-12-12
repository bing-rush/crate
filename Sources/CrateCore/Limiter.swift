// Copyright (C) 2026 Christian Kierdorf
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import AudioToolbox

/// Keeps the sound under full scale by turning it down around the
/// samples that would pass it, and only there: what stays under the
/// ceiling comes out as it went in, 5 ms later.
///
/// It looks 5 ms ahead. For each sample it asks what gain would hold it
/// at the ceiling, takes the least of those over the 5 ms to come, lets
/// that rise again slowly (150 ms) and smooths the result over the same
/// 5 ms, so the gain has come down by the time the peak arrives and
/// neither jumps nor lets the peak through. All channels get the one
/// gain, or the picture between them would move.
///
/// Made once per stream and then only handed samples: nothing in
/// `process` allocates, it runs on the audio thread.
public final class PeakLimiter: @unchecked Sendable {
    public static let ceiling: Float = 1
    public static let lookAhead = 0.005
    public static let release = 0.150

    public let channels: Int
    /// By how many frames the output lags the input.
    public let delay: Int

    private let window: Int
    private let lines: UnsafeMutablePointer<Float>
    private let smoothed: UnsafeMutablePointer<Float>
    private let leastValue: UnsafeMutablePointer<Float>
    private let leastIndex: UnsafeMutablePointer<Int>
    private let capacity: Int
    private var head = 0
    private var count = 0
    private var frame = 0
    private var linePosition = 0
    private var smoothedPosition = 0
    private var sum: Double
    private var held: Float = 1
    private let releaseFactor: Float

    public init(sampleRate: Double, channels: Int) {
        self.channels = max(channels, 1)
        delay = max(Int((sampleRate * Self.lookAhead).rounded()), 1)
        window = delay + 1
        capacity = window + 1
        releaseFactor = Float(exp(-1 / (sampleRate * Self.release)))
        lines = .allocate(capacity: delay * self.channels)
        smoothed = .allocate(capacity: window)
        leastValue = .allocate(capacity: capacity)
        leastIndex = .allocate(capacity: capacity)
        sum = Double(window)
        lines.initialize(repeating: 0, count: delay * self.channels)
        smoothed.initialize(repeating: 1, count: window)
        leastValue.initialize(repeating: 1, count: capacity)
        leastIndex.initialize(repeating: 0, count: capacity)
    }

    deinit {
        lines.deallocate()
        smoothed.deallocate()
        leastValue.deallocate()
        leastIndex.deallocate()
    }

    /// As new: nothing of what went through before comes out.
    public func reset() {
        lines.update(repeating: 0, count: delay * channels)
        smoothed.update(repeating: 1, count: window)
        head = 0
        count = 0
        frame = 0
        linePosition = 0
        smoothedPosition = 0
        sum = Double(window)
        held = 1
    }

    /// In place: `data[channel][frame]`, as many channels as the limiter
    /// was made for.
    public func process(_ data: UnsafePointer<UnsafeMutablePointer<Float>>, frames: Int) {
        let ceiling = Self.ceiling
        for i in 0..<frames {
            var peak: Float = 0
            for c in 0..<channels {
                let value = abs(data[c][i])
                // What is no number becomes silence: it would stay in
                // the sums for good.
                if !(value <= .greatestFiniteMagnitude) {
                    data[c][i] = 0
                } else if value > peak {
                    peak = value
                }
            }
            let needed = peak > ceiling ? ceiling / peak : 1

            // The least gain needed over this frame and the `delay`
            // before it: a queue of candidates, rising from its head.
            while count > 0, leastValue[(head + count - 1) % capacity] >= needed { count -= 1 }
            let tail = (head + count) % capacity
            leastValue[tail] = needed
            leastIndex[tail] = frame
            count += 1
            if leastIndex[head] <= frame - window {
                head = (head + 1) % capacity
                count -= 1
            }
            let least = leastValue[head]

            // Down at once, up slowly: a share of the way back to 1 with
            // each frame, and one step of a float at least. Close to 1
            // that share is less than a float can tell, and the gain
            // stood still at 0.9998 for the rest of the stream.
            if least < held {
                held = least
            } else if held < 1 {
                let risen = 1 - (1 - held) * releaseFactor
                held = min(risen > held ? risen : held.nextUp, least)
            }

            // The mean over the window: every value in it is at most what
            // the frame now leaving the delay needs.
            sum += Double(held) - Double(smoothed[smoothedPosition])
            smoothed[smoothedPosition] = held
            smoothedPosition = smoothedPosition + 1 == window ? 0 : smoothedPosition + 1
            let gain = Float(sum / Double(window))

            for c in 0..<channels {
                let line = lines + c * delay
                let out = line[linePosition]
                line[linePosition] = data[c][i]
                // The rounding of the sum may leave a hair over.
                data[c][i] = gain >= 1 ? out : min(max(out * gain, -ceiling), ceiling)
            }
            linePosition = linePosition + 1 == delay ? 0 : linePosition + 1
            frame += 1
        }
    }
}

/// The limiter as a unit of the engine's chain.
public final class LimiterUnit: AUAudioUnit, @unchecked Sendable {
    public static let unitDescription = AudioComponentDescription(
        componentType: kAudioUnitType_Effect,
        componentSubType: 0x6c696d74,       // 'limt'
        componentManufacturer: 0x43726174,  // 'Crat'
        componentFlags: 0, componentFlagsMask: 0)

    private static let registered: Bool = {
        AUAudioUnit.registerSubclass(LimiterUnit.self, as: unitDescription, name: "Crate: Limiter", version: 1)
        return true
    }()

    /// A node for an `AVAudioEngine`.
    public static func makeNode() -> AVAudioUnit {
        _ = registered
        return AVAudioUnitEffect(audioComponentDescription: unitDescription)
    }

    /// What the render block works with; it must not hold the unit.
    private final class State: @unchecked Sendable {
        static let maxChannels = 64
        var limiter: PeakLimiter?
        var input: AVAudioPCMBuffer?
        let own = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: maxChannels)
        let pointers = UnsafeMutablePointer<UnsafeMutablePointer<Float>>.allocate(capacity: maxChannels)
        deinit {
            own.deallocate()
            pointers.deallocate()
        }
    }

    private let state = State()
    private var inputBus: AUAudioUnitBus!
    private var outputBus: AUAudioUnitBus!
    private var inputArray: AUAudioUnitBusArray!
    private var outputArray: AUAudioUnitBusArray!

    public override init(componentDescription: AudioComponentDescription, options: AudioComponentInstantiationOptions = []) throws {
        try super.init(componentDescription: componentDescription, options: options)
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        inputBus = try AUAudioUnitBus(format: format)
        outputBus = try AUAudioUnitBus(format: format)
        inputArray = AUAudioUnitBusArray(audioUnit: self, busType: .input, busses: [inputBus])
        outputArray = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [outputBus])
        maximumFramesToRender = 4096
    }

    public override var inputBusses: AUAudioUnitBusArray { inputArray }
    public override var outputBusses: AUAudioUnitBusArray { outputArray }
    public override var latency: TimeInterval { PeakLimiter.lookAhead }
    public override var canProcessInPlace: Bool { true }

    public override func allocateRenderResources() throws {
        let format = outputBus.format
        guard format.channelCount <= State.maxChannels, inputBus.format.channelCount == format.channelCount,
              format.commonFormat == .pcmFormatFloat32, !format.isInterleaved,
              let buffer = AVAudioPCMBuffer(pcmFormat: inputBus.format, frameCapacity: maximumFramesToRender)
        else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_FormatNotSupported)) }
        try super.allocateRenderResources()
        let list = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        for c in 0..<list.count { state.own[c] = list[c].mData }
        state.input = buffer
        state.limiter = PeakLimiter(sampleRate: format.sampleRate, channels: Int(format.channelCount))
    }

    public override func deallocateRenderResources() {
        super.deallocateRenderResources()
        state.limiter = nil
        state.input = nil
    }

    public override func reset() {
        super.reset()
        state.limiter?.reset()
    }

    public override var internalRenderBlock: AUInternalRenderBlock {
        let state = state
        return { _, timestamp, frameCount, _, outputData, _, pullInputBlock in
            guard let pullInputBlock, let limiter = state.limiter, let input = state.input else {
                return kAudioUnitErr_NoConnection
            }
            guard frameCount <= input.frameCapacity else { return kAudioUnitErr_TooManyFramesToProcess }
            let bytes = UInt32(frameCount) * UInt32(MemoryLayout<Float>.size)
            // The pull may put buffers of its own into the list: ours go
            // back in before each one.
            let inList = UnsafeMutableAudioBufferListPointer(input.mutableAudioBufferList)
            for c in 0..<inList.count {
                inList[c].mData = state.own[c]
                inList[c].mDataByteSize = bytes
            }
            var flags = AudioUnitRenderActionFlags()
            let status = pullInputBlock(&flags, timestamp, frameCount, 0, inList.unsafeMutablePointer)
            guard status == noErr else { return status }
            let outList = UnsafeMutableAudioBufferListPointer(outputData)
            guard outList.count == limiter.channels, inList.count == limiter.channels else {
                return kAudioUnitErr_FormatNotSupported
            }
            for c in 0..<outList.count {
                guard let source = inList[c].mData else { return kAudioUnitErr_NoConnection }
                if outList[c].mData == nil {
                    outList[c].mData = source
                } else if outList[c].mData != source {
                    memcpy(outList[c].mData, source, Int(bytes))
                }
                outList[c].mDataByteSize = bytes
                state.pointers[c] = outList[c].mData!.assumingMemoryBound(to: Float.self)
            }
            limiter.process(state.pointers, frames: Int(frameCount))
            return noErr
        }
    }
}
