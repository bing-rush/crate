// Copyright (C) 2026 Christian Kierdorf
// SPDX-License-Identifier: GPL-3.0-or-later

package de.schliweb.crate.core

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

class AlbumTest {
    @Test
    fun groupsByAlbumArtistAndTitleCaseInsensitively() {
        val tracks = listOf(
            makeTrack("x2", artist = "Guest", album = "Blue", albumArtist = "Band", track = 2),
            makeTrack("x1", artist = "band", album = "blue", track = 1),
            makeTrack("y1", artist = "Other", album = "Red", track = 1, year = 1999),
        )
        val albums = Album.group(tracks)
        assertEquals(listOf("Blue", "Red"), albums.map { it.title })
        assertEquals("Band", albums[0].artist)
        assertEquals(listOf("x1", "x2"), albums[0].tracks.map { it.title })
        assertEquals(1999, albums[1].year)
    }

    @Test
    fun sortsByDiscThenTrackThenTitle() {
        val tracks = listOf(
            makeTrack("c", album = "A", track = 1, disc = 2),
            makeTrack("b", album = "A", track = 2, disc = 1),
            makeTrack("a", album = "A", track = 1, disc = 1),
            makeTrack("zz", album = "A"),
            makeTrack("aa", album = "A"),
        )
        assertEquals(listOf("a", "b", "aa", "zz", "c"), Album.group(tracks)[0].tracks.map { it.title })
    }

    @Test
    fun untaggedTracksAreNamedAfterTheirFolderAndItsParent() {
        val albums = Album.group(listOf(makeTrack("loose", folder = "/music/Harbour Sessions/Vol 1")), roots = listOf("/music"))
        assertEquals(1, albums.size)
        assertEquals("Vol 1", albums[0].title)
        assertEquals("Harbour Sessions", albums[0].artist)

        // Directly under the watched folder there is no artist to take.
        assertEquals(Album.UNKNOWN_ARTIST, Album.group(listOf(makeTrack("loose", folder = "/music/dune")), listOf("/music"))[0].artist)
        assertEquals(Album.UNKNOWN_ARTIST, Album.group(listOf(makeTrack("loose", folder = "/music")), listOf("/music"))[0].artist)
    }

    @Test
    fun documentPathsWithoutLeadingSlashWorkTheSame() {
        // Android paths start with the tree's document id, not "/".
        val root = "primary:Music"
        val albums = Album.group(listOf(makeTrack("loose", folder = "$root/Harbour Sessions/Vol 1")), roots = listOf(root))
        assertEquals("Harbour Sessions", albums[0].artist)
        assertEquals(Album.UNKNOWN_ARTIST, Album.group(listOf(makeTrack("loose", folder = "$root/dune")), listOf(root))[0].artist)
        assertEquals(Album.UNKNOWN_ARTIST, Album.group(listOf(makeTrack("loose", folder = root)), listOf(root))[0].artist)
    }

    @Test
    fun oneMistaggedTrackDoesNotMakeACompilation() {
        val tracks = (1..6).map { makeTrack("$it", artist = "Moss Quartet", album = "Landfall", track = it, folder = "/m/a") }
            .toMutableList()
        tracks[5] = tracks[5].copy(artist = "Landfall;")
        val albums = Album.group(tracks)
        assertEquals(1, albums.size)
        assertEquals("Moss Quartet", albums[0].artist)
    }

    @Test
    fun siblingFoldersWithTheSameAlbumAreItsDiscs() {
        val tracks = listOf(
            makeTrack("1", artist = "VA", album = "Soul", track = 1, folder = "/m/soul_1-2/soul_1"),
            makeTrack("2", artist = "VA", album = "Soul", track = 2, folder = "/m/soul_1-2/soul_1"),
            makeTrack("3", artist = "VA", album = "Soul", track = 1, folder = "/m/soul_1-2/soul_2"),
            // Same title by someone else next door is not a disc of it.
            makeTrack("4", artist = "Other", album = "Soul", track = 1, folder = "/m/soul_1-2/other"),
        )
        val albums = Album.group(tracks)
        assertEquals(2, albums.size)
        val merged = albums.first { it.artist == "VA" }
        assertEquals(3, merged.tracks.size)
        assertEquals("/m/soul_1-2", merged.folder)
    }

