//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.runtime

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/** The pure parts of the app description; the rest is checked on a device. */
class AndroidAppDescriberTest {
    @Test
    fun theSystemVersionNamesTheReleaseAndTheApiLevel() {
        assertEquals("16 (API 36)", AndroidAppDescriber.systemVersion("16", 36))
    }

    @Test
    fun emulatorsAreRecognisedByTheirBuildProperties() {
        assertTrue(AndroidAppDescriber.isEmulator("google/sdk_gphone64_arm64/emu64a:16/…", "ranchu", "sdk_gphone64_arm64"))
        assertFalse(AndroidAppDescriber.isEmulator("google/husky/husky:16/…", "husky", "husky"))
    }
}
