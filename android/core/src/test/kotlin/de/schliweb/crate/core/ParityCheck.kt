// Copyright (C) 2026 Christian Kierdorf
// SPDX-License-Identifier: GPL-3.0-or-later

package de.schliweb.crate.core

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import org.junit.Test
import java.io.File
import java.util.Locale

/**
 * What this core makes of a set of tracks, as text, for comparing with
 * the Swift core's answer to the same tracks. Does nothing without
 * CRATE_PARITY, the directory `crate-scan --parity` wrote `tracks.json`
 * and `swift.txt` into; writes `kotlin.txt` beside them, line for line in
 * the layout of `Sources/crate-scan/Parity.swift`. `scripts/parity.sh`
 * runs both and compares with cmp.
 */
class ParityCheck {
    @Serializable
    private data class ParityTrack(
        val path: String,
        val fileSize: Long,
        val modified: Long,
        val title: String,
        val artist: String? = null,
        val albumArtist: String? = null,
        val album: String? = null,
        val trackNumber: Int? = null,
        val trackTotal: Int? = null,
        val discNumber: Int? = null,
        val discTotal: Int? = null,
        val year: Int? = null,
        val genre: String? = null,
        val composer: String? = null,
        val compilation: Boolean = false,
        val artistSort: String? = null,
        val albumArtistSort: String? = null,
        val albumSort: String? = null,
        val trackGain: Double? = null,
        val albumGain: Double? = null,
        val duration: Double = 0.0,
    ) {
        fun track() = Track(
            uri = "file://$path", path = path, fileSize = fileSize, modified = modified, title = title,
            artist = artist, albumArtist = albumArtist, album = album, trackNumber = trackNumber,
            trackTotal = trackTotal, discNumber = discNumber, discTotal = discTotal, year = year, genre = genre,
            composer = composer, compilation = compilation, artistSort = artistSort,
            albumArtistSort = albumArtistSort, albumSort = albumSort, trackGain = trackGain, albumGain = albumGain,
            duration = duration,
        )
    }

    @Serializable
    private data class ParityInput(val roots: List<String>, val tracks: List<ParityTrack>)

    private val json = Json { ignoreUnknownKeys = true }

    private fun clean(text: String?): String =
        text?.replace('\t', ' ')?.replace('\n', ' ')?.replace('\r', ' ') ?: "-"

    private fun fnv(text: String): String {
        var hash = -0x340d631b7bdddcdbL // 0xcbf29ce484222325
        for (byte in text.toByteArray(Charsets.UTF_8)) {
            hash = hash xor (byte.toLong() and 0xff)
            hash *= 0x100000001b3L
        }
        return String.format(Locale.ROOT, "%016x", hash)
    }

    /** In ten-thousandths of a dB, as a whole number rounded to the even
     *  one: "%.4f" rounds a tie one way here and another in Swift. */
    private fun decibels(value: Double?): String =
        value?.let { if (it.isFinite()) Math.rint(it * 10_000).toLong().toString() else "?" } ?: "-"

    private fun queries(albums: List<Album>): List<String> {
        val queries = mutableListOf("the", "live", "vol 1", "é", "ö", "ss", "1999", "a b", "artist:Various Artists")
        val seen = queries.toHashSet()
        for (album in albums) {
            val word = album.title.split(' ').firstOrNull { it.isNotEmpty() } ?: ""
            for (query in listOf(SearchQuery.textForArtist(album.artist), word)) {
                if (query.isNotEmpty() && seen.add(query)) queries.add(query)
            }
        }
        return queries
    }

    @Test
    fun writesWhatThisCoreMakesOfTheTracks() {
        val directory = System.getenv("CRATE_PARITY")?.takeIf { it.isNotEmpty() }?.let(::File) ?: return
        val input = json.decodeFromString(ParityInput.serializer(), File(directory, "tracks.json").readText())
        val albums = Album.group(input.tracks.map { it.track() }, roots = input.roots)
        val lines = ArrayList<String>()
        for (album in albums) {
            val ms = Math.round(album.duration * 1000)
            lines += listOf(
                "A", clean(album.title), clean(album.artist), album.year?.toString() ?: "-", clean(album.genre),
                album.folder, clean(album.sortArtist), clean(album.sortTitle), ms.toString(),
            ).joinToString("\t")
            for (disc in album.discs) {
                lines += "D\t${disc.number}\t${disc.tracks.size}"
                for (track in disc.tracks) lines += "T\t${track.path}"
            }
            val mean = ReplayGain.albumMean(album.tracks)
            lines += "G\t${decibels(mean)}"
            for (track in album.tracks) {
                val loose = ReplayGain.playbackGain(track, asAlbum = false, albumMean = null)
                val inAlbum = ReplayGain.playbackGain(track, asAlbum = true, albumMean = mean)
                lines += "g\t${decibels(loose)}\t${decibels(inAlbum)}"
            }
        }
        val ordered = albums.flatMap { it.tracks }
        for (track in ordered) if (Skip.isOffered(track)) lines += "S\t${track.path}"
        for (track in recentlyAdded(ordered)) lines += "R\t${track.path}"
        val index = SearchIndex(albums)
        for (query in queries(albums)) {
            val result = index.search(SearchQuery(query))
            val ids = result.albums.joinToString("\n") { it.id } + "|" + result.tracks.joinToString("\n") { it.id }
            lines += "Q\t${clean(query)}\t${result.albums.size}\t${result.tracks.size}\t${fnv(ids)}"
        }
        File(directory, "kotlin.txt").writeText(lines.joinToString("\n") + "\n")
    }
}