    /** Numbered sibling folders merge into the parent's key; tracks of
     *  the same album lying in the parent itself must stay in it. */
    @Test
    fun siblingDiscsJoinTracksInTheParentFolder() {
        val tracks = listOf(
            makeTrack("1", artist = "Band", album = "X", track = 1, folder = "/m/X"),
            makeTrack("2", artist = "Band", album = "X", track = 2, folder = "/m/X"),
            makeTrack("3", artist = "Band", album = "X", track = 3, folder = "/m/X/Bonus 1"),
            makeTrack("4", artist = "Band", album = "X", track = 4, folder = "/m/X/Bonus 2"),
        )
        val albums = Album.group(tracks)
        assertEquals(1, albums.size)
        assertEquals(listOf("1", "2", "3", "4"), albums[0].tracks.map { it.title })
    }

    /** One folder tagged by two tools, one writing decomposed (NFD)
     *  umlauts: one album and one artist, as on the Mac. */
    @Test
    fun composedAndDecomposedSpellingsAreOneAlbum() {
        val nfc = java.text.Normalizer.normalize("Björk Ödland", java.text.Normalizer.Form.NFC)
        val nfd = java.text.Normalizer.normalize(nfc, java.text.Normalizer.Form.NFD)
        assertTrue(nfc != nfd)
        val tracks = listOf(
            makeTrack("1", artist = nfc, album = "Über $nfc", track = 1, folder = "/m/a"),
            makeTrack("2", artist = nfd, album = java.text.Normalizer.normalize("Über $nfc", java.text.Normalizer.Form.NFD), track = 2, folder = "/m/a"),
        )
        val albums = Album.group(tracks)
        assertEquals(1, albums.size)
        assertEquals(2, albums[0].tracks.size)
        assertTrue(albums[0].artist != Album.VARIOUS_ARTISTS)
    }

    @Test
    fun compilationWithoutAlbumArtistIsOneAlbumByVariousArtists() {
        val tracks = listOf(
            makeTrack("1", artist = "Arbor", album = "Sampler 100", track = 1, folder = "/music/sampler"),
            makeTrack("2", artist = "Cinder", album = "Sampler 100", track = 2, folder = "/music/sampler"),
            makeTrack("3", artist = "Delta", album = "Sampler 100", track = 3, folder = "/music/sampler"),
        )
        val albums = Album.group(tracks)
        assertEquals(1, albums.size)
        assertEquals(Album.VARIOUS_ARTISTS, albums[0].artist)
        assertEquals(3, albums[0].tracks.size)

        // A per-track album artist tag that names each track's artist is
        // the same situation, not three albums.
        val perTrack = tracks.map { it.copy(albumArtist = it.artist) }
        assertEquals(listOf(Album.VARIOUS_ARTISTS), Album.group(perTrack).map { it.artist })
    }

    @Test
    fun spellingNoiseInTitleOrArtistDoesNotSplitAFolder() {
        val tracks = listOf(
            makeTrack("1", artist = "Moss Quartet", album = "Winter-Works", track = 1, folder = "/m/a"),
            makeTrack("2", artist = "Moss Quartet", album = "Winter-Works", track = 2, folder = "/m/a"),
            makeTrack("3", artist = "Moss Quartet;", album = "Winterworks", track = 3, folder = "/m/a"),
        )
        val albums = Album.group(tracks)
        assertEquals(1, albums.size)
        assertEquals("Winter-Works", albums[0].title, "the majority spelling")
        assertEquals("Moss Quartet", albums[0].artist)
    }

