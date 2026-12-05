//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.demo

import android.os.Build
import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.dynamicDarkColorScheme
import androidx.compose.material3.dynamicLightColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.platform.LocalContext
import dev.lantern.android.Lantern

/**
 * The demo's only screen. Lantern needs no code to start: AndroidX Startup started it with
 * the process (debug builds), or the no-op artifact stands in for it (release builds). The
 * one call here is optional: it makes a DataStore editable from the host.
 */
class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        // Where an app creates its DataStore, it hands it to Lantern so that a host can edit it.
        Lantern.registerDataStore(BrewDataStores.SETTINGS, applicationContext.brewSettings)
        val actions = DemoActions(applicationContext)
        openedFromPush.value = describePush(intent)
        setContent {
            BrewTheme {
                PlaygroundScreen(actions, isLanternRunning = Lantern.isRunning, openedFromPush = openedFromPush.value)
            }
        }
    }

    /** A tapped push notification opens this activity again (singleTop) with the push's data. */
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        openedFromPush.value = describePush(intent)
    }

    private val openedFromPush = mutableStateOf<String?>(null)

    /** What a push's data says, for the screen: its `data` entries arrive as the intent's extras. */
    private fun describePush(intent: Intent): String? {
        val extras = intent.extras ?: return null
        val data = extras.keySet().filterNot { it.startsWith("google.") || it.startsWith("gcm.") || it == "from" || it == "collapse_key" }
        if (data.isEmpty()) return null
        return "Opened from a push: " + data.sorted().joinToString { "$it=${extras.getString(it)}" }
    }
}

@Composable
private fun BrewTheme(content: @Composable () -> Unit) {
    val dark = isSystemInDarkTheme()
    val colors = when {
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && dark -> dynamicDarkColorScheme(LocalContext.current)
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.S -> dynamicLightColorScheme(LocalContext.current)
        dark -> darkColorScheme()
        else -> lightColorScheme()
    }
    MaterialTheme(colorScheme = colors, content = content)
}
