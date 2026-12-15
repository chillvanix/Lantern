//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import AppKit
import LanternKit
import SwiftUI

/// Renders arbitrary bytes the best way it can: image, JSON, property list, text or hex.
struct DataPreview: View {
    enum Kind: Equatable {
        case image, json, propertyList, sqlite, text, binary
    }

    let data: Data
    var contentType: String?
    var fileName: String?

    var body: some View {
        switch kind {
        case .image:
            ImagePreview(data: data)
        case .json:
            CodeBlock(JSONHighlighter.highlight(data))
        case .propertyList:
            if let value = propertyList {
                PlistOutline(value: value)
            } else {
                CodeBlock(plain: Format.hexDump(data))
            }
        case .sqlite:
            ContentUnavailableView {
                Label("SQLite Database", systemImage: "cylinder.split.1x2")
            } description: {
                Text("Browse its tables and run SQL in the Database tab.")
            }
        case .text:
            CodeBlock(plain: String(decoding: data, as: UTF8.self))
        case .binary:
            CodeBlock(plain: Format.hexDump(data))
        }
    }

    var kind: Kind {
        let type = contentType?.lowercased() ?? ""
        let ext = (fileName.map { ($0 as NSString).pathExtension.lowercased() }) ?? ""
        if data.starts(with: Data("SQLite format 3".utf8)) { return .sqlite }
        if data.starts(with: Data("bplist00".utf8)) || ext == "plist" { return .propertyList }
        if type.hasPrefix("image/") || ["png", "jpg", "jpeg", "gif", "heic", "webp", "tiff", "svg"].contains(ext),
           let image = NSImage(data: data), Self.isReasonable(image.size) {
            return .image
        }
        if type.contains("json") || ext == "json" || JSONHighlighter.isJSON(data) { return .json }
        if let text = String(data: data.prefix(4096), encoding: .utf8), !text.contains("\0") { return .text }
        return .binary
    }

    /// Untrusted bytes: an SVG can declare any size. Refuse to lay out absurd images.
    static func isReasonable(_ size: NSSize) -> Bool {
        size.width.isFinite && size.height.isFinite && size.width > 0 && size.height > 0
            && size.width * size.height <= 100_000_000
    }

    private var propertyList: PlistValue? {
        (try? PropertyListSerialization.propertyList(from: data, format: nil)).flatMap(PlistValue.init(foundation:))
    }
}

private struct ImagePreview: View {
    let data: Data

    var body: some View {
        if let image = NSImage(data: data) {
            VStack(spacing: 10) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(maxWidth: min(image.size.width, 520), maxHeight: min(image.size.height, 520))
                    .background(Checkerboard())
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .shadow(color: .black.opacity(0.15), radius: 8, y: 2)
                Text("\(String(format: "%.0f × %.0f", image.size.width, image.size.height)) px · \(Format.bytes(data.count))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.codeBackground)
        }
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
