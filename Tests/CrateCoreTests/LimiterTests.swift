// Copyright (C) 2026 Christian Kierdorf
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import Foundation
import Testing
@testable import CrateCore

@Suite struct LimiterTests {
    /// Runs the samples through a limiter, in pieces of `chunk` frames.
    private func run(_ channels: [[Float]], rate: Double = 48_000, chunk: Int = 512) -> [[Float]] {
        let limiter = PeakLimiter(sampleRate: rate, channels: channels.count)
        var data = channels
        let frames = channels[0].count
        var start = 0
        while start < frames {
            let n = min(chunk, frames - start)
            var pointers: [UnsafeMutablePointer<Float>] = []
            for c in data.indices {
                data[c].withUnsafeMutableBufferPointer { pointers.append($0.baseAddress! + start) }
            }
            pointers.withUnsafeBufferPointer { limiter.process($0.baseAddress!, frames: n) }
            start += n
        }
        return data
    }

    private func tone(_ amplitude: Float, frames: Int, rate: Double = 48_000, frequency: Double = 440) -> [Float] {
        (0..<frames).map { amplitude * Float(sin(2 * .pi * frequency * Double($0) / rate)) }
    }

    @Test func whatStaysUnderTheCeilingComesOutAsItWentInOnlyLater() {
        let input = tone(0.9, frames: 20_000)
        let output = run([input])[0]
        let delay = PeakLimiter(sampleRate: 48_000, channels: 1).delay
        #expect(delay == 240)
        #expect(output[..<delay].allSatisfy { $0 == 0 })
        #expect(Array(output[delay...]) == Array(input[..<(input.count - delay)]))
    }

    @Test func nothingPassesTheCeiling() {
        // 3 dB over, as the gain rule allows, and a burst far over.
        var input = tone(1.41, frames: 48_000)
        for i in 20_000..<20_050 { input[i] = i % 2 == 0 ? 4 : -4 }
        let output = run([input])[0]
        #expect(output.map(abs).max()! <= PeakLimiter.ceiling)
        // and it is not simply silent: the tone is still nearly full
        #expect(output[40_000...].map(abs).max()! > 0.95)
    }

    @Test func aSinglePeakIsTakenBackAndTheGainReturns() {
        var input = tone(0.5, frames: 96_000)
        input[10_000] = 2
        let output = run([input])[0]
        let delay = 240
        // the peak itself lands on the ceiling
        #expect(abs(output[10_000 + delay] - 1) < 1e-4)
        // just before it the tone is turned down, by less than the peak needs
        let before = output[10_000 + delay - 100] / input[10_000 - 100]
        #expect(before < 1 && before > 0.5)
        // a second later (the release is 150 ms) the tone is back
        #expect(abs(output[60_000 + delay] - input[60_000]) < 1e-3)
    }

    /// After a peak the sound is the input again, to the bit, for the
    /// rest of the stream: the gain comes all the way back to 1.
    @Test func afterAPeakTheSoundIsUntouchedAgain() {
        for rate in [44_100.0, 48_000.0, 192_000.0] {
            var input = tone(0.9, frames: Int(rate) * 4, rate: rate)
            input[Int(rate) / 2] = 1.4
            let output = run([input], rate: rate)[0]
            let delay = PeakLimiter(sampleRate: rate, channels: 1).delay
            // two seconds after the peak, to the end
            let from = Int(rate) * 5 / 2
            #expect(Array(output[(from + delay)...]) == Array(input[from..<(input.count - delay)]))
        }
    }

    @Test func theGainNeverJumps() {
        var input = [Float](repeating: 0.5, count: 48_000)
        input[10_000] = 2
        let output = run([input])[0]
        let gains = output[240...].map { $0 / 0.5 }.prefix(20_000)
        var worst: Float = 0
        var last = gains.first!
        for (i, gain) in gains.enumerated() where i != 10_000 {   // the peak's own sample is not 0.5
            if i != 10_001 { worst = max(worst, abs(gain - last)) }
            last = gain
        }
        #expect(worst < 0.01)
    }

    @Test func bothChannelsGetTheSameGain() {
        var left = [Float](repeating: 0.4, count: 20_000)
        let right = [Float](repeating: 0.2, count: 20_000)
        left[5_000] = 3
        let output = run([left, right])
        for i in stride(from: 5_100, to: 5_400, by: 50) {
            #expect(abs(output[0][i] / 0.4 - output[1][i] / 0.2) < 1e-5)
        }
        #expect(output[1][5_230] < 0.2)
    }

    @Test func thePiecesItComesInDoNotMatter() {
        var input = tone(1.3, frames: 30_000)
        input[7_000] = 5
        #expect(run([input], chunk: 512) == run([input], chunk: 37))
        #expect(run([input], chunk: 512) == run([input], chunk: 30_000))
    }

    @Test func whatIsNoNumberBecomesSilence() {
        var input = tone(0.5, frames: 20_000)
        input[3_000] = .nan
        let output = run([input])[0]
        #expect(output.allSatisfy { $0.isFinite })
        #expect(abs(output[15_000 + 240] - input[15_000]) < 1e-3)
    }

    /// The unit in an engine's chain, rendered offline: a tone 3 dB over
    /// full scale comes out under it.
    @Test func theUnitHoldsTheCeilingInAnEngine() throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let frames = 48_000
        let source = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        source.frameLength = AVAudioFrameCount(frames)
        let samples = tone(1.41, frames: frames)
        for c in 0..<2 { for i in 0..<frames { source.floatChannelData![c][i] = samples[i] } }

        let engine = AVAudioEngine()
        let node = AVAudioPlayerNode()
        let limiter = LimiterUnit.makeNode()
        engine.attach(node)
        engine.attach(limiter)
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
        engine.connect(node, to: limiter, format: format)
        engine.connect(limiter, to: engine.mainMixerNode, format: format)
        try engine.start()
        node.scheduleBuffer(source)
        node.play()
        let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 512)!
        var output: [Float] = []
        while output.count < frames {
            guard try engine.renderOffline(512, to: buffer) == .success else { break }
            output.append(contentsOf: UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
        }
        engine.stop()
        #expect(output.count >= frames)
        #expect(output.map(abs).max()! <= 1)
        #expect(output[24_000...].map(abs).max()! > 0.95)
    }

    @Test func aMeasuredGainMayPassThePeakByTheLimitersReach() {
        // -26 LUFS with a peak of -4 dBFS: 10 dB wanted, 4 dB of room.
        let quiet = TrackLoudness(loudness: -26, peak: pow(10, -4.0 / 20), histogram: LoudnessHistogram())
        #expect(abs(quiet.gain! - 7) < 1e-9)
        // enough room: the target is reached and nothing more
        let roomy = TrackLoudness(loudness: -18, peak: 0.5, histogram: LoudnessHistogram())
        #expect(abs(roomy.gain! - 2) < 1e-9)
        // tags keep the peak as their bound
        #expect(abs(ReplayGain.limited(10, peak: pow(10, -4.0 / 20)) - 4) < 1e-9)
    }
}
