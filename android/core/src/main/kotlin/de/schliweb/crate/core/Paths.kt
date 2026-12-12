// Copyright (C) 2026 Christian Kierdorf
// SPDX-License-Identifier: GPL-3.0-or-later

package de.schliweb.crate.core

import java.text.Normalizer

/**
 * The few path operations the library needs, on plain "/"-separated
 * strings. Track paths are not file system paths on Android (they are
 * built from document names), so java.io.File would be the wrong tool.
 */
object Paths {
    /** Everything after the last "/", or the whole string without one. */
    fun lastComponent(path: String): String = path.substringAfterLast('/')

    /** Everything before the last "/"; empty when there is none, which
     *  marks the top. */
    fun parent(path: String): String = if ('/' in path) path.substringBeforeLast('/') else ""

    fun withoutExtension(name: String): String {
        val dot = name.lastIndexOf('.')
        return if (dot > 0) name.substring(0, dot) else name
    }

    fun extension(name: String): String {
        val dot = name.lastIndexOf('.')
        return if (dot >= 0) name.substring(dot + 1).lowercase() else ""
    }

    fun isUnder(path: String, folder: String): Boolean =
        path.startsWith(if (folder.endsWith("/")) folder else "$folder/")

    fun join(folder: String, name: String): String =
        if (folder.isEmpty() || folder.endsWith("/")) folder + name else "$folder/$name"
}

/** Trimmed, or null when nothing is left. */
internal fun String?.trimmedOrNull(): String? = this?.trim()?.takeIf { it.isNotEmpty() }

/**
 * Lowercased with diacritics stripped, so "Señorita" and "senorita"
 * compare equal.
 */
fun String.foldedForSearch(): String =
    Normalizer.normalize(this, Normalizer.Form.NFD)
        .replace(COMBINING_MARKS, "")
        .lowercase()
        // ß has no decomposition; Foundation's comparison matches it with
        // "ss" ("Weiß" contains "weiss" on the Mac).
        .replace("ß", "ss")

private val COMBINING_MARKS = Regex("\\p{M}+")

/** [foldedForSearch] plus the letters without a decomposition that
 *  sort as their base letters ("Øystein" under O, "Æther" as "ae",
 *  "Łódź" under L), the final sigma as the sigma it is (lowercasing
 *  makes one of a capital at a word's end here and not on the Mac), and
 *  the digits of every script as 0 to 9: [naturalCompare] takes runs of
 *  digits by their value, and "１" as a letter beside "1" as a number
 *  made a circle of "10" < "a" < "１" < "10". Only for sorting: the
 *  search does not match "oystein" with "Øystein". The Swift core's
 *  `foldedForSorting` is the same, step for step. */
private fun String.foldedForSorting(): String {
    val folded = foldedForSearch()
    if (folded.none { it in SORT_FOLDS || it == FINAL_SIGMA || (it > '9' && it.isDigit()) }) return folded
    val out = StringBuilder(folded.length + 2)
    for (c in folded) {
        val fold = SORT_FOLDS[c]
        when {
            fold != null -> out.append(fold)
            c == FINAL_SIGMA -> out.append('σ')
            c > '9' && c.isDigit() -> out.append('0' + Character.digit(c, 10))
            else -> out.append(c)
        }
    }
    return out.toString()
}

private const val FINAL_SIGMA = 'ς'

private val SORT_FOLDS = mapOf('ø' to "o", 'æ' to "ae", 'œ' to "oe", 'ł' to "l", 'đ' to "d")

/**
 * Case-insensitive, diacritic-insensitive, and runs of digits compare by
 * value so that "Track 2" sorts before "Track 10". Equal under that rule
 * falls back to the plain comparison, so the order stays total.
 */
fun naturalCompare(a: String, b: String): Int {
    val x = a.foldedForSorting()
    val y = b.foldedForSorting()
    var i = 0
    var j = 0
    while (i < x.length && j < y.length) {
        val cx = x[i]
        val cy = y[j]
        if (cx.isDigit() && cy.isDigit()) {
            var ei = i
            while (ei < x.length && x[ei].isDigit()) ei++
            var ej = j
            while (ej < y.length && y[ej].isDigit()) ej++
            val nx = x.substring(i, ei).trimStart('0')
            val ny = y.substring(j, ej).trimStart('0')
            if (nx.length != ny.length) return nx.length.compareTo(ny.length)
            val byValue = nx.compareTo(ny)
            if (byValue != 0) return byValue
            i = ei
            j = ej
        } else {
            if (cx != cy) return cx.compareTo(cy)
            i++
            j++
        }
    }
    val byLength = (x.length - i).compareTo(y.length - j)
    return if (byLength != 0) byLength else a.compareTo(b)
}
