// Copyright (C) 2026 Christian Kierdorf
// SPDX-License-Identifier: GPL-3.0-or-later

package de.schliweb.crate.core

import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.pow
import kotlin.math.sin
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class PeakLimiterTest {
    /** Runs one channel through a limiter, in pieces of [chunk] frames. */
    private fun run(input: FloatArray, rate: Int = 48_000, chunk: Int = 512): FloatArray {
        val limiter = PeakLimiter(rate, 1)
        val data = input.copyOf()
        var start = 0
        while (start < data.size) {
            val n = minOf(chunk, data.size - start)
            limiter.process(data, start, n)
            start += n
        }
        return data
    }

    private fun tone(amplitude: Float, frames: Int, rate: Int = 48_000, frequency: Double = 440.0) =
        FloatArray(frames) { amplitude * sin(2 * PI * frequency * it / rate).toFloat() }

    @Test
    fun whatStaysUnderTheCeilingComesOutAsItWentInOnlyLater() {
        val input = tone(0.9f, 20_000)
        val output = run(input)
        val delay = PeakLimiter(48_000, 1).delay
        assertEquals(240, delay)
        assertEquals(221, PeakLimiter(44_100, 2).delay)
        assertTrue(output.take(delay).all { it == 0f })
        assertContentEquals(input.copyOfRange(0, input.size - delay), output.copyOfRange(delay, output.size))
    }

    @Test
    fun nothingPassesTheCeiling() {
        val input = tone(1.41f, 48_000)
        for (i in 20_000 until 20_050) input[i] = if (i % 2 == 0) 4f else -4f
        val output = run(input)
        assertTrue(output.maxOf { abs(it) } <= 1f)
        assertTrue(output.drop(40_000).maxOf { abs(it) } > 0.95f)
    }

    @Test
    fun aSinglePeakIsTakenBackAndTheGainReturns() {
        val input = tone(0.5f, 96_000)
        input[10_000] = 2f
        val output = run(input)
        val delay = 240
        assertTrue(abs(output[10_000 + delay] - 1f) < 1e-4f)
        val before = output[10_000 + delay - 100] / input[10_000 - 100]
        assertTrue(before < 1f && before > 0.5f)
        assertTrue(abs(output[60_000 + delay] - input[60_000]) < 1e-3f)
    }

    /** After a peak the sound is the input again, to the bit, for the
     *  rest of the stream: the gain comes all the way back to 1. */
    @Test
    fun afterAPeakTheSoundIsUntouchedAgain() {
        for (rate in listOf(44_100, 48_000, 192_000)) {
            val input = tone(0.9f, rate * 4, rate)
            input[rate / 2] = 1.4f
            val output = run(input, rate)
            val delay = PeakLimiter(rate, 1).delay
            val from = rate * 5 / 2
            assertContentEquals(input.copyOfRange(from, input.size - delay), output.copyOfRange(from + delay, output.size))
        }
    }

    @Test
    fun bothChannelsGetTheSameGain() {
        val frames = 20_000
        val data = FloatArray(frames * 2) { if (it % 2 == 0) 0.4f else 0.2f }
        data[5_000 * 2] = 3f
        PeakLimiter(48_000, 2).process(data, 0, frames)
        for (i in 5_100 until 5_400 step 50) {
            assertTrue(abs(data[i * 2] / 0.4f - data[i * 2 + 1] / 0.2f) < 1e-5f)
        }
        assertTrue(data[5_230 * 2 + 1] < 0.2f)
    }

    @Test
    fun thePiecesItComesInDoNotMatter() {
        val input = tone(1.3f, 30_000)
        input[7_000] = 5f
        assertContentEquals(run(input, chunk = 512), run(input, chunk = 37))
        assertContentEquals(run(input, chunk = 512), run(input, chunk = 30_000))
    }

    @Test
    fun whatIsNoNumberBecomesSilence() {
        val input = tone(0.5f, 20_000)
        input[3_000] = Float.NaN
        val output = run(input)
        assertTrue(output.all { it.isFinite() })
        assertTrue(abs(output[15_000 + 240] - input[15_000]) < 1e-3f)
    }

    @Test
    fun theCeilingMayBeInTheSamplesOwnUnit() {
        val limiter = PeakLimiter(48_000, 1, ceiling = 32_767f)
        val data = FloatArray(10_000) { 20_000f }
        data[4_000] = 60_000f
        limiter.process(data, 0, data.size)
        assertTrue(data.maxOf { abs(it) } <= 32_767f)
        assertEquals(20_000f, data[3_000])
    }

    @Test
    fun aMeasuredGainMayPassThePeakByTheLimitersReach() {
        // -26 LUFS with a peak of -4 dBFS: 10 dB wanted, 4 dB of room.
        val quiet = TrackLoudness(-26.0, 10.0.pow(-4.0 / 20), LoudnessHistogram())
        assertEquals(7.0, quiet.gain!!, 1e-9)
        val roomy = TrackLoudness(-18.0, 0.5, LoudnessHistogram())
        assertEquals(2.0, roomy.gain!!, 1e-9)
        // tags keep the peak as their bound
        assertEquals(4.0, ReplayGain.limited(10.0, 10.0.pow(-4.0 / 20)), 1e-9)
    }
}
