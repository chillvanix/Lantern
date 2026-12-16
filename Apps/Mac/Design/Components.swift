//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import AppKit
import LanternKit
import SwiftUI

/// Small tinted capsule: types, methods, categories.
struct Badge: View {
    let text: String
    var color: Color = .secondary
    var monospaced = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Text(text)
            .font(monospaced ? .code(size: 10.5, weight: .semibold) : .system(size: 10.5, weight: .semibold, design: .rounded))
            // Darker on light backgrounds: orange or green text on its own pale tint reads at
            // under 3:1 otherwise.
            .foregroundStyle(colorScheme == .light ? color.mix(with: .black, by: 0.3) : color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
            .lineLimit(1)
            .fixedSize()
    }
}

struct MethodBadge: View {
    let method: String
    var body: some View {
        Badge(text: method.uppercased(), color: HTTPStyle.color(forMethod: method), monospaced: true)
    }
}

struct StatusBadge: View {
    let transaction: HTTPTransaction

    var body: some View {
        switch (transaction.state, transaction.statusCode) {
        case (.pending, _):
            ProgressView().controlSize(.mini)
        case (.failed, _):
            Badge(text: "ERR", color: .red, monospaced: true)
        case (_, let code?) where transaction.redirectedTo != nil:
            Badge(text: "\(code) →", color: transaction.statusColor, monospaced: true)
                .help("Redirected to \(transaction.redirectedTo ?? "")")
        case (_, let code?):
            Badge(text: String(code), color: transaction.statusColor, monospaced: true)
        default:
            Badge(text: "—")
        }
    }
}

struct StatusDot: View {
    let status: Session.Status

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .shadow(color: color.opacity(status == .connected ? 0.7 : 0), radius: 3)
            .help(help)
    }

    private var color: Color {
        switch status {
        case .connected: .green
        case .connecting: .orange
        case .disconnected: .secondary.opacity(0.5)
        }
    }

    private var help: String {
        switch status {
        case .connected: "Connected"
        case .connecting: "Connecting…"
        case .disconnected(let reason): reason.map { "Disconnected: \($0)" } ?? "Disconnected"
        }
    }
}

/// The inspected app's icon, or a monogram tile when the SDK couldn't read one.
struct AppIconView: View {
    let session: Session
    var size: CGFloat = 32

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
        Group {
            if let data = session.info?.icon, data.count <= 512 * 1024, let image = NSImage(data: data) {
                Image(nsImage: image).resizable().interpolation(.high)
            } else {
                let tint = Palette.color(for: session.bundleID.isEmpty ? session.appName : session.bundleID)
                ZStack {
                    LinearGradient(colors: [tint.opacity(0.85), tint], startPoint: .top, endPoint: .bottom)
                    Text(String(session.appName.prefix(1)).uppercased())
                        .font(.system(size: size * 0.5, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.black.opacity(0.08), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.12), radius: size * 0.04, y: size * 0.02)
        .saturation(session.status.isDisconnected ? 0.2 : 1)
        .opacity(session.status.isDisconnected ? 0.75 : 1)
    }
}

/// A rounded panel with an optional header, used across Overview and inspectors.
struct Card<Content: View>: View {
    var title: String?
    var systemImage: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                Label(title, systemImage: systemImage ?? "circle")
                    .labelStyle(CardTitleLabelStyle(showsIcon: systemImage != nil))
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.hairline.opacity(0.6), lineWidth: 0.5))
    }
}

private struct CardTitleLabelStyle: LabelStyle {
    let showsIcon: Bool

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            if showsIcon { configuration.icon.foregroundStyle(Color.lantern) }
            configuration.title
        }
        .font(.system(size: 11, weight: .semibold))
        .textCase(.uppercase)
        .foregroundStyle(.secondary)
    }
}

/// Label/value line for info cards.
struct InfoRow: View {
    let label: String
    let value: String
    var monospaced = false

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value)
                .font(monospaced ? .code(.body) : .body)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
                .lineLimit(2)
                .truncationMode(.middle)
        }
        .font(.callout)
    }
}

/// Copy-to-clipboard button with a brief checkmark.
struct CopyButton: View {
    let text: () -> String
    var label = "Copy"
    @State private var copied = false

    var body: some View {
        Button {
            Pasteboard.copy(text())
            withAnimation(.snappy) { copied = true }
            Task {
                try? await Task.sleep(for: .seconds(1.2))
                withAnimation(.snappy) { copied = false }
            }
        } label: {
            Label(copied ? "Copied" : label, systemImage: copied ? "checkmark" : "doc.on.doc")
                .contentTransition(.symbolEffect(.replace))
        }
        .help("Copy to Clipboard")
    }
}

/// Scrollable, selectable monospaced text.
struct CodeBlock: View {
    let text: AttributedString

    init(_ text: AttributedString) { self.text = text }
    init(plain: String) { self.text = AttributedString(plain) }

    var body: some View {
        ScrollView {
            Text(text)
                .font(.code(size: 12))
                .lineSpacing(2)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(14)
        }
        .background(Color.codeBackground)
    }
}

/// Checkerboard behind transparent images.
struct Checkerboard: View {
    var body: some View {
        Canvas { context, size in
            let tile: CGFloat = 8
            for row in 0..<Int(size.height / tile) + 1 {
                for column in 0..<Int(size.width / tile) + 1 where (row + column).isMultiple(of: 2) {
                    context.fill(Path(CGRect(x: CGFloat(column) * tile, y: CGFloat(row) * tile, width: tile, height: tile)),
                                 with: .color(.gray.opacity(0.12)))
                }
            }
        }
    }
}

/// A filter row's height: that of a segmented control, the tallest thing any of them holds.
private let toolFilterRowHeight: CGFloat = 24

extension View {
    /// A tool's filters in a bar above its list. When the window is too narrow for them (an
    /// inspector open beside the list, say), the bar scrolls sideways: filters that insist on
    /// their width make the split view wider than the window, which then cuts off both edges.
    func filters<Filters: View>(@ViewBuilder _ filters: () -> Filters) -> some View {
        let filters = filters()
        return VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                filters
                ScrollView(.horizontal, showsIndicators: false) { filters }
            }
            .filterBar()
            self
        }
    }

    /// The same, with a shorter version of the filters to try before scrolling. Not nested
    /// view-that-fits: inside the scroll view there's no width limit, so a nested one would
    /// always pick the long version.
    func filters<Filters: View, Compact: View>(
        @ViewBuilder _ filters: () -> Filters, @ViewBuilder compact: () -> Compact
    ) -> some View {
        let full = filters()
        let compact = compact()
        return VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                full
                compact
                ScrollView(.horizontal, showsIndicators: false) { compact }
            }
            .filterBar()
            self
        }
    }

    /// A header bar over a tool or one of its panes. macOS 26 draws no material behind it: the
    /// window's own glass already sets the toolbar apart.
    func filterBar() -> some View {
        // One minimum height for every bar, so lists don't jump between tools and the two
        // panes of a split tool (Push) end their headers on the same line.
        frame(minHeight: toolFilterRowHeight)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .barBackground()
            .overlay(alignment: .bottom) { Divider() }
    }

    /// The bar material behind a strip at the top or bottom of a list, before macOS 26 only:
    /// there the window's glass already sets it apart.
    func barBackground() -> some View {
        background {
            if #unavailable(macOS 26) { Rectangle().fill(.bar) }
        }
    }
}
