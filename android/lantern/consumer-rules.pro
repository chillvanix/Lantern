# Lantern — https://github.com/chillvanix/Lantern
# Copyright © 2026 Ivan Basai. Licensed under the MIT License.
#
# Rules for apps that run R8 on a build with the Lantern SDK in it.

# The push inspector asks Firebase Messaging, when the app has it, whether it registers for
# pushes, through reflection (FirebaseMessagingBridge.isAutoInitEnabled). The SDK doesn't
# depend on Firebase, so an app without it has nothing to keep and nothing to warn about.
-keep class com.google.firebase.messaging.FirebaseMessaging {
    public static com.google.firebase.messaging.FirebaseMessaging getInstance();
    public boolean isAutoInitEnabled();
}
-dontwarn com.google.firebase.messaging.FirebaseMessaging
