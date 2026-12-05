//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.demo

import android.app.Application
import com.google.firebase.FirebaseApp
import com.google.firebase.FirebaseOptions
import dev.lantern.android.LanternTree
import timber.log.Timber

/**
 * What a typical app sets up at launch: Timber, and Firebase for its pushes. Nothing here is
 * needed for Lantern, which started before this ran; the one Lantern line is the Timber tree,
 * which adds the file and line of each Timber call.
 */
class BrewApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        // DebugTree for Android Studio's Logcat; Lantern shows each line once all the same.
        Timber.plant(Timber.DebugTree(), LanternTree())
        // A real app gets its options from google-services.json. Brew has no Firebase project,
        // so it never registers with FCM (auto-init is off in the manifest) and gets pushes
        // only from Lantern, which hands them to Firebase the way Play services would.
        if (FirebaseApp.getApps(this).isEmpty()) FirebaseApp.initializeApp(this, DEMO_FIREBASE_OPTIONS)
        Timber.tag("Lifecycle").i("Brew started")
    }

    private companion object {
        val DEMO_FIREBASE_OPTIONS: FirebaseOptions = FirebaseOptions.Builder()
            .setApplicationId("1:000000000000:android:0000000000000000")
            .setProjectId("brew-demo")
            .setApiKey("brew-demo-has-no-key")
            .setGcmSenderId("000000000000")
            .build()
    }
}
