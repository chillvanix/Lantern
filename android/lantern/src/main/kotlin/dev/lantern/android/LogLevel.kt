//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android

import dev.lantern.protocol.LogLevel as WireLogLevel

/**
 * How serious a [Lantern.log] message is; hosts filter and colour lines by it. The same levels
 * as the Swift SDK, so an app's lines look alike on both platforms. Logcat has no `Notice`:
 * such a line is written there as info.
 */
public enum class LogLevel {
    Debug,
    Info,
    Notice,
    Warning,
    Error,
    Fault,
    ;

    internal val wire: WireLogLevel
        get() = when (this) {
            Debug -> WireLogLevel.Debug
            Info -> WireLogLevel.Info
            Notice -> WireLogLevel.Notice
            Warning -> WireLogLevel.Warning
            Error -> WireLogLevel.Error
            Fault -> WireLogLevel.Fault
        }
}
