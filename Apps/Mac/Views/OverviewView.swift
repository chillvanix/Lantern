//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import AppKit
import LanternHost
import LanternKit
import SwiftUI

struct OverviewView: View {
    let session: Session

    var body: some View {
        ScrollView {
            OverviewContent(session: session)
        }
    }
}

/// The page itself, separate from its scroll view so it can be rendered offscreen.
struct OverviewContent: View {
    let session: Session

    var body: some View {
            VStack(alignment: .leading, spacing: 20) {
                Header(session: session)
                StatTiles(session: session)
                // A real grid, not an adaptive one: cards in a row share their height,
                // and the four of them always form a tidy 2 × 2.
                Grid(horizontalSpacing: 16, verticalSpacing: 16) {
                    GridRow {
                        ApplicationCard(session: session)
                        DeviceCard(session: session)
                    }
                    GridRow {
                        ConnectionCard(session: session)
                        SandboxCard(session: session)
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 1100)
            .frame(maxWidth: .infinity)
    }
}

private struct Header: View {
    let session: Session

    var body: some View {
        HStack(spacing: 18) {
            AppIconView(session: session, size: 76)
            VStack(alignment: .leading, spacing: 6) {
                Text(session.appName)
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                Text(session.bundleID)
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                HStack(spacing: 6) {
                    if let info = session.info {
                        Badge(text: "v\(info.appVersion) (\(info.buildNumber))", color: .lantern)
                        Badge(text: "\(info.systemName) \(info.systemVersion)", color: .blue)
                        if info.isSimulator { Badge(text: info.deviceKind, color: .purple) }
                    }
                    StatusBadgeLabel(status: session.status)
                }
            }
            Spacer()
        }
        .padding(20)
        .background {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(LinearGradient(colors: [Color.lantern.opacity(0.16), Color.lantern.opacity(0.03)], startPoint: .topLeading, endPoint: .bottomTrailing))
        }
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.lantern.opacity(0.25), lineWidth: 0.5))
    }
}

private struct StatusBadgeLabel: View {
    let status: Session.Status

    var body: some View {
        switch status {
        case .connected: Badge(text: "● Connected", color: .green)
        case .connecting: Badge(text: "Connecting…", color: .orange)
        case .disconnected: Badge(text: "Disconnected", color: .secondary)
        }
    }
}

private struct StatTiles: View {
    let session: Session

    var body: some View {
        HStack(spacing: 12) {
            Tile(value: session.network.transactions.count, label: "Requests", symbol: "network", tint: .blue) { session.tool = .network }
            Tile(value: session.network.failedCount, label: "Failed", symbol: "exclamationmark.triangle.fill",
                 tint: session.network.failedCount > 0 ? .red : .secondary) { session.tool = .network }
            Tile(value: session.logs.entries.count, label: "Log Entries", symbol: "text.alignleft", tint: .teal) { session.tool = .logs }
            Tile(value: session.logs.errorCount, label: "Errors Logged", symbol: "xmark.octagon.fill",
                 tint: session.logs.errorCount > 0 ? .pink : .secondary) { session.tool = .logs }
            Tile(value: session.defaults.entries.count, label: "Defaults Keys", symbol: "slider.horizontal.3", tint: .lantern) { session.tool = .defaults }
        }
    }

    private struct Tile: View {
        let value: Int
        let label: String
        let symbol: String
        let tint: Color
        let action: () -> Void
        @State private var isHovered = false

        var body: some View {
            Button(action: action) {
                VStack(alignment: .leading, spacing: 8) {
                    Image(systemName: symbol)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(tint)
                    Text(value.formatted())
                        .font(.system(size: 26, weight: .bold, design: .rounded).monospacedDigit())
                        .contentTransition(.numericText(value: Double(value)))
                    Text(label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(isHovered ? tint.opacity(0.6) : Color.hairline.opacity(0.6), lineWidth: isHovered ? 1 : 0.5))
                .animation(.snappy, value: value)
            }
            .buttonStyle(.plain)
            .onHover { isHovered = $0 }
        }
    }
}

// MARK: - Info cards

/// A titled panel that fills its grid cell, so neighbours line up.
private struct InfoCard<Content: View>: View {
    let title: String
    let symbol: String
    let tint: Color
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 26, height: 26)
                    .background(tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
            }
            .padding(.bottom, 2)
            content
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.hairline.opacity(0.5), lineWidth: 0.5))
    }
}

/// Label/value rows separated by hairlines, like a grouped form.
private struct InfoTable: View {
    struct Row: Identifiable {
        let label: String
        let value: String
        var monospaced = false
        var id: String { label }
    }

    let rows: [Row]

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                if index > 0 { Divider() }
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(row.label)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Text(row.value)
                        .font(row.monospaced ? .system(.callout, design: .monospaced) : .callout)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                .font(.callout)
                .padding(.vertical, 7)
            }
        }
    }
}

private struct ApplicationCard: View {
    let session: Session

