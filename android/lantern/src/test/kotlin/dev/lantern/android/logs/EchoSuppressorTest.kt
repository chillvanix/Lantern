//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.logs

import android.util.Log
import kotlin.test.Test
import kotlin.test.assertFalse
import kotlin.test.assertTrue
import kotlin.time.Duration.Companion.seconds
import kotlin.time.Instant

/** Logcat's copy of a line the SDK captured itself is recognised once, and nothing else is. */
class EchoSuppressorTest {
    private val echoes = EchoSuppressor(window = 2.seconds, capacity = 3)

    @Test
    fun theCopyOfAnExpectedLineIsAnEcho() {
        expect("Card declined", millis = 1_000)

        assertTrue(echoes.isEcho(logcatRecord("Card declined", millis = 1_005)))
    }

    @Test
    fun eachExpectedLineAbsorbsOneCopy() {
        expect("Tap", millis = 1_000)

        assertTrue(echoes.isEcho(logcatRecord("Tap", millis = 1_001)))
        assertFalse(echoes.isEcho(logcatRecord("Tap", millis = 1_002)), "the app logged it a second time itself")
    }

    @Test
    fun aLineWithAnotherTagOrPriorityIsNotAnEcho() {
        expect("Card declined", millis = 1_000)

        assertFalse(echoes.isEcho(logcatRecord("Card declined", millis = 1_000, tag = "Payments")))
        assertFalse(echoes.isEcho(logcatRecord("Card declined", millis = 1_000, priority = Log.ERROR)))
    }

    @Test
    fun aLineMoreThanTheWindowApartIsNotAnEcho() {
        expect("Card declined", millis = 1_000)

        assertFalse(echoes.isEcho(logcatRecord("Card declined", millis = 3_500)))
    }

    /** Times are when the lines were logged, so a reader catching up later still matches them. */
    @Test
    fun aReaderRunningBehindStillRecognisesEchoes() {
        expect("first", millis = 1_000)
        expect("second", millis = 9_000)

        assertTrue(echoes.isEcho(logcatRecord("first", millis = 1_000)))
        assertTrue(echoes.isEcho(logcatRecord("second", millis = 9_000)))
    }

    /** `DebugTree` splits long messages at newlines, and the pieces arrive in order. */
    @Test
    fun theSplitPiecesOfALongLineAreAllEchoes() {
        expect("first half\nsecond half", millis = 1_000)

        assertTrue(echoes.isEcho(logcatRecord("first half", millis = 1_000)))
        assertTrue(echoes.isEcho(logcatRecord("second half", millis = 1_000)))
        assertFalse(echoes.isEcho(logcatRecord("second half", millis = 1_000)))
    }

    /** liblog cuts a message at about 4 KB: what Logcat shows is the start of it. */
    @Test
    fun aTruncatedCopyIsAnEcho() {
        val long = "x".repeat(5_000)
        expect(long, millis = 1_000)

        assertTrue(echoes.isEcho(logcatRecord(long.take(4_068), millis = 1_000)))
    }

    @Test
    fun keepsOnlyTheNewestExpectations() {
        for (index in 1..4) expect("line $index", millis = 1_000)

        assertFalse(echoes.isEcho(logcatRecord("line 1", millis = 1_000)), "the oldest was dropped")
        assertTrue(echoes.isEcho(logcatRecord("line 4", millis = 1_000)))
    }

    private fun expect(message: String, millis: Long) {
        echoes.expect(Log.INFO, "Menu", message, Instant.fromEpochMilliseconds(millis))
    }
}
