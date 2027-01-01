//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import AppKit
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

/// The page itself, separate from its scroll view so it can be rendered offscreen: the app up
/// top, then grouped sections in one calm column, the way System Settings lays out a page.
/// Plain stacks rather than a grouped `Form`, which an offscreen render can't draw.
struct OverviewContent: View {
    let session: Session

    var body: some View {
        VStack(spacing: 24) {
            Header(session: session)
            ActivitySection(session: session)
            if let info = session.info {
                ApplicationSection(session: session, info: info)
                DeviceSection(info: info)
                ConnectionSection(session: session, info: info)
                SandboxSection(session: session, info: info)
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 20)
        .padding(.bottom, 32)
        .frame(maxWidth: 640)
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Header

private struct Header: View {
    let session: Session

    var body: some View {
        VStack(spacing: 8) {
            AppIconView(session: session, size: 84)
                .padding(.bottom, 4)
            Text(session.appName)
                .font(.system(size: 26, weight: .bold, design: .rounded))
            if let info = session.info {
                Text("\(info.bundleID) · \(info.appVersion) (\(info.buildNumber))")
                    .font(.code(.callout))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            HStack(spacing: 6) {
                StatusBadgeLabel(status: session.status)
                if let info = session.info {
                    Badge(text: info.isSimulator ? "Simulator" : "\(info.systemName) device", color: .purple)
                    if info.isInjected == true { Badge(text: "No SDK", color: .teal) }
                }
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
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

// MARK: - Sections

/// A titled group of rows on a rounded fill, System Settings style.
private struct GroupedSection<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 12)
            VStack(spacing: 0) { content }
                .background(.fill.quaternary)
                // Clipped, so a hovered first or last row keeps the group's rounded corners.
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }
}

/// The line between two rows, starting where the text does.
private struct RowDivider: View {
    var leading: CGFloat = 12

    var body: some View {
        Divider().padding(.leading, leading)
    }
}

/// What the app has done so far; each row opens the tool that shows it.
private struct ActivitySection: View {
    let session: Session

    var body: some View {
        GroupedSection(title: "Activity") {
            ActivityRow(title: "Requests", symbol: "network", tint: .blue,
                        value: session.network.transactions.count.formatted()) { session.tool = .network }
            RowDivider(leading: 48)
            ActivityRow(title: "Failed requests", symbol: "exclamationmark.triangle.fill", tint: .red,
                        value: session.network.failedCount.formatted(),
                        isAlert: session.network.failedCount > 0) { session.tool = .network }
            RowDivider(leading: 48)
            ActivityRow(title: "Log entries", symbol: "text.alignleft", tint: .teal, value: logsValue) { session.tool = .logs }
            RowDivider(leading: 48)
            ActivityRow(title: "Defaults keys", symbol: "slider.horizontal.3", tint: .orange, value: defaultsValue) {
                session.tool = .defaults
            }
            if session.supports(.database) {
                RowDivider(leading: 48)
                // The list is read when the Database tab first opens; until then there's no count.
                ActivityRow(title: "Databases", symbol: "cylinder.split.1x2", tint: .indigo,
                            value: session.databases.hasLoaded ? session.databases.files.count.formatted() : "") {
                    session.tool = .database
                }
            }
        }
    }

    private var logsValue: String {
        let errors = session.logs.errorCount
        let count = session.logs.entries.count.formatted()
        return errors == 0 ? count : "\(count) · \(errors) \(errors == 1 ? "error" : "errors")"
    }

    private var defaultsValue: String {
        let changed = session.defaults.recentlyChanged.count
        let count = session.defaults.entries.count.formatted()
        return changed == 0 ? count : "\(count) · \(changed) changed"
    }
}

private struct ActivityRow: View {
    let title: String
    let symbol: String
    let tint: Color
    let value: String
    var isAlert = false
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 24, height: 24)
                    .background(tint.gradient, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                Text(title)
                Spacer(minLength: 8)
                Text(value)
                    .monospacedDigit()
                    .fontWeight(isAlert ? .semibold : .regular)
                    .foregroundStyle(isAlert ? AnyShapeStyle(.readable(.red)) : AnyShapeStyle(.secondary))
                    .contentTransition(.numericText())
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .font(.callout)
            .padding(.horizontal, 12)
            .frame(height: 38)
            .contentShape(Rectangle())
            .background(isHovered ? Color.primary.opacity(0.05) : .clear)
            .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: value)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityHint("Opens \(title.lowercased())")
    }
}

/// Label/value rows separated by hairlines.
private struct InfoRows: View {
    struct Row: Identifiable {
        let label: String
        let value: String
        var monospaced = false
        var id: String { label }
    }

    let rows: [Row]

    var body: some View {
        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
            if index > 0 { RowDivider() }
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(row.label)
                Spacer(minLength: 12)
                Text(row.value)
                    .font(row.monospaced ? .code(.callout) : .callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            .font(.callout)
            .padding(.horizontal, 12)
            .frame(minHeight: 36)
        }
    }
}

private struct ApplicationSection: View {
    let session: Session
    let info: AppInfo

    var body: some View {
        GroupedSection(title: "Application") {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                VStack(spacing: 0) {
                    InfoRows(rows: [
                        .init(label: "Version", value: info.appVersion),
                        .init(label: "Build", value: info.buildNumber),
                        .init(label: "Launched", value: info.launchDate.formatted(date: .omitted, time: .standard)),
                        .init(label: session.disconnectedAt == nil ? "Running for" : "Ran for",
                              value: Format.uptime(since: info.launchDate, now: session.disconnectedAt ?? context.date)),
                    ])
                }
            }
        }
    }
}

private struct DeviceSection: View {
    let info: AppInfo

    var body: some View {
        let isMac = info.systemName == "macOS"
        GroupedSection(title: "Device") {
            InfoRows(rows: [
                .init(label: "Name", value: info.deviceName),
                .init(label: "Model", value: info.deviceModel, monospaced: true),
                .init(label: "System", value: "\(info.systemName) \(info.systemVersion)"),
                .init(label: "Kind", value: info.isSimulator ? "Simulator" : (isMac ? "Mac" : "Physical device")),
            ] + optionalRows(info))
        }
    }

    private func optionalRows(_ info: AppInfo) -> [InfoRows.Row] {
        var rows: [InfoRows.Row] = []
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
}

private struct ConnectionSection: View {
    let session: Session
    let info: AppInfo

    var body: some View {
        GroupedSection(title: "Connection") {
            InfoRows(rows: rows)
            if !info.plugins.isEmpty {
                RowDivider()
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text("Plugins").font(.callout)
                    Spacer(minLength: 12)
                    FlowLayout(spacing: 6) {
                        ForEach(info.plugins, id: \.self) { plugin in
                            Badge(text: plugin.rawValue.capitalized, color: .green)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 360, alignment: .trailing)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
            }
        }
    }

    private var rows: [InfoRows.Row] {
        var rows: [InfoRows.Row] = [.init(label: "Status", value: statusText)]
        if let route = session.route {
            let path = switch route {
            case .simulator: "loopback"
            case .usb: "usbmuxd"
            }
            rows.append(.init(label: "Transport", value: "\(route.title) · \(path)"))
        }
        if let since = session.connectedSince {
            rows.append(.init(label: "Connected at", value: since.formatted(date: .omitted, time: .standard)))
        }
        let mismatch = info.protocolVersion == LanternService.protocolVersion ? "" : " (mismatch)"
        let injected = info.isInjected == true ? " (inserted at launch)" : ""
        rows.append(.init(label: "SDK", value: "Lantern \(info.sdkVersion)\(injected) · protocol v\(info.protocolVersion)\(mismatch)"))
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

private struct SandboxSection: View {
    let session: Session
    let info: AppInfo

    var body: some View {
        GroupedSection(title: "Sandbox") {
            VStack(alignment: .leading, spacing: 10) {
                Text(info.isSimulator ? "The app's container, on this Mac." : "The app's container on the device.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text(Self.abbreviated(info.sandboxPath))
                    .font(.code(size: 11.5))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 8) {
                    Button("Browse Files", systemImage: "folder") { session.tool = .files }
                    if canReveal {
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
            .padding(12)
        }
    }

    private var canReveal: Bool {
        info.isSimulator && FileManager.default.fileExists(atPath: info.sandboxPath)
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
        // Its own width, not all it was offered, so a trailing frame can line it up on the right.
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: width, height: height)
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
