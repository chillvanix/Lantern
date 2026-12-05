//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import AppKit
import LanternKit
import SwiftUI

struct FilesView: View {
    let session: Session

    @State private var selection: FileItem.ID?
    @State private var sortOrder = [KeyPathComparator(\FileItem.name, comparator: .localizedStandard)]
    @State private var query = ""
    @State private var itemPendingDeletion: FileItem?
    #if DEBUG
    @Environment(\.snapshotSelectsFirstRow) private var snapshotSelectsFirstRow
    #endif

    private var store: FileStore { session.files }

    private var rows: [FileItem] {
        let items = store.listing?.items ?? []
        let filtered = query.isEmpty ? items : items.filter { $0.name.localizedCaseInsensitiveContains(query) }
        let sorted = filtered.sorted(using: sortOrder)
        // Folders stay on top whatever the column sort.
        return sorted.filter(\.isDirectory) + sorted.filter { !$0.isDirectory }
    }

    private var selectedFile: FileItem? {
        rows.first { $0.id == selection && !$0.isDirectory }
    }

    var body: some View {
        VStack(spacing: 0) {
            PathBar(path: store.path, sandboxPath: session.info?.sandboxPath, canReveal: session.info?.sandboxIsOnThisMac ?? false,
                    download: store.download) {
                session.openDirectory($0)
            }
            Table(rows, selection: $selection, sortOrder: $sortOrder) {
                TableColumn("Name", value: \.name) { item in
                    Label {
                        Text(item.displayName).lineLimit(1).truncationMode(.middle)
                    } icon: {
                        Image(systemName: item.symbol)
                            .foregroundStyle(item.tint)
                            .frame(width: 18)
                    }
                }
                .width(min: 140, ideal: 340)
                TableColumn("Size", value: \.size) { item in
                    Text(item.isDirectory ? itemsText(item.childCount ?? 0) : Format.bytes(Int(item.size)))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .width(min: 60, ideal: 90, max: 120)
                TableColumn("Modified", value: \.sortModified) { item in
                    Text(item.modified?.formatted(.relative(presentation: .named)) ?? "—")
                        .foregroundStyle(.secondary)
                }
                .width(min: 80, ideal: 130, max: 180)
                TableColumn("Kind", value: \.kind) { item in
                    Text(item.kind).foregroundStyle(.secondary)
                }
                .width(min: 60, ideal: 100, max: 140)
            }
            .contextMenu(forSelectionType: FileItem.ID.self) { ids in
                if let item = rows.first(where: { ids.contains($0.id) }) {
                    if item.isDirectory {
                        Button("Open") { open(item) }
                    } else {
                        Button("Save As…") { saveFile(item) }
                    }
                    Button("Copy Path") { Pasteboard.copy(item.path) }
                    Divider()
                    Button("Delete…", role: .destructive) { itemPendingDeletion = item }
                }
            } primaryAction: { ids in
                if let item = rows.first(where: { ids.contains($0.id) }), item.isDirectory { open(item) }
            }
            .onDeleteCommand {
                itemPendingDeletion = rows.first { $0.id == selection }
            }
            .overlay { emptyState }
        }
        .searchable(text: $query, placement: .toolbar, prompt: "Filter this folder")
        #if DEBUG
        .task {
            guard snapshotSelectsFirstRow else { return }
            session.openDirectory("Documents")
            try? await Task.sleep(for: .milliseconds(300))
            selection = "Documents/avatar.png"
        }
        #endif
        .toolbar {
            ToolbarItemGroup {
                Button { goUp() } label: { Label("Enclosing Folder", systemImage: "chevron.up") }
                    .keyboardShortcut(.upArrow, modifiers: .command)
                    .disabled(store.path.isEmpty)
                Button { session.openDirectory(store.path) } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                    .keyboardShortcut("r", modifiers: .command)
            }
        }
        .onChange(of: selection) { _, id in
            if let item = rows.first(where: { $0.id == id }), !item.isDirectory {
                session.previewFile(item.path)
            }
        }
        .inspector(isPresented: Binding(get: { selectedFile != nil }, set: { if !$0 { selection = nil } })) {
            Group {
                if let file = selectedFile {
                    FilePreviewInspector(
                        item: file,
                        contents: store.preview?.path == file.path ? store.preview : nil,
                        error: store.previewError,
                        onSave: { saveFile(file) },
                        onDelete: { itemPendingDeletion = file }
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .inspectorColumnWidth(min: 300, ideal: 420, max: 640)
        }
        .alert(
            "Something Went Wrong",
            isPresented: Binding(get: { store.actionError != nil }, set: { if !$0 { session.files.actionError = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(store.actionError ?? "")
        }
        .confirmationDialog(
            "Delete “\(itemPendingDeletion?.name ?? "")”?",
            isPresented: Binding(get: { itemPendingDeletion != nil }, set: { if !$0 { itemPendingDeletion = nil } })
        ) {
            Button("Delete", role: .destructive) {
                if let item = itemPendingDeletion {
                    session.deleteFile(item.path)
                    if selection == item.id { selection = nil }
                }
            }
        } message: {
            Text(itemPendingDeletion?.isDirectory == true
                 ? "The folder and everything inside it is removed from the app's sandbox."
                 : "The file is removed from the app's sandbox. This can't be undone.")
        }
    }

    /// Always a full download (in chunks), never the 8 MB preview — a truncated database
    /// saved from the preview would be silently corrupt.
    private func saveFile(_ item: FileItem) {
        guard let destination = FileSaver.chooseDestination(suggestedName: item.displayName) else { return }
        session.downloadFile(item.path, to: destination)
    }

    private func open(_ item: FileItem) {
        selection = nil
        query = ""
        session.openDirectory(item.path)
    }

    private func goUp() {
        selection = nil
        session.openDirectory(store.path.split(separator: "/").dropLast().joined(separator: "/"))
    }

    private func itemsText(_ count: Int) -> String {
        count == 1 ? "1 item" : "\(count) items"
    }

    @ViewBuilder private var emptyState: some View {
        if let error = store.error {
            ContentUnavailableView("Can't Open Folder", systemImage: "exclamationmark.triangle", description: Text(error))
        } else if store.listing == nil {
            ProgressView("Reading sandbox…")
        } else if rows.isEmpty {
            if query.isEmpty {
                ContentUnavailableView("Empty Folder", systemImage: "folder")
            } else {
                ContentUnavailableView.search(text: query)
            }
        }
    }
}

/// Clickable breadcrumbs from the sandbox root to the current folder.
private struct PathBar: View {
    let path: String
    let sandboxPath: String?
    /// The sandbox is a folder on this Mac (a Simulator app), so Finder can show it.
    let canReveal: Bool
    let download: FileStore.Download?
    let onSelect: (String) -> Void

    private var crumbs: [(name: String, path: String)] {
        let components = path.split(separator: "/").map(String.init)
        return components.indices.map { (components[$0], components[...$0].joined(separator: "/")) }
    }

    var body: some View {
        HStack(spacing: 4) {
            crumb("Sandbox", systemImage: "shippingbox.fill", path: "", isLast: crumbs.isEmpty)
            ForEach(crumbs, id: \.path) { crumb in
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.tertiary)
                let isGroup = crumb.name.hasPrefix("@")
                self.crumb(isGroup ? String(crumb.name.dropFirst()) : crumb.name,
                           systemImage: isGroup ? "square.stack.3d.up.fill" : "folder.fill",
                           path: crumb.path, isLast: crumb.path == path)
            }
            Spacer()
            // App Group containers live elsewhere on disk; only the sandbox can be revealed.
            if canReveal, let sandboxPath, !path.hasPrefix("@") {
                let url = URL(filePath: sandboxPath).appending(path: path)
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } label: {
                    Label("Reveal in Finder", systemImage: "arrow.up.forward.app")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .disabled(!FileManager.default.fileExists(atPath: url.path))
            }
            if let download {
                HStack(spacing: 6) {
                    ProgressView(value: download.fraction).frame(width: 80)
                    Text("Saving \(download.destination.lastPathComponent)…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .filterBar()
    }

    private func crumb(_ title: String, systemImage: String, path: String, isLast: Bool) -> some View {
        Button { onSelect(path) } label: {
            Label(title, systemImage: systemImage)
                .font(.callout.weight(isLast ? .semibold : .regular))
                .foregroundStyle(isLast ? .primary : .secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(isLast ? Color.lantern.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .disabled(isLast)
    }
}

private struct FilePreviewInspector: View {
    let item: FileItem
    let contents: FileContents?
    let error: String?
    let onSave: () -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: item.symbol)
                    .font(.system(size: 26))
                    .foregroundStyle(item.tint)
                    .frame(width: 40, height: 40)
                    .background(item.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name).font(.headline).lineLimit(2).textSelection(.enabled)
                    Text(details)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(16)

            HStack {
                Button(action: onSave) { Label("Save As…", systemImage: "square.and.arrow.down") }
                CopyButton(text: { item.path }, label: "Copy Path")
                Spacer()
                Button(role: .destructive, action: onDelete) { Label("Delete", systemImage: "trash") }
            }
            .controlSize(.small)
            .padding(.horizontal, 16)
            .padding(.bottom, 12)

            if let contents, contents.isTruncated {
                Label("Showing the first \(Format.bytes(contents.data.count)) of \(Format.bytes(Int(contents.totalSize)))", systemImage: "scissors")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
            Divider()
            if let contents {
                DataPreview(data: contents.data, fileName: item.name)
            } else if let error {
                ContentUnavailableView("Can't Read File", systemImage: "exclamationmark.triangle", description: Text(error))
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var details: String {
        let modified = item.modified.map { " · \($0.formatted(date: .abbreviated, time: .shortened))" } ?? ""
        return "\(item.kind) · \(Format.bytes(Int(item.size)))" + modified
    }

}

enum FileSaver {
    static func chooseDestination(suggestedName: String) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedName
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func save(_ data: Data, suggestedName: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedName
        if panel.runModal() == .OK, let url = panel.url {
            try? data.write(to: url)
        }
    }
}
