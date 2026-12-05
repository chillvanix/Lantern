//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android

/** The SDK's log levels, so that calls to [Lantern.log] compile in release builds. */
public enum class LogLevel {
    Debug,
    Info,
    Notice,
    Warning,
    Error,
    Fault,
}