    @Test
    fun untaggedTracksJoinTheFolderOnlyTaggedAlbum() {
        val tracks = listOf(
            makeTrack("1", artist = "Dune", album = "First Light", track = 1, folder = "/m/dune"),
            makeTrack("2", folder = "/m/dune"),
            makeTrack("3", folder = "/m/dune"),
        )
        val albums = Album.group(tracks)
        assertEquals(1, albums.size)
        assertEquals("First Light", albums[0].title)
        assertEquals(3, albums[0].tracks.size)

        // With two tagged albums in the folder there is no telling; the
        // untagged ones stay on their own.
        val ambiguous = tracks + makeTrack("4", artist = "Dune", album = "Second Wind", folder = "/m/dune")
        assertEquals(3, Album.group(ambiguous).size)
    }

    @Test
    fun discSubfoldersBelongToTheParentAlbum() {
        val tracks = listOf(
            makeTrack("1", artist = "A", album = "Live", track = 1, disc = 1, folder = "/m/live/CD1"),
            makeTrack("2", artist = "A", album = "Live", track = 1, disc = 2, folder = "/m/live/Disc 2"),
        )
        val albums = Album.group(tracks)
        assertEquals(1, albums.size)
        assertEquals("/m/live", albums[0].folder)
        assertEquals(listOf("1", "2"), albums[0].tracks.map { it.title })
        assertEquals("/m/cdrom", Album.groupingFolder("/m/cdrom/x.mp3"))
    }

    @Test
    fun sameTagsInDifferentFoldersAreDifferentAlbums() {
        val tracks = listOf(
            makeTrack("1", artist = "A", album = "Greatest Hits", folder = "/m/one"),
            makeTrack("2", artist = "A", album = "Greatest Hits", folder = "/m/two"),
        )
        val albums = Album.group(tracks)
        assertEquals(2, albums.size)
        assertEquals(2, albums.map { it.id }.toSet().size)
    }

    @Test
    fun albumsSortByArtistYearTitle() {
        val tracks = listOf(
            makeTrack("1", artist = "B", album = "Late", year = 2001),
            makeTrack("2", artist = "B", album = "Early", year = 1990),
            makeTrack("3", artist = "A", album = "Z"),
        )
        assertEquals(listOf("Z", "Early", "Late"), Album.group(tracks).map { it.title })
    }

    @Test
    fun aNumberedSeriesSortsByItsNumbersNotTheEditionsYear() {
        val tracks = listOf(
            makeTrack("a", artist = "Die drei ???", album = "Die drei ??? Volume 98: Tal", year = 2001, folder = "/m/98"),
            makeTrack("b", artist = "Die drei ???", album = "Die drei ??? Volume 36: Wal", year = 2010, folder = "/m/36"),
            makeTrack("c", artist = "Die drei ???", album = "Die drei ??? Volume 3: Hund", year = 1979, folder = "/m/3"),
            makeTrack("d", artist = "Die drei ???", album = "Folge 194: Zeitreisende", folder = "/m/194"),
            makeTrack("e", artist = "Die drei ???", album = "Die drei ??? und der 5. Advent", year = 2012, folder = "/m/advent"),
            makeTrack("f", artist = "Die drei ???", album = "Folge 120: Skorpion", year = 2005, folder = "/m/120"),
        )
        assertEquals(
            listOf(
                "Die drei ??? Volume 3: Hund", "Die drei ??? Volume 36: Wal", "Die drei ??? Volume 98: Tal",
                "Folge 120: Skorpion", "Folge 194: Zeitreisende", "Die drei ??? und der 5. Advent",
            ),
            Album.group(tracks).map { it.title },
        )
    }

    @Test
    fun aNumberAtTheEndAndAnAbbreviationCountToo() {
        val titles = listOf("Der böse Ort: Peter Grant 4", "Schwarzer Mond: Peter Grant 2", "Ein Wispern: Peter Grant 3")
        assertEquals(listOf(4, 2, 3), Album.seriesNumbers(titles))
        val beatles = listOf("Deluxe Vol. 1 (Disc 2)", "Deluxe Vol. 1 (Disc 1)", "Deluxe, Volume 2", "Deluxe Vol. 3", "White Album")
        assertEquals(listOf(1, 1, 2, 3, null), Album.seriesNumbers(beatles))
    }

