//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.agent

import android.util.Log
import dev.lantern.android.addLantern
import okhttp3.OkHttpClient

/**
 * Gives each OkHttp client the app builds Lantern's interceptor, through the SDK's own
 * [addLantern]: the line an app with the SDK would have written, added where the client is
 * constructed. That covers everything built on OkHttp — Retrofit, Ktor's OkHttp engine,
 * Coil, Apollo — whatever builds the client.
 *
 * The interceptor goes last among the application interceptors, as the SDK recommends, so it
 * records what the app's own interceptors added. A builder that already has it (a client made
 * with `newBuilder()` from one that had it) keeps the one it has.
 */
internal object OkHttpHook {
    private const val TAG = "Lantern"

    /**
     * OkHttp 4 and 5, which the interceptor is built against: OkHttp 3, in Java, lacks the
     * companion objects it builds mock responses with. `okhttp3.OkHttp` arrived with 4.0.
     */
    private const val SUPPORTED_VERSION_MARKER = "okhttp3.OkHttp"

    @Volatile
    private var isSupported: Boolean? = null

    /** Adds Lantern to [builder], an `OkHttpClient.Builder` of the app's OkHttp; anything else is left alone. */
    fun prepare(builder: Any) {
        if (builder !is OkHttpClient.Builder || !supports(builder)) return
        builder.addLantern()
    }

    private fun supports(builder: OkHttpClient.Builder): Boolean =
        isSupported ?: isModern(builder.javaClass.classLoader).also { supported ->
            isSupported = supported
            if (!supported) Log.w(TAG, "This app's OkHttp is older than 4.0; Lantern's agent records OkHttp 4 and 5 only.")
        }

    private fun isModern(okHttpClassLoader: ClassLoader?): Boolean =
        try {
            Class.forName(SUPPORTED_VERSION_MARKER, false, okHttpClassLoader)
            true
        } catch (_: ClassNotFoundException) {
            false
        }
}
