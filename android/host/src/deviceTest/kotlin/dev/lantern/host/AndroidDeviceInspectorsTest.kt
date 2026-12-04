//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.host

import dev.lantern.host.DemoDevice.Companion.DEMO_PACKAGE
import dev.lantern.protocol.DefaultsChannel
import dev.lantern.protocol.DefaultsDeviceMessage
import dev.lantern.protocol.DefaultsHostMessage
import dev.lantern.protocol.FilesChannel
import dev.lantern.protocol.FilesDeviceMessage
import dev.lantern.protocol.FilesHostMessage
import dev.lantern.protocol.PlistValue
import dev.lantern.protocol.PluginId
import dev.lantern.transport.WireConnection
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertContains
import kotlin.test.assertEquals
import kotlin.test.assertIs
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout

/**
 * The demo app's preferences and files, inspected from this machine over adb the way the Mac
 * and Windows hosts do it — including the DataStore the demo registers with Lantern.
 */
class AndroidDeviceInspectorsTest {
    private val device = DemoDevice()
    private lateinit var connection: WireConnection

    @BeforeTest
    fun connectToTheDemo() = runBlocking<Unit> {
        device.installDebugDemo()
        connection = device.connect(device.launchAndFindSocket())
        assertIs<HandshakeResult.Connected>(HostHandshake.perform(connection, hostName = "Lantern device test"))
    }

    @AfterTest
    fun disconnect() {
        connection.close()
        device.close()
    }

    @Test
    fun aHostEditsTheRegisteredDataStoreWithItsType() = runBlocking<Unit> {
        val suite = "datastore/brew_settings"

        connection.send(DefaultsChannel.encodeHost(DefaultsHostMessage.Set("waterTemperature", PlistValue.Float(93.5f), suite)))

        val snapshot = nextDefaults { it is DefaultsDeviceMessage.Snapshot && it.snapshot.suite == suite }
        val entry = assertIs<DefaultsDeviceMessage.Snapshot>(snapshot).snapshot.entries.single { it.key == "waterTemperature" }
        assertEquals(PlistValue.Float(93.5f), entry.value)
        assertContains(snapshot.snapshot.availableSuites, suite)
    }

    @Test
    fun anUnregisteredDataStoreIsReadOnly() = runBlocking<Unit> {
        connection.send(DefaultsChannel.encodeHost(DefaultsHostMessage.Set("origins", PlistValue.String("Peru"), "datastore/brew_cache")))

        val failure = assertIs<DefaultsDeviceMessage.Failure>(nextDefaults { it is DefaultsDeviceMessage.Failure })
        assertContains(failure.message, "read-only")
    }

    @Test
    fun aHostReadsAFileTheAppWrote() = runBlocking<Unit> {
        device.adb.run("-s", device.serial, "shell", "run-as", DEMO_PACKAGE, "sh", "-c", "'echo brewed > files/device-test.txt'")

        connection.send(FilesChannel.encodeHost(FilesHostMessage.Read("files/device-test.txt")))

        val contents = assertIs<FilesDeviceMessage.Contents>(nextFiles { it is FilesDeviceMessage.Contents }).contents
        assertEquals("brewed\n", contents.data.toByteArray().decodeToString())
    }

    @Test
    fun aHostCantLeaveTheSandbox() = runBlocking<Unit> {
        connection.send(FilesChannel.encodeHost(FilesHostMessage.Read("../../../system/etc/hosts")))

        val failure = assertIs<FilesDeviceMessage.Failure>(nextFiles { it is FilesDeviceMessage.Failure })
        assertEquals("That path is outside the app's sandbox.", failure.message)
    }

    private suspend fun nextDefaults(matching: (DefaultsDeviceMessage) -> Boolean): DefaultsDeviceMessage = withTimeout(10_000) {
        val envelope = connection.incoming.first { it.plugin == PluginId.Defaults && matching(DefaultsChannel.decodeDevice(it)) }
        DefaultsChannel.decodeDevice(envelope)
    }

    private suspend fun nextFiles(matching: (FilesDeviceMessage) -> Boolean): FilesDeviceMessage = withTimeout(10_000) {
        val envelope = connection.incoming.first { it.plugin == PluginId.Files && matching(FilesChannel.decodeDevice(it)) }
        FilesChannel.decodeDevice(envelope)
    }
}