    var body: some View {
        InfoCard(title: "Application", symbol: "apps.iphone", tint: .lantern) {
            if let info = session.info {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    InfoTable(rows: [
                        .init(label: "Name", value: info.appName),
                        .init(label: "Bundle ID", value: info.bundleID, monospaced: true),
                        .init(label: "Version", value: info.appVersion),
                        .init(label: "Build", value: info.buildNumber),
                        .init(label: "Launched", value: info.launchDate.formatted(date: .omitted, time: .standard)),
                        .init(label: "Running for", value: Format.uptime(since: info.launchDate, now: context.date)),
                    ])
                }
            }
        }
    }
}

private struct DeviceCard: View {
    let session: Session

    var body: some View {
        InfoCard(title: "Device", symbol: session.info?.deviceSymbol ?? "iphone", tint: .blue) {
            if let info = session.info {
                InfoTable(rows: [
                    .init(label: "Name", value: info.deviceName),
                    .init(label: "Model", value: info.deviceModel, monospaced: true),
                    .init(label: "System", value: "\(info.systemName) \(info.systemVersion)"),
                    .init(label: "Kind", value: info.deviceKind),
                ] + optionalRows(info))
            }
        }
    }
}

private func optionalRows(_ info: AppInfo) -> [InfoTable.Row] {
    var rows: [InfoTable.Row] = []
    if let locale = info.locale {
        let name = Locale.current.localizedString(forIdentifier: locale) ?? locale
        rows.append(.init(label: "Locale", value: "\(name) (\(locale))"))
    }
    if let timeZone = info.timeZone {
        rows.append(.init(label: "Time Zone", value: timeZone))
    }
    if let udid = info.simulatorUDID {
        rows.append(.init(label: "Simulator ID", value: udid, monospaced: true))
    }
    return rows
}

private struct ConnectionCard: View {
    let session: Session

    var body: some View {
        InfoCard(title: "Connection", symbol: "bolt.horizontal.fill", tint: .green) {
            VStack(alignment: .leading, spacing: 12) {
                InfoTable(rows: rows)
                if let plugins = session.info?.plugins, !plugins.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Plugins").font(.callout).foregroundStyle(.secondary)
                        FlowLayout(spacing: 6) {
                            ForEach(plugins, id: \.self) { plugin in
                                Badge(text: plugin.rawValue.capitalized, color: .green)
                            }
                        }
                    }
                }
            }
        }
    }

    private var rows: [InfoTable.Row] {
        var rows: [InfoTable.Row] = [.init(label: "Status", value: statusText)]
        if let route = session.route {
            rows.append(.init(label: "Transport", value: route.detail, monospaced: route.source == .android))
        }
        if let since = session.connectedSince {
            rows.append(.init(label: "Connected at", value: since.formatted(date: .omitted, time: .standard)))
        }
        if let info = session.info {
            let mismatch = info.protocolVersion == LanternService.protocolVersion ? "" : " (mismatch)"
            let injected = info.isInjected == true ? " (inserted at launch)" : ""
            rows.append(.init(label: "SDK", value: "Lantern \(info.sdkVersion)\(injected) · protocol v\(info.protocolVersion)\(mismatch)"))
        }
        return rows
    }

    private var statusText: String {
        switch session.status {
        case .connected: session.isDemo ? "Demo (in-memory)" : "Connected"
        case .connecting: "Connecting…"
        case .disconnected(let reason): reason.map { "Disconnected — \($0)" } ?? "Disconnected"
        }
    }
}

private struct SandboxCard: View {
    let session: Session

    var body: some View {
        InfoCard(title: "Sandbox", symbol: "shippingbox.fill", tint: .orange) {
            if let info = session.info {
                VStack(alignment: .leading, spacing: 12) {
                    Text(location(of: info))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Text(Self.abbreviated(info.sandboxPath))
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .lineLimit(4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    Spacer(minLength: 0)
                    HStack(spacing: 8) {
                        Button("Browse Files", systemImage: "folder") { session.tool = .files }
                        if canReveal(info) {
                            Button("Reveal in Finder", systemImage: "arrow.up.forward.app") {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: info.sandboxPath)])
                            }
                        }
                        Spacer()
                        CopyButton(text: { info.sandboxPath }, label: "Copy Path")
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .frame(maxHeight: .infinity, alignment: .top)
            }
        }
    }

    private func canReveal(_ info: AppInfo) -> Bool {
        info.sandboxIsOnThisMac && FileManager.default.fileExists(atPath: info.sandboxPath)
    }

    private func location(of info: AppInfo) -> String {
        if info.sandboxIsOnThisMac { return "The app's container, on this Mac." }
        if info.platform == .android { return "The app's data directory on the \(info.deviceKind.lowercased())." }
        return "The app's container on the device."
    }

    /// `/Users/me/Library/…` → `~/Library/…`
    private static func abbreviated(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }
}

/// Wraps children onto new lines, left to right.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(subviews, width: bounds.width) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows = [Row()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if !rows[rows.count - 1].indices.isEmpty, rows[rows.count - 1].width + spacing + size.width > width {
                rows.append(Row())
            }
            var row = rows[rows.count - 1]
            row.width += (row.indices.isEmpty ? 0 : spacing) + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
            rows[rows.count - 1] = row
        }
        return rows.filter { !$0.indices.isEmpty }
    }
}
