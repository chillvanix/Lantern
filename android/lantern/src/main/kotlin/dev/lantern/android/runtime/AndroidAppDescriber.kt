//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.runtime

import android.content.Context
import android.content.pm.PackageInfo
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.Drawable
import android.os.Build
import android.os.Process
import android.os.SystemClock
import android.provider.Settings
import dev.lantern.android.BuildConfig
import dev.lantern.protocol.AppInfo
import dev.lantern.protocol.LanternService
import dev.lantern.protocol.Platform
import dev.lantern.protocol.PluginId
import java.io.ByteArrayOutputStream
import java.util.Locale
import java.util.TimeZone
import kotlin.time.Instant
import kotlin.uuid.Uuid
import kotlinx.io.bytestring.ByteString

/** [AppInfo] from Android's own sources, as docs/protocol.md §10.1 maps them. */
internal class AndroidAppDescriber(private val context: Context, private val sessionId: Uuid) : AppDescriber {
    override fun describe(plugins: List<PluginId>, capabilities: List<String>): AppInfo {
        val packageInfo = context.packageManager.getPackageInfo(context.packageName, 0)
        return AppInfo(
            sessionId = sessionId,
            appName = context.applicationInfo.loadLabel(context.packageManager).toString(),
            bundleId = context.packageName,
            appVersion = packageInfo.versionName ?: "—",
            buildNumber = packageInfo.versionCodeCompat.toString(),
            deviceName = deviceName(),
            deviceModel = Build.MODEL,
            systemName = "Android",
            systemVersion = systemVersion(Build.VERSION.RELEASE, Build.VERSION.SDK_INT),
            isSimulator = isEmulator(Build.FINGERPRINT, Build.HARDWARE, Build.PRODUCT),
            launchDate = processStart(),
            sandboxPath = context.dataDir.absolutePath,
            sdkVersion = BuildConfig.SDK_VERSION,
            protocolVersion = LanternService.PROTOCOL_VERSION,
            plugins = plugins,
            icon = iconPng(),
            locale = Locale.getDefault().toString(),
            timeZone = TimeZone.getDefault().id,
            capabilities = capabilities,
            platform = Platform.Android,
        )
    }

    /** The name the user gave the device in Settings, else its model. */
    private fun deviceName(): String =
        Settings.Global.getString(context.contentResolver, Settings.Global.DEVICE_NAME)?.takeIf { it.isNotBlank() } ?: Build.MODEL

    /** When the process started, as wall-clock time: Android records it on the monotonic clock. */
    private fun processStart(): Instant {
        val sinceStart = SystemClock.elapsedRealtime() - Process.getStartElapsedRealtime()
        return Instant.fromEpochMilliseconds(System.currentTimeMillis() - sinceStart)
    }

    /** The launcher icon as a PNG, small enough for a sidebar; `null` when it can't be drawn. */
    private fun iconPng(): ByteString? = try {
        val drawable = context.packageManager.getApplicationIcon(context.applicationInfo)
        ByteString(drawable.toPng(ICON_SIZE))
    } catch (_: RuntimeException) {
        null
    }

    private fun Drawable.toPng(size: Int): ByteArray {
        val bitmap = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        setBounds(0, 0, size, size)
        draw(Canvas(bitmap))
        return ByteArrayOutputStream().use { output ->
            bitmap.compress(Bitmap.CompressFormat.PNG, 100, output)
            bitmap.recycle()
            output.toByteArray()
        }
    }

    private val PackageInfo.versionCodeCompat: Long
        get() = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) longVersionCode else @Suppress("DEPRECATION") versionCode.toLong()

    companion object {
        /** Pixels per side: twice the 64-point sidebar icon of the hosts. */
        private const val ICON_SIZE = 128

        /** `"16 (API 36)"`: the marketing version for people, the API level for developers. */
        fun systemVersion(release: String, apiLevel: Int): String = "$release (API $apiLevel)"

        /**
         * Whether this is the Android Emulator. There is no API for it; these are the build
         * properties every emulator image sets (`ranchu` is the current virtual board,
         * `goldfish` the one before it).
         */
        fun isEmulator(fingerprint: String, hardware: String, product: String): Boolean =
            hardware == "ranchu" || hardware == "goldfish" ||
                fingerprint.startsWith("generic") || fingerprint.contains("emulator") ||
                product.startsWith("sdk_") || product.contains("_sdk_")
    }
}
