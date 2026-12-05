//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.host

import dev.lantern.host.DemoDevice.Companion.DEMO_PACKAGE
import dev.lantern.protocol.AppCapability
import dev.lantern.protocol.AppInfo
import dev.lantern.protocol.LogEntry
import dev.lantern.protocol.LogsChannel
import dev.lantern.protocol.LogsDeviceMessage
import dev.lantern.protocol.PluginId
import dev.lantern.protocol.PushChannel
import dev.lantern.protocol.PushDelivery
import dev.lantern.protocol.PushDeliveryResult
import dev.lantern.protocol.PushDeviceMessage
import dev.lantern.protocol.PushHostMessage
import dev.lantern.transport.WireConnection
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertIs
import kotlin.test.assertNotNull
import kotlin.uuid.Uuid
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.withTimeoutOrNull

/**
 * The demo app's logs and push, from this machine over adb as the Mac and Windows hosts see
 * them: a push the host sends reaches Brew's `FirebaseMessagingService`, which logs through
 * `Lantern.log`, Timber and Logcat — and each of those lines reaches the host once.
 */
class AndroidDeviceLogsAndPushTest {
    private val device = DemoDevice()
    private lateinit var connection: WireConnection
    private lateinit var appInfo: AppInfo

    @BeforeTest
    fun connectToTheDemo() = runBlocking<Unit> {
        device.installDebugDemo()
        device.adb.run("-s", device.serial, "shell", "pm", "grant", DEMO_PACKAGE, "android.permission.POST_NOTIFICATIONS")
        connection = device.connect(device.launchAndFindSocket())
        appInfo = assertIs<HandshakeResult.Connected>(HostHandshake.perform(connection, hostName = "Lantern device test")).appInfo
    }

    @AfterTest
    fun disconnect() {
        connection.close()
        device.close()
    }

    /** The order hosts list their tools in, the same as an iOS app's. */
    @Test
    fun theDemoOffersEveryInspectorAndDelivery() {
        assertEquals(listOf(PluginId.Defaults, PluginId.Network, PluginId.Logs, PluginId.Files, PluginId.Push), appInfo.plugins)
        assertEquals(listOf(AppCapability.RESPONSE_MOCKS, AppCapability.PUSH_DELIVERY), appInfo.capabilities)
    }

    @Test
    fun aPushReachesTheAppsMessagingServiceAndItsLogLinesReachTheHost() = runBlocking<Unit> {
        val id = Uuid.random()
        val marker = "device-test-$id"
        connection.send(PushChannel.encodeHost(PushHostMessage.Deliver(PushDelivery(id, """{"data":{"sync":"$marker"}}"""))))

        val lines = mutableMapOf<Uuid, LogEntry>()
        var outcome: PushDeliveryResult.Outcome? = null
        suspend fun readUntil(isDone: () -> Boolean) = connection.incoming.first { envelope ->
            when (envelope.plugin) {
                PluginId.Push -> (PushChannel.decodeDevice(envelope) as? PushDeviceMessage.Delivery)
                    ?.takeIf { it.result.id == id }?.let { outcome = it.result.outcome }
                PluginId.Logs -> entries(LogsChannel.decodeDevice(envelope))
                    .filter { marker in it.message }
                    .forEach { lines[it.id] = it } // by id, as hosts merge history and appends
                else -> Unit
            }
            isDone()
        }

        // Brew logs the push twice: with Lantern.log (its data), and with Timber ("syncing <marker>").
        withTimeout(20_000) { readUntil { outcome != null && lines.size >= 2 } }
        // Timber's DebugTree and Lantern.log write to Logcat too; those copies must not arrive.
        withTimeoutOrNull(3_000) { readUntil { false } }

        assertEquals(PushDeliveryResult.Outcome.MessagingService("dev.lantern.demo.BrewMessagingService"), outcome)
        assertEquals(
            setOf(LogEntry.Origin.Lantern to "Push", LogEntry.Origin.Timber to "Push"),
            lines.values.map { it.origin to it.category }.toSet(),
        )
        assertNotNull(lines.values.single { it.origin == LogEntry.Origin.Timber }.location, "Timber lines carry their call site")
    }

    private fun entries(message: LogsDeviceMessage): List<LogEntry> = when (message) {
        is LogsDeviceMessage.History -> message.entries
        is LogsDeviceMessage.Append -> message.entries
        LogsDeviceMessage.Cleared -> emptyList()
    }
}
