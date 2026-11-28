//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Testing
@testable import Lantern

/// Suites that install the interceptor or reconfigure `NetworkRecorder.shared` share one
/// process-wide recorder. Swift Testing runs suites in parallel and `.serialized` only
/// orders tests inside a suite, so they nest here to run one at a time.
@Suite(.serialized)
enum SharedNetworkState {
    /// Every test that configures the recorder uses the same set, so a configuration made
    /// by a suite running in parallel (Alamofire's) never changes what another one sees.
    static let redactedHeaders: Set<String> = ["Authorization", "Set-Cookie"]
}
