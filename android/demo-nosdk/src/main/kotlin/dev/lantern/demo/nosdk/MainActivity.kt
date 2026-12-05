//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.demo.nosdk

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import java.io.IOException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * Brew NoSDK's one screen. Like a real app it counts the launch and loads its menu as it
 * opens, so a host attached through the agent sees a preference, a request and a log line
 * without anyone touching the screen; the buttons repeat each on demand.
 */
class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        val actions = (application as BrewNoSdkApplication).actions
        val launches = actions.recordLaunch()
        setContent {
            MaterialTheme {
                BrewScreen(actions, greeting = "Launch $launches. Nothing in this app refers to Lantern.")
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun BrewScreen(actions: BrewActions, greeting: String) {
    val scope = rememberCoroutineScope()
    var lastResult by remember { mutableStateOf(greeting) }

    /** Runs [work] off the main thread and shows its result, a network failure included. */
    fun perform(work: () -> String) {
        scope.launch {
            lastResult = try {
                withContext(Dispatchers.IO) { work() }
            } catch (error: IOException) {
                "Failed: ${error.message}"
            }
        }
    }

    // The menu loads once, as the screen first appears.
    LaunchedEffect(Unit) { perform(actions::loadMenu) }

    Scaffold(topBar = { TopAppBar(title = { Text("Brew NoSDK") }) }) { padding ->
        Column(
            modifier = Modifier.padding(padding).padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Text(lastResult, style = MaterialTheme.typography.bodyLarge)
            ActionButton("Add a cart item") { perform(actions::addCartItem) }
            ActionButton("Load menu") { perform(actions::loadMenu) }
            ActionButton("Load menu with HttpURLConnection") { perform(actions::loadMenuWithUrlConnection) }
            ActionButton("Log.i") { perform(actions::logInfo) }
            ActionButton("System.out") { perform(actions::printToStandardOutput) }
        }
    }
}

@Composable
private fun ActionButton(title: String, onClick: () -> Unit) {
    FilledTonalButton(onClick = onClick, modifier = Modifier.fillMaxWidth()) { Text(title) }
}
