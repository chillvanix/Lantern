//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.host.agent

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

class PackageFactsTest {
    @Test
    fun readsTheFlagsAndAbiOfThePackageItself() {
        assertEquals(PackageFacts(isDebuggable = true, primaryAbi = "arm64-v8a"), PackageFacts.parse(dump(), PACKAGE))
    }

    @Test
    fun anAppWithoutTheDebuggableFlagIsNotDebuggable() {
        val dump = dump(flags = "[ HAS_CODE ALLOW_CLEAR_USER_DATA ALLOW_BACKUP ]")
        assertEquals(false, PackageFacts.parse(dump, PACKAGE)?.isDebuggable)
    }

    @Test
    fun anAppWithoutNativeCodeHasNoAbiOfItsOwn() {
        assertNull(PackageFacts.parse(dump(abi = "null"), PACKAGE)?.primaryAbi)
    }

    @Test
    fun anUnknownPackageIsNotInstalled() {
        assertNull(PackageFacts.parse("Unable to find package: $PACKAGE\n", PACKAGE))
    }

    @Test
    fun linesBeforeThePackagesHeaderAreNotItsOwn() {
        val dump = "Shared users:\n  pkgFlags=[ DEBUGGABLE ]\n" + dump(flags = "[ HAS_CODE ]")
        assertEquals(false, PackageFacts.parse(dump, PACKAGE)?.isDebuggable)
    }

    /** The parts of `dumpsys package` the agent reads, as an API 36 emulator prints them. */
    private fun dump(flags: String = "[ DEBUGGABLE HAS_CODE ALLOW_CLEAR_USER_DATA ALLOW_BACKUP ]", abi: String = "arm64-v8a") = """
        Activity Resolver Table:
          Non-Data Actions:
              android.intent.action.MAIN:
                5c3d0b1 $PACKAGE/.MainActivity filter 9c1a2f
        Packages:
          Package [$PACKAGE] (5536341):
            appId=10251
            primaryCpuAbi=$abi
            secondaryCpuAbi=null
            flags=$flags
            pkgFlags=$flags
            User 0: ceDataInode=369390 installed=true hidden=false
              dataDir=/data/user/0/$PACKAGE
    """.trimIndent()

    private companion object {
        const val PACKAGE = "dev.lantern.demo.nosdk"
    }
}
