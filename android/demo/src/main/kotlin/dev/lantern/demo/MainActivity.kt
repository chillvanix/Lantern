//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.demo

import android.os.Build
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
        setContent {
            BrewTheme {
                PlaygroundScreen(actions, isLanternRunning = Lantern.isRunning)
            }
        }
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
