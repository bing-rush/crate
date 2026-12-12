// Copyright (C) 2026 Christian Kierdorf
// SPDX-License-Identifier: GPL-3.0-or-later

package de.schliweb.crate.playback

import androidx.media3.common.C
import androidx.media3.common.audio.AudioProcessor
import androidx.media3.common.audio.BaseAudioProcessor
import androidx.media3.common.util.UnstableApi
import de.schliweb.crate.core.PeakLimiter
import java.nio.ByteBuffer

/**
 * The loudness stage: multiplies the decoded 16-bit samples by the
 * current track's gain before they reach the audio track, separate from
 * the system volume. `player.volume` would only attenuate; Sound Check
 * also turns quiet tracks up. A measured gain may lift a file's peak
 * over full scale by `ReplayGain.LIMITER_REACH`; the [PeakLimiter] takes
 * that back around the loudest samples and passes everything else as it
 * is. Every sample goes through it, at any gain. It holds the sound back
 * by 5 ms; that delay is taken off each stream's start and the frames
 * still in it are put out at the stream's end, so a stream comes out as
 * long as it went in and two that follow each other join without a gap.
 * Other sample formats pass through untouched (the processor reports
 * itself inactive for them), so an odd file still plays, only
 * unlevelled.
 */
@UnstableApi
class GainProcessor : BaseAudioProcessor() {
    /** Linear factor; 1 leaves the audio as is. Set from the player thread,
     *  read on the audio thread. */
    @Volatile
    var factor: Float = 1f

    private var limiter: PeakLimiter? = null
    private var limiterRate = 0
    private var scratch = FloatArray(0)

    /** Frames still to be left out at a stream's start: the limiter's
     *  delay comes out first, and it is nothing of the stream. */
    private var lead = 0

    /** The stream's last frames, still in the limiter when its end is
     *  told: handed out by [getOutput] once what was put out before
     *  has been taken. */
    private var tailPending = false
    private var tailDone = false

    override fun onConfigure(inputAudioFormat: AudioProcessor.AudioFormat): AudioProcessor.AudioFormat =
        if (inputAudioFormat.encoding == C.ENCODING_PCM_16BIT) inputAudioFormat else AudioProcessor.AudioFormat.NOT_SET

    /** A new stream, or a seek: nothing of the old sound may come out. */
    override fun onFlush() {
        val format = inputAudioFormat
        val current = limiter
        if (format.encoding != C.ENCODING_PCM_16BIT) {
            limiter = null
        } else if (current == null || current.channels != format.channelCount || limiterRate != format.sampleRate) {
            limiter = PeakLimiter(format.sampleRate, format.channelCount, FULL_SCALE)
            limiterRate = format.sampleRate
        } else {
            current.reset()
        }
        lead = limiter?.delay ?: 0
        tailPending = false
        tailDone = false
    }

    override fun onReset() {
        limiter = null
        scratch = FloatArray(0)
        lead = 0
        tailPending = false
        tailDone = false
    }

    override fun queueInput(inputBuffer: ByteBuffer) {
        // The pipeline also queues an empty buffer, the shared EMPTY_BUFFER,
        // and replaceOutputBuffer(0) hands that same object back: copying
        // it into itself threw and stopped playback of every untagged
        // file in 0.6.0. Nothing to do, nothing to output.
        val limiter = limiter
        val channels = limiter?.channels ?: 1
        val frames = inputBuffer.remaining() / 2 / channels
        if (frames == 0) {
            // Less than a frame cannot be played; drop it rather than loop forever.
            inputBuffer.position(inputBuffer.limit())
            return
        }
        val count = frames * channels
        if (scratch.size < count) scratch = FloatArray(count)
        val f = factor
        for (i in 0 until count) scratch[i] = inputBuffer.short * f
        inputBuffer.position(inputBuffer.limit())
        limiter?.process(scratch, 0, frames)
        // As many frames go out as came in: the delay is taken off the
        // stream's start and its last frames follow at its end.
        val skipped = minOf(lead, frames)
        lead -= skipped
        if (skipped < frames) write(skipped * channels, count)
    }

    /** Told again and again while a processor in front has ended (the
     *  pipeline does that on every pass): only the first time counts,
     *  and nothing is put out here. The buffer put out last may not be
     *  taken yet, and putting out another would wipe it. */
    override fun onQueueEndOfStream() {
        if (!tailDone) tailPending = true
    }

    override fun getOutput(): ByteBuffer {
        if (tailPending && super.isEnded()) {
            tailPending = false
            tailDone = true
            val limiter = limiter
            // A stream shorter than the delay has that much less to come.
            val frames = if (limiter == null) 0 else limiter.delay - lead
            lead = 0
            if (limiter != null && frames > 0) {
                val count = limiter.delay * limiter.channels
                if (scratch.size < count) scratch = FloatArray(count)
                scratch.fill(0f, 0, count)
                limiter.process(scratch, 0, limiter.delay)
                write((limiter.delay - frames) * limiter.channels, count)
            }
        }
        return super.getOutput()
    }

    override fun isEnded(): Boolean = super.isEnded() && !tailPending

    /** The samples of [scratch] from [from] up to [until] as 16-bit output. */
    private fun write(from: Int, until: Int) {
        val out = replaceOutputBuffer((until - from) * 2)
        for (i in from until until) out.putShort(scratch[i].toInt().coerceIn(-32768, 32767).toShort())
        out.flip()
    }

    private companion object {
        /** The most negative sample: a file that reaches it at unity
         *  gain is not to be touched. The one step a positive sample
         *  could pass 32767 by is cut off in [write]. */
        const val FULL_SCALE = 32_768f
    }
}
