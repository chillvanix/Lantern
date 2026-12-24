//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import LanternHost
import SwiftUI

/// Scrollable, selectable monospaced text of any length.
///
/// A text view rather than SwiftUI's `Text`, which lays out everything at once and freezes the
/// window for seconds over a megabyte. ⌘F searches in it when it has the focus.
struct CodeBlock: View {
    private let content: CodeText.Content

    init(_ text: StyledText) { content = .styled(text) }
    init(plain: String) { content = .plain(plain) }

    var body: some View {
        CodeText(content: content).background(Color.codeBackground)
    }
}

struct CodeText: NSViewRepresentable {
    enum Content: Equatable {
        case plain(String)
        case styled(StyledText)
    }

    let content: Content

    nonisolated static var attributes: [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 2
        return [.font: NSFont.code(size: 12), .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph]
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        guard let textView = scrollView.documentView as? NSTextView else { return scrollView }
        textView.isEditable = false
        textView.isSelectable = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.textContainerInset = NSSize(width: 9, height: 14)
        textView.backgroundColor = .textBackgroundColor
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard context.coordinator.shown != content, let textView = scrollView.documentView as? NSTextView else { return }
        context.coordinator.shown = content
        let text = switch content {
        case .plain(let string): NSAttributedString(string: string, attributes: Self.attributes)
        case .styled(let styled): styled.value
        }
        textView.textStorage?.setAttributedString(text)
        textView.scrollToBeginningOfDocument(nil)
    }

    /// Fills what it's given. Inside a scroll view, which offers no height, it asks for its lines.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite else { return nil }
        if let height = proposal.height, height.isFinite { return CGSize(width: width, height: height) }
        let text = (nsView.documentView as? NSTextView)?.string ?? ""
        let lines = text.utf8.prefix(20_000).reduce(1) { $1 == UInt8(ascii: "\n") ? $0 + 1 : $0 }
        return CGSize(width: width, height: CGFloat(lines) * 18 + 28)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var shown: Content?
    }
}

/// Plain-text code editor with every "smart" substitution off — curly quotes break JSON and SQL.
struct CodeEditor: NSViewRepresentable {
    @Binding var text: String
    /// Off for text that isn't JSON (HTTP headers, SQL), which the colouring would only garble.
    var highlightsJSON = true

    /// Where the first character sits, for a placeholder laid over an empty editor.
    static let textOrigin = CGPoint(x: 15, y: 12)
    private static var attributes: [NSAttributedString.Key: Any] { [.font: NSFont.code(size: 12.5), .foregroundColor: NSColor.labelColor] }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        guard let textView = scrollView.documentView as? NSTextView else { return scrollView }
        textView.font = .code(size: 12.5)
        textView.typingAttributes = Self.attributes
        textView.isRichText = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.textContainerInset = NSSize(width: 10, height: 12)
        textView.backgroundColor = .textBackgroundColor
        textView.string = text
        textView.delegate = context.coordinator
        if highlightsJSON { JSONSyntax.highlight(textView.textStorage) }
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.text = $text
        guard let textView = scrollView.documentView as? NSTextView, textView.string != text else { return }
        // Through the text view's own editing, so that ⌘Z brings back what a template, a picked
        // table or Format replaced. Setting `string` would leave the undo history describing text
        // that's no longer there.
        let whole = NSRange(location: 0, length: (textView.string as NSString).length)
        guard textView.shouldChangeText(in: whole, replacementString: text) else { return }
        // With attributes: an empty text has none to pass on, and the new one would be in Helvetica.
        textView.textStorage?.replaceCharacters(in: whole, with: NSAttributedString(string: text, attributes: Self.attributes))
        textView.didChangeText()
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text, highlightsJSON: highlightsJSON) }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        private let highlightsJSON: Bool
        /// Each editor's own: on the window's, ⌘Z would reach edits of an editor that's gone.
        private let undoManager = UndoManager()

        init(text: Binding<String>, highlightsJSON: Bool) {
            self.text = text
            self.highlightsJSON = highlightsJSON
        }

        func undoManager(for view: NSTextView) -> UndoManager? { undoManager }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            if highlightsJSON { JSONSyntax.highlight(textView.textStorage) }
            // Not when the change came from the binding: that's a view update, no time to write.
            if text.wrappedValue != textView.string { text.wrappedValue = textView.string }
        }
    }
}

