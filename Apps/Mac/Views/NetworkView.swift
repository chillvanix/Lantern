//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import AppKit
import LanternHost
import LanternKit
import SwiftUI
import UniformTypeIdentifiers

struct NetworkView: View {
    @Environment(Workspace.self) private var workspace
    @Bindable var session: Session

    #if DEBUG
    @Environment(\.snapshotSelectsFirstRow) private var snapshotSelectsFirstRow
    #endif

    private var store: NetworkStore { session.network }
    private var selection: HTTPTransaction.ID? { session.networkView.selection }

    private var rows: [HTTPTransaction] {
        let state = session.networkView
        let query = TransactionQuery(method: state.method, text: state.query, outcome: state.filter.outcome)
        return store.transactions.filter(query.matches).sorted(using: state.sortOrder)
    }

    /// Longest finished request, for scaling the timing bars (capped so one 30 s timeout
    /// doesn't flatten everything else).
    private var slowest: TimeInterval {
        min(store.transactions.compactMap(\.duration).max() ?? 1, 5)
    }

    private var activeMocks: Int { session.mocks.count(where: \.isEnabled) }
    private var mocksTitle: String { activeMocks == 0 ? "Mocks" : "Mocks (\(activeMocks))" }

    private var methods: [String] { Array(Set(store.transactions.map(\.method))).sorted() }
    private var selected: HTTPTransaction? { store.transactions.first { $0.id == selection } }

