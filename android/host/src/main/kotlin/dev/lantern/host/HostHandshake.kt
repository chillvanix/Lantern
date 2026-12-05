//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.host

import dev.lantern.protocol.AppChannel
import dev.lantern.protocol.AppDeviceMessage
import dev.lantern.protocol.AppHostMessage
import dev.lantern.protocol.AppInfo
import dev.lantern.protocol.Envelope
import dev.lantern.protocol.Handshake
import dev.lantern.protocol.Incompatibility
import dev.lantern.protocol.LanternService
import dev.lantern.protocol.PluginId
import dev.lantern.transport.WireConnection
import kotlinx.coroutines.TimeoutCancellationException
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.SerializationException

/** How a handshake ended, when the peer turned out to be a Lantern app. */
public sealed interface HandshakeResult {
    /**
     * The app introduced itself. [earlyFrames] arrived before its hello (docs/protocol.md
     * §6.5) and are to be handled first, in order.
     */
    public data class Connected(public val appInfo: AppInfo, public val earlyFrames: List<Envelope>) : HandshakeResult

    /** The app speaks another protocol version; show [incompatibility] and don't reconnect. */
    public data class Incompatible(public val incompatibility: Incompatibility) : HandshakeResult
}

/** The peer isn't a Lantern app, or stopped being one mid-handshake. The caller closes the connection. */
public class HandshakeException(message: String) : Exception(message)

/** The host's side of the handshake (docs/protocol.md §6). */
public object HostHandshake {
    /** Frames buffered before the app's hello; more than that, and it isn't a Lantern app. */
    public const val MAXIMUM_EARLY_FRAMES: Int = 64

    /**
     * Says hello as [hostName] and waits for the app to introduce itself.
     *
     * @throws HandshakeException when the app doesn't answer within [Handshake.hostTimeout],
     *   closes the connection, or sends something that isn't a handshake.
     * @throws java.io.IOException when the connection breaks.
     */
    public suspend fun perform(connection: WireConnection, hostName: String): HandshakeResult {
        connection.send(AppChannel.encodeHost(AppHostMessage.Hello(hostName, LanternService.PROTOCOL_VERSION)))

        val earlyFrames = mutableListOf<Envelope>()
        val reply = try {
            withTimeout(Handshake.hostTimeout) {
                connection.incoming.first { envelope ->
                    val isHandshake = envelope.plugin == PluginId.App
                    if (!isHandshake) {
                        earlyFrames += envelope
                        if (earlyFrames.size > MAXIMUM_EARLY_FRAMES) throw HandshakeException("No hello after $MAXIMUM_EARLY_FRAMES frames")
                    }
                    isHandshake
                }
            }
        } catch (_: TimeoutCancellationException) {
            throw HandshakeException("No hello within ${Handshake.hostTimeout}")
        } catch (_: NoSuchElementException) {
            throw HandshakeException("The app closed the connection before saying hello")
        }

        val message = try {
            AppChannel.decodeDevice(reply)
        } catch (error: SerializationException) {
            throw HandshakeException("Not a hello: ${error.message}")
        }
        return when (message) {
            is AppDeviceMessage.Incompatible -> HandshakeResult.Incompatible(message.incompatibility)
            is AppDeviceMessage.Hello -> checkVersion(message.appInfo, earlyFrames)
        }
    }

    /** An app whose SDK predates the app-side check says hello whatever the version: check here too. */
    private fun checkVersion(info: AppInfo, earlyFrames: List<Envelope>): HandshakeResult =
        if (Handshake.isCompatible(host = LanternService.PROTOCOL_VERSION, app = info.protocolVersion)) {
            HandshakeResult.Connected(info, earlyFrames)
        } else {
            HandshakeResult.Incompatible(
                Incompatibility(
                    appName = info.appName, bundleId = info.bundleId, sdkVersion = info.sdkVersion,
                    appProtocolVersion = info.protocolVersion, hostProtocolVersion = LanternService.PROTOCOL_VERSION,
                ),
            )
        }
}
