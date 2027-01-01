//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import AppKit
import LanternHost
import LanternKit
import SwiftUI

/// Renders arbitrary bytes the best way it can: image, JSON, property list, text or hex.
struct DataPreview: View {
    let data: Data
    var contentType: String?
    var fileName: String?
    /// The data is only the start of something longer.
    var isCutOff = false

    /// What the data turned out to be. Worked out away from the main thread: a few megabytes of
    /// JSON take a noticeable moment.
    @State private var content: Content?

    nonisolated enum Content: @unchecked Sendable { // An image is only read once it's here.
        case preparing
        case image(NSImage, size: Int)
        case code(StyledText)
        case plain(String)
        case propertyList(PlistValue)
        case sqlite
    }

    private struct Source: Equatable {
        let data: Data
        let contentType: String?
        let fileName: String?
        let isCutOff: Bool
    }

    var body: some View {
        Group {
            switch content {
            case nil: Color.codeBackground
            case .preparing: ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .image(let image, let size): ImagePreview(image: image, size: size)
            case .code(let text): CodeBlock(text)
            case .plain(let text): CodeBlock(plain: text)
            case .propertyList(let value): PlistOutline(value: value)
            case .sqlite:
                ContentUnavailableView {
                    Label("SQLite Database", systemImage: "cylinder.split.1x2")
                } description: {
                    Text("Browse its tables and run SQL in the Database tab.")
                }
            }
        }
        .task(id: Source(data: data, contentType: contentType, fileName: fileName, isCutOff: isCutOff)) {
            // Most data is ready at once, and a spinner for one frame would only flicker.
            let spinner = Task {
                try await Task.sleep(for: .milliseconds(200))
                // The sleep can end just as the content is ready: then this would replace it.
                try Task.checkCancellation()
                content = .preparing
            }
            let ready = await withTaskCancellationHandler {
                await Self.content(of: data, contentType: contentType, fileName: fileName, isCutOff: isCutOff)
            } onCancel: {
                spinner.cancel() // Other data is shown by now.
            }
            spinner.cancel()
            if !Task.isCancelled { content = ready }
        }
    }

    @concurrent
    private nonisolated static func content(of data: Data, contentType: String?, fileName: String?, isCutOff: Bool) async -> Content {
        let type = contentType?.lowercased() ?? ""
        let ext = (fileName.map { ($0 as NSString).pathExtension.lowercased() }) ?? ""
        if data.starts(with: Data("SQLite format 3".utf8)) { return .sqlite }
        if data.starts(with: Data("bplist00".utf8)) || ext == "plist",
           let value = (try? PropertyListSerialization.propertyList(from: data, format: nil)).flatMap(PlistValue.init(foundation:)) {
            return .propertyList(value)
        }
        if type.hasPrefix("image/") || ["png", "jpg", "jpeg", "gif", "heic", "webp", "tiff", "svg"].contains(ext),
           let image = NSImage(data: data), isReasonable(image.size) {
            return .image(image, size: data.count)
        }
        // Labelled or not, only what reads as JSON is laid out as JSON.
        if type.contains("json") || ext == "json" || JSONText.isDocument(data), let json = JSONText(data) {
            return .code(JSONHighlighter.highlight(json))
        }
        guard data.looksLikeText(isCutOff: isCutOff) else { return .plain(Format.hexDump(data)) }
        return .plain(data.utf8Text(isCutOff: isCutOff) ?? String(decoding: data, as: UTF8.self))
    }

    /// Untrusted bytes: an SVG can declare any size. Refuse to lay out absurd images.
    private nonisolated static func isReasonable(_ size: NSSize) -> Bool {
        size.width.isFinite && size.height.isFinite && size.width > 0 && size.height > 0
            && size.width * size.height <= 100_000_000
    }
}

private struct ImagePreview: View {
    let image: NSImage
    let size: Int

    var body: some View {
        VStack(spacing: 10) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(maxWidth: min(image.size.width, 520), maxHeight: min(image.size.height, 520))
                .background(Checkerboard())
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .shadow(color: .black.opacity(0.15), radius: 8, y: 2)
            Text("\(String(format: "%.0f × %.0f", image.size.width, image.size.height)) px · \(Format.bytes(size))")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.codeBackground)
    }
}

/// Expandable tree of a property-list value.
struct PlistOutline: View {
    struct Node: Identifiable {
        let id: String
        let key: String
        let value: PlistValue
        var children: [Node]? {
            guard value.isContainer else { return nil }
            return value.children.map { Node(id: id + "/" + $0.key, key: $0.key, value: $0.value) }
        }
    }

    let value: PlistValue

    var body: some View {
        let roots = value.isContainer
            ? value.children.map { Node(id: $0.key, key: $0.key, value: $0.value) }
            : [Node(id: "value", key: "Value", value: value)]
        List(roots, children: \.children) { node in
            NodeRow(node: node)
        }
        .listStyle(.inset)
    }

    /// Key and value on one line when both fit; otherwise the value goes under the key with the
    /// whole width to itself, rather than the key wrapping and the row cutting both off. The
    /// type shows in the value's colour (and its tooltip), not in a badge that took a third of
    /// a narrow inspector.
    private struct NodeRow: View {
        let node: Node

        var body: some View {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    key.fixedSize()
                    Spacer(minLength: 12)
                    value.fixedSize()
                }
                VStack(alignment: .leading, spacing: 2) {
                    key
                        .lineLimit(1)
                        .truncationMode(.middle)
                    value
                        .lineLimit(3)
                        .truncationMode(.middle)
                }
            }
            .padding(.vertical, 2)
        }

        private var key: some View {
            Text(node.key).font(.code(.callout))
        }

        @ViewBuilder private var value: some View {
            if node.value.isContainer {
                Text(node.value.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help(node.value.kind.title)
            } else {
                Text(node.value.summary)
                    .font(.code(.callout))
                    .foregroundStyle(node.value.kind.color)
                    .textSelection(.enabled)
                    .help("\(node.value.kind.title): \(node.value.summary)")
            }
        }
    }
}
