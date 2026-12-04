//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.runtime

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class PeerPolicyTest {
    @Test
    fun onlyAdbAndTheAppItselfMayConnect() {
        val policy = PeerPolicy(appUid = 10_123)
        assertTrue(policy.allows(PeerPolicy.SHELL_UID))
        assertTrue(policy.allows(PeerPolicy.ROOT_UID))
        assertTrue(policy.allows(10_123))
        assertFalse(policy.allows(10_124), "another app")
        assertFalse(policy.allows(1000), "system")
    }
}
