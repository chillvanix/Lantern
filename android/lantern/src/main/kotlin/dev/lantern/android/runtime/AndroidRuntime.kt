//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.runtime

import android.content.Context
import android.os.Process
import dev.lantern.protocol.LanternService
import kotlin.uuid.Uuid

/** The composition root: a [LanternRuntime] wired to Android's socket, app description and plugins. */
internal object AndroidRuntime {
    fun create(context: Context): LanternRuntime {
        val socketName = LanternService.androidSocketName(context.packageName, Process.myPid())
        val policy = PeerPolicy(appUid = Process.myUid())
        return LanternRuntime(
            openServer = { LocalSocketServer(socketName, policy) },
            describer = AndroidAppDescriber(context, sessionId = Uuid.random()),
            // The inspectors, in the order hosts list their tools. Each feature of
            // docs/protocol.md §7 (defaults, network, logs, files, push) adds its plugin here.
            plugins = emptyList(),
        )
    }
}
