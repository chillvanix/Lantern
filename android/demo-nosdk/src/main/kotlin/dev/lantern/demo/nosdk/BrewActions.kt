//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.demo.nosdk

import android.content.Context
import android.util.Log
import androidx.core.content.edit
import java.net.HttpURLConnection
import java.net.URL
import okhttp3.OkHttpClient
import okhttp3.Request

/**
 * What Brew NoSDK does, in plain Android APIs: preferences, Logcat and HTTP, each of which
 * Lantern's agent shows a host without a line of Lantern code here. Calls block; run the
 * network ones off the main thread.
 */
class BrewActions(context: Context, private val client: OkHttpClient) {
    private val preferences = context.getSharedPreferences("${context.packageName}_preferences", Context.MODE_PRIVATE)

    /** Counts launches, as many apps do, so every launch changes the preferences a host sees. */
    fun recordLaunch(): Int {
        val launches = preferences.getInt(LAUNCH_COUNT, 0) + 1
        preferences.edit { putInt(LAUNCH_COUNT, launches) }
        return launches
    }

    fun addCartItem(): String {
        val items = preferences.getInt(CART_ITEMS, 0) + 1
        preferences.edit {
            putInt(CART_ITEMS, items)
            putLong(CART_UPDATED_AT, System.currentTimeMillis())
        }
        return "$items items in the cart"
    }

    /** The menu through the app's OkHttp client, the one the agent hooks. */
    fun loadMenu(): String {
        val request = Request.Builder().url(MENU_URL).header("Accept", "application/json").build()
        val summary = client.newCall(request).execute().use { "HTTP ${it.code} · ${it.body.bytes().size} bytes" }
        Log.i(MENU_TAG, "opened the menu: $summary")
        return summary
    }

    /** The menu through the platform's HttpURLConnection, which the agent doesn't record (docs/android-no-sdk.md). */
    fun loadMenuWithUrlConnection(): String {
        val connection = URL(MENU_URL).openConnection() as HttpURLConnection
        return try {
            "HTTP ${connection.responseCode} · ${connection.inputStream.use { it.readBytes() }.size} bytes"
        } finally {
            connection.disconnect()
        }
    }

    fun logInfo(): String {
        Log.i(MENU_TAG, "looked at the menu")
        return "Logged with Log.i"
    }

    fun printToStandardOutput(): String {
        println("Brew NoSDK printed to System.out")
        return "Printed to System.out"
    }

    companion object {
        const val TAG = "Brew"
        const val MENU_TAG = "Menu"
        const val LAUNCH_COUNT = "launchCount"
        const val CART_ITEMS = "cart.items"
        const val CART_UPDATED_AT = "cart.updatedAt"
        const val MENU_URL = "https://dummyjson.com/recipes?limit=5&select=name,cuisine,rating"
    }
}
