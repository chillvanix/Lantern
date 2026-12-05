//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.support

/**
 * The code that called a logging function, found on the stack: Kotlin has no `#fileID` and
 * `#line` like Swift, so this is how a log entry learns its `location`.
 *
 * Walking the stack costs a few microseconds, which a debug build can afford for a log call;
 * Timber's `DebugTree` does the same for every line to find its tag.
 */
internal object CallSite {
    /** The innermost frame of [stack] whose class isn't one of [skipping] (the logging code itself). */
    fun find(stack: Array<StackTraceElement>, skipping: Set<String>): StackTraceElement? =
        stack.firstOrNull { it.className !in skipping }

    /** `File.kt:42`, or `null` when the class was compiled without its file name. */
    fun location(frame: StackTraceElement): String? {
        val file = frame.fileName ?: return null
        return if (frame.lineNumber > 0) "$file:${frame.lineNumber}" else file
    }
}
