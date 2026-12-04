//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.runtime

import android.util.Log
import dev.lantern.android.Lantern
import dev.lantern.protocol.AppChannel
import dev.lantern.protocol.AppDeviceMessage
import dev.lantern.protocol.AppHostMessage
import dev.lantern.protocol.AppInfo
import dev.lantern.protocol.Envelope
import dev.lantern.protocol.FrameException
import dev.lantern.protocol.Handshake
import dev.lantern.protocol.Incompatibility
import dev.lantern.protocol.LanternService
import dev.lantern.protocol.PluginId
import dev.lantern.protocol.WireChannel
import dev.lantern.protocol.WireFrame
import dev.lantern.transport.WireConnection
import dev.lantern.transport.WireSocket
import java.io.Closeable
import java.io.IOException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicLong
import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineExceptionHandler
import kotlinx.coroutines.CoroutineName
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.SerializationException

/** Where the runtime listens: the abstract socket on Android, a loopback TCP port in tests. */
internal interface PeerServer : Closeable {
    /**
     * Blocks until a host connects and returns its socket.
     *
     * @throws IOException once the server is closed, which is how a blocked accept ends.
     */
    fun accept(): WireSocket
}

/** Says who the app is. Called once, on the first handshake and off the main thread. */
internal fun interface AppDescriber {
    fun describe(plugins: List<PluginId>, capabilities: List<String>): AppInfo
}

/**
 * Owns the listener, the connected hosts and the plugins: the Kotlin counterpart of the
 * Swift SDK's `LanternRuntime` actor, with the same handshake and delivery rules
 * (docs/protocol.md §6).
 *
 * **Concurrency.** Every piece of mutable state below is touched only on [confined], a
 * dispatcher that runs one coroutine at a time — what an actor is in Swift. Blocking I/O
 * leaves it ([WireConnection] reads and writes on `Dispatchers.IO`), so while one host is
 * being written to, the runtime keeps serving the others; state is re-read after every
 * suspension, as in an actor.
 *
 * **Lifetimes.** Everything runs in [scope]: the accept loop, one receive loop per
 * connection, and one hello timer per connection. [stop] closes the server and every
 * connection at once, which ends the blocking reads and accepts that cancellation alone
 * can't, then deactivates the plugins and cancels the scope. A runtime is started once;
 * the [Launcher] makes a new one for the next start.
 */
