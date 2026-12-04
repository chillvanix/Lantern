//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.demo

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.util.Log
import androidx.core.content.edit
import java.io.File
import java.util.UUID
import kotlin.random.Random
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

/**
 * What the demo's buttons do: ordinary app work — preferences, requests, logs, files,
 * notifications — that Lantern shows from the outside. Nothing here calls Lantern; that is
 * the point. Each action returns a line for the screen's "last result".
 */
class DemoActions(private val context: Context, private val api: DemoApi = DemoApi()) {
    /** The default preferences file, which Lantern shows as the standard suite. */
    val preferences = context.getSharedPreferences("${context.packageName}_preferences", Context.MODE_PRIVATE)

    // MARK: - Preferences

    fun addCartItem(): String {
        val cart = JSONArray(preferences.getString(CART_KEY, "[]"))
        cart.put(JSONObject().put("name", DRINKS.random()).put("quantity", Random.nextInt(1, 4)).put("addedAt", System.currentTimeMillis()))
        preferences.edit {
            putString(CART_KEY, cart.toString())
            putLong("cart.updatedAt", System.currentTimeMillis())
        }
        Log.i(TAG_CART, "Cart now has ${cart.length()} items")
        return "Cart has ${cart.length()} items"
    }

    // MARK: - Network

    suspend fun loadMenu(): String = api.menu()

    suspend fun placeOrder(milk: String): String = api.placeOrder(milk)

    suspend fun serverError(): String = api.status(500)

    suspend fun burst(): String = api.burst()

    // MARK: - Logs

    fun logInfo(name: String): String {
        Log.i("Menu", "User $name opened the menu")
        return "Logged to Logcat (info)"
    }

    fun logError(): String {
        Log.e("Checkout", "Payment declined: insufficient funds", IllegalStateException("card_declined"))
        return "Logged to Logcat (error)"
    }

    fun printLine(): String {
        println("🛒 cart: ${JSONArray(preferences.getString(CART_KEY, "[]")).length()} items")
        return "Printed to System.out"
    }

    fun logFault(): String {
        Log.wtf("Database", "Migration failed at step ${Random.nextInt(1, 10)}")
        return "Logged to Logcat (assert)"
    }

    // MARK: - Files

    suspend fun saveReceipt(): String = withContext(Dispatchers.IO) {
        val orderId = "ord_" + UUID.randomUUID().toString().take(6)
        val receipt = JSONObject().put("orderId", orderId).put("total", Random.nextInt(80, 401)).put("currency", "UAH")
        val folder = File(context.filesDir, "receipts").apply { mkdirs() }
        File(folder, "$orderId.json").writeText(receipt.toString(2))
        "Saved $orderId.json"
    }

    suspend fun cacheMenu(): String {
        val data = api.menuJson()
        return withContext(Dispatchers.IO) {
            File(context.cacheDir, "menu").apply { mkdirs() }.resolve("menu.json").writeBytes(data)
            "Cached ${data.size} bytes"
        }
    }

    suspend fun clearCaches(): String = withContext(Dispatchers.IO) {
        File(context.cacheDir, "menu").deleteRecursively()
        Log.w("Storage", "Caches cleared by user")
        "Caches cleared"
    }

    // MARK: - Notifications

    /** Posts an order notification on the app's own channel; needs POST_NOTIFICATIONS from Android 13. */
    fun postOrderNotification(): String {
        val manager = context.getSystemService(NotificationManager::class.java)
        if (!manager.areNotificationsEnabled()) return "Notifications are off for Brew"
        manager.createNotificationChannel(NotificationChannel(ORDERS_CHANNEL, "Orders", NotificationManager.IMPORTANCE_DEFAULT))
        val notification = Notification.Builder(context, ORDERS_CHANNEL)
            .setSmallIcon(R.drawable.ic_launcher_foreground)
            .setContentTitle("Your order is ready")
            .setContentText("${DRINKS.random()} ×2 is waiting at the counter.")
            .setCategory(Notification.CATEGORY_STATUS)
            .setGroup("orders")
            .build()
        val id = Random.nextInt(1, 1_000)
        manager.notify("orders", id, notification)
        return "Posted notification orders:$id"
    }

    private companion object {
        const val CART_KEY = "cart.items"
        const val TAG_CART = "Cart"
        const val ORDERS_CHANNEL = "orders"
        val DRINKS = listOf("Flat White", "Cortado", "Cold Brew", "Cappuccino", "Matcha Latte")
    }
}
