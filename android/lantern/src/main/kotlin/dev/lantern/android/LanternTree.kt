//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android

import dev.lantern.android.logs.LogCapture
import dev.lantern.android.support.CallSite
import dev.lantern.protocol.LogEntry
import timber.log.Timber

/**
 * Sends an app's Timber lines to Lantern, with the source location of each logging call:
 *
 * ```kotlin
 * if (BuildConfig.DEBUG) {
 *     Timber.plant(Timber.DebugTree()) // optional: Lantern skips the copies this writes to Logcat
 *     Timber.plant(LanternTree())
 * }
 * ```
 *
 * Without it Lantern still shows Timber's lines, through Logcat, when a `DebugTree` is
 * planted; the tree adds the `File.kt:42` of each call, and works without a `DebugTree`.
 * It doesn't write to Logcat itself, so planting both doesn't double Android Studio's Logcat.
 *
 * The tag is the one `DebugTree` uses: the explicit `Timber.tag(…)`, or else the simple name
 * of the calling class. That is what lets Lantern recognise `DebugTree`'s copy of the line.
 * The message is Timber's, with the throwable's stack trace when there is one.
 *
 * Only the app needs Timber: an app that doesn't plant this tree never loads it. While
 * Lantern isn't running, the tree drops every line. Release builds use `lantern-no-op`, whose
 * `LanternTree` does nothing.
 */
public class LanternTree internal constructor(private val capture: LogCapture) : Timber.Tree() {
    public constructor() : this(Lantern.logs)

    override fun log(priority: Int, tag: String?, message: String, t: Throwable?) {
        val caller = CallSite.find(Throwable().stackTrace, skipping = TIMBER_FRAMES)
        capture.captureOwn(
            priority = priority,
            tag = tag ?: caller?.let(::classTag) ?: UNKNOWN_TAG,
            message = message,
            origin = LogEntry.Origin.Timber,
            location = caller?.let(CallSite::location),
        )
    }

    private companion object {
        /** The frames between the app's call and this tree, as `DebugTree` skips them. */
        val TIMBER_FRAMES: Set<String> = setOf(
            Timber::class.java.name,
            Timber.Forest::class.java.name,
            Timber.Tree::class.java.name,
            Timber.DebugTree::class.java.name,
            LanternTree::class.java.name,
        )

        /** `DebugTree`'s rule: an anonymous class (`Foo$1`) takes the name of the class around it. */
        val ANONYMOUS_CLASS = Regex("""(\$\d+)+$""")

        const val UNKNOWN_TAG = "Timber"

        fun classTag(frame: StackTraceElement): String = frame.className.substringAfterLast('.').replace(ANONYMOUS_CLASS, "")
    }
}
