//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.demo

import android.Manifest
import android.os.Build
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.material3.Card
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.FilterChip
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Slider
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import androidx.core.content.edit
import java.io.IOException
import kotlinx.coroutines.launch

/**
 * A button for every feature Lantern inspects, grouped like the host's tools. Preferences
 * are written as they change, so the host's Defaults tool updates live.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PlaygroundScreen(actions: DemoActions, isLanternRunning: Boolean, openedFromPush: String?) {
    val scope = rememberCoroutineScope()
    var lastResult by remember(openedFromPush) { mutableStateOf(openedFromPush) }
    var isBusy by remember { mutableStateOf(false) }

    /** Runs [work] off the UI, shows its result, and turns a network failure into a line too. */
    fun perform(work: suspend () -> String) {
        scope.launch {
            isBusy = true
            lastResult = try {
                work()
            } catch (error: IOException) {
                "Failed: ${error.message}"
            } finally {
                isBusy = false
            }
        }
    }

    Scaffold(topBar = { TopAppBar(title = { Text("Brew") }) }) { padding ->
        LazyColumn(
            contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = padding.calculateTopPadding(), bottom = 32.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            item { StatusCard(isLanternRunning) }
            if (isBusy) item { LinearProgressIndicator(Modifier.fillMaxWidth()) }
            lastResult?.let { result ->
                item { Text(result, style = MaterialTheme.typography.bodySmall, fontFamily = FontFamily.Monospace) }
            }
            preferencesSection(actions, onResult = { lastResult = it })
            section("DataStore", "brew_settings is registered with Lantern and editable from the host; brew_cache is read-only there.") {
                ActionButton("Save brew settings") { perform(actions::saveBrewSettings) }
                ActionButton("Cache bean origins") { perform(actions::cacheBeanOrigins) }
            }
            section("Network", "Recorded by the network inspector; mock any of them from the host.") {
                ActionButton("Load menu") { perform(actions::loadMenu) }
                ActionButton("Place order (POST)") { perform { actions.placeOrder(actions.preferences.getString("milk", "oat")!!) } }
                ActionButton("Server error (500)") { perform(actions::serverError) }
                ActionButton("Burst of 8 requests") { perform(actions::burst) }
            }
            section("HTTP clients", "One request per client Lantern records. Mock a todo's URL from the host to see which answered.") {
                for (stack in HttpStack.entries) ActionButton(stack.title) { perform { actions.todo(stack) } }
            }
            section("Logs", "Logcat, System.out and System.err, Lantern.log and Timber, each with its own level — and each line once.") {
                ActionButton("Log.i") { lastResult = actions.logInfo(actions.preferences.getString("name", "Olena")!!) }
                ActionButton("Log.e with a stack trace") { lastResult = actions.logError() }
                ActionButton("println()") { lastResult = actions.printLine() }
                ActionButton("System.err") { lastResult = actions.printError() }
                ActionButton("Log.wtf") { lastResult = actions.logFault() }
                ActionButton("Lantern.log") { lastResult = actions.logThroughLantern() }
                ActionButton("Timber") { lastResult = actions.logThroughTimber() }
            }
            section("Files", "In the app's data directory and external storage: browse, preview and download them.") {
                ActionButton("Save a receipt") { perform(actions::saveReceipt) }
                ActionButton("Cache menu JSON") { perform(actions::cacheMenu) }
                ActionButton("Export orders (external storage)") { perform(actions::exportOrders) }
                ActionButton("Save a 12 MiB backup") { perform(actions::saveLargeBackup) }
                ActionButton("Clear caches") { perform(actions::clearCaches) }
            }
            notificationsSection(actions, onResult = { lastResult = it })
        }
    }
}

@Composable
private fun StatusCard(isLanternRunning: Boolean) {
    Card(Modifier.fillMaxWidth()) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(if (isLanternRunning) "Lantern is running" else "Lantern is off", style = MaterialTheme.typography.titleMedium)
            Text(
                if (isLanternRunning) {
                    "Open Lantern on your Mac or PC — with the device connected over adb, this app shows up in its sidebar."
                } else {
                    "This build doesn't include Lantern: release builds use the no-op artifact."
                },
                style = MaterialTheme.typography.bodyMedium,
            )
        }
    }
}

private fun LazyListScope.preferencesSection(actions: DemoActions, onResult: (String) -> Unit) {
    item {
        val preferences = actions.preferences
        var name by remember { mutableStateOf(preferences.getString("name", "Olena")!!) }
        var notifications by remember { mutableStateOf(preferences.getBoolean("notifications", true)) }
        var roast by remember { mutableIntStateOf(preferences.getInt("roast", 3)) }
        var milk by remember { mutableStateOf(preferences.getString("milk", "oat")!!) }

        SectionCard("Preferences", "Each change is written to SharedPreferences; watch the host's Defaults tool.") {
            OutlinedTextField(
                value = name,
                onValueChange = {
                    name = it
                    preferences.edit { putString("name", it) }
                },
                label = { Text("Name") },
                modifier = Modifier.fillMaxWidth(),
            )
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Push notifications", Modifier.weight(1f))
                Switch(
                    checked = notifications,
                    onCheckedChange = {
                        notifications = it
                        preferences.edit { putBoolean("notifications", it) }
                    },
                )
            }
            Text("Roast level: $roast")
            Slider(
                value = roast.toFloat(),
                onValueChange = {
                    roast = it.toInt()
                    preferences.edit { putInt("roast", roast) }
                },
                valueRange = 1f..5f,
                steps = 3,
            )
            FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                for (option in listOf("whole", "oat", "almond", "none")) {
                    FilterChip(
                        selected = milk == option,
                        onClick = {
                            milk = option
                            preferences.edit { putString("milk", option) }
                        },
                        label = { Text(option.replaceFirstChar(Char::uppercase)) },
                    )
                }
            }
            ActionButton("Add a cart item") { onResult(actions.addCartItem()) }
            ActionButton("Stamp the loyalty card (another file)") { onResult(actions.stampLoyaltyCard()) }
        }
    }
}

private fun LazyListScope.notificationsSection(actions: DemoActions, onResult: (String) -> Unit) {
    item {
        val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
            onResult(if (granted) "Notifications allowed" else "Notifications refused")
        }
        var throughFirebase by remember { mutableStateOf(actions.deliversThroughFirebase) }
        SectionCard(
            "Notifications",
            "Send pushes from the host's Push tool. Through Firebase they reach BrewMessagingService; " +
                "without it, Lantern shows them as notifications for the app.",
        ) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                ActionButton("Ask for permission") { permission.launch(Manifest.permission.POST_NOTIFICATIONS) }
            }
            ActionButton("Post an order notification") { onResult(actions.postOrderNotification()) }
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Pushes go through Firebase", Modifier.weight(1f))
                Switch(
                    checked = throughFirebase,
                    onCheckedChange = {
                        actions.deliversThroughFirebase = it
                        throughFirebase = it
                    },
                )
            }
        }
    }
}

private fun LazyListScope.section(title: String, footer: String, content: @Composable () -> Unit) {
    item { SectionCard(title, footer, content) }
}

@Composable
private fun SectionCard(title: String, footer: String, content: @Composable () -> Unit) {
    Card(Modifier.fillMaxWidth()) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(title, style = MaterialTheme.typography.titleMedium)
            content()
            Text(footer, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@Composable
private fun ActionButton(title: String, onClick: () -> Unit) {
    FilledTonalButton(onClick = onClick, modifier = Modifier.fillMaxWidth()) { Text(title) }
}
