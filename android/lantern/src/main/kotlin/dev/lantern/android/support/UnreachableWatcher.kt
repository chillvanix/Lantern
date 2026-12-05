//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.support

import android.util.Log
import dev.lantern.android.Lantern
import java.lang.ref.PhantomReference
import java.lang.ref.ReferenceQueue
import java.util.concurrent.ConcurrentHashMap
import kotlin.concurrent.thread

/**
 * Runs an action once an object has become unreachable: the garbage collector's notice that
 * the app let go of it without saying so.
 *
 * `java.lang.ref.Cleaner` does this from Android 13 on; this is the same mechanism for
 * minSdk 26 — a phantom reference per watched object, and one daemon thread, started on first
 * use, that waits for the collector to enqueue them.
 *
 * The action runs on that thread, some time after the object became unreachable (the next
 * collection, not at once), and must not refer to the object: if it did, the object would
 * never become unreachable.
 */
internal object UnreachableWatcher {
    private val queue = ReferenceQueue<Any>()

    /**
     * The watches not yet run or cancelled. Holding them matters: a phantom reference that is
     * itself collected is never enqueued.
     */
    private val pending: MutableSet<Watch> = ConcurrentHashMap.newKeySet()

    init {
        thread(isDaemon = true, name = "Lantern unreachable watcher") { runActions() }
    }

    /** Runs [action] once [target] has become unreachable, unless the returned watch is cancelled first. */
    fun watch(target: Any, action: () -> Unit): Watch = Watch(target, action).also { pending += it }

    class Watch internal constructor(target: Any, internal val action: () -> Unit) : PhantomReference<Any>(target, queue) {
        /** The action is no longer wanted: it won't run, and the watch is released. */
        fun cancel() {
            pending -= this
            clear()
        }
    }

    private fun runActions() {
        while (true) {
            val watch = queue.remove() as Watch
            // A watch cancelled while the collector enqueued it is no longer pending.
            if (!pending.remove(watch)) continue
            try {
                watch.action()
            } catch (error: Exception) {
                // One failing action must not stop the thread that runs all the others, nor crash the app.
                Log.e(Lantern.LOG_TAG, "Lantern failed to end the work of an object the app let go of", error)
            }
        }
    }
}
