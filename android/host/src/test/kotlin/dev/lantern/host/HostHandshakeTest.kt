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
import dev.lantern.protocol.LanternService
import dev.lantern.protocol.LogsChannel
import dev.lantern.protocol.LogsDeviceMessage
import dev.lantern.protocol.Platform
import dev.lantern.transport.FrameReader
import dev.lantern.transport.FrameWriter
import dev.lantern.transport.TcpWireSocket
import dev.lantern.transport.WireConnection
import java.net.InetAddress
import java.net.ServerSocket
import kotlin.concurrent.thread
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertIs
import kotlin.time.Instant
import kotlin.uuid.Uuid
import kotlinx.coroutines.runBlocking

/** The host's side of the handshake against a scripted app on a loopback socket. */
class HostHandshakeTest {
    private val server = ServerSocket(0, 1, InetAddress.getLoopbackAddress())

    @AfterTest
    fun closeServer() = server.close()

    private val appInfo = AppInfo(
        sessionId = Uuid.random(), appName = "Brew", bundleId = "coffee.brew", appVersion = "1", buildNumber = "1",
        deviceName = "Pixel", deviceModel = "Pixel", systemName = "Android", systemVersion = "16 (API 36)", isSimulator = true,
        launchDate = Instant.fromEpochMilliseconds(0), sandboxPath = "/data/user/0/coffee.brew", sdkVersion = "0.5.0",
        protocolVersion = LanternService.PROTOCOL_VERSION, plugins = emptyList(), platform = Platform.Android,
    )

    /** An app that reads the host's hello, then sends [replies]. */
    private fun scriptedApp(vararg replies: Envelope) = thread {
        server.accept().use { socket ->
            val hello = AppChannel.decodeHost(checkNotNull(FrameReader(socket.getInputStream()).read()))
            check(hello is AppHostMessage.Hello)
            val writer = FrameWriter(socket.getOutputStream())
            replies.forEach(writer::write)
        }
    }

    private fun handshake(): HandshakeResult = runBlocking {
        WireConnection(TcpWireSocket.connect("127.0.0.1", server.localPort)).use { HostHandshake.perform(it, "Test host") }
    }

    @Test
    fun framesBeforeTheHelloAreKeptForLater() {
        val early = LogsChannel.encodeDevice(LogsDeviceMessage.Cleared)
        scriptedApp(early, AppChannel.encodeDevice(AppDeviceMessage.Hello(appInfo)))

        assertEquals(HandshakeResult.Connected(appInfo, listOf(early)), handshake())
    }

    @Test
    fun anAppOnAnotherVersionIsIncompatibleEvenIfItSaysHello() {
        scriptedApp(AppChannel.encodeDevice(AppDeviceMessage.Hello(appInfo.copy(protocolVersion = 2))))

        val result = assertIs<HandshakeResult.Incompatible>(handshake())
        assertEquals(2, result.incompatibility.appProtocolVersion)
        assertEquals(LanternService.PROTOCOL_VERSION, result.incompatibility.hostProtocolVersion)
    }

    @Test
    fun anAppThatHangsUpIsNotALanternApp() {
        scriptedApp()
        assertFailsWith<HandshakeException> { handshake() }
    }

    @Test
    fun tooManyFramesBeforeAHelloAreNotALanternApp() {
        val noise = LogsChannel.encodeDevice(LogsDeviceMessage.Cleared)
        scriptedApp(*Array(HostHandshake.MAXIMUM_EARLY_FRAMES + 1) { noise })
        assertFailsWith<HandshakeException> { handshake() }
    }
}
