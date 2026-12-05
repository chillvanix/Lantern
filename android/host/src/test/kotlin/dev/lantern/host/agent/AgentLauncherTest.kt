//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.host.agent

import dev.lantern.host.Adb
import dev.lantern.host.CommandResult
import dev.lantern.host.CommandRunner
import java.io.File
import java.nio.file.Files
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue
import kotlin.time.Duration

/** [AgentLauncher] against a scripted device: the adb commands it runs, and when it refuses. */
class AgentLauncherTest {
    private val directory = Files.createTempDirectory("agent-launcher-test").toFile()
    private val bundle = AgentBundle(bundleFile(directory, abis = listOf("arm64-v8a", "x86_64")))

    @AfterTest
    fun removeFiles() {
        directory.deleteRecursively()
    }

    @Test
    fun relaunchingChecksInstallsAndStartsTheLauncherActivityWithTheAgent() {
        val device = FakeDevice()

        AgentLauncher(Adb("adb", device), bundle).relaunch(SERIAL, PACKAGE)

        val installDirectory = "$DATA_DIRECTORY/code_cache/lantern"
        assertEquals(
            listOf(
                "shell getprop ro.build.version.sdk",
                "shell dumpsys package $PACKAGE",
                "shell cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.LAUNCHER $PACKAGE",
                "push <native agent> /data/local/tmp/lantern-agent-$PACKAGE/liblantern_agent.so",
                "push ${bundle.file.path} /data/local/tmp/lantern-agent-$PACKAGE/lantern-agent.apk",
                "shell run-as $PACKAGE sh -c 'rm -rf code_cache/lantern && mkdir -p code_cache/lantern && " +
                    "cp /data/local/tmp/lantern-agent-$PACKAGE/liblantern_agent.so /data/local/tmp/lantern-agent-$PACKAGE/lantern-agent.apk code_cache/lantern/ && " +
                    "chmod 400 code_cache/lantern/liblantern_agent.so code_cache/lantern/lantern-agent.apk && pwd'",
                "shell rm -rf /data/local/tmp/lantern-agent-$PACKAGE",
                "shell am start -S -W --attach-agent-bind '$installDirectory/liblantern_agent.so=$installDirectory/lantern-agent.apk' -n '$PACKAGE/.MainActivity'",
            ),
            device.commands,
        )
    }

    @Test
    fun theNativeAgentPushedIsTheOneForTheAppsAbi() {
        val device = FakeDevice(abi = "x86_64")

        AgentLauncher(Adb("adb", device), bundle).relaunch(SERIAL, PACKAGE)

        assertEquals("x86_64 agent", device.pushedNativeAgent)
    }

    @Test
    fun anAppWithoutNativeCodeRunsAsTheDevicesAbi() {
        val device = FakeDevice(abi = null, deviceAbi = "x86_64")

        AgentLauncher(Adb("adb", device), bundle).relaunch(SERIAL, PACKAGE)

        assertEquals("x86_64 agent", device.pushedNativeAgent)
    }

    @Test
    fun anAppThatIsNotDebuggableIsRefusedBeforeAnythingChanges() {
        val device = FakeDevice(debuggable = false)

        val refusal = assertFailsWith<AgentException> { AgentLauncher(Adb("adb", device), bundle).relaunch(SERIAL, PACKAGE) }

        assertTrue(refusal.message!!.startsWith("$PACKAGE isn't debuggable."))
        assertTrue(device.commands.none { it.startsWith("push") || it.contains("am ") }, "nothing pushed or started")
    }

    @Test
    fun aDeviceOlderThanAndroid10IsRefused() {
        val refusal = assertFailsWith<AgentException> {
            AgentLauncher(Adb("adb", FakeDevice(apiLevel = 28)), bundle).relaunch(SERIAL, PACKAGE)
        }
        assertEquals("$SERIAL runs Android API 28; Lantern's agent needs Android 10 (API 29) or newer.", refusal.message)
    }

    @Test
    fun anAppThatIsNotInstalledIsRefused() {
        val refusal = assertFailsWith<AgentException> {
            AgentLauncher(Adb("adb", FakeDevice(installed = false)), bundle).relaunch(SERIAL, PACKAGE)
        }
        assertEquals("$PACKAGE isn't installed on $SERIAL.", refusal.message)
    }

    @Test
    fun anAbiTheBundleLacksIsRefused() {
        val refusal = assertFailsWith<AgentException> {
            AgentLauncher(Adb("adb", FakeDevice(abi = "riscv64")), bundle).relaunch(SERIAL, PACKAGE)
        }
        assertEquals("$PACKAGE runs as riscv64, and the agent bundle has no agent for it (only arm64-v8a, x86_64).", refusal.message)
    }

    @Test
    fun anErrorFromAmIsReported() {
        val device = FakeDevice(amStartOutput = "Starting: Intent { cmp=$PACKAGE/.MainActivity }\nError: Activity not started, unable to resolve Intent\n")

        val failure = assertFailsWith<AgentException> { AgentLauncher(Adb("adb", device), bundle).relaunch(SERIAL, PACKAGE) }

        assertEquals("Android couldn't start $PACKAGE: Activity not started, unable to resolve Intent", failure.message)
    }

