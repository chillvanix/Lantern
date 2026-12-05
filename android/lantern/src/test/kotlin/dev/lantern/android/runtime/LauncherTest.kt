//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.runtime

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertTrue

class LauncherTest {
    private class CountingRuntime : Startable {
        var starts = 0
        var stops = 0

        override fun start() {
            starts += 1
        }

        override fun stop() {
            stops += 1
        }
    }

    private val launcher = Launcher()

    @Test
    fun aNonDebuggableAppNeverGetsARuntime() {
        var made = 0
        val result = launcher.start(isDebuggable = false) { made += 1; CountingRuntime() }

        assertIs<StartResult.Refused>(result)
        assertEquals(0, made, "A refused start must not even build a runtime")
        assertFalse(launcher.isRunning)
    }

    @Test
    fun aDebuggableAppStartsOnce() {
        val runtime = CountingRuntime()
        assertEquals(StartResult.Started, launcher.start(isDebuggable = true) { runtime })
        assertEquals(StartResult.AlreadyRunning, launcher.start(isDebuggable = true) { CountingRuntime() })
        assertEquals(1, runtime.starts)
        assertTrue(launcher.isRunning)
    }

    @Test
    fun stoppingAllowsAFreshStart() {
        val first = CountingRuntime()
        val second = CountingRuntime()
        launcher.start(isDebuggable = true) { first }
        launcher.stop()
        launcher.start(isDebuggable = true) { second }

        assertEquals(1, first.stops)
        assertEquals(1, second.starts)
    }

    @Test
    fun theBuildGuardAcceptsOnlyDebuggableApps() {
        assertEquals(null, BuildGuard.decide(isDebuggable = true))
        assertIs<StartResult.Refused>(BuildGuard.decide(isDebuggable = false))
    }
}
