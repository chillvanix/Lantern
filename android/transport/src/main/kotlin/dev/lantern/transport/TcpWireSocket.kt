//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.transport

import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.InetSocketAddress
import java.net.Socket
import jdk.net.ExtendedSocketOptions
import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds

/** A TCP connection, as a desktop host makes it: to a loopback port, an adb forward or usbmuxd. */
public class TcpWireSocket private constructor(private val socket: Socket) : WireSocket {
    override val input: InputStream = socket.getInputStream()
    override val output: OutputStream = socket.getOutputStream()

    override fun close() {
        socket.close()
    }

    public companion object {
        /**
         * Connects with the TCP options docs/protocol.md §2.1 asks for: no Nagle delay
         * (messages are small and interactive) and keep-alive (a killed app is noticed).
         *
         * Blocking: call it on [kotlinx.coroutines.Dispatchers.IO].
         *
         * @throws java.io.IOException when nothing accepts the connection in time.
         */
        public fun connect(host: String, port: Int, timeout: Duration = 2.seconds): TcpWireSocket {
            val socket = Socket()
            try {
                socket.tcpNoDelay = true
                socket.keepAlive = true
                socket.setKeepAliveTiming()
                socket.connect(InetSocketAddress(host, port), timeout.inWholeMilliseconds.toInt())
            } catch (error: IOException) {
                socket.close()
                throw error
            }
            return TcpWireSocket(socket)
        }

        /** Idle 5 s, then a probe every 2 s, three times: where the JDK can set them on this OS. */
        private fun Socket.setKeepAliveTiming() {
            val timing = mapOf(
                ExtendedSocketOptions.TCP_KEEPIDLE to 5,
                ExtendedSocketOptions.TCP_KEEPINTERVAL to 2,
                ExtendedSocketOptions.TCP_KEEPCOUNT to 3,
            )
            for ((option, value) in timing) {
                if (option in supportedOptions()) setOption(option, value)
            }
        }
    }
}
