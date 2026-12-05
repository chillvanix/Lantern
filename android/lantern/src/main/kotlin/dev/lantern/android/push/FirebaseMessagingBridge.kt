//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.push

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import java.lang.reflect.InvocationTargetException
import kotlin.time.Clock
import kotlin.uuid.Uuid

/**
 * Everything the SDK knows about Firebase Cloud Messaging, in one place. The SDK has no
 * dependency on Firebase: most apps don't use it, and those that do bring their own version.
 *
 * **Delivering** uses no Firebase class at all: it is the contract between Google Play services
 * and Firebase Messaging, which can't change without breaking every app already installed.
 * Play services delivers a message as an explicit `com.google.android.c2dm.intent.RECEIVE`
 * broadcast to Firebase's `FirebaseInstanceIdReceiver`, with the message in the intent's
 * extras ([FcmIntentExtras]); the SDK sends the same broadcast. Firebase then does what it
 * does with a real push — on its own threads, starting or binding to the app's
 * `FirebaseMessagingService` even when the app is in the background, calling
 * `onMessageReceived` or showing the notification itself — so the app's handling is tested
 * exactly as it runs in production.
 *
 * The receiver is protected by Play services' signature permission; Android lets an app send
 * to its own components regardless, so this works only for the app the SDK runs in.
 *
 * **Asking whether Firebase is set up** ([isAutoInitEnabled]) is the one place that reaches
 * Firebase's classes, through reflection: `FirebaseMessaging.getInstance().isAutoInitEnabled()`,
 * two public methods that have been stable since Firebase Messaging 17.
 */
internal class FirebaseMessagingBridge(private val context: Context, private val clock: Clock = Clock.System) {
    /** The app's way into Firebase Messaging, when it has one. */
    class Route(val receiver: ComponentName, val serviceClassName: String)

    /**
     * The receiver Play services would deliver to, and the service that will get the message:
     * the app's own `FirebaseMessagingService` subclass, which outranks the one Firebase declares.
     */
    fun route(): Route? {
        val packageManager = context.packageManager
        val receiver = packageManager.queryBroadcastReceivers(Intent(RECEIVE).setPackage(context.packageName), 0)
            .firstOrNull()?.activityInfo ?: return null
        val service = packageManager.resolveService(Intent(MESSAGING_EVENT).setPackage(context.packageName), 0)
            ?.serviceInfo ?: return null
        return Route(ComponentName(receiver.packageName, receiver.name), service.name)
    }

    /** Hands [payload] to Firebase as Play services would; Firebase takes it from there. */
    fun deliver(route: Route, payload: PushPayload) {
        val extras = FcmIntentExtras.of(payload, messageId = "lantern:${Uuid.random()}", sentAt = clock.now())
        val intent = Intent(RECEIVE).setComponent(route.receiver)
        for ((key, value) in extras) intent.putExtra(key, value)
        context.sendBroadcast(intent)
    }

    /** Whether Firebase Messaging is in the app and set to register for pushes; `false` when it isn't there. */
    fun isAutoInitEnabled(): Boolean = try {
        val messaging = Class.forName(FIREBASE_MESSAGING)
        val instance = messaging.getMethod("getInstance").invoke(null)
        messaging.getMethod("isAutoInitEnabled").invoke(instance) as Boolean
    } catch (_: ClassNotFoundException) {
        false // no Firebase Messaging in the app
    } catch (_: InvocationTargetException) {
        false // FirebaseApp isn't initialized (no google-services.json)
    } catch (_: ReflectiveOperationException) {
        false // a Firebase too different to ask
    }

    companion object {
        /** What Play services sends a push with. */
        const val RECEIVE: String = "com.google.android.c2dm.intent.RECEIVE"

        /** What a `FirebaseMessagingService` declares that it handles. */
        const val MESSAGING_EVENT: String = "com.google.firebase.MESSAGING_EVENT"

        /** The tag Firebase gives a notification it shows when the message names none. */
        const val NOTIFICATION_TAG_PREFIX: String = "FCM-Notification:"

        private const val FIREBASE_MESSAGING = "com.google.firebase.messaging.FirebaseMessaging"
    }
}
