//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android

import android.content.Context
import android.net.LocalSocket
import android.net.LocalSocketAddress
import android.os.Process
import dev.lantern.android.runtime.LocalWireSocket
import dev.lantern.protocol.AppChannel
import dev.lantern.protocol.AppHostMessage
import dev.lantern.protocol.LanternService
import dev.lantern.transport.WireConnection
import kotlinx.coroutines.runBlocking

/**
 * The smallest host there is, for instrumented tests: it reaches the SDK that AndroidX Startup
 * started in this process over its abstract socket, and says hello. What comes back is the
 * real wire format, frame by frame.
 */
internal object InstrumentedHost {
    fun connect(context: Context): WireConnection {
        val socket = LocalSocket().apply {
            connect(LocalSocketAddress(LanternService.androidSocketName(context.packageName, Process.myPid())))
        }
        val connection = WireConnection(LocalWireSocket(socket))
        runBlocking {
            connection.send(AppChannel.encodeHost(AppHostMessage.Hello("Instrumented host", LanternService.PROTOCOL_VERSION)))
        }
        return connection
    }
}
