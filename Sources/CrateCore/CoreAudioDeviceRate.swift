// Copyright (C) 2026 Christian Kierdorf
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation

/// Real-time description of the currently playing audio file and hardware output.
public struct AudioStreamQuality: Equatable, Sendable {
    public let codec: String
    public let bitDepth: Int?
    public let sourceSampleRate: Double
    public let outputSampleRate: Double
    public let channels: Int
    public let directMode: Bool

    public var isRateMatched: Bool {
        abs(sourceSampleRate - outputSampleRate) < 1.0
    }

    public var isHiRes: Bool {
        sourceSampleRate > 48_000 || (bitDepth ?? 0) >= 24
    }

    public var badgeText: String {
        var parts: [String] = [codec]
        if let bitDepth, bitDepth > 0 {
            parts.append("\(bitDepth)bit")
        }
        let srText = Self.formatRate(sourceSampleRate)
        if isRateMatched {
            parts.append(srText)
        } else {
            parts.append("\(srText)→\(Self.formatRate(outputSampleRate))")
        }
        if directMode {
            parts.append(isRateMatched ? "原声直通" : "母带SRC")
        }
        return parts.joined(separator: " · ")
    }

    private static func formatRate(_ hz: Double) -> String {
        let khz = hz / 1000.0
        if abs(khz - khz.rounded()) < 0.05 {
            return String(format: "%.0fkHz", khz)
        }
        return String(format: "%.1fkHz", khz)
    }
}

/// Queries and switches the default macOS CoreAudio output device's nominal
/// sample rate so FLAC / Hi-Res audio plays at its native rate without SRC.
enum CoreAudioOutputDevice {
    static func defaultOutputDeviceID() -> AudioDeviceID? {
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        )
        guard status == noErr, deviceID != kAudioObjectUnknown else { return nil }
        return deviceID
    }

    static func nominalSampleRate(deviceID: AudioDeviceID) -> Double? {
        var rate: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &rate)
        return status == noErr && rate > 0 ? rate : nil
    }

    static func supportedSampleRates(deviceID: AudioDeviceID) -> [AudioValueRange] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyAvailableNominalSampleRates,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr,
              size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<AudioValueRange>.size
        var ranges = [AudioValueRange](repeating: AudioValueRange(mMinimum: 0, mMaximum: 0), count: count)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &ranges)
        return status == noErr ? ranges : []
    }

    /// Attempts to switch the default output device to match `targetRate`
    /// (or an exact integer multiple if the exact rate is unavailable).
    /// Returns the active device sample rate after the attempt.
    @discardableResult
    static func matchSampleRate(to targetRate: Double) -> Double {
        guard targetRate > 0, let deviceID = defaultOutputDeviceID() else {
            return targetRate
        }
        let current = nominalSampleRate(deviceID: deviceID) ?? 0
        if abs(current - targetRate) < 1.0 {
            return current
        }

        let ranges = supportedSampleRates(deviceID: deviceID)
        func supports(_ rate: Double) -> Bool {
            ranges.contains { rate >= $0.mMinimum - 1.0 && rate <= $0.mMaximum + 1.0 }
        }

        var chosen: Double?
        if supports(targetRate) {
            chosen = targetRate
        } else if supports(targetRate * 2) {
            chosen = targetRate * 2
        } else if targetRate > 96_000, supports(targetRate / 2) {
            chosen = targetRate / 2
        }

        guard var newRate = chosen else {
            return current > 0 ? current : targetRate
        }

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectSetPropertyData(
            deviceID,
            &address,
            0,
            nil,
            UInt32(MemoryLayout<Float64>.size),
            &newRate
        )
        if status == noErr {
            // Wait briefly for CoreAudio HAL to settle the new clock rate.
            for _ in 0..<15 {
                if let actual = nominalSampleRate(deviceID: deviceID), abs(actual - newRate) < 1.0 {
                    return actual
                }
                usleep(10_000)
            }
            return nominalSampleRate(deviceID: deviceID) ?? newRate
        }
        return current > 0 ? current : targetRate
    }

    /// Configures Mastering-grade sample rate conversion & maximum render quality
    /// on an AVAudioNode's underlying AudioUnit (when available).
    static func applyMasteringQuality(to audioUnit: AudioUnit?) {
        guard let unit = audioUnit else { return }
        var maxQuality: UInt32 = 127 // kRenderQuality_Max
        AudioUnitSetProperty(
            unit,
            kAudioUnitProperty_RenderQuality,
            kAudioUnitScope_Global,
            0,
            &maxQuality,
            UInt32(MemoryLayout<UInt32>.size)
        )
        var complexity: UInt32 = kAudioUnitSampleRateConverterComplexity_Mastering
        AudioUnitSetProperty(
            unit,
            kAudioUnitProperty_SampleRateConverterComplexity,
            kAudioUnitScope_Global,
            0,
            &complexity,
            UInt32(MemoryLayout<UInt32>.size)
        )
    }

    static func inspectQuality(file: AVAudioFile, url: URL, outputRate: Double, directMode: Bool) -> AudioStreamQuality {
        let ext = url.pathExtension.uppercased()
        let codec = ext.isEmpty ? "PCM" : ext
        let settings = file.fileFormat.settings
        var bitDepth = settings[AVLinearPCMBitDepthKey] as? Int
        if bitDepth == nil {
            let asbd = file.fileFormat.streamDescription.pointee
            if asbd.mBitsPerChannel > 0 {
                bitDepth = Int(asbd.mBitsPerChannel)
            } else if codec == "FLAC" || codec == "ALAC" {
                // AVAudioFile reports 0 for mBitsPerChannel on some compressed lossless streams;
                // read FLAC STREAMINFO header directly when available.
                bitDepth = readFLACBitDepth(url: url)
            }
        }
        return AudioStreamQuality(
            codec: codec,
            bitDepth: bitDepth,
            sourceSampleRate: file.processingFormat.sampleRate,
            outputSampleRate: outputRate > 0 ? outputRate : file.processingFormat.sampleRate,
            channels: Int(file.processingFormat.channelCount),
            directMode: directMode
        )
    }

    /// Reads exact bits-per-sample (16 / 24 / 32) from FLAC STREAMINFO block (bytes 20-21).
    private static func readFLACBitDepth(url: URL) -> Int? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 42), data.count >= 26 else { return nil }
        // "fLaC" magic (0..3), STREAMINFO block header (4..7), STREAMINFO body (8..41)
        // Bits per sample is 5 bits at byte 20 (low 1 bit) + byte 21 (high 4 bits) -> value + 1
        guard data[0] == 0x66, data[1] == 0x4C, data[2] == 0x61, data[3] == 0x43 else { return nil }
        let b20 = Int(data[20])
        let b21 = Int(data[21])
        let bps = ((b20 & 0x01) << 4) | ((b21 >> 4) & 0x0F)
        let bits = bps + 1
        return (bits >= 8 && bits <= 32) ? bits : nil
    }
}
