//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.host.agent

import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith

class AgentBundleTest {
    private val directory = Files.createTempDirectory("agent-bundle-test").toFile()

    @AfterTest
    fun removeFiles() {
        directory.deleteRecursively()
    }

    @Test
    fun listsTheAbisItHasANativeAgentFor() {
        val bundle = AgentBundle(bundle("lib/arm64-v8a/liblantern_agent.so", "lib/x86/liblantern_agent.so", "lib/x86/libother.so", "classes.dex"))

        assertEquals(setOf("arm64-v8a", "x86"), bundle.abis)
    }

    @Test
    fun extractsTheNativeAgentForAnAbi() {
        val bundle = AgentBundle(bundle("lib/arm64-v8a/liblantern_agent.so", "lib/x86/liblantern_agent.so"))

        val library = bundle.extractNativeAgent("x86", directory)

        assertEquals(AgentBundle.NATIVE_AGENT, library.name)
        assertEquals("lib/x86/liblantern_agent.so", library.readText())
    }

    @Test
    fun anAbiWithoutAnAgentIsAnError() {
        val bundle = AgentBundle(bundle("lib/arm64-v8a/liblantern_agent.so"))

        assertFailsWith<IOException> { bundle.extractNativeAgent("x86_64", directory) }
    }

    @Test
    fun aMissingBundleSaysHowToBuildIt() {
        val failure = assertFailsWith<IllegalArgumentException> { AgentBundle(File(directory, "missing.apk")) }
        assertEquals("No agent bundle at ${File(directory, "missing.apk")}; build it with ./gradlew :agent:agentBundle", failure.message)
    }

    /** A zip with an entry per name, each holding its own name. */
    private fun bundle(vararg entries: String): File {
        val file = File(directory, "bundle-${entries.size}.apk")
        ZipOutputStream(file.outputStream()).use { zip ->
            for (name in entries) {
                zip.putNextEntry(ZipEntry(name))
                zip.write(name.toByteArray())
            }
        }
        return file
    }
}
