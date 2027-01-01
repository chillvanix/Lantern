//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import LanternHost
import SwiftUI

/// Text with its colours worked out, ready for a text view. Never changed once made, so it can be
/// made away from the main thread.
nonisolated struct StyledText: @unchecked Sendable, Equatable {
    let value: NSAttributedString

    static func == (lhs: StyledText, rhs: StyledText) -> Bool { lhs.value === rhs.value }
}

/// Colours for JSON laid out by ``JSONText``.
nonisolated enum JSONHighlighter {
    /// Beyond this many pieces, colouring takes longer than it's worth: the text stays plain.
    private static let runLimit = 60_000

    static func highlight(_ json: JSONText) -> StyledText {
        let text = NSMutableAttributedString(string: json.text, attributes: CodeText.attributes)
        guard json.runs.count <= runLimit else { return StyledText(value: text) }
        text.beginEditing()
        for run in json.runs {
            text.addAttribute(.foregroundColor, value: color(for: run.token), range: run.range)
        }
        text.endEditing()
        return StyledText(value: text)
    }

    /// The same for a short JSON shown in a `Text`.
    static func attributedString(_ json: JSONText) -> AttributedString {
        var text = AttributedString(json.text)
        for run in json.runs {
            guard let range = Range(run.range, in: text) else { continue }
            text[range].foregroundColor = Color(nsColor: color(for: run.token))
        }
        return text
    }

    static func color(for token: JSONText.Token) -> NSColor {
        switch token {
        case .key: .systemPurple
        case .string: .systemRed
        case .number: .systemBlue
        case .keyword: .systemPink
        case .punctuation: .secondaryLabelColor
        }
    }
}
