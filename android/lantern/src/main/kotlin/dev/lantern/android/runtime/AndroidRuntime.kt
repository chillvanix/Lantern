//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.runtime

import android.app.Application
import android.content.Context
import android.os.Process
import dev.lantern.android.defaults.AndroidPreferenceCatalog
import dev.lantern.android.defaults.DataStoreRegistry
import dev.lantern.android.defaults.DefaultsPlugin
import dev.lantern.android.files.AndroidFileRoots
import dev.lantern.android.files.FilesPlugin
import dev.lantern.android.logs.LogCapture
import dev.lantern.android.logs.LogcatTail
import dev.lantern.android.logs.LogsPlugin
import dev.lantern.android.logs.OwnProcessLogcat
import dev.lantern.android.network.NetworkCapture
import dev.lantern.android.network.NetworkPlugin
import dev.lantern.android.push.AndroidNotifications
import dev.lantern.android.push.PushPlugin
import dev.lantern.protocol.LanternService
import kotlin.uuid.Uuid

/** The composition root: a [LanternRuntime] wired to Android's socket, app description and plugins. */
internal object AndroidRuntime {
    /**
     * @param dataStores the DataStores the app registered; they belong to the process and
     *   outlive this runtime.
     * @param network what the app's HTTP hooks record into; it belongs to the process too.
     * @param logs what `Lantern.log` and the Timber tree write into, and where reading Logcat
     *   left off; it belongs to the process too.
     */
    fun create(context: Context, dataStores: DataStoreRegistry, network: NetworkCapture, logs: LogCapture): LanternRuntime {
        val socketName = LanternService.androidSocketName(context.packageName, Process.myPid())
        val policy = PeerPolicy(appUid = Process.myUid())
        return LanternRuntime(
            openServer = { LocalSocketServer(socketName, policy) },
            describer = AndroidAppDescriber(context, sessionId = Uuid.random()),
            // The inspectors, in the order hosts list their tools. Each feature of
            // docs/protocol.md §7 (defaults, network, logs, files, push) adds its plugin here.
            plugins = listOf(
                DefaultsPlugin(AndroidPreferenceCatalog(context, dataStores)),
                NetworkPlugin(network.recorder, network.mocks),
                LogsPlugin(logs, LogcatTail(OwnProcessLogcat(Process.myPid()), logs.logcatCursor)),
                FilesPlugin(paths = { AndroidFileRoots.paths(context) }),
                PushPlugin(AndroidNotifications(context.applicationContext as Application)),
            ),
        )
    }
}
