//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.runtime

import dev.lantern.protocol.AppChannel
import dev.lantern.protocol.AppDeviceMessage
import dev.lantern.protocol.Envelope
import dev.lantern.protocol.LanternService
import dev.lantern.protocol.LogsChannel
import dev.lantern.protocol.LogsDeviceMessage
import dev.lantern.protocol.LogsHostMessage
import dev.lantern.protocol.PluginId
import java.io.IOException
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertIs
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlin.time.Duration.Companion.milliseconds
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.io.bytestring.ByteString

/** The real runtime over loopback TCP: the handshake and delivery rules of docs/protocol.md §6. */
class LanternRuntimeTest {
    private val plugin = RecordingPlugin()
    private val server = TcpPeerServer(port = 0)
    private val describer = AppDescriber { plugins, capabilities -> testAppInfo.copy(plugins = plugins, capabilities = capabilities) }
    private val runtime = LanternRuntime(
        openServer = { server },
        describer = describer,
        plugins = listOf(plugin),
        helloTimeout = 500.milliseconds,
    )
    private val hostScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    init {
        runtime.start()
    }

    @AfterTest
    fun tearDown() {
        runtime.stop()
        hostScope.cancel()
    }

    private fun host() = TestHost(server.port, hostScope)

    @Test
    fun aCompatibleHostGetsTheAppThenThePluginStateThenLiveUpdates() = runBlocking<Unit> {
        val host = host()
        host.hello()

        val hello = AppChannel.decodeDevice(host.next())
        assertIs<AppDeviceMessage.Hello>(hello)
        assertEquals(listOf(PluginId.Logs), hello.appInfo.plugins)
        assertEquals(listOf("test.capability"), hello.appInfo.capabilities)

        // The plugin broadcast "live" before it sent "history": the host still sees history first.
        assertIs<LogsDeviceMessage.History>(LogsChannel.decodeDevice(host.next()))
        assertIs<LogsDeviceMessage.Append>(LogsChannel.decodeDevice(host.next()))
    }

    @Test
    fun anIncompatibleHostIsToldWhichSideToUpdateAndDisconnected() = runBlocking<Unit> {
        val host = host()
        host.hello(protocolVersion = LanternService.PROTOCOL_VERSION - 1)

        val reply = AppChannel.decodeDevice(host.next())
        assertIs<AppDeviceMessage.Incompatible>(reply)
        assertEquals(LanternService.PROTOCOL_VERSION, reply.incompatibility.appProtocolVersion)
        assertEquals(LanternService.PROTOCOL_VERSION - 1, reply.incompatibility.hostProtocolVersion)
        host.awaitClosed()
        assertTrue("connect" !in plugin.events)
    }

    @Test
    fun theAppSaysNothingBeforeAHelloAndDropsASilentConnection() = runBlocking<Unit> {
        val host = host()
        host.connection.send(LogsChannel.encodeHost(LogsHostMessage.Clear))

        assertNull(host.nextOrNull(300.milliseconds))
        host.awaitClosed()
        assertTrue(plugin.events.none { it.startsWith("receive") })
    }

    @Test
    fun pluginsReceiveTheirFramesOnlyAfterTheHandshake() = runBlocking<Unit> {
        val host = host()
        host.hello()
        repeat(3) { host.next() }
        host.connection.send(LogsChannel.encodeHost(LogsHostMessage.Clear))
        host.connection.send(Envelope(PluginId("unknown"), ByteString())) // Ignored, the connection stays.

        eventually { "receive ${LogsHostMessage.Clear}" in plugin.events }
        assertTrue(host.connection.isOpen)
    }

    @Test
    fun aFrameOverTheHostLimitClosesTheConnection() = runBlocking<Unit> {
        val host = host()
        host.hello()
        repeat(3) { host.next() }
        try {
            host.connection.send(Envelope(PluginId.Logs, ByteString(ByteArray(1024 * 1024 + 1))))
        } catch (_: IOException) {
            // The app may close as soon as it has read the frame's length, before the rest is written.
        }
        host.awaitClosed()
        eventually { "disconnect isLast=true" in plugin.events }
    }

    @Test
    fun theLastHostLeavingIsReportedAsTheLast() = runBlocking<Unit> {
        val first = host().apply { hello() }
        val second = host().apply { hello() }
        repeat(3) { first.next() }
        repeat(3) { second.next() }

        first.connection.close()
        eventually { "disconnect isLast=false" in plugin.events }
        second.connection.close()
        eventually { "disconnect isLast=true" in plugin.events }
    }

    @Test
    fun stoppingDisconnectsHostsAndDeactivatesPlugins() = runBlocking<Unit> {
        val host = host()
        host.hello()
        host.next()

        runtime.stop()
        host.awaitClosed()
        eventually { "deactivate" in plugin.events }
        assertEquals("activate", plugin.events.first())
    }

    /** Polls [condition]: the runtime reacts on its own coroutines. */
    private suspend fun eventually(condition: () -> Boolean) {
        withTimeout(5.seconds) {
            while (!condition()) delay(10)
        }
    }
}
