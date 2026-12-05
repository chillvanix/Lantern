//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.agent

import kotlin.test.Test
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/** The agent's decision to run, which the native agent asks for once per process. */
class LanternAgentTest {
    /** An app built without Lantern: its class loader knows nothing but the platform's classes. */
    private val appWithoutLantern = object : ClassLoader(null) {}

    /** An app built with the SDK: the test's own class path has :lantern on it. */
    private val appWithTheSdk = checkNotNull(LanternAgentTest::class.java.classLoader)

    /** An app built with lantern-no-op: it has `Lantern`, but not the SDK's runtime. */
    private val appWithTheNoOpArtifact = object : ClassLoader(null) {
        override fun loadClass(name: String): Class<*> =
            if (name == "dev.lantern.android.Lantern") Any::class.java else throw ClassNotFoundException(name)
    }

    @Test
    fun runsInAnAppWithoutLantern() {
        assertTrue(LanternAgent.attach(appWithoutLantern))
    }

    @Test
    fun theEmbeddedSdkWins() {
        assertFalse(LanternAgent.attach(appWithTheSdk))
    }

    @Test
    fun theNoOpArtifactDoesNotCountAsTheSdk() {
        assertTrue(LanternAgent.attach(appWithTheNoOpArtifact))
    }

    @Test
    fun aClassLoaderThatFailsKeepsTheAgentOffWithoutThrowing() {
        val broken = object : ClassLoader(null) {
            override fun loadClass(name: String): Class<*> = throw LinkageError("broken app")
        }

        assertFalse(LanternAgent.attach(broken))
    }

    @Test
    fun aHookNeverThrowsIntoTheApp() {
        LanternAgent.okHttpClientBuilding(Any())
    }
}
