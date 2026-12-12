// Copyright (C) 2026 Christian Kierdorf
// SPDX-License-Identifier: GPL-3.0-or-later

import Accelerate
import AVFoundation
import Foundation

/// A passage of a track and the places where it comes again.
public struct RepeatFamily: Equatable, Sendable {
    /// In seconds, in the order they play; two at least.
    public let places: [ClosedRange<TimeInterval>]

    public init(places: [ClosedRange<TimeInterval>]) {
        self.places = places
    }
}

/// Finds what a track plays more than once: a verse, a refrain, the
/// rounds of a blues, a riff of eight seconds and more. By the harmony,
/// not the sound, so a refrain sung again counts although no two
/// performances of it are the same sound.
///
/// The track is cut into quarter seconds, each described by how strong
/// the twelve pitch classes are in it. Every quarter second is compared
/// with every other, and a repeat is a run of them that stays alike
/// when the track is laid on itself with a shift: what plays at t plays
/// again at t + shift. A place counts as alike only if it is among the
/// 3 % best places both of its ends could be laid on, which is what
/// keeps a track that sits on one chord from being all repeats.
///
/// Why these numbers: measured on some 650 songs and play-alongs, with
/// the same search run on each track laid against itself backwards (the
/// same chords in the same amounts, and nothing a repeat of anything).
/// What that finds is chance: 6 % of the repeats of 8 to 12 s, 1 % of
/// those of 12 to 16 s, none to speak of beyond. With the harmony
/// smoothed over a second and a half and compared in windows of 8 s, as
/// first tried, everything under 20 s was chance. Against the refrains
/// that timed lyrics show (lines that come again), on 150 songs held
/// back from the tuning, 75 % of their places lie inside a family, with
/// four families and ten places a track.
public enum Repeats {
    /// The length of one step of the comparison, in seconds.
    public static let cell: TimeInterval = 0.25
    /// Tracks longer than this are left alone: the comparison grows
    /// with the square of the length, and what is practised is a song.
    public static let longest: TimeInterval = 12 * 60

    static let rate = 11_025.0
    static let size = 4096
    static let hop = 256
    /// Cells a place must stay alike over to count at all (2 s).
    static let window = 8
    static let quantile = 0.97
    /// Cells a run may miss and still be one run.
    static let bridge = 2
    /// The shortest repeat, in cells (8 s).
    static let least = 32
    /// How far below the likeness inside a run its ends may lie, as a
    /// share of the way down to what a place has to reach at all.
    static let edge: Float = 0.3
    /// By how much the best places of a row must beat its middle one
    /// for the row to count, as a share of what the middle one lacks
    /// to being the same.
    static let flat: Float = 0.1
    /// A cell with less than this share of the loudest cell's energy
    /// is a pause (45 dB under it).
    static let quiet: Float = 3.1622777e-5
    /// A passage that passes at this share of the shifts between 2 and
    /// 8 s stands still and is no repeat.
    static let still: Float = 0.3
    /// How many families a track gets at most.
    static let most = 5
    /// Two repeats are about the same passage if their lengths are
    /// within this of each other and they share this much of it.
    static let ratio = 0.6
    static let share = 0.7

    struct Stripe: Equatable {
        var start, lag, length: Int
    }

    /// Decodes the file and finds its repeats. Blocking: call it off the
    /// main thread. Checks for cancellation as it goes.
    public static func read(_ url: URL) throws -> [RepeatFamily] {
        let file = try AVAudioFile(forReading: url)
        let seconds = Double(file.length) / file.processingFormat.sampleRate
        guard seconds <= longest, seconds >= Double(least) * cell * 2 else { return [] }
        let samples = try mono(file)
        try Task.checkCancellation()
        let (cells, count) = chroma(samples)
        try Task.checkCancellation()
        return families(try stripes(cells, count: count), count: count, seconds: Double(samples.count) / rate)
    }

