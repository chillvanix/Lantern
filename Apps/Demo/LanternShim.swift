//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

// The "Brew (no SDK)" target compiles the demo without the Lantern package, to try
// "Relaunch with Lantern" on an app that has never heard of it. These stand-ins keep the
// demo's `Lantern.log` calls compiling there; they write to the unified log, which the
// injected Lantern then picks up like any other app's output.

#if NO_LANTERN
import OSLog

enum Lantern {
    enum Level { case debug, info, notice, warning, error, fault }

    static func log(_ message: @autoclosure () -> String, level: Level = .info, category: String = "App") {
        let text = message()
        let logger = Logger(subsystem: "dev.lantern.demo", category: category)
        switch level {
        case .debug: logger.debug("\(text, privacy: .public)")
        case .info: logger.info("\(text, privacy: .public)")
        case .notice: logger.notice("\(text, privacy: .public)")
        case .warning, .error: logger.error("\(text, privacy: .public)")
        case .fault: logger.fault("\(text, privacy: .public)")
        }
    }
}
#endif
