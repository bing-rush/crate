// Copyright (C) 2026 Christian Kierdorf
// SPDX-License-Identifier: GPL-3.0-or-later

package de.schliweb.crate.core

import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min

/**
 * Keeps the sound under the ceiling by turning it down around the
 * samples that would pass it, and only there: what stays under it comes
 * out as it went in, 5 ms later. The Swift core's `PeakLimiter`, step
 * for step.
 *
 * It looks 5 ms ahead. For each frame it asks what gain would hold it at
 * the ceiling, takes the least of those over the 5 ms to come, lets that
 * rise again slowly (150 ms) and smooths the result over the same 5 ms,
 * so the gain has come down by the time the peak arrives and neither
 * jumps nor lets the peak through. All channels get the one gain.
 *
 * Made once per stream; [process] allocates nothing.
 *
 * @param ceiling full scale in the samples' own unit (1 for floats,
 *   32768 for 16-bit values held in floats).
 */
class PeakLimiter(sampleRate: Int, channels: Int, private val ceiling: Float = 1f) {
    val channels: Int = max(channels, 1)

    /** By how many frames the output lags the input. */
    val delay: Int = max(Math.round(sampleRate * LOOK_AHEAD).toInt(), 1)

    private val window = delay + 1
    private val capacity = window + 1
    private val lines = FloatArray(delay * this.channels)
    private val smoothed = FloatArray(window) { 1f }
    private val leastValue = FloatArray(capacity)
    private val leastIndex = LongArray(capacity)
    private var head = 0
    private var count = 0
    private var frame = 0L
    private var linePosition = 0
    private var smoothedPosition = 0
    private var sum = window.toDouble()
    private var held = 1f
    private val releaseFactor = exp(-1 / (sampleRate * RELEASE)).toFloat()

    /** As new: nothing of what went through before comes out. */
    fun reset() {
        lines.fill(0f)
        smoothed.fill(1f)
        head = 0
        count = 0
        frame = 0
        linePosition = 0
        smoothedPosition = 0
        sum = window.toDouble()
        held = 1f
    }

    /** In place: [frames] frames of interleaved samples from [offset] on. */
    fun process(data: FloatArray, offset: Int, frames: Int) {
        for (i in 0 until frames) {
            val at = offset + i * channels
            var peak = 0f
            for (c in 0 until channels) {
                val value = abs(data[at + c])
                // What is no number becomes silence: it would stay in
                // the sums for good.
                if (!(value <= Float.MAX_VALUE)) {
                    data[at + c] = 0f
                } else if (value > peak) {
                    peak = value
                }
            }
            val needed = if (peak > ceiling) ceiling / peak else 1f

            // The least gain needed over this frame and the `delay`
            // before it: a queue of candidates, rising from its head.
            while (count > 0 && leastValue[(head + count - 1) % capacity] >= needed) count--
            val tail = (head + count) % capacity
            leastValue[tail] = needed
            leastIndex[tail] = frame
            count++
            if (leastIndex[head] <= frame - window) {
                head = (head + 1) % capacity
                count--
            }
            val least = leastValue[head]

            // Down at once, up slowly: a share of the way back to 1 with
            // each frame, and one step of a float at least. Close to 1
            // that share is less than a float can tell, and the gain
            // stood still at 0.9998 for the rest of the stream.
            if (least < held) {
                held = least
            } else if (held < 1f) {
                val risen = 1 - (1 - held) * releaseFactor
                held = min(if (risen > held) risen else Math.nextUp(held), least)
            }

            // The mean over the window: every value in it is at most what
            // the frame now leaving the delay needs.
            sum += held.toDouble() - smoothed[smoothedPosition].toDouble()
            smoothed[smoothedPosition] = held
            smoothedPosition = if (smoothedPosition + 1 == window) 0 else smoothedPosition + 1
            val gain = (sum / window).toFloat()

            for (c in 0 until channels) {
                val line = c * delay + linePosition
                val out = lines[line]
                lines[line] = data[at + c]
                // The rounding of the sum may leave a hair over.
                data[at + c] = if (gain >= 1f) out else min(max(out * gain, -ceiling), ceiling)
            }
            linePosition = if (linePosition + 1 == delay) 0 else linePosition + 1
            frame++
        }
    }

    companion object {
        const val LOOK_AHEAD = 0.005
        const val RELEASE = 0.150
    }
}
