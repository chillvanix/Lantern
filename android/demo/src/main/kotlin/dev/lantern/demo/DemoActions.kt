//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.demo

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.ComponentName
import android.content.Context
import android.content.pm.PackageManager
import android.util.Log
import androidx.core.content.edit
import androidx.datastore.preferences.core.booleanPreferencesKey
import androidx.datastore.preferences.core.byteArrayPreferencesKey
import androidx.datastore.preferences.core.doublePreferencesKey
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.floatPreferencesKey
import androidx.datastore.preferences.core.intPreferencesKey
import androidx.datastore.preferences.core.longPreferencesKey
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.core.stringSetPreferencesKey
import dev.lantern.android.Lantern
import dev.lantern.android.LogLevel
import java.io.File
import java.util.UUID
import kotlin.random.Random
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import timber.log.Timber

/**
 * What the demo's buttons do: ordinary app work — preferences, requests, logs, files,
 * notifications — that Lantern shows from the outside. Nothing here calls Lantern but
 * `Lantern.log`, its one API for an app's own code; that is the point. Each action returns a
 * line for the screen's "last result".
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

    /** A second SharedPreferences file, which Lantern lists as the suite "brew.loyalty". */
    fun stampLoyaltyCard(): String {
        val card = context.getSharedPreferences(LOYALTY_SUITE, Context.MODE_PRIVATE)
        val stamps = card.getInt("stamps", 0) + 1
        card.edit {
            putInt("stamps", stamps)
            putLong("memberSince", card.getLong("memberSince", System.currentTimeMillis()))
            putFloat("discount", if (stamps >= 10) 0.1f else 0f)
            putString("tier", if (stamps >= 10) "gold" else "regular")
            putStringSet("favourites", setOf(DRINKS.random(), DRINKS.random()))
        }
        return "Loyalty card has $stamps stamps"
    }

    // MARK: - DataStore

    /** Every type DataStore stores, in the DataStore the host may edit. */
    suspend fun saveBrewSettings(): String {
        context.brewSettings.edit { settings ->
            settings[stringPreferencesKey("method")] = listOf("V60", "AeroPress", "Chemex").random()
            settings[intPreferencesKey("grindSize")] = Random.nextInt(8, 30)
            settings[longPreferencesKey("lastBrewAt")] = System.currentTimeMillis()
            settings[floatPreferencesKey("waterTemperature")] = Random.nextInt(88, 97).toFloat()
            settings[doublePreferencesKey("ratio")] = 1.0 / Random.nextInt(14, 18)
            settings[booleanPreferencesKey("bloom")] = Random.nextBoolean()
            settings[stringSetPreferencesKey("beans")] = BEANS.shuffled().take(Random.nextInt(1, BEANS.size + 1)).toSet()
            settings[byteArrayPreferencesKey("recipeHash")] = Random.nextBytes(8)
        }
        return "Saved brew settings to DataStore"
    }

    /** A DataStore the app doesn't register with Lantern: the host shows it, read-only. */
    suspend fun cacheBeanOrigins(): String {
        context.brewCache.edit { cache ->
            cache[stringPreferencesKey("origins")] = BEANS.joinToString()
            cache[longPreferencesKey("fetchedAt")] = System.currentTimeMillis()
        }
        return "Cached bean origins in DataStore"
    }

    // MARK: - Network

    suspend fun loadMenu(): String = api.menu()

    suspend fun placeOrder(milk: String): String = api.placeOrder(milk)

    suspend fun serverError(): String = api.status(500)

    suspend fun burst(): String = api.burst()

    suspend fun todo(stack: HttpStack): String = api.todo(stack)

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

    fun printError(): String {
        System.err.println("⚠️ low on oat milk: ${Random.nextInt(1, 5)} cartons left")
        return "Printed to System.err"
    }

    fun logThroughLantern(): String {
        Lantern.log("Checkout started for ${DRINKS.random()}", LogLevel.Notice, category = "Checkout")
        return "Logged with Lantern.log (notice)"
    }

    fun logThroughTimber(): String {
        Timber.tag("Loyalty").w("Stamp rejected: card expired")
        return "Logged with Timber (warning)"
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

    /** App-specific external storage, which Lantern shows under "@external". */
    suspend fun exportOrders(): String = withContext(Dispatchers.IO) {
        val folder = context.getExternalFilesDir("exports") ?: return@withContext "No external storage"
        val order = JSONObject().put("orderId", "ord_" + UUID.randomUUID().toString().take(6)).put("total", 120)
        File(folder, "orders.json").writeText(JSONArray().put(order).toString(2))
        "Exported orders.json to external storage"
    }

    /** A file bigger than Lantern's 8 MiB preview: the host downloads it in 4 MiB chunks. */
    suspend fun saveLargeBackup(): String = withContext(Dispatchers.IO) {
        val block = ByteArray(BACKUP_BLOCK_SIZE) { it.toByte() }
        File(context.noBackupFilesDir, "backup.sqlite").outputStream().buffered().use { output ->
            repeat(BACKUP_SIZE / BACKUP_BLOCK_SIZE) { output.write(block) }
        }
        "Saved a ${BACKUP_SIZE / (1024 * 1024)} MiB backup to no_backup"
    }

    suspend fun clearCaches(): String = withContext(Dispatchers.IO) {
        File(context.cacheDir, "menu").deleteRecursively()
        Log.w("Storage", "Caches cleared by user")
        "Caches cleared"
    }

    // MARK: - Notifications

    /**
     * Whether pushes from Lantern go through Firebase Messaging (Brew's service) or, as for an
     * app without Firebase, become notifications Lantern posts. Switching Firebase's receiver
     * off is what makes Brew look like an app without it.
     */
    var deliversThroughFirebase: Boolean
        get() = context.packageManager.getComponentEnabledSetting(firebaseReceiver) != PackageManager.COMPONENT_ENABLED_STATE_DISABLED
        set(value) {
            val state = if (value) PackageManager.COMPONENT_ENABLED_STATE_DEFAULT else PackageManager.COMPONENT_ENABLED_STATE_DISABLED
            context.packageManager.setComponentEnabledSetting(firebaseReceiver, state, PackageManager.DONT_KILL_APP)
        }

    private val firebaseReceiver = ComponentName(context, "com.google.firebase.iid.FirebaseInstanceIdReceiver")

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
        const val LOYALTY_SUITE = "brew.loyalty"
        const val BACKUP_SIZE = 12 * 1024 * 1024
        const val BACKUP_BLOCK_SIZE = 64 * 1024
        val BEANS = listOf("Ethiopia Guji", "Kenya Nyeri", "Colombia Huila")
        const val TAG_CART = "Cart"
        const val ORDERS_CHANNEL = "orders"
        val DRINKS = listOf("Flat White", "Cortado", "Cold Brew", "Cappuccino", "Matcha Latte")
    }
}
