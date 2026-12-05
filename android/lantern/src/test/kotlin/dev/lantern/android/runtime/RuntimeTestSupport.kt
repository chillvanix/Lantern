//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.runtime

import dev.lantern.protocol.AppChannel
import dev.lantern.protocol.AppHostMessage
import dev.lantern.protocol.AppInfo
import dev.lantern.protocol.Envelope
import dev.lantern.protocol.LanternService
import dev.lantern.protocol.LogEntry
import dev.lantern.protocol.LogLevel
import dev.lantern.protocol.LogsChannel
import dev.lantern.protocol.LogsDeviceMessage
import dev.lantern.protocol.Platform
import dev.lantern.protocol.PluginId
import dev.lantern.transport.TcpWireSocket
import dev.lantern.transport.WireConnection
import dev.lantern.transport.WireSocket
import java.net.InetAddress
import java.net.ServerSocket
import java.io.IOException
import java.util.Collections
import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds
import kotlin.time.Instant
import kotlin.uuid.Uuid
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.withTimeoutOrNull

/**
 * The runtime's platform edge replaced by a loopback TCP server, so the real runtime — its
 * handshake, ordering and lifetimes — runs in a JVM test. Only [LocalSocketServer] differs on
 * a device, and the device tests cover it.
 */
internal class TcpPeerServer(port: Int) : PeerServer {
    private val server = ServerSocket(port, 50, InetAddress.getLoopbackAddress())

    val port: Int get() = server.localPort

    override fun accept(): WireSocket {
        val socket = server.accept()
        return object : WireSocket {
            override val input = socket.getInputStream()
            override val output = socket.getOutputStream()

            override fun close() = socket.close()
        }
    }

    override fun close() = server.close()
}

internal val testAppInfo = AppInfo(
    sessionId = Uuid.parse("00000000-0000-4000-8000-000000000001"), appName = "Test", bundleId = "dev.lantern.test",
    appVersion = "1.0", buildNumber = "1", deviceName = "JVM", deviceModel = "JVM", systemName = "Android",
    systemVersion = "16 (API 36)", isSimulator = true, launchDate = Instant.fromEpochMilliseconds(0), sandboxPath = "/data",
    sdkVersion = "0.5.0", protocolVersion = LanternService.PROTOCOL_VERSION, plugins = emptyList(), platform = Platform.Android,
)

internal fun logEntry(message: String) = LogEntry(
    id = Uuid.random(), date = Instant.fromEpochMilliseconds(0), level = LogLevel.Info, subsystem = "test", category = "test",
    message = message, origin = LogEntry.Origin.Lantern,
)

/** A plugin that records its lifecycle, and on connect sends a broadcast then the host's history. */
internal class RecordingPlugin(override val id: PluginId = PluginId.Logs) : DevicePlugin {
    val events: MutableList<String> = Collections.synchronizedList(mutableListOf())
    lateinit var hub: Hub

    override val capabilities: Set<String> = setOf("test.capability")

    override suspend fun activate(hub: Hub) {
        this.hub = hub
        events += "activate"
    }

    override suspend fun peerDidConnect(peer: PeerId) {
        events += "connect"
        // A live update that happens while this host still receives its initial state…
        hub.send(LogsChannel, LogsDeviceMessage.Append(listOf(logEntry("live"))))
        // …must reach it after that state.
        hub.send(LogsChannel, LogsDeviceMessage.History(listOf(logEntry("history"))), to = peer)
    }

    override suspend fun receive(envelope: Envelope, from: PeerId) {
        events += "receive ${LogsChannel.decodeHost(envelope)}"
    }

    override suspend fun peerDidDisconnect(peer: PeerId, isLast: Boolean) {
        events += "disconnect isLast=$isLast"
    }

    override suspend fun deactivate() {
        events += "deactivate"
    }
}

/** A minimal host: connects, and collects what the app sends. */
internal class TestHost(port: Int, scope: CoroutineScope) {
    val connection = WireConnection(TcpWireSocket.connect("127.0.0.1", port))
    private val received = Channel<Envelope>(Channel.UNLIMITED)

    /** Set once the app closed the connection. */
    val closed = Channel<Unit>(1)

    init {
        scope.launch(Dispatchers.IO) {
            try {
                connection.incoming.collect { received.send(it) }
            } catch (_: IOException) {
                // Closed by the test.
            } finally {
                closed.trySend(Unit)
            }
        }
    }

    suspend fun hello(protocolVersion: Int = LanternService.PROTOCOL_VERSION) {
        connection.send(AppChannel.encodeHost(AppHostMessage.Hello("Test host", protocolVersion)))
    }

    suspend fun next(timeout: Duration = 5.seconds): Envelope = withTimeout(timeout) { received.receive() }

    suspend fun nextOrNull(timeout: Duration): Envelope? = withTimeoutOrNull(timeout) { received.receive() }

    suspend fun awaitClosed(timeout: Duration = 5.seconds) = withTimeout(timeout) { closed.receive() }
}