    @Test
    fun attachingNeedsTheAppRunning() {
        val refusal = assertFailsWith<AgentException> {
            AgentLauncher(Adb("adb", FakeDevice(pid = null)), bundle).attach(SERIAL, PACKAGE)
        }
        assertEquals("$PACKAGE isn't running. Relaunch it with Lantern instead, or start it first.", refusal.message)
    }

    @Test
    fun attachingInstallsAndAttachesToTheRunningProcess() {
        val device = FakeDevice()

        AgentLauncher(Adb("adb", device), bundle).attach(SERIAL, PACKAGE)

        val installDirectory = "$DATA_DIRECTORY/code_cache/lantern"
        assertEquals(
            "shell am attach-agent $PACKAGE '$installDirectory/liblantern_agent.so=$installDirectory/lantern-agent.apk'",
            device.commands.last(),
        )
    }

    @Test
    fun listsTheDebuggableAppsTheDeviceReportsSorted() {
        val device = FakeDevice(debuggableApps = "dev.lantern.demo.nosdk\napp.granu\n")

        assertEquals(listOf("app.granu", "dev.lantern.demo.nosdk"), AgentLauncher(Adb("adb", device), bundle).debuggableApps(SERIAL))
    }

    @Test
    fun somethingThatIsNotAPackageNameNeverReachesTheShell() {
        val device = FakeDevice()

        assertFailsWith<IllegalArgumentException> { AgentLauncher(Adb("adb", device), bundle).relaunch(SERIAL, "x; reboot") }
        assertTrue(device.commands.isEmpty())
    }

    /**
     * A device with one app, answering the agent's adb commands the way an API 36 emulator
     * does. Records each command without `adb -s <serial>`, and a pushed native agent's
     * temporary path as `<native agent>`.
     */
    private class FakeDevice(
        val apiLevel: Int = 36,
        val installed: Boolean = true,
        val debuggable: Boolean = true,
        val abi: String? = "arm64-v8a",
        val deviceAbi: String = "arm64-v8a",
        val pid: Int? = 4242,
        val amStartOutput: String = "Status: ok\nLaunchState: COLD\nComplete\n",
        val debuggableApps: String = "",
    ) : CommandRunner {
        val commands = mutableListOf<String>()
        var pushedNativeAgent: String? = null

        override fun run(command: List<String>, timeout: Duration): CommandResult {
            val arguments = command.drop(3) // adb -s <serial>
            if (arguments.first() == "push") return push(File(arguments[1]), arguments[2])
            commands += arguments.joinToString(" ")
            val shell = arguments.drop(1).single()
            return when {
                shell == "getprop ro.build.version.sdk" -> ok("$apiLevel\n")
                shell == "getprop ro.product.cpu.abi" -> ok("$deviceAbi\n")
                shell == "dumpsys package $PACKAGE" -> ok(packageDump())
                shell.startsWith("cmd package resolve-activity") -> ok("priority=0 preferredOrder=0 match=0x108000\n$PACKAGE/.MainActivity\n")
                shell.startsWith("run-as $PACKAGE") -> ok("$DATA_DIRECTORY\n")
                shell.startsWith("pidof") -> ok(pid?.let { "$it\n" }.orEmpty())
                shell.startsWith("am start") -> ok(amStartOutput)
                shell.startsWith("for p in") -> ok(debuggableApps)
                else -> ok("")
            }
        }

        private fun push(local: File, remote: String): CommandResult {
            val isNativeAgent = local.name == AgentBundle.NATIVE_AGENT
            if (isNativeAgent) pushedNativeAgent = local.readText()
            commands += "push ${if (isNativeAgent) "<native agent>" else local.path} $remote"
            return ok("1 file pushed\n")
        }

        private fun packageDump(): String {
            if (!installed) return "Unable to find package: $PACKAGE\n"
            val flags = if (debuggable) "[ DEBUGGABLE HAS_CODE ]" else "[ HAS_CODE ]"
            return "Packages:\n  Package [$PACKAGE] (1):\n    primaryCpuAbi=${abi ?: "null"}\n    pkgFlags=$flags\n"
        }

        private fun ok(output: String) = CommandResult(0, output, "")
    }

    private companion object {
        const val SERIAL = "emulator-5554"
        const val PACKAGE = "dev.lantern.demo.nosdk"
        const val DATA_DIRECTORY = "/data/user/0/dev.lantern.demo.nosdk"

        /** A bundle as :agent lays it out, with a native agent per ABI whose bytes name the ABI. */
        fun bundleFile(directory: File, abis: List<String>): File {
            val file = File(directory, AgentBundle.FILE_NAME)
            ZipOutputStream(file.outputStream()).use { zip ->
                zip.putNextEntry(ZipEntry("classes.dex"))
                zip.write(byteArrayOf(0x64, 0x65, 0x78))
                for (abi in abis) {
                    zip.putNextEntry(ZipEntry("lib/$abi/${AgentBundle.NATIVE_AGENT}"))
                    zip.write("$abi agent".toByteArray())
                }
            }
            return file
        }
    }
}