    @Test
    fun numbersNowAndThenAreNoSeries() {
        assertNull(Album.seriesNumbers(listOf("Calling Card", "Cologne 1990", "Japan Tour 74", "Jinx", "Blues Box CD 2")))
        // Two numbered titles are too few, and one number repeated is a copy.
        assertNull(Album.seriesNumbers(listOf("Vol. 1", "Vol. 2", "Blue")))
        assertNull(Album.seriesNumbers(listOf("Band 1-4", "Band 1-4", "Band 1-4")))
        val tracks = listOf(
            makeTrack("1", artist = "B", album = "Live 1991", year = 1991, folder = "/m/1"),
            makeTrack("2", artist = "B", album = "Hits Vol. 2", year = 1980, folder = "/m/2"),
            makeTrack("3", artist = "B", album = "Blue", year = 1975, folder = "/m/3"),
        )
        assertEquals(listOf("Blue", "Hits Vol. 2", "Live 1991"), Album.group(tracks).map { it.title })
    }

    @Test
    fun onlyFreeStandingNumbersCount() {
        val found = Album.numberedWords("Die Dr3i 5: Das Haus der 1.000 Rätsel, CD 2, Teil 12345")
        assertEquals(listOf("dr3i" to 5), found)
        assertEquals(listOf("" to 1), Album.numberedWords("001 - Anfang"))
    }

    @Test
    fun aLeadingTheDoesNotDecideTheOrder() {
        val tracks = listOf(
            makeTrack("1", artist = "The Beatles", album = "Help!", folder = "/m/beatles"),
            makeTrack("2", artist = "Arcade Fire", album = "Funeral", folder = "/m/arcade"),
            makeTrack("3", artist = "Can", album = "Ege Bamyasi", folder = "/m/can"),
            makeTrack("4", artist = "Theo Parrish", album = "Parallel", folder = "/m/theo"),
        )
        assertEquals(listOf("Arcade Fire", "The Beatles", "Can", "Theo Parrish"), Album.group(tracks).map { it.artist })
        assertEquals("Beatles, The", Album.sortName("The Beatles"))
        assertEquals("Theo Parrish", Album.sortName("Theo Parrish"))
        assertEquals("The", Album.sortName("The "))
    }

    @Test
    fun sortTagsWinOverTheName() {
        val beatles = makeTrack("1", artist = "The Beatles", album = "Help!", folder = "/m/beatles").copy(artistSort = "Beatles, The")
        val zappa = makeTrack("2", artist = "Frank Zappa", album = "Apostrophe", folder = "/m/zappa").copy(artistSort = "Zappa, Frank")
        // The album artist's sort tag is the one that counts.
        val dylan = makeTrack("3", artist = "Bob Dylan", album = "Desire", albumArtist = "Bob Dylan", folder = "/m/dylan")
            .copy(artistSort = "Dylan, Bob", albumArtistSort = "Aaa")
        val titled = makeTrack("4", artist = "Can", album = "The Lost Tapes", folder = "/m/can").copy(albumSort = "Lost Tapes, The")
        val albums = Album.group(listOf(beatles, zappa, dylan, titled))
        assertEquals(listOf("Bob Dylan", "The Beatles", "Can", "Frank Zappa"), albums.map { it.artist })
        assertEquals(listOf("Aaa", "Beatles, The", "Can", "Zappa, Frank"), albums.map { it.sortArtist })
        assertEquals("Lost Tapes, The", albums[2].sortTitle)
    }

    @Test
    fun compilationFlagMakesVariousArtistsWithoutAlbumArtist() {
        // A tribute album: one artist on two thirds of the tracks would
        // pass as the album's artist, but the tagger said compilation.
        val tracks = listOf(
            makeTrack("1", artist = "Moss Quartet", album = "Tribute", track = 1, folder = "/m/t"),
            makeTrack("2", artist = "Moss Quartet", album = "Tribute", track = 2, folder = "/m/t"),
            makeTrack("3", artist = "Guest", album = "Tribute", track = 3, folder = "/m/t"),
        )
        assertEquals("Moss Quartet", Album.group(tracks)[0].artist)
        val flagged = tracks.map { it.copy(compilation = true) }
        assertEquals(Album.VARIOUS_ARTISTS, Album.group(flagged)[0].artist)

        // The flag on a minority of tracks changes nothing, and an album
        // artist tag beats the flag: iTunes sets it on single-artist
        // albums filed under a name too.
        val minority = listOf(flagged[0], tracks[1], tracks[2])
        assertEquals("Moss Quartet", Album.group(minority)[0].artist)
        val withAlbumArtist = flagged.map { it.copy(albumArtist = "Moss Quartet") }
        assertEquals("Moss Quartet", Album.group(withAlbumArtist)[0].artist)
    }