    var body: some View {
        Table(rows, selection: $session.networkView.selection, sortOrder: $session.networkView.sortOrder) {
            TableColumn("Status", value: \.sortStatus) { StatusBadge(transaction: $0, isLive: !session.status.isDisconnected) }
                .width(min: 40, ideal: 58, max: 70)
            TableColumn("Method", value: \.method) { MethodBadge(method: $0.method) }
                .width(min: 48, ideal: 64, max: 80)
            TableColumn("URL", value: \.url) { transaction in
                // The path, which tells requests to one host apart, keeps its room. When the
                // whole address doesn't fit, the host shrinks to its first label ("api",
                // "cdn"); the inspector and the tooltip have the rest.
                HStack(spacing: 0) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) {
                            Text(transaction.host).foregroundStyle(.secondary)
                            Text(transaction.pathAndQuery)
                        }
                        .fixedSize()
                        HStack(spacing: 6) {
                            Text(Self.shortHost(transaction.host)).foregroundStyle(.secondary).fixedSize()
                            Text(transaction.pathAndQuery).truncationMode(.middle)
                        }
                    }
                    .help(transaction.url)
                    .layoutPriority(1)
                    if let operation = transaction.graphQLOperation {
                        Badge(text: operation, color: .indigo)
                            .padding(.leading, 6)
                            .layoutPriority(2)
                    }
                    if transaction.mockRuleID != nil {
                        Badge(text: "MOCK", color: .purple)
                            .padding(.leading, 6)
                            .layoutPriority(2)
                            .help("Answered by a mock rule; the network wasn't asked.")
                    }
                }
                .font(.code(.body))
                .lineLimit(1)
            }
            .width(min: 100, ideal: 520)
            TableColumn("Duration", value: \.sortDuration) { transaction in
                DurationCell(duration: transaction.duration, slowest: slowest)
            }
            .width(min: 64, ideal: 96, max: 160)
            TableColumn("Size", value: \.responseSize) { transaction in
                Text(transaction.responseBody == nil ? "—" : Format.compactBytes(transaction.responseSize))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .width(min: 48, ideal: 64, max: 90)
            .alignment(.numeric)
            TableColumn("Time", value: \.startDate) { transaction in
                Text(Format.time(transaction.startDate))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .help(Format.clock(transaction.startDate))
            }
            .width(min: 60, ideal: 72, max: 100)
        }
        // The table measures rows when it first shows them; rows inserted later get this height.
        // It matches what the badges need, so every row is the same height however it arrived.
        .environment(\.defaultMinListRowHeight, 26)
        .contextMenu(forSelectionType: HTTPTransaction.ID.self) { ids in
            if let transaction = store.transactions.first(where: { ids.contains($0.id) }) {
                Button("Copy URL") { Pasteboard.copy(transaction.url) }
                Button("Copy as cURL") { Pasteboard.copy(transaction.curlCommand) }
                if let text = transaction.responseBody?.text, !text.isEmpty {
                    Button("Copy Response Body") { Pasteboard.copy(text) }
                }
                Divider()
                // Only the captured prefix of a truncated body was recorded; a mock of it would
                // hand the app a cut-off response.
                let isTruncated = transaction.responseBody?.isTruncated == true
                Button(isTruncated ? "Mock This Response… (body too large to copy)" : "Mock This Response…") {
                    workspace.editMock(MockRule(recreating: transaction), for: session.bundleID)
                }
                .disabled(!session.supportsMocks || isTruncated)
                if let id = transaction.mockRuleID, session.mocks.contains(where: { $0.id == id }) {
                    Button("Show Mock Rule") {
                        session.mocksView.selection = [id]
                        session.tool = .mocks
                    }
                }
            }
        }
        .overlay { emptyState }
        .filters { filterContent }
        .searchable(text: $session.networkView.query, placement: .toolbar, prompt: "Filter URLs")
        #if DEBUG
        .task { if snapshotSelectsFirstRow { session.networkView.selection = rows.first { $0.method == "POST" }?.id ?? rows.first?.id } }
        #endif
        .toolbar {
            ToolbarItem {
                Button { session.tool = .mocks } label: {
                    Label(mocksTitle, systemImage: activeMocks > 0 ? "theatermasks.fill" : "theatermasks")
                }
                .foregroundStyle(activeMocks > 0 ? AnyShapeStyle(.purple) : AnyShapeStyle(.primary))
                .help(activeMocks > 0
                      ? "\(activeMocks) response mock\(activeMocks == 1 ? "" : "s") active: open Mocks"
                      : "Response mocks: answer matching requests with your own response")
            }
            ToolbarItem {
                Button(role: .destructive) { session.clearNetwork() } label: {
                    Label("Clear", systemImage: "trash")
                }
                .help("Clear recorded requests (⌘K)")
                .disabled(store.transactions.isEmpty)
            }
        }
        .inspector(isPresented: Binding(get: { selection != nil }, set: { if !$0 { session.networkView.selection = nil } })) {
            Group {
                if let selected {
                    TransactionDetailView(
                        transaction: selected,
                        tab: $session.networkView.detailTab,
                        isLive: !session.status.isDisconnected,
                        mockTitle: selected.mockRuleID.map { id in session.mocks.first { $0.id == id }?.title ?? "a rule since deleted" }
                    )
                } else {
                    ContentUnavailableView("Request Cleared", systemImage: "network.slash")
                }
            }
            // Flexible in both directions: an inspector whose height depends on its width
            // makes AppKit re-run constraint passes during live resize until it throws.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .inspectorColumnWidth(min: 300, ideal: 440, max: 640)
        }
    }

    /// `api.brew.coffee` → `api`: enough to tell hosts apart in a narrow column. An IP address
    /// stays whole: its first number tells nothing apart.
    static func shortHost(_ host: String) -> String {
        let labels = host.split(separator: ".")
        guard labels.count > 2, !labels.allSatisfy({ $0.allSatisfy(\.isNumber) }) else { return host }
        return String(labels[0])
    }

    private var filterContent: some View {
        HStack(spacing: 12) {
            Picker("Filter", selection: $session.networkView.filter) {
                ForEach(NetworkViewState.Filter.allCases) { filter in
                    // Counts stay out of the segments: a label that changes as requests come and go
                    // would resize every segment of the control while you watch.
                    Text(filter.rawValue).tag(filter)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()

            Menu {
                Picker("Method", selection: $session.networkView.method) {
                    Text("Any Method").tag(String?.none)
                    Divider()
                    ForEach(methods, id: \.self) { Text($0).tag(Optional($0)) }
                }
                .pickerStyle(.inline)
            } label: {
                Text(session.networkView.method ?? "Any Method")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            Spacer()
            Text(summary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }

    private var summary: String {
        var parts = [rows.count == 1 ? "1 request" : "\(rows.count) requests"]
        if store.failedCount > 0 { parts.append("\(store.failedCount) failed") }
        parts.append("\(Format.bytes(store.totalBytes)) received")
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private var emptyState: some View {
        if store.transactions.isEmpty {
            ContentUnavailableView {
                Label("No Requests Yet", systemImage: "network")
            } description: {
                Text("HTTP(S) requests made through URLSession appear here as they happen.")
            }
        } else if rows.isEmpty {
            let state = session.networkView
            if state.query.isEmpty {
                let kind = [state.filter == .all ? nil : state.filter.rawValue, state.method].compactMap(\.self).joined(separator: " ")
                ContentUnavailableView("No \(kind) Requests", systemImage: "line.3.horizontal.decrease.circle",
                                       description: Text("None of the \(store.transactions.count) recorded match the filter."))
            } else {
                ContentUnavailableView.search(text: state.query)
            }
        }
    }
}

// MARK: - Detail

struct TransactionDetailView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case response = "Response", request = "Request", headers = "Headers", curl = "cURL"
        var id: Self { self }
    }

    let transaction: HTTPTransaction
    /// Kept outside: stepping through requests with the arrow keys stays on one tab.
    @Binding var tab: Tab
    var isLive = true
    /// The mock rule that answered, by name.
    var mockTitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            summary
            Picker("Section", selection: $tab) {
                ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
            Divider()
            switch tab {
            case .response:
                BodyView(content: transaction.responseBody, placeholder: responsePlaceholder)
            case .request:
                BodyView(content: transaction.requestBody, placeholder: "No request body")
            case .headers:
                HeadersView(transaction: transaction)
            case .curl:
                VStack(spacing: 0) {
                    HStack {
                        Text("Paste into Terminal to replay this request.").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        CopyButton(text: { transaction.curlCommand })
                    }
                    .controlSize(.small)
                    .padding(10)
                    if let note = transaction.curlNote {
                        Label(note, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.readable(.orange))
                            .lineLimit(4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding([.horizontal, .bottom], 10)
                    }
                    Divider()
                    CodeBlock(plain: transaction.curlCommand)
                }
            }
        }
    }

    private var responsePlaceholder: String {
        guard transaction.state == .pending else { return "No response body" }
        return isLive ? "Waiting for response…" : "The app disconnected before the response came"
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                MethodBadge(method: transaction.method)
                Text(transaction.statusText)
                    .font(.headline)
                    .foregroundStyle(.readable(transaction.statusColor))
                    .lineLimit(1)
                Spacer(minLength: 8)
                if let duration = transaction.duration {
                    Label(Format.duration(duration), systemImage: "stopwatch")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
            }
            Text(transaction.url)
                .font(.code(.callout))
                .textSelection(.enabled)
                .lineLimit(5)
            // On a line of its own: next to the method and status, a long operation name made
            // the inspector wider than the window has room for, pushing the window's edges out.
            if let operation = transaction.graphQLOperation {
                Badge(text: "GraphQL · \(operation)", color: .indigo)
            }
            if let mockTitle {
                Label("Answered by mock: \(mockTitle)", systemImage: "theatermasks.fill")
                    .font(.callout)
                    .foregroundStyle(.readable(.purple))
                    .lineLimit(2)
                    .help("This response came from a mock rule; the request never reached the network.")
            }
            if let target = transaction.redirectedTo {
                // The next hop is its own row; this one ended by being followed.
                Label {
                    Text(target)
                        .font(.code(.callout))
                        .textSelection(.enabled)
                        .lineLimit(3)
                } icon: {
                    Image(systemName: "arrow.turn.down.right")
                }
                .foregroundStyle(.blue)
                .help("The app followed this redirect; the next request is listed separately.")
            }
            HStack(spacing: 14) {
                Label(transaction.startDate.formatted(date: .omitted, time: .standard), systemImage: "clock")
                if let body = transaction.responseBody {
                    Label(Format.bytes(body.totalSize), systemImage: "arrow.down.circle")
                }
                if let body = transaction.requestBody {
                    Label(Format.bytes(body.totalSize), systemImage: "arrow.up.circle")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            if let error = transaction.errorDescription {
                Label(error, systemImage: "exclamationmark.octagon.fill")
                    .font(.callout)
                    .foregroundStyle(.readable(.red))
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .padding(16)
    }
}

private struct BodyView: View {
    let content: HTTPBody?
    let placeholder: String

    var body: some View {
        if let content {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    if let type = content.contentType {
                        Text(type)
                            .font(.code(size: 10.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Text(Format.bytes(content.totalSize)).font(.caption).foregroundStyle(.secondary)
                    if content.isTruncated {
                        Label("Truncated", systemImage: "scissors").font(.caption).foregroundStyle(.readable(.orange))
                    }
                    Spacer()
                    if let text = content.text, !text.isEmpty {
                        CopyButton(text: { text })
                    }
                    Button { save(content) } label: { Label("Save…", systemImage: "square.and.arrow.down") }
                }
                .controlSize(.small)
                .padding(10)
                Divider()
                DataPreview(data: content.data, contentType: content.contentType, isCutOff: content.isTruncated)
            }
        } else {
            ContentUnavailableView(placeholder, systemImage: "doc")
        }
    }

    private func save(_ content: HTTPBody) {
        // "text/html; charset=utf-8" → "html"
        let mimeType = content.contentType?.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces) }
        let ext = mimeType.flatMap { UTType(mimeType: $0)?.preferredFilenameExtension } ?? "bin"
        FileSaver.save(content.data, suggestedName: "body.\(ext)")
    }
}

private struct HeadersView: View {
    let transaction: HTTPTransaction

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                section("Response Headers", transaction.responseHeaders)
                section("Request Headers", transaction.requestHeaders)
            }
            .padding(16)
        }
    }

    private func section(_ title: String, _ headers: [HTTPHeader]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.headline)
                Text("\(headers.count)").font(.caption).foregroundStyle(.secondary)
                Spacer()
                CopyButton(text: { headers.map { "\($0.name): \($0.value)" }.joined(separator: "\n") })
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
            }
            if headers.isEmpty {
                Text("None").foregroundStyle(.secondary).font(.callout)
            } else {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
                    ForEach(headers, id: \.self) { header in
                        GridRow {
                            Text(header.name)
                                .foregroundStyle(.secondary)
                                .gridColumnAlignment(.trailing)
                            Text(header.value)
                                .textSelection(.enabled)
                        }
                        .font(.code(size: 12))
                    }
                }
            }
        }
    }
}

/// Duration text over a thin bar scaled to the slowest request — slow calls stand out at a glance.
///
/// The bar is an overlay below the text rather than a second line: the table measures a row's
/// height only when it first shows its rows, so requests arriving later would get the standard
/// height and a stacked bar would spill into the next row. As an overlay, every row is the same.
private struct DurationCell: View {
    let duration: TimeInterval?
    let slowest: TimeInterval

    var body: some View {
        if let duration {
            let fraction = min(max(duration / max(slowest, 0.001), 0.04), 1)
            let color: Color = duration > 1 ? .orange : duration > 0.4 ? .yellow : .green
            Text(Format.duration(duration))
                .monospacedDigit()
                .foregroundStyle(duration > 1 ? AnyShapeStyle(.readable(.orange)) : AnyShapeStyle(.secondary))
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .bottomLeading) {
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.primary.opacity(0.08))
                            Capsule().fill(color.gradient).frame(width: max(proxy.size.width * fraction, 3))
                        }
                    }
                    .frame(height: 2)
                    .offset(y: 3)
                }
        } else {
            Text("—").foregroundStyle(.secondary)
        }
    }
}
