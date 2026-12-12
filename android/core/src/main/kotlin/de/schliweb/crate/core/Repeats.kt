// Copyright (C) 2026 Christian Kierdorf
// SPDX-License-Identifier: GPL-3.0-or-later

package de.schliweb.crate.core

import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.File
import java.security.MessageDigest

/** A passage of a track and the places where it comes again, in
 *  seconds, in the order they play; two at least. */
data class RepeatFamily(val places: List<ClosedFloatingPointRange<Double>>)

/**
 * What a track plays more than once: a verse, a refrain, the rounds of
 * a blues, from 8 s up. The search itself is the app's native code
 * (`repeats.c`), a port of the Swift core's `Repeats`, where the why and
 * the measurements are; here is what both sides of it need.
 */
object Repeats {
    /** Tracks longer than this are left alone, in seconds: the search
     *  grows with the square of the length. */
    const val LONGEST = 12 * 60.0

    /** The native search takes no sample rate under this one. */
    const val LOWEST_RATE = 11_025.0

    /** The native search's numbers: how many families, then for each how
     *  many places and each place's start and end. Empty for null and
     *  for anything that does not add up. */
    fun parse(flat: DoubleArray?): List<RepeatFamily> {
        if (flat == null || flat.isEmpty()) return emptyList()
        val families = mutableListOf<RepeatFamily>()
        var at = 1
        repeat(flat[0].toInt()) {
            if (at >= flat.size) return emptyList()
            val count = flat[at++].toInt()
            if (count < 2 || count > (flat.size - at) / 2) return emptyList()
            val places = List(count) { flat[at + 2 * it]..flat[at + 2 * it + 1] }
            if (!places.all(::sound)) return emptyList()
            at += 2 * count
            families += RepeatFamily(places)
        }
        return families
    }

    /** A place that starts in the track and ends after it starts. */
    internal fun sound(place: ClosedFloatingPointRange<Double>) =
        place.start >= 0 && place.endInclusive > place.start && place.endInclusive.isFinite()
}

/**
 * The repeats of the tracks they were looked for in, one small file
 * each, so that the practice sheet has them at once the second time:
 * finding them means decoding the whole file. Valid while the track's
 * size and modification time are the ones it was made from; a track
 * without repeats is kept too (an empty list), or it would be searched
 * every time. In the app's cache, so it may be cleared at any time.
 *
 * Format: "PZR2" (the number goes up with the search's rules, and what
 * an older build kept is searched again), size, modified, the family count, then for each
 * family its place count and each place's start and end as doubles.
 */
class FileRepeatsCache(private val directory: File) {
    fun get(track: Track): List<RepeatFamily>? {
        val file = fileFor(track)
        if (!file.exists()) return null
        return runCatching {
            DataInputStream(file.inputStream().buffered()).use { input ->
                val magic = ByteArray(4).also { input.readFully(it) }
                if (!magic.contentEquals(MAGIC)) return null
                if (input.readLong() != track.fileSize || input.readLong() != track.modified) return null
                val families = input.readInt()
                if (families !in 0..100) return null
                List(families) {
                    val places = input.readInt()
                    if (places !in 2..10_000) return null
                    RepeatFamily(List(places) { input.readDouble().let { start -> start..input.readDouble() } })
                        .also { family -> if (!family.places.all(Repeats::sound)) return null }
                }
            }
        }.getOrNull()
    }

    fun put(track: Track, families: List<RepeatFamily>) {
        directory.mkdirs()
        val file = fileFor(track)
        val temp = File(file.path + ".tmp")
        DataOutputStream(temp.outputStream().buffered()).use { output ->
            output.write(MAGIC)
            output.writeLong(track.fileSize)
            output.writeLong(track.modified)
            output.writeInt(families.size)
            for (family in families) {
                output.writeInt(family.places.size)
                for (place in family.places) {
                    output.writeDouble(place.start)
                    output.writeDouble(place.endInclusive)
                }
            }
        }
        if (!temp.renameTo(file)) {
            file.delete()
            temp.renameTo(file)
        }
    }

    private fun fileFor(track: Track): File {
        val digest = MessageDigest.getInstance("SHA-256").digest(track.id.toByteArray())
        return File(directory, digest.joinToString("") { "%02x".format(it) }.take(32) + ".repeats")
    }

    private companion object {
        val MAGIC = "PZR2".toByteArray()
    }
}