    @Test
    fun genreIsTheMajorityOfTheTracks() {
        val tracks = (1..3).map { makeTrack("$it", artist = "A", album = "B", track = it) }
        assertEquals(null, Album.group(tracks)[0].genre)
        val tagged = listOf(tracks[0].copy(genre = "Jazz"), tracks[1].copy(genre = "Jazz"), tracks[2].copy(genre = "Rock"))
        assertEquals("Jazz", Album.group(tagged)[0].genre)
    }

    /** Where Swift and Kotlin would part, or the order would go in a
     *  circle; the same cases are in the Swift tests. */
    @Test
    fun naturalOrderIsTheSameOrderForOddNames() {
        // digits of another script are numbers too: no circle
        assertTrue(naturalCompare("10", "a") < 0)
        assertTrue(naturalCompare("１", "a") < 0)
        assertTrue(naturalCompare("１", "10") < 0)
        assertTrue(naturalCompare("Vol. ٣", "Vol. 12") < 0)
        // a capital sigma at a word's end
        assertTrue(naturalCompare("ΟΔΟΣ", "οδος") < 0)
        assertTrue(naturalCompare("ΟΔΟΣ Β", "οδοσ α") > 0)
        // a joiner behind a letter that is folded
        assertTrue(naturalCompare("Ø\u200C", "p") < 0)
    }

    @Test
    fun naturalOrderComparesNumbersByValue() {
        assertEquals(listOf("Track 2", "Track 10", "track 11"), listOf("track 11", "Track 10", "Track 2").sortedWith(::naturalCompare))
        assertTrue(naturalCompare("a", "B") < 0)
        assertTrue(naturalCompare("Éa", "eb") < 0)
        // As the Mac's collation: Ø, Æ, Ł sort with their base letters.
        assertTrue(naturalCompare("Ølsen", "Pa") < 0)
        assertTrue(naturalCompare("Ølsen", "Olr") > 0)
        assertTrue(naturalCompare("Ærø", "Af") < 0)
        assertTrue(naturalCompare("Ærø", "Adz") > 0)
        assertTrue(naturalCompare("Łaba", "Lac") < 0)
        assertTrue(naturalCompare("Łaba", "Laa") > 0)
    }

    @Test
    fun discsGroupTheTracksByDiscNumber() {
        val tracks = listOf(
            makeTrack("b", album = "Box", track = 1, disc = 2), makeTrack("a2", album = "Box", track = 2, disc = 1),
            makeTrack("a1", album = "Box", track = 1, disc = 1),
        )
        val album = Album.group(tracks, listOf("/music"))[0]
        val discs = album.discs
        assertEquals(listOf(1, 2), discs.map { it.number })
        assertEquals(listOf("a1", "a2"), discs[0].tracks.map { it.title })
        assertEquals(listOf("b"), discs[1].tracks.map { it.title })
    }

    @Test
    fun untaggedDiscsAreOneDisc() {
        val tracks = listOf(makeTrack("a", album = "One", track = 1), makeTrack("b", album = "One", track = 2))
        val album = Album.group(tracks, listOf("/music"))[0]
        assertEquals(1, album.discs.size)
        assertEquals(1, album.discs[0].number)
        assertEquals(2, album.discs[0].tracks.size)
    }

