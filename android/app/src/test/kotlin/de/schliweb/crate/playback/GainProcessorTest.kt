// Copyright (C) 2026 Christian Kierdorf
// SPDX-License-Identifier: GPL-3.0-or-later

package de.schliweb.crate.playback

import androidx.media3.common.C
import androidx.media3.common.audio.AudioProcessingPipeline
import androidx.media3.common.audio.AudioProcessor
import androidx.media3.common.audio.BaseAudioProcessor
import com.google.common.collect.ImmutableList
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class GainProcessorTest {
    private fun configured(): GainProcessor = GainProcessor().apply {
        configure(AudioProcessor.AudioFormat(44_100, 2, C.ENCODING_PCM_16BIT))
        flush()
    }

    private fun samples(vararg values: Int): ByteBuffer {
        val buffer = ByteBuffer.allocateDirect(values.size * 2).order(ByteOrder.nativeOrder())
        for (v in values) buffer.putShort(v.toShort())
        buffer.flip()
        return buffer
    }

    /** What comes out for the input, to the stream's end. */
    private fun GainProcessor.process(input: ByteBuffer): List<Int> {
        val all = mutableListOf<Int>()
        fun drain() { val out = output; while (out.remaining() >= 2) all += out.short.toInt() }
        queueInput(input); drain()
        queueEndOfStream()
        while (!isEnded) drain()
        flush()
        return all
    }

    /** 0.6.0 threw "The source buffer is this buffer" here and stopped
     *  playback of every untagged file: the pipeline queues the shared
     *  empty buffer, and replaceOutputBuffer(0) returns that same object. */
    @Test
    fun emptyInputIsIgnoredAtUnityGain() {
        val processor = configured()
        processor.factor = 1f
        processor.queueInput(AudioProcessor.EMPTY_BUFFER)
        assertFalse(processor.output.hasRemaining())
        processor.queueInput(ByteBuffer.allocateDirect(0).order(ByteOrder.nativeOrder()))
        assertFalse(processor.output.hasRemaining())
    }

    @Test
    fun unityGainPassesSamplesThrough() {
        val processor = configured()
        processor.factor = 1f
        assertEquals(listOf(1000, -1000, 32767, -32768), processor.process(samples(1000, -1000, 32767, -32768)))
    }

    @Test
    fun gainScalesAndWhatPassesFullScaleIsHeldAtIt() {
        val processor = configured()
        processor.factor = 0.5f
        assertEquals(listOf(500, -500, 16383, -16384), processor.process(samples(1000, -1000, 32767, -32768)))
        processor.factor = 2f
        // The frame with 20000 needs the gain 32768/40000; the frame
        // before it is already turned down, a little less.
        val out = processor.process(samples(1000, 1000, 20000, -20000))
        assertEquals(listOf(32767, -32768), out.drop(2))
        assertTrue(out[0] in 1639..1999 && out[0] == out[1])
    }

    @Test
    fun theOutputIsAsLongAsTheInput() {
        val processor = configured()
        processor.factor = 1.3f
        val input = IntArray(2 * 5000) { if (it / 2 == 4000) 30000 else 12000 }
        val out = processor.process(samples(*input))
        assertEquals(input.size, out.size)
        assertTrue(out.all { it in -32768..32767 })
        // before the peak comes into sight the sample is the scaled one
        assertEquals((12000 * 1.3f).toInt(), out[2 * 300])
        // just before it the sound is turned down, and the peak is held
        assertTrue(out[2 * 3990] < (12000 * 1.3f).toInt())
        assertEquals(32767, out[2 * 4000])
    }

    @Test
    fun aSeekDropsWhatTheLimiterHeld() {
        val processor = configured()
        processor.factor = 1f
        processor.queueInput(samples(*IntArray(2 * 1000) { 5000 }))
        processor.output
        processor.flush()
        assertEquals(listOf(7, 7), processor.process(samples(7, 7)))
    }

    /** The limiter's gain is part of what a seek drops: left turned
     *  down, the sound after the seek would start too quiet. */
    @Test
    fun aSeekWhileTheLimiterHoldsBackLeavesTheNextSoundAlone() {
        val processor = configured()
        processor.factor = 2f
        // Twice full scale: the gain is down to a half.
        processor.queueInput(samples(*IntArray(2 * 1000) { 32000 }))
        processor.output
        processor.flush()
        val quiet = IntArray(2 * 600) { 4000 }
        assertEquals(quiet.map { it * 2 }, processor.process(samples(*quiet)))
    }

    @Test
    fun aStreamShorterThanTheDelayComesOutWhole() {
        val processor = configured()
        processor.factor = 1f
        val input = IntArray(2 * 50) { it + 1 }
        assertEquals(input.toList(), processor.process(samples(*input)))
    }

    @Test
    fun theEndToldTwiceIsToldOnce() {
        val processor = configured()
        processor.factor = 1f
        val input = IntArray(2 * 600) { it % 1000 + 1 }
        val all = mutableListOf<Int>()
        fun drain() { val out = processor.output; while (out.remaining() >= 2) all += out.short.toInt() }
        processor.queueInput(samples(*input)); drain()
        repeat(5) { processor.queueEndOfStream() }
        var rounds = 0
        while (!processor.isEnded && rounds++ < 10) { drain(); processor.queueEndOfStream() }
        assertTrue(processor.isEnded)
        assertEquals(input.toList(), all)
    }

    /** The pipeline tells a processor the end on every pass while the
     *  one in front of it has ended. Told as a new end each time, the
     *  stage put out 5 ms of silence for each and never ended: the next
     *  track did not start. */
    @Test
    fun behindAnotherProcessorTheStreamEndsAndComesOutWhole() {
        val pipeline = AudioProcessingPipeline(ImmutableList.of(PassThrough(), GainProcessor()))
        assertEquals(ramp(5000), drive(pipeline, 5000, pendingAtEnd = false))
        assertTrue(pipeline.isEnded)
    }

    /** The sink has often not written all of the last buffer when it
     *  tells the end; that rest must not be wiped by the tail. */
    @Test
    fun whatTheSinkHasNotTakenYetSurvivesTheEnd() {
        for (processors in listOf(listOf<AudioProcessor>(GainProcessor()), listOf(PassThrough(), GainProcessor()))) {
            val pipeline = AudioProcessingPipeline(ImmutableList.copyOf(processors))
            assertEquals(ramp(5000), drive(pipeline, 5000, pendingAtEnd = true))
            assertTrue(pipeline.isEnded)
        }
    }

    @Test
    fun twoStreamsJoinWithNothingBetween() {
        val pipeline = AudioProcessingPipeline(ImmutableList.of(PassThrough(), GainProcessor()))
        val first = drive(pipeline, 3000, pendingAtEnd = false)
        // The sink flushes the pipeline for the next stream.
        val second = drive(pipeline, 2000, pendingAtEnd = false, configure = false)
        assertEquals(ramp(3000) + ramp(2000), first + second)
    }

    private class PassThrough : BaseAudioProcessor() {
        override fun onConfigure(inputAudioFormat: AudioProcessor.AudioFormat) = inputAudioFormat
        override fun queueInput(inputBuffer: ByteBuffer) {
            val size = inputBuffer.remaining()
            if (size > 0) replaceOutputBuffer(size).put(inputBuffer).flip()
        }
    }

    /** The left channel of [frames] frames counting up from 1. */
    private fun ramp(frames: Int): List<Int> = List(frames) { it + 1 }

    /** Drives the pipeline as DefaultAudioSink does: input in buffers of
     *  1024 frames, the output taken before more is queued, then the end
     *  told until the pipeline says it has ended. With [pendingAtEnd]
     *  the sink has taken only half of the last output when it tells
     *  the end. Returns the left channel. */
    private fun drive(pipeline: AudioProcessingPipeline, frames: Int, pendingAtEnd: Boolean, configure: Boolean = true): List<Int> {
        if (configure) pipeline.configure(AudioProcessor.AudioFormat(44_100, 2, C.ENCODING_PCM_16BIT))
        pipeline.flush(AudioProcessor.StreamMetadata.DEFAULT)
        val out = mutableListOf<Int>()
        fun take(buffer: ByteBuffer, frames: Int = buffer.remaining() / 4) {
            repeat(frames) { out += buffer.short.toInt(); buffer.short }
        }
        var pending: ByteBuffer? = null
        var next = 1
        var left = frames
        while (left > 0) {
            val n = minOf(1024, left)
            val input = ByteBuffer.allocateDirect(n * 4).order(ByteOrder.nativeOrder())
            repeat(n) { val v = (next++).toShort(); input.putShort(v); input.putShort(v) }
            input.flip()
            left -= n
            pipeline.queueInput(input)
            var buffer = pipeline.output
            while (buffer.hasRemaining()) {
                if (pendingAtEnd && left == 0) {
                    take(buffer, buffer.remaining() / 8)
                    pending = buffer
                    break
                }
                take(buffer)
                buffer = pipeline.output
            }
        }
        var rounds = 0
        while (rounds++ < 20) {
            pipeline.queueEndOfStream()
            pending?.let { take(it); pending = null }
            var buffer = pipeline.output
            while (buffer.hasRemaining()) { take(buffer); buffer = pipeline.output }
            if (pipeline.isEnded) break
        }
        return out
    }

    @Test
    fun otherFormatsPassUntouched() {
        val processor = GainProcessor()
        val float = processor.configure(AudioProcessor.AudioFormat(48_000, 2, C.ENCODING_PCM_FLOAT))
        assertEquals(AudioProcessor.AudioFormat.NOT_SET, float)
        assertFalse(processor.isActive)
        assertTrue(configured().isActive)
    }

}
