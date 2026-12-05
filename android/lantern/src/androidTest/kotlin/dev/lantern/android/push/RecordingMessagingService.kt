//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.push

import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage
import kotlinx.coroutines.channels.Channel

/** An app's `FirebaseMessagingService`, as the test APK's: it keeps what Firebase hands it. */
class RecordingMessagingService : FirebaseMessagingService() {
    override fun onMessageReceived(message: RemoteMessage) {
        received.trySend(message)
    }

    override fun onNewToken(token: String) = Unit

    companion object {
        /** Every message, in the order Firebase delivered them; the service instances come and go. */
        val received = Channel<RemoteMessage>(Channel.UNLIMITED)
    }
}
