//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.support

import android.os.FileObserver
import java.io.File
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.callbackFlow

/**
 * The names of files in [folder] that were written, moved in or deleted, for as long as the
 * flow is collected. Atomic writes (a temporary file renamed over the real one, as DataStore
 * does) arrive as a move into the folder under the real name.
 *
 * Watches only a folder that exists when collection starts: inotify can't watch a path that
 * isn't there yet.
 */
internal fun folderChanges(folder: File): Flow<String> = callbackFlow {
    // The File constructor needs API 29; the path one works on every level the SDK supports.
    @Suppress("DEPRECATION")
    val observer = object : FileObserver(folder.path, CLOSE_WRITE or MOVED_TO or DELETE) {
        override fun onEvent(event: Int, path: String?) {
            if (path != null) trySend(path)
        }
    }
    observer.startWatching()
    awaitClose { observer.stopWatching() }
}