    @Test
    fun untaggedDiscFoldersPlayOneDiscAfterTheOther() {
        // A rip without disc tags: CD1 and CD2 are one album, and their
        // tracks must not interleave (CD1-01, CD2-01, CD1-02, ...).
        val tracks = listOf(
            makeTrack("a1", artist = "A", album = "Live", track = 1, folder = "/m/live/CD1"),
            makeTrack("b1", artist = "A", album = "Live", track = 1, folder = "/m/live/CD2"),
            makeTrack("a2", artist = "A", album = "Live", track = 2, folder = "/m/live/CD1"),
            makeTrack("b2", artist = "A", album = "Live", track = 2, folder = "/m/live/CD2"),
        )
        val album = Album.group(tracks)[0]
        assertEquals(listOf("a1", "a2", "b1", "b2"), album.tracks.map { it.title })
        assertEquals(listOf(1, 2), album.discs.map { it.number })

        // The sibling merge ("soul_1", "soul_2") orders the same way.
        val soul = listOf(
            makeTrack("1", artist = "VA", album = "Soul", track = 1, folder = "/m/soul/soul_1"),
            makeTrack("3", artist = "VA", album = "Soul", track = 1, folder = "/m/soul/soul_2"),
            makeTrack("2", artist = "VA", album = "Soul", track = 2, folder = "/m/soul/soul_1"),
        )
        val merged = Album.group(soul)[0]
        assertEquals(listOf("1", "2", "3"), merged.tracks.map { it.title })
        assertEquals(listOf(1, 2), merged.discs.map { it.number })

        // A disc tag still wins over the folder.
        val tagged = tracks.map { it.copy(discNumber = if (it.title.startsWith("a")) 2 else 1) }
        assertEquals(listOf("b1", "b2", "a1", "a2"), Album.group(tagged)[0].tracks.map { it.title })
    }

    @Test
    fun twoSiblingGroupsWithOneTitleStayApart() {
        val tracks = listOf(
            makeTrack("p1", artist = "P", album = "Soul", folder = "/m/s/soul_1"),
            makeTrack("p2", artist = "P", album = "Soul", folder = "/m/s/soul_2"),
            makeTrack("q1", artist = "Q", album = "Soul", folder = "/m/s/funk_1"),
            makeTrack("q2", artist = "Q", album = "Soul", folder = "/m/s/funk_2"),
        )
        val albums = Album.group(tracks)
        assertEquals(4, albums.sumOf { it.tracks.size })
        // As on the Mac: the first group (by stem) merges, the other's
        // folders stay albums of their own.
        assertEquals(3, albums.size)
    }

    @Test
    fun compilationsSortAsVariousArtists() {
        val tracks = listOf(
            makeTrack("1", artist = "The Beatles", album = "Hits", track = 1, folder = "/m/hits").copy(artistSort = "Beatles, The"),
            makeTrack("2", artist = "Cream", album = "Hits", track = 2, folder = "/m/hits").copy(artistSort = "Cream"),
            makeTrack("3", artist = "The Doors", album = "Hits", track = 3, folder = "/m/hits").copy(artistSort = "Doors, The"),
        )
        val album = Album.group(tracks)[0]
        assertEquals(Album.VARIOUS_ARTISTS, album.artist)
        assertEquals(Album.VARIOUS_ARTISTS, album.sortArtist)

        // Album artist sort tags that agree still count.
        val sorted = tracks.mapIndexed { i, t -> t.copy(albumArtistSort = "Hits Collection", compilation = i < 2) }
        assertEquals("Hits Collection", Album.group(sorted)[0].sortArtist)
    }

    /** The same record in several folders: equal in artist, title and
     *  year, so the folder decides, whatever order the tracks come in. */
    @Test
    fun equalAlbumsSortByTheirFolder() {
        val folders = listOf("/m/c", "/m/a", "/m/e", "/m/b", "/m/d", "/m/f", "/m/h", "/m/g")
        val tracks = folders.map { makeTrack("1", artist = "Artist", album = "Record", track = 1, year = 2000, folder = it) }
        assertEquals(folders.sorted(), Album.group(tracks).map { it.folder })
        assertEquals(folders.sorted(), Album.group(tracks.reversed()).map { it.folder })
    }
}
