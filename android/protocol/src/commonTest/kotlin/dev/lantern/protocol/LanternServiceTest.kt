//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.protocol

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class LanternServiceTest {
    @Test
    fun anAndroidSocketIsNamedAfterThePackageAndPid() {
        assertEquals("lantern_coffee.brew.android_12345", LanternService.androidSocketName("coffee.brew.android", 12345))
    }

    @Test
    fun aLongPackageIsShortenedFromTheStart() {
        val name = LanternService.androidSocketName("com." + "a".repeat(200) + ".app", 7)
        assertEquals(LanternService.ANDROID_SOCKET_NAME_MAXIMUM_LENGTH, name.length)
        assertTrue(name.startsWith("lantern_a"))
        assertTrue(name.endsWith("a.app_7"))
    }

    @Test
    fun chunksStayWithinTheBudget() {
        val chunks = listOf(4L, 4L, 4L, 10L, 1L).chunkedByBudget(budget = 8) { it }
        assertEquals(listOf(listOf(4L, 4L), listOf(4L), listOf(10L), listOf(1L)), chunks)
        assertEquals(emptyList(), emptyList<Long>().chunkedByBudget(budget = 8) { it })
    }
}
