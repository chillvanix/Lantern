//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.demo.nosdk

import android.app.Application
import android.util.Log
import okhttp3.OkHttpClient

/**
 * Builds the app's HTTP client in `onCreate`, where many apps build theirs. With the default
 * constructor, too: an agent that only caught `OkHttpClient.Builder.build()` would miss it.
 */
class BrewNoSdkApplication : Application() {
    lateinit var actions: BrewActions
        private set

    override fun onCreate() {
        super.onCreate()
        Log.i(BrewActions.TAG, "Brew NoSDK started")
        actions = BrewActions(this, OkHttpClient())
    }
}