    /// The file as one channel at 11 kHz: all the harmony needs. The
    /// channels are mixed here: a converter asked for one channel takes
    /// the first and drops the rest, and a record with the band on the
    /// right would be silence.
    static func mono(_ file: AVAudioFile) throws -> [Float] {
        let source = file.processingFormat
        let channels = Int(source.channelCount)
        guard channels > 0,
              let mixed = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: source.sampleRate, channels: 1, interleaved: false),
              let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: mixed, to: target),
              let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: 1 << 15),
              let mix = AVAudioPCMBuffer(pcmFormat: mixed, frameCapacity: 1 << 15),
              let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: 1 << 13)
        else { return [] }
        var samples: [Float] = []
        samples.reserveCapacity(Int(Double(file.length) / source.sampleRate * rate) + 1)
        var ended = false
        while true {
            try Task.checkCancellation()
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, state in
                if ended { state.pointee = .endOfStream; return nil }
                // A read that fails after some sound is the file's end
                // (an MP3's length is an estimate).
                guard (try? file.read(into: input)) != nil, input.frameLength > 0,
                      let data = input.floatChannelData, let sum = mix.floatChannelData?[0]
                else {
                    ended = true
                    state.pointee = .endOfStream
                    return nil
                }
                let frames = Int(input.frameLength)
                let scale = 1 / Float(channels)
                for i in 0..<frames {
                    var value: Float = 0
                    // What is no number counts as silence: it would
                    // spoil every sum it comes into.
                    // Nor is a float file's sample of 1e25 sound: its
                    // square is no number either.
                    for c in 0..<channels where abs(data[c][i]) <= 1e9 { value += data[c][i] }
                    sum[i] = value * scale
                }
                mix.frameLength = input.frameLength
                state.pointee = .haveData
                return mix
            }
            if output.frameLength > 0, let data = output.floatChannelData {
                samples.append(contentsOf: UnsafeBufferPointer(start: data[0], count: Int(output.frameLength)))
            }
            if status == .endOfStream || status == .error { break }
        }
        return samples
    }

    /// Twelve numbers per cell, each cell of length one: how strong the
    /// pitch classes are in it. Flat, `count` rows of twelve.
    static func chroma(_ samples: [Float]) -> (cells: [Float], count: Int) {
        guard samples.count >= size else { return ([], 0) }
        let log2n = vDSP_Length(12)
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return ([], 0) }
        defer { vDSP_destroy_fftsetup(setup) }
        var window = [Float](repeating: 0, count: size)
        vDSP_hann_window(&window, vDSP_Length(size), Int32(vDSP_HANN_NORM))
        var pitchClass = [Int](repeating: -1, count: size / 2)
        for k in 1..<(size / 2) {
            let frequency = Double(k) * rate / Double(size)
            if frequency >= 80, frequency <= 2000 {
                pitchClass[k] = ((Int((12 * log2(frequency / 440)).rounded()) % 12) + 12) % 12
            }
        }
        let frames = (samples.count - size) / hop + 1
        // A frame belongs to the cell its middle lies in.
        func cellIndex(_ frame: Int) -> Int { Int(Double(frame * hop + size / 2) / rate / cell) }
        let count = cellIndex(frames - 1) + 1
        var cells = [Float](repeating: 0, count: count * 12)
        var energy = [Float](repeating: 0, count: count)
        var real = [Float](repeating: 0, count: size / 2)
        var imaginary = [Float](repeating: 0, count: size / 2)
        var buffer = [Float](repeating: 0, count: size)
        var power = [Float](repeating: 0, count: size / 2)
        for frame in 0..<frames {
            samples.withUnsafeBufferPointer {
                vDSP_vmul($0.baseAddress! + frame * hop, 1, window, 1, &buffer, 1, vDSP_Length(size))
            }
            real.withUnsafeMutableBufferPointer { r in
                imaginary.withUnsafeMutableBufferPointer { i in
                    var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                    buffer.withUnsafeBytes {
                        vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(size / 2))
                    }
                    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                    vDSP_zvmags(&split, 1, &power, 1, vDSP_Length(size / 2))
                }
            }
            let index = cellIndex(frame)
            let row = index * 12
            // Compressed: a loud bass note must not drown the chord.
            for k in 1..<(size / 2) where pitchClass[k] >= 0 {
                cells[row + pitchClass[k]] += log(1 + 100 * power[k].squareRoot())
                energy[index] += power[k]
            }
        }
        // A cell far under the loudest one is a pause, whatever hiss or
        // hum fills it, and stays all zero: made of length one like the
        // others, the noise floor of two pauses was the best repeat of
        // the track.
        let floor = (energy.max() ?? 0) * quiet
        for c in 0..<count {
            var norm: Float = 0
            for k in 0..<12 { norm += cells[c * 12 + k] * cells[c * 12 + k] }
            norm = norm.squareRoot()
            if norm > 1e-6, energy[c] > floor {
                for k in 0..<12 { cells[c * 12 + k] /= norm }
            } else {
                for k in 0..<12 { cells[c * 12 + k] = 0 }
            }
        }
        return (cells, count)
    }

    /// The runs along which the track is like itself with a shift.
    static func stripes(_ cells: [Float], count n: Int) throws -> [Stripe] {
        let w = window
        let last = n - w
        guard last > 3 * w else { return [] }
        // How alike any two cells are.
        var likeness = [Float](repeating: 0, count: n * n)
        var transposed = [Float](repeating: 0, count: n * 12)
        vDSP_mtrans(cells, 1, &transposed, 1, 12, vDSP_Length(n))
        vDSP_mmul(cells, 1, transposed, 1, &likeness, 1, vDSP_Length(n), vDSP_Length(n), 12)
        try Task.checkCancellation()
        // How alike the `w` cells from i and the `w` cells from j are:
        // the mean along the diagonal, by a running sum. Symmetric, so
        // only the half above the diagonal is worked out.
        let side = last + 1
        var along = [Float](repeating: 0, count: side * side)
        for lag in 0...last {
            var sum: Float = 0
            for t in 0..<w { sum += likeness[t * n + t + lag] }
            var i = 0
            while true {
                let value = sum / Float(w)
                along[i * side + i + lag] = value
                along[(i + lag) * side + i] = value
                if i + lag >= last { break }
                sum += likeness[(i + w) * n + i + w + lag] - likeness[i * n + i + lag]
                i += 1
            }
        }
        likeness = []
        try Task.checkCancellation()
        // What a place has to reach: the best 3 % of all the places its
        // row could be laid on, those too near itself left out.
        var bar = [Float](repeating: .infinity, count: side)
        var row = [Float](repeating: 0, count: side)
        for i in 0..<side {
            var m = 0
            for j in 0..<side where abs(j - i) >= w {
                row[m] = along[i * side + j]
                m += 1
            }
            guard m > 0 else { continue }
            vDSP_vsort(&row, vDSP_Length(m), 1)
            // Where the best places are hardly better than the usual
            // one (a held chord, a drone) the bar says nothing, and
            // nothing passes it.
            let best = row[min(m - 1, Int(Double(m - 1) * quantile))]
            let middle = row[m / 2]
            if best - middle >= flat * (1 - middle), best - middle > 1e-5 { bar[i] = best }
        }
        try Task.checkCancellation()
        // Silence is like nothing, itself included: a place that lies
        // mostly in a pause (cells `chroma` left at zero) is no repeat.
        // Without this a pause of ten seconds was a family of its own,
        // and the first.
        var silentBefore = [Int](repeating: 0, count: n + 1)
        for c in 0..<n {
            var any = false
            for k in 0..<12 where cells[c * 12 + k] != 0 { any = true }
            silentBefore[c + 1] = silentBefore[c] + (any ? 0 : 1)
        }
        func silent(_ i: Int) -> Bool { (silentBefore[i + w] - silentBefore[i]) * 2 > w }
        // A passage that stands still (a held tone, a chord left
        // ringing) is like itself at whatever shift, and so its halves
        // were each other's repeat. What moves is like itself at the
        // shifts of its beat and at few others: of the shifts between
        // 2 and 8 s a passage of the songs measured passes at 4 in a
        // hundred, a held tone at 36 and more.
        func stands(_ from: Int, _ to: Int) -> Bool {
            var passing = 0, tried = 0
            for shift in w...(4 * w) {
                var hits = 0, m = 0
                for i in from...to where i + shift <= last {
                    m += 1
                    if along[i * side + i + shift] >= max(bar[i], bar[i + shift]) { hits += 1 }
                }
                guard m > 0 else { continue }
                tried += 1
                if hits * 2 >= m { passing += 1 }
            }
            return tried > 0 && Float(passing) >= still * Float(tried)
        }
        var found: [Stripe] = []
        var values: [Float] = []
        for lag in w...last {
            var start = -1, previous = -1
            func close() {
                guard start >= 0, previous - start + w >= least else { return }
                // A window that lies only partly on the repeat already
                // passes, so a run reaches out over both ends of it, by
                // up to the window. Its ends are cut back to where the
                // likeness comes near what it is inside the run.
                values.removeAll(keepingCapacity: true)
                for i in start...previous { values.append(along[i * side + i + lag]) }
                let inside = values.sorted()[values.count / 2]
                var from = start, to = previous
                while from < to, along[from * side + from + lag] < inside - edge * (inside - max(bar[from], bar[from + lag])) {
                    from += 1
                }
                while to > from, along[to * side + to + lag] < inside - edge * (inside - max(bar[to], bar[to + lag])) {
                    to -= 1
                }
                if to - from + w >= least, !stands(from, to) {
                    found.append(Stripe(start: from, lag: lag, length: to - from + w))
                }
            }
            for i in 0...(last - lag) {
                let value = along[i * side + i + lag]
                guard value >= bar[i], value >= bar[i + lag], !silent(i), !silent(i + lag) else { continue }
                if start < 0 || i - previous > bridge {
                    close()
                    start = i
                }
                previous = i
            }
            close()
        }
        // The same run shows at the shifts beside it: the longest stays.
        found.sort { $0.length != $1.length ? $0.length > $1.length : ($0.lag, $0.start) < ($1.lag, $1.start) }
        var kept: [Stripe] = []
        for stripe in found where !kept.contains(where: {
            abs($0.lag - stripe.lag) <= 2 && stripe.start < $0.start + $0.length && $0.start < stripe.start + stripe.length
        }) {
            kept.append(stripe)
        }
        return kept
    }

    /// A stripe is a passage and the place it comes again. Stripes about
    /// the same passage make one family; the longest passages first, and
    /// a stripe much longer or shorter than a family's passage (a verse
    /// with its refrain against the refrain alone) starts its own.
    static func families(_ stripes: [Stripe], count n: Int, seconds: Double = .infinity) -> [RepeatFamily] {
        typealias Place = (start: Int, length: Int)
        func overlap(_ a: Place, _ b: Place) -> Double {
            let shared = min(a.start + a.length, b.start + b.length) - max(a.start, b.start)
            return shared <= 0 ? 0 : Double(shared) / Double(min(a.length, b.length))
        }
        // A run longer than its shift lies on itself: the track goes
        // round there, every `lag` cells the same again. Its rounds are
        // the passages, one after the other, not two long stretches that
        // cover each other. A round shorter than the shortest repeat
        // (a riff of two seconds) is taken several times over until it
        // is long enough: tiny blocks are no use as loops and crowded
        // the verses out of the rows.
        var left: [Stripe] = []
        for stripe in stripes {
            guard stripe.lag < stripe.length else { left.append(stripe); continue }
            let round = stripe.lag * ((least + stripe.lag - 1) / stripe.lag)
            let rounds = (stripe.lag + stripe.length) / round
            guard rounds >= 2 else { continue }
            for index in 0..<(rounds - 1) {
                left.append(Stripe(start: stripe.start + index * round, lag: round, length: round))
            }
        }
        left.sort { $0.length != $1.length ? $0.length > $1.length : ($0.lag, $0.start) < ($1.lag, $1.start) }
        var result: [(places: [Place], length: Int)] = []
        while !left.isEmpty {
            let seed = left.removeFirst()
            var places: [Place] = [(seed.start, seed.length), (seed.start + seed.lag, seed.length)]
            var grew = true
            while grew {
                grew = false
                for (index, other) in left.enumerated().reversed() {
                    let relative = Double(other.length) / Double(seed.length)
                    guard relative >= ratio, relative <= 1 / ratio else { continue }
                    let a: Place = (other.start, other.length), b: Place = (other.start + other.lag, other.length)
                    guard places.contains(where: { overlap($0, a) >= share || overlap($0, b) >= share }) else { continue }
                    for place in [a, b] where !places.contains(where: { overlap($0, place) >= 0.5 }) {
                        places.append((place.start, min(place.length, seed.length)))
                        grew = true
                    }
                    left.remove(at: index)
                }
            }
            places.sort { $0.start < $1.start }
            // No place of a family lies on another: where two would,
            // the earlier ends where the later begins, and a later one
            // that would leave less than the shortest repeat of it is
            // left out. Blocks drawn over each other cannot be chosen.
            var apart: [Place] = []
            for place in places {
                guard let before = apart.last, before.start + before.length > place.start else {
                    apart.append(place)
                    continue
                }
                if place.start - before.start >= least {
                    apart[apart.count - 1].length = place.start - before.start
                    apart.append(place)
                }
            }
            places = apart
            if places.count < 2 { continue }
            // Not a family that an earlier one already is: the same
            // places at about the same length. A passage inside a longer
            // one (the refrain in verse and refrain) is its own family.
            func same(_ a: Place, _ b: Place) -> Bool {
                let shared = min(a.start + a.length, b.start + b.length) - max(a.start, b.start)
                return Double(shared) >= 0.6 * Double(max(a.length, b.length))
            }
            let known = result.contains { family in
                places.allSatisfy { place in family.places.contains { same($0, place) } }
            }
            if !known { result.append((places, seed.length)) }
        }
        // Most places first, then the longer passage, then the earlier one.
        result.sort {
            if $0.places.count != $1.places.count { return $0.places.count > $1.places.count }
            if $0.length != $1.length { return $0.length > $1.length }
            return $0.places[0].start < $1.places[0].start
        }
        return result.prefix(most).map { family in
            RepeatFamily(places: family.places.map {
                // The last cell may reach past the sound's end.
                (Double($0.start) * cell)...min(Double($0.start + $0.length) * cell, seconds)
            })
        }
    }
}
