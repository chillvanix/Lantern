//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.runtime

import dev.lantern.protocol.WireChannel
import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.withTimeoutOrNull

/** A [Hub] that keeps what a plugin sends, so a plugin test needs no runtime and no socket. */
internal class RecordingHub : Hub {
    /** One message a plugin sent: to one host, or to all of them when [to] is `null`. */
    data class Sent(val message: Any, val to: PeerId?)

    private val sent = Channel<Sent>(Channel.UNLIMITED)

    override suspend fun hasPeers(): Boolean = true

    override suspend fun <D : Any> send(channel: WireChannel<*, D>, message: D, to: PeerId?) {
        // Through the real encoding, so a message the wire can't carry fails the test here.
        channel.decodeDevice(channel.encodeDevice(message))
        sent.send(Sent(message, to))
    }

    suspend fun next(timeout: Duration = 5.seconds): Sent = withTimeout(timeout) { sent.receive() }

    suspend fun nextOrNull(timeout: Duration): Sent? = withTimeoutOrNull(timeout) { sent.receive() }
}