/// What ⌘F searches: the code the cursor is in, else the tool's list through its search field.
enum FindCommand {
    static func perform() {
        guard let window = NSApplication.shared.keyWindow else { return }
        if let textView = searchedText(from: window.firstResponder) {
            let sender = NSMenuItem()
            sender.tag = NSTextFinder.Action.showFindInterface.rawValue
            textView.performTextFinderAction(sender)
        } else if let search = window.toolbar?.items.lazy.compactMap({ $0 as? NSSearchToolbarItem }).first {
            search.beginSearchInteraction()
        } else {
            NSSound.beep()
        }
    }

    /// The code the cursor is in, or whose find bar it's in.
    private static func searchedText(from responder: NSResponder?) -> NSTextView? {
        if let textView = responder as? NSTextView, textView.usesFindBar { return textView }
        var view = (responder as? NSView)?.superview
        while let current = view {
            if let scrollView = current as? NSScrollView, scrollView.isFindBarVisible { return scrollView.documentView as? NSTextView }
            view = current.superview
        }
        return nil
    }
}

/// Colours JSON in place inside an editable text view: keys, strings, numbers, literals.
/// Only foreground colours change, so typing, selection and undo are unaffected.
enum JSONSyntax {
    static func highlight(_ storage: NSTextStorage?) {
        guard let storage else { return }
        let text = storage.string as NSString
        let whole = NSRange(location: 0, length: text.length)
        storage.beginEditing()
        storage.addAttribute(.foregroundColor, value: NSColor.labelColor, range: whole)
        var index = 0
        var stack: [unichar] = []
        var expectingKey = false
        while index < text.length {
            let char = text.character(at: index)
            switch char {
            case 0x7B, 0x5B: // { [
                stack.append(char)
                expectingKey = char == 0x7B
                paint(storage, NSRange(location: index, length: 1), .secondaryLabelColor)
                index += 1
            case 0x7D, 0x5D: // } ]
                _ = stack.popLast()
                paint(storage, NSRange(location: index, length: 1), .secondaryLabelColor)
                index += 1
            case 0x2C: // ,
                expectingKey = stack.last == 0x7B
                index += 1
            case 0x3A: // :
                expectingKey = false
                paint(storage, NSRange(location: index, length: 1), .secondaryLabelColor)
                index += 1
            case 0x22: // "
                var end = index + 1
                while end < text.length, text.character(at: end) != 0x22 {
                    end += text.character(at: end) == 0x5C ? 2 : 1
                }
                let range = NSRange(location: index, length: min(end + 1, text.length) - index)
                paint(storage, range, expectingKey ? .systemPurple : .systemRed)
                index = range.upperBound
            case 0x2D, 0x30...0x39, 0x74, 0x66, 0x6E: // - digits t f n
                var end = index
                while end < text.length, !delimiters.contains(text.character(at: end)) { end += 1 }
                let range = NSRange(location: index, length: max(end - index, 1))
                let isLiteral = char == 0x74 || char == 0x66 || char == 0x6E
                paint(storage, range, isLiteral ? .systemPink : .systemBlue)
                index = range.upperBound
            default:
                index += 1
            }
        }
        storage.endEditing()
    }

    private static let delimiters: Set<unichar> = [0x2C, 0x7D, 0x5D, 0x3A, 0x20, 0x0A, 0x0D, 0x09]

    private static func paint(_ storage: NSTextStorage, _ range: NSRange, _ color: NSColor) {
        storage.addAttribute(.foregroundColor, value: color, range: range)
    }
}
