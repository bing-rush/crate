// Copyright (C) 2026 Christian Kierdorf
// SPDX-License-Identifier: GPL-3.0-or-later

package de.schliweb.crate.core

import java.io.File
import java.nio.file.Files
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

class RepeatsTest {
    private val directory: File = Files.createTempDirectory("crate-repeats").toFile()

    @AfterTest
    fun cleanUp() {
        directory.deleteRecursively()
    }

    private val track = Track(uri = "content://x/1", path = "Music/A/1.mp3", title = "1", duration = 200.0, fileSize = 1234, modified = 5678)

    @Test
    fun theNativeNumbersBecomeFamilies() {
        val families = Repeats.parse(doubleArrayOf(2.0, 3.0, 0.0, 12.0, 27.0, 39.0, 51.5, 63.5, 2.0, 100.0, 110.0, 150.0, 160.0))
        assertEquals(2, families.size)
        assertEquals(listOf(0.0..12.0, 27.0..39.0, 51.5..63.5), families[0].places)
        assertEquals(listOf(100.0..110.0, 150.0..160.0), families[1].places)
    }

    @Test
    fun noRepeatsAndNothingAreBothEmpty() {
        assertTrue(Repeats.parse(doubleArrayOf(0.0)).isEmpty())
        assertTrue(Repeats.parse(null).isEmpty())
        assertTrue(Repeats.parse(DoubleArray(0)).isEmpty())
    }

    @Test
    fun numbersThatDoNotAddUpGiveNothing() {
        // says two families, holds one
        assertTrue(Repeats.parse(doubleArrayOf(2.0, 2.0, 0.0, 10.0, 20.0, 30.0)).isEmpty())
        // a place count past the end
        assertTrue(Repeats.parse(doubleArrayOf(1.0, 5.0, 0.0, 10.0)).isEmpty())
        // a place that ends before it starts
        assertTrue(Repeats.parse(doubleArrayOf(1.0, 2.0, 10.0, 5.0, 20.0, 30.0)).isEmpty())
        // a family of one place is none
        assertTrue(Repeats.parse(doubleArrayOf(1.0, 1.0, 0.0, 10.0)).isEmpty())
    }

    @Test
    fun aCountThatIsNoCountGivesNothing() {
        // Twice 1.5e9 is no Int: it gave an array of that size, not nothing.
        assertTrue(Repeats.parse(doubleArrayOf(1.0, 1.5e9)).isEmpty())
        assertTrue(Repeats.parse(doubleArrayOf(1.0, 2.0, Double.NaN, Double.NaN, 1.0, 2.0)).isEmpty())
        assertTrue(Repeats.parse(doubleArrayOf(1.0, 2.0, 0.0, Double.POSITIVE_INFINITY, 1.0, 2.0)).isEmpty())
    }

    @Test
    fun whatAnOlderBuildKeptIsNotAnswered() {
        val cache = FileRepeatsCache(directory)
        cache.put(track, listOf(RepeatFamily(listOf(0.0..12.0, 27.0..39.0))))
        val file = directory.listFiles()!!.single()
        val bytes = file.readBytes()
        // The format before the rules changed.
        file.writeBytes("PZR1".toByteArray() + bytes.drop(4))
        assertNull(cache.get(track))
        // And a place that is none.
        cache.put(track, listOf(RepeatFamily(listOf(12.0..0.0, 27.0..39.0))))
        assertNull(cache.get(track))
    }

    @Test
    fun theCacheGivesBackWhatItWasGiven() {
        val cache = FileRepeatsCache(directory)
        assertNull(cache.get(track))
        val families = listOf(RepeatFamily(listOf(0.0..12.25, 27.0..39.25)), RepeatFamily(listOf(5.0..15.0, 60.0..70.0, 90.5..100.5)))
        cache.put(track, families)
        assertEquals(families, FileRepeatsCache(directory).get(track))
    }

    @Test
    fun aTrackWithoutRepeatsIsRememberedAsSuch() {
        val cache = FileRepeatsCache(directory)
        cache.put(track, emptyList())
        assertEquals(emptyList(), cache.get(track))
    }

    @Test
    fun aChangedFileIsNotAnsweredFromTheCache() {
        val cache = FileRepeatsCache(directory)
        cache.put(track, listOf(RepeatFamily(listOf(0.0..12.0, 27.0..39.0))))
        assertNull(cache.get(track.copy(modified = 9999)))
        assertNull(cache.get(track.copy(fileSize = 4321)))
    }
}
