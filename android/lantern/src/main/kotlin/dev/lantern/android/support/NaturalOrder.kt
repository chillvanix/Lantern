//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.support

import java.text.Collator
import java.util.Locale

/**
 * Orders names the way Finder does, and the way Swift's `localizedStandardCompare` orders
 * them on Apple platforms, so the Android SDK sorts keys and files exactly like the iOS one:
 * case doesn't matter, letters follow the locale's alphabet, and runs of digits compare as
 * numbers — `photo2` before `photo10`.
 *
 * Names that differ only in case or in leading zeros still get a fixed order (by their
 * plain text), so a sort is the same every time.
 *
 * Not thread-safe ([Collator] isn't): make one per sort.
 */
internal class NaturalOrder(locale: Locale = Locale.getDefault()) : Comparator<String> {
    private val collator = Collator.getInstance(locale).apply { strength = Collator.SECONDARY }

    override fun compare(left: String, right: String): Int {
        val leftRuns = runs(left)
        val rightRuns = runs(right)
        for (index in 0 until minOf(leftRuns.size, rightRuns.size)) {
            val result = compareRuns(leftRuns[index], rightRuns[index])
            if (result != 0) return result
        }
        return leftRuns.size.compareTo(rightRuns.size).takeIf { it != 0 } ?: left.compareTo(right)
    }

    private fun compareRuns(left: String, right: String): Int {
        val bothNumbers = left.first().isAsciiDigit() && right.first().isAsciiDigit()
        return if (bothNumbers) compareNumbers(left, right) else collator.compare(left, right)
    }

    /** Compares digit runs of any length as numbers, without parsing them into a type that could overflow. */
    private fun compareNumbers(left: String, right: String): Int {
        val leftDigits = left.trimStart('0')
        val rightDigits = right.trimStart('0')
        return leftDigits.length.compareTo(rightDigits.length).takeIf { it != 0 } ?: leftDigits.compareTo(rightDigits)
    }

    /** Splits [text] into alternating runs of ASCII digits and of everything else. */
    private fun runs(text: String): List<String> {
        val runs = mutableListOf<String>()
        var start = 0
        for (index in 1..text.length) {
            val isBoundary = index == text.length || text[index].isAsciiDigit() != text[index - 1].isAsciiDigit()
            if (isBoundary) {
                runs += text.substring(start, index)
                start = index
            }
        }
        return runs
    }

    private fun Char.isAsciiDigit(): Boolean = this in '0'..'9'
}
