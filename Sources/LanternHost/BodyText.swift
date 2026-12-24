//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit

extension Data {
    /// The data as UTF-8 text, or `nil` when it isn't text.
    ///
    /// - Parameter isCutOff: The data is the start of something longer. A cut can fall inside a
    ///   character, which outside English is most of them; what's left of it is dropped.
    public func utf8Text(isCutOff: Bool = false) -> String? {
        if let text = String(data: self, encoding: .utf8) { return text }
        guard isCutOff else { return nil }
        for dropped in 1...3 where count > dropped {
            if let text = String(data: dropLast(dropped), encoding: .utf8) { return text }
        }
        return nil
    }

    /// Whether the data reads as text, going by its first 4 KB.
    ///
    /// - Parameter isCutOff: as in ``utf8Text(isCutOff:)``.
    public func looksLikeText(isCutOff: Bool = false) -> Bool {
        guard let text = prefix(4_096).utf8Text(isCutOff: isCutOff || count > 4_096) else { return false }
        return !text.contains("\0")
    }
}

extension HTTPBody {
    /// The body as text, as much of it as was captured; `nil` when it isn't text.
    public var text: String? { data.utf8Text(isCutOff: isTruncated) }
}
