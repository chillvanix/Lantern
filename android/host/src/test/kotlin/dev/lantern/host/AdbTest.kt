//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.host

import java.io.IOException
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.time.Duration

class AdbTest {
    /** Answers each adb command with canned output, and records what was asked. */
    private class FakeRunner(private val outputs: Map<String, CommandResult>) : CommandRunner {
        val commands = mutableListOf<String>()

        override fun run(command: List<String>, timeout: Duration): CommandResult {
            val line = command.drop(1).joinToString(" ")
            commands += line
            return outputs[line] ?: CommandResult(1, "", "unexpected: $line")
        }
    }

    private fun ok(output: String) = CommandResult(0, output, "")

    /** Lines as an API 36 emulator prints them, with a Lantern app among other apps' sockets. */
    private val procNetUnix = """
        Num       RefCount Protocol Flags    Type St Inode Path
        0000000000000000: 00000003 00000000 00000000 0005 03 11163 /dev/socket/adbd
        0000000000000000: 00000002 00000000 00010000 0001 01 16576 @stetho_com.google.android.apps.messaging_devtools_remote
        0000000000000000: 00000002 00000000 00010000 0001 01 51234 @lantern_coffee.brew_android_12345
        0000000000000000: 00000003 00000000 00000000 0001 03 51240 @lantern_coffee.brew_android_12345
        0000000000000000: 00000002 00000000 00010000 0001 01 51299 @lantern_dev.lantern.demo_877
        0000000000000000: 00000002 00000000 00010000 0001 01 51300 @lantern_not_a_pid_x
        0000000000000000: 00000002 00000000 00010000 0001 01 51301 /data/local/tmp/lantern_file_1
    """.trimIndent()

    @Test
    fun findsListeningLanternSocketsOnly() {
        assertEquals(
            listOf(
                AndroidAppSocket("lantern_coffee.brew_android_12345", packageName = "coffee.brew_android", pid = 12345),
                AndroidAppSocket("lantern_dev.lantern.demo_877", packageName = "dev.lantern.demo", pid = 877),
            ),
            AndroidSocketTable.lanternSockets(procNetUnix),
        )
    }

    @Test
    fun listsOnlyDevicesThatAreReady() {
        val runner = FakeRunner(mapOf("devices" to ok("List of devices attached\nemulator-5554\tdevice\nR58M\tunauthorized\n\n")))
        assertEquals(listOf(AdbDevice("emulator-5554")), Adb("adb", runner).devices())
    }

    @Test
    fun forwardsToTheAbstractSocketAndReturnsThePort() {
        val socket = AndroidAppSocket("lantern_dev.lantern.demo_877", "dev.lantern.demo", 877)
        val runner = FakeRunner(
            mapOf(
                "-s emulator-5554 forward tcp:0 localabstract:lantern_dev.lantern.demo_877" to ok("50123\n"),
                "-s emulator-5554 forward --remove tcp:50123" to ok(""),
            ),
        )
        val adb = Adb("adb", runner)

        val port = adb.forward("emulator-5554", socket)
        adb.removeForward("emulator-5554", port)

        assertEquals(50123, port)
        assertEquals(2, runner.commands.size)
    }

    @Test
    fun aFailingCommandIsAnError() {
        assertFailsWith<IOException> { Adb("adb", FakeRunner(emptyMap())).devices() }
    }

    @Test
    fun adbIsTakenFromTheAndroidSdkWhenThereIsOne() {
        assertEquals("adb", Adb.locate(environment = mapOf("ANDROID_HOME" to "/nonexistent")).removeSuffix(".exe"))
    }
}