internal class LanternRuntime(
    private val openServer: () -> PeerServer,
    private val describer: AppDescriber,
    plugins: List<DevicePlugin>,
    private val helloTimeout: Duration = Handshake.appTimeout,
    private val rebindDelay: Duration = 2.seconds,
) : Startable {
    private val registry = PluginRegistry(plugins)
    private val confined = Dispatchers.Default.limitedParallelism(1, "Lantern")
    private val scope = CoroutineScope(
        SupervisorJob() + confined + CoroutineName("Lantern") +
            CoroutineExceptionHandler { _, error -> Log.e(Lantern.LOG_TAG, "Lantern runtime failure", error) },
    )
    private val hub = RuntimeHub()
    private val peerIds = AtomicLong()

    // Touched by stop() on the caller's thread, so they are thread-safe on their own.
    @Volatile private var isStopped = false

    @Volatile private var server: PeerServer? = null
    private var serveJob: Job? = null
    private val connections = ConcurrentHashMap<PeerId, WireConnection>()

    // Confined state.
    /** Connected but not yet introduced: port probes, hosts mid-handshake, strangers. */
    private val pending = mutableSetOf<PeerId>()

    /** Hosts that finished the handshake, in the order they did: the only ones that get data. */
    private val peers = LinkedHashMap<PeerId, WireConnection>()

    /** Hosts still receiving their initial state: broadcasts for them wait here. */
    private val syncing = mutableMapOf<PeerId, MutableList<Envelope>>()
    private var appInfo: AppInfo? = null

    override fun start() {
        serveJob = scope.launch {
            for (plugin in registry.all) plugin.safely("activate") { activate(hub) }
            serve()
        }
    }

    override fun stop() {
        isStopped = true
        serveJob?.cancel()
        // Synchronously: a start() right after must be able to bind the same socket name.
        server?.close()
        connections.values.forEach(WireConnection::close)
        scope.launch {
            // A connection accepted while the lines above ran is closed here; none can follow,
            // since accept() refuses once the runtime is stopped.
            connections.values.forEach(WireConnection::close)
            pending.clear()
            peers.clear()
            syncing.clear()
            for (plugin in registry.all) plugin.safely("deactivate") { deactivate() }
            scope.cancel()
        }
    }

    // MARK: - Listening

    /** Keeps the server up for as long as the runtime runs, binding again if it ever fails. */
    private suspend fun serve() {
        while (!isStopped) {
            val server = bind()
            if (server != null) {
                this.server = server
                // stop() may have run while binding; it couldn't close a server it didn't see.
                if (isStopped) {
                    server.close()
                    return
                }
                acceptAll(server)
            }
            delay(rebindDelay)
        }
    }

    private suspend fun bind(): PeerServer? = try {
        withContext(Dispatchers.IO) { openServer() }
    } catch (error: IOException) {
        Log.e(Lantern.LOG_TAG, "Lantern can't listen: ${error.message}")
        null
    }

    private suspend fun acceptAll(server: PeerServer) {
        try {
            while (true) accept(withContext(Dispatchers.IO) { server.accept() })
        } catch (error: IOException) {
            if (!isStopped) Log.w(Lantern.LOG_TAG, "Lantern stopped accepting hosts: ${error.message}")
        } finally {
            server.close()
            this.server = null
        }
    }

    // MARK: - Connections

    private fun accept(socket: WireSocket) {
        if (isStopped) {
            socket.close()
            return
        }
        val id = PeerId(peerIds.incrementAndGet())
        // Hosts only send small commands; anything bigger is a protocol violation.
        val connection = WireConnection(socket, maximumInboundLength = WireFrame.MAXIMUM_HOST_MESSAGE_LENGTH)
        connections[id] = connection
        pending += id
        scope.launch { receive(id, connection) }
        // No hello in time: a probe, or something that isn't Lantern.
        scope.launch {
            delay(helloTimeout)
            if (pending.remove(id)) connection.close()
        }
    }

    private suspend fun receive(id: PeerId, connection: WireConnection) {
        try {
            connection.incoming.collect { envelope -> handle(envelope, id, connection) }
        } catch (error: CancellationException) {
            throw error
        } catch (error: FrameException) {
            Log.w(Lantern.LOG_TAG, "Lantern closed a connection that sent a bad frame: ${error.message}")
        } catch (_: IOException) {
            // The host went away mid-frame; nothing to report.
        } finally {
            connection.close()
            withContext(NonCancellable) { didClose(id) }
        }
    }

    private suspend fun handle(envelope: Envelope, id: PeerId, connection: WireConnection) {
        when {
            envelope.plugin == PluginId.App -> handshake(envelope, id, connection)
            id in peers -> registry[envelope.plugin]?.safely("receive") { receive(envelope, id) }
            // Anything else from a host that hasn't introduced itself is ignored.
        }
    }

    private suspend fun didClose(id: PeerId) {
        connections.remove(id)
        pending.remove(id)
        syncing.remove(id)
        if (peers.remove(id) != null) {
            for (plugin in registry.all) {
                // Re-read after every call: a host may have connected meanwhile, and must not
                // lose its state to a stale "the last one is gone".
                plugin.safely("peerDidDisconnect") { peerDidDisconnect(id, isLast = peers.isEmpty()) }
            }
        }
    }

    // MARK: - Handshake

    private suspend fun handshake(envelope: Envelope, id: PeerId, connection: WireConnection) {
        if (id !in pending) return
        val hello = try {
            AppChannel.decodeHost(envelope) as? AppHostMessage.Hello
        } catch (_: SerializationException) {
            null
        } ?: return
        pending.remove(id)
        val info = appInfo ?: describeApp().also { appInfo = it }

        if (!Handshake.isCompatible(host = hello.protocolVersion, app = LanternService.PROTOCOL_VERSION)) {
            Log.w(Lantern.LOG_TAG, "${hello.hostName} speaks protocol ${hello.protocolVersion}, this SDK ${LanternService.PROTOCOL_VERSION}")
            val incompatibility = Incompatibility(
                appName = info.appName, bundleId = info.bundleId, sdkVersion = info.sdkVersion,
                appProtocolVersion = LanternService.PROTOCOL_VERSION, hostProtocolVersion = hello.protocolVersion,
            )
            write(connection, AppChannel.encodeDevice(AppDeviceMessage.Incompatible(incompatibility)))
            connection.close()
            return
        }

        peers[id] = connection
        syncing[id] = mutableListOf()
        Log.i(Lantern.LOG_TAG, "${hello.hostName} connected")
        write(connection, AppChannel.encodeDevice(AppDeviceMessage.Hello(info)))
        for (plugin in registry.all) plugin.safely("peerDidConnect") { peerDidConnect(id) }
        // The initial state is out; now the live updates that arrived meanwhile, oldest first.
        while (true) {
            val queued = syncing[id]?.takeIf { it.isNotEmpty() } ?: break
            syncing[id] = mutableListOf()
            for (queuedEnvelope in queued) write(connection, queuedEnvelope)
        }
        syncing.remove(id)
    }

    private suspend fun describeApp(): AppInfo =
        withContext(Dispatchers.IO) { describer.describe(registry.ids, registry.capabilities) }

    // MARK: - Sending

    /**
     * Direct sends go out at once: that's how plugins deliver a host's initial state.
     * Broadcasts wait for a host still receiving it, then follow in order.
     */
    private suspend fun deliver(envelope: Envelope, to: PeerId?) {
        if (to != null) {
            peers[to]?.let { write(it, envelope) }
            return
        }
        for ((id, connection) in peers.entries.toList()) {
            val queue = syncing[id]
            if (queue != null) queue += envelope else write(connection, envelope)
        }
    }

    /** A write that fails closes the connection; its receive loop then cleans up. */
    private suspend fun write(connection: WireConnection, envelope: Envelope) {
        try {
            connection.send(envelope)
        } catch (error: FrameException) {
            Log.e(Lantern.LOG_TAG, "Lantern dropped a ${envelope.plugin} message: ${error.message}")
        } catch (_: IOException) {
            connection.close()
        }
    }

    private inner class RuntimeHub : Hub {
        override suspend fun hasPeers(): Boolean = withContext(confined) { peers.isNotEmpty() }

        override suspend fun <D : Any> send(channel: WireChannel<*, D>, message: D, to: PeerId?) {
            // Nobody listening: skip the encoding work entirely.
            if (to == null && !hasPeers()) return
            // Encoded on the caller's dispatcher, so a large message doesn't hold up the runtime.
            val envelope = try {
                channel.encodeDevice(message)
            } catch (error: SerializationException) {
                Log.e(Lantern.LOG_TAG, "Lantern can't encode a ${channel.id} message", error)
                return
            }
            withContext(confined) { deliver(envelope, to) }
        }
    }
}

/** A plugin's failure is logged and contained: it must not take the connection or the runtime down with it. */
private suspend inline fun DevicePlugin.safely(what: String, block: DevicePlugin.() -> Unit) {
    try {
        block()
    } catch (error: CancellationException) {
        throw error
    } catch (error: Exception) {
        Log.e(Lantern.LOG_TAG, "Lantern's $id plugin failed in $what", error)
    }
}
