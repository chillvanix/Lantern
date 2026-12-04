//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.support

import java.util.Locale
import kotlin.test.Test
import kotlin.test.assertEquals

class NaturalOrderTest {
    private fun sorted(vararg names: String) = names.sortedWith(NaturalOrder(Locale.US))

    @Test
    fun numbersCompareByValue() {
        assertEquals(listOf("photo1", "photo2", "photo10", "photo100"), sorted("photo100", "photo10", "photo2", "photo1"))
    }

    @Test
    fun caseDoesntDecideTheOrder() {
        assertEquals(listOf("apple", "Banana", "cherry"), sorted("cherry", "Banana", "apple"))
    }

    @Test
    fun numbersLongerThanALongStillCompare() {
        val huge = "9".repeat(30)
        assertEquals(listOf("v2", "v$huge"), sorted("v$huge", "v2"))
    }

    @Test
    fun aPrefixComesFirst() {
        assertEquals(listOf("", "a", "a1", "ab"), sorted("ab", "a1", "a", ""))
    }

    @Test
    fun namesThatDifferOnlyInCaseOrZerosHaveAFixedOrder() {
        assertEquals(sorted("File", "file", "a01", "a1"), sorted("file", "File", "a1", "a01"))
    }
}
