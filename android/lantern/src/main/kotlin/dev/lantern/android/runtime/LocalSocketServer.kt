//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.runtime

import android.net.LocalServerSocket
import android.net.LocalSocket
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import android.util.Log
import dev.lantern.android.Lantern
import dev.lantern.transport.WireSocket
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream

/**
 * Who may connect to the app's socket (docs/protocol.md §12). An abstract socket is reachable
 * by every process on the device, so the connecting process's uid is checked before a byte is
 * read: only adb — which carries `adb forward` connections as the shell user, or as root on
 * emulators and userdebug builds — and the app itself get in. Every other app is refused.
 */
internal class PeerPolicy(private val appUid: Int) {
    fun allows(uid: Int): Boolean = uid == ROOT_UID || uid == SHELL_UID || uid == appUid

    companion object {
        const val ROOT_UID: Int = 0

        /** `android.os.Process.SHELL_UID`, which the SDK doesn't expose. */
        const val SHELL_UID: Int = 2000
    }
}

/**
 * Listens on the abstract socket `lantern_<package>_<pid>` (docs/protocol.md §2.3).
 *
 * @throws IOException when the name can't be bound (another server holds it).
 */
internal class LocalSocketServer(name: String, private val policy: PeerPolicy) : PeerServer {
    // The String constructor binds in the abstract namespace: no file, nothing to clean up.
    private val server = LocalServerSocket(name)

    override fun accept(): WireSocket {
        while (true) {
            val socket = server.accept()
            val uid = socket.peerCredentials.uid
            if (policy.allows(uid)) return LocalWireSocket(socket)
            Log.w(Lantern.LOG_TAG, "Lantern refused a connection from uid $uid")
            socket.close()
        }
    }

    /**
     * Closing a `LocalServerSocket` alone doesn't wake a thread blocked in `accept()`; shutting
     * the descriptor down first does, which is how [LanternRuntime.stop] ends the accept loop.
     */
    override fun close() {
        try {
            Os.shutdown(server.fileDescriptor, OsConstants.SHUT_RDWR)
        } catch (_: ErrnoException) {
            // Already shut down, or never connected: closing is all that's left.
        }
        server.close()
    }
}

/** A connected [LocalSocket] as the transport layer sees it. */
internal class LocalWireSocket(private val socket: LocalSocket) : WireSocket {
    override val input: InputStream = socket.inputStream
    override val output: OutputStream = socket.outputStream

    override fun close() {
        try {
            socket.shutdownInput()
        } catch (_: IOException) {
            // Already closed by the peer.
        }
        socket.close()
    }
}
