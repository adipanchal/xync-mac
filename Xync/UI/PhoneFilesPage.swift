import AppKit
import XyncCore
import SwiftUI
import UniformTypeIdentifiers

/// Files page: browse the phone's storage like a Finder window. Drag items out to Finder to copy them
/// to the Mac; drop Mac files or folders onto the list (or onto a folder in it) to copy them to the phone.
struct PhoneFilesPage: View {
    @EnvironmentObject var model: AppModel
    @State private var history: [String] = [""]
    @State private var index = 0
    @State private var showHidden = false
    @State private var transfersOpen = true

    private var path: String { history[index] }

    var body: some View {
        let fs = model.state.phoneFiles
        let shown = fs.listedPath == path ? fs.entries.filter { showHidden || !$0.name.hasPrefix(".") } : []
        let writable = path.isEmpty || fs.volume(of: path)?.volume?.writable != false
        VStack(spacing: 0) {
            PathBar(path: path, volume: fs.volume(of: path), go: go)
            Divider()
            PhoneFileTable(entries: shown, folder: path, phoneFiles: model.phoneFiles, files: model.files,
                           open: open, download: download, canDrop: !model.state.phones.isEmpty && writable)
                .overlay { overlay(fs, empty: shown.isEmpty) }
            Divider()
            HStack(spacing: 6) {
                Image(systemName: path.isEmpty ? "internaldrive" : writable ? "hand.draw" : "lock").foregroundStyle(.secondary)
                Text(path.isEmpty ? "Double-click a storage to open it. You can also drop files onto one."
                     : writable ? "Drag files to Finder to copy them to this Mac. Drop files here to copy them to your phone."
                     : "This storage is read-only: you can copy files from it, not to it.")
                if let edit = fs.edits.first { Spacer(); ProgressView().controlSize(.small); Text(edit) }
                else if fs.activePulls > 0 { Spacer(); ProgressView().controlSize(.small); Text("Copying from phone…") }
                Spacer()
            }
            .font(.caption).foregroundStyle(.secondary)
            .padding(.horizontal, 12).padding(.vertical, 6)
            TransfersStrip(open: $transfersOpen)
        }
        .navigationTitle(title(fs))
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button { move(-1) } label: { Image(systemName: "chevron.left") }.help("Back").disabled(index == 0)
                Button { move(1) } label: { Image(systemName: "chevron.right") }.help("Forward").disabled(index >= history.count - 1)
            }
            ToolbarItemGroup {
                Toggle(isOn: $showHidden) { Image(systemName: showHidden ? "eye" : "eye.slash") }.help("Show hidden files")
                Button { model.phoneFiles.list(path) } label: { Image(systemName: "arrow.clockwise") }.help("Refresh").disabled(fs.loading)
                Button { PhoneFileEdits.newFolder(in: path, model.phoneFiles) } label: { Label("New Folder", systemImage: "folder.badge.plus") }
                    .help("New folder here")
                    .disabled(model.connectedPhone == nil || path.isEmpty || !writable)
                Button(action: upload) { Label("Copy to phone…", systemImage: "square.and.arrow.up") }
                    .help("Choose Mac files or folders to copy into this phone folder")
                    .disabled(model.state.phones.isEmpty || path.isEmpty || !writable)
                Button { model.openReceivedFiles() } label: { Label("Received files", systemImage: "folder") }
                    .help("Open Downloads → Xync on this Mac")
            }
        }
        .onAppear { model.phoneFiles.list(path) }
        .onChange(of: model.connectedPhone?.id) { _, id in if id != nil { model.phoneFiles.list(path) } }
    }

    private func title(_ fs: PhoneFilesState) -> String {
        if path.isEmpty { return "Files" }
        if path.contains("/") { return (path as NSString).lastPathComponent }
        return fs.volume(of: path)?.volume.map(volumeName) ?? path
    }

    private func go(_ p: String) {
        guard p != path else { model.phoneFiles.list(p); return }
        history = Array(history.prefix(index + 1)) + [p]
        index = history.count - 1
        model.phoneFiles.list(p)
    }

    private func move(_ d: Int) {
        index = max(0, min(history.count - 1, index + d))
        model.phoneFiles.list(path)
    }

    private func open(_ e: FsEntry) {
        if e.dir { go(FilesFeature.joinPath([path, e.name])) }
        else { download(e, thenOpen: true) }
    }

    private func download(_ e: FsEntry, thenOpen: Bool) {
        model.phoneFiles.download(e, in: path) { url in
            guard let url else { return }
            DispatchQueue.main.async {
                if thenOpen && !e.dir { ReceivedMedia.openOrReveal(url) } else { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
        }
    }

    private func upload() {
        NSApp.activate()
        let selectionAtOpen = model.state.selectionID
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.prompt = "Copy"
        panel.message = "Choose files or folders to copy to “\(title(model.state.phoneFiles))” on your phone"
        if panel.runModal() == .OK { model.files.send(panel.urls, destDir: path, selection: selectionAtOpen) }
    }

    @ViewBuilder private func overlay(_ fs: PhoneFilesState, empty: Bool) -> some View {
        if fs.loading && (empty || fs.listedPath != path) {
            ProgressView()
        } else if let e = fs.error {
            VStack(spacing: 10) {
                Image(systemName: e == "permission_denied" ? "lock.shield" : e == "offline" ? "iphone.slash" : "exclamationmark.triangle")
                    .font(.system(size: 34)).foregroundStyle(.secondary)
                Text(message(e)).multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 380)
                HStack {
                    if e == "not_found" { Button("Go to Top") { go("") } }
                    Button("Try Again") { model.phoneFiles.list(path) }
                }
            }
            .padding(24)
        } else if empty && fs.listedPath == path {
            VStack(spacing: 6) {
                Image(systemName: "folder").font(.system(size: 34)).foregroundStyle(.tertiary)
                Text(path.isEmpty ? "The phone didn't report any storage." : "This folder is empty. Drop files here to copy them to your phone.")
                    .foregroundStyle(.secondary)
            }
            .allowsHitTesting(false)
        }
    }

    private func message(_ code: String) -> String {
        switch code {
        case "permission_denied": return "Your phone hasn't allowed Xync to read its files yet. On the phone, open Xync → Files → Let my Mac browse this phone's files."
        case "offline": return "Connect your phone to browse its files."
        case "not_found": return "This folder isn't on the phone anymore."
        case "timeout": return "The phone didn't answer."
        default: return "The phone couldn't open this folder."
        }
    }
}

/// "Phone › DCIM › Camera" with each part clickable.
private struct PathBar: View {
    let path: String
    let volume: FsEntry?
    let go: (String) -> Void
    var body: some View {
        let parts = path.split(separator: "/").map(String.init)
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                crumb("Phone", symbol: "iphone.gen3", target: "", last: parts.isEmpty)
                ForEach(parts.indices, id: \.self) { i in
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                    crumb(i == 0 ? volume?.volume.map(volumeName) ?? parts[0] : parts[i],
                          symbol: i == 0 ? volumeSymbol(volume?.volume?.kind) : "folder.fill",
                          target: parts[...i].joined(separator: "/"), last: i == parts.count - 1)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
        }
    }

    private func crumb(_ title: String, symbol: String, target: String, last: Bool) -> some View {
        Button { go(target) } label: {
            Label(title, systemImage: symbol).font(.callout.weight(last ? .semibold : .regular)).lineLimit(1)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(last ? .primary : .secondary)
    }
}

/// Running and recent transfers, collapsible, under the file list.
private struct TransfersStrip: View {
    @EnvironmentObject var model: AppModel
    @Binding var open: Bool
    var body: some View {
        let all = model.state.transfers
        if !all.isEmpty {
            let active = all.filter { !$0.finished }
            VStack(alignment: .leading, spacing: 0) {
                Divider()
                Button { withAnimation { open.toggle() } } label: {
                    HStack {
                        Image(systemName: "chevron.right").rotationEffect(.degrees(open ? 90 : 0)).font(.caption2)
                        Text(active.isEmpty ? "Transfers" : "Transfers · \(active.count) in progress").font(.caption.weight(.semibold))
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .padding(.horizontal, 12).padding(.vertical, 6)
                if open {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach((active + all.filter(\.finished)).prefix(30)) { t in TransferRow(t: t) }
                        }
                        .padding(.horizontal, 12).padding(.bottom, 8)
                    }
                    .frame(maxHeight: 150)
                }
            }
        }
    }
}

// MARK: - The table (AppKit: file promises for dragging out, folder rows as drop targets)

/// What a dragged-out row promises: the phone item to pull when Finder asks for it.
private final class PromisedItem: NSObject {
    let path: String
    let entry: FsEntry
    let phoneFiles: PhoneFilesFeature
    let selection: UUID?
    init(path: String, entry: FsEntry, phoneFiles: PhoneFilesFeature) { self.selection = phoneFiles.selection; self.path = path; self.entry = entry; self.phoneFiles = phoneFiles }
}

private struct PhoneFileTable: NSViewRepresentable {
    let entries: [FsEntry]
    let folder: String
    let phoneFiles: PhoneFilesFeature
    let files: FilesFeature
    let open: (FsEntry) -> Void
    let download: (FsEntry, Bool) -> Void
    let canDrop: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let table = FileTableView()
        table.style = .inset
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = true
        table.rowHeight = 24
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        for (id, title, width) in [("name", "Name", 240.0), ("modified", "Date Modified", 165.0), ("size", "Size", 105.0), ("kind", "Kind", 190.0)] {
            let c = NSTableColumn(identifier: .init(id))
            c.title = title
            c.width = width
            c.minWidth = id == "name" ? 160 : 60
            c.sortDescriptorPrototype = NSSortDescriptor(key: id, ascending: true)
            if id == "size" { c.headerCell.alignment = .right }
            table.addTableColumn(c)
        }
        table.sortDescriptors = [NSSortDescriptor(key: "name", ascending: true)]
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        table.target = context.coordinator
        table.doubleAction = #selector(Coordinator.doubleClicked(_:))
        table.registerForDraggedTypes([.fileURL])
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.setDraggingSourceOperationMask([], forLocal: true)
        table.menu = context.coordinator.menu
        table.edits = context.coordinator
        context.coordinator.table = table

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true // only when the window is too narrow for all columns
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        return scroll
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.update(self)
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSFilePromiseProviderDelegate, NSMenuDelegate {
        weak var table: NSTableView?
        private var parent: PhoneFileTable?
        private var rows: [FsEntry] = []
        private var source: [FsEntry] = []
        private var folder = ""
        private var iconCache: [String: NSImage] = [:]
        nonisolated let promiseQueue: OperationQueue = {
            let q = OperationQueue()
            q.qualityOfService = .userInitiated
            q.maxConcurrentOperationCount = 4
            return q
        }()
        lazy var menu: NSMenu = { let m = NSMenu(); m.delegate = self; return m }()

        private static let dates: DateFormatter = {
            let f = DateFormatter()
            f.dateStyle = .medium; f.timeStyle = .short; f.doesRelativeDateFormatting = true
            return f
        }()

        func update(_ p: PhoneFileTable) {
            parent = p
            guard p.entries != source || p.folder != folder else { return }
            let folderChanged = p.folder != folder
            let selected = Set(table?.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0].name : nil } ?? [])
            source = p.entries; folder = p.folder
            sortRows()
            table?.reloadData()
            if folderChanged { table?.scrollRowToVisible(0) }
            else { table?.selectRowIndexes(IndexSet(rows.indices.filter { selected.contains(rows[$0].name) }), byExtendingSelection: false) }
        }

        private func sortRows() {
            if folder.isEmpty { rows = source; return } // volumes: in the phone's order, internal first
            let d = table?.sortDescriptors.first ?? NSSortDescriptor(key: "name", ascending: true)
            let asc = d.ascending
            rows = source.sorted { a, b in
                if a.dir != b.dir { return a.dir } // folders first, like Finder's option
                let r: ComparisonResult
                switch d.key {
                case "modified": r = a.modified == b.modified ? .orderedSame : (a.modified < b.modified ? .orderedAscending : .orderedDescending)
                case "size": r = a.size == b.size ? .orderedSame : (a.size < b.size ? .orderedAscending : .orderedDescending)
                case "kind": r = Self.kind(a).localizedStandardCompare(Self.kind(b))
                default: r = .orderedSame
                }
                let res = r == .orderedSame ? a.name.localizedStandardCompare(b.name) : r
                return asc ? res == .orderedAscending : res == .orderedDescending
            }
        }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            sortRows(); tableView.reloadData()
        }

        // MARK: cells

        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let col = tableColumn?.identifier.rawValue, rows.indices.contains(row) else { return nil }
            let e = rows[row]
            let id = NSUserInterfaceItemIdentifier("cell." + col)
            let cell = tableView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView ?? makeCell(id, withIcon: col == "name")
            let text: String
            if let v = e.volume {
                switch col {
                case "name": text = volumeName(v); cell.imageView?.image = NSImage(systemSymbolName: volumeSymbol(v.kind), accessibilityDescription: nil)
                case "modified": text = "--"
                case "size": text = ByteCountFormatter.string(fromByteCount: v.free, countStyle: .file) + " free"
                default: text = volumeKind(v.kind) + " · " + ByteCountFormatter.string(fromByteCount: v.total, countStyle: .file) + (v.writable ? "" : " · read-only")
                }
                cell.textField?.stringValue = text
                cell.textField?.textColor = col == "name" ? .labelColor : .secondaryLabelColor
                cell.textField?.alignment = col == "size" ? .right : .left
                return cell
            }
            switch col {
            case "name": text = e.name; cell.imageView?.image = icon(e)
            case "modified": text = e.modified > 0 ? Self.dates.string(from: Date(timeIntervalSince1970: Double(e.modified) / 1000)) : "--"
            case "size": text = e.dir ? "--" : ByteCountFormatter.string(fromByteCount: e.size, countStyle: .file)
            default: text = Self.kind(e)
            }
            cell.textField?.stringValue = text
            cell.textField?.textColor = col == "name" ? (e.name.hasPrefix(".") ? .secondaryLabelColor : .labelColor) : .secondaryLabelColor
            cell.textField?.alignment = col == "size" ? .right : .left
            return cell
        }

        private func makeCell(_ id: NSUserInterfaceItemIdentifier, withIcon: Bool) -> NSTableCellView {
            let cell = NSTableCellView()
            cell.identifier = id
            let tf = NSTextField(labelWithString: "")
            tf.lineBreakMode = .byTruncatingMiddle
            tf.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(tf)
            cell.textField = tf
            if withIcon {
                let iv = NSImageView()
                iv.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(iv)
                cell.imageView = iv
                NSLayoutConstraint.activate([
                    iv.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                    iv.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    iv.widthAnchor.constraint(equalToConstant: 18), iv.heightAnchor.constraint(equalToConstant: 18),
                    tf.leadingAnchor.constraint(equalTo: iv.trailingAnchor, constant: 6),
                ])
            } else {
                tf.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2).isActive = true
            }
            NSLayoutConstraint.activate([
                tf.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
                tf.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            return cell
        }

        private func icon(_ e: FsEntry) -> NSImage {
            let key = e.dir ? "/" : (e.name as NSString).pathExtension.lowercased()
            if let i = iconCache[key] { return i }
            let type = e.dir ? UTType.folder : (UTType(filenameExtension: key) ?? .data)
            let i = NSWorkspace.shared.icon(for: type)
            iconCache[key] = i
            return i
        }

        static func kind(_ e: FsEntry) -> String {
            if e.dir { return "Folder" }
            let ext = (e.name as NSString).pathExtension
            return UTType(filenameExtension: ext)?.localizedDescription?.capitalizedFirst ?? (ext.isEmpty ? "Document" : ext.uppercased() + " file")
        }

        // MARK: open / menu

        @objc func doubleClicked(_ sender: NSTableView) {
            let r = sender.clickedRow >= 0 ? sender.clickedRow : sender.selectedRow
            guard rows.indices.contains(r) else { return }
            parent?.open(rows[r])
        }

        /// Clicked row, or the selection if the click was inside it.
        private func targets() -> [FsEntry] {
            guard let t = table else { return [] }
            let r = t.clickedRow
            if r >= 0, t.selectedRowIndexes.contains(r) { return t.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0] : nil } }
            return rows.indices.contains(r) ? [rows[r]] : []
        }

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            menu.autoenablesItems = false
            let items = targets()
            let canEdit = parent?.canDrop == true
            guard !items.isEmpty else { // blank space: this folder
                if !folder.isEmpty {
                    add(menu, "New Folder…", #selector(newFolder), enabled: canEdit)
                    add(menu, "Paste", #selector(pasteHere), enabled: canPaste)
                    menu.addItem(.separator())
                    add(menu, "Copy Mac Files Here…", #selector(uploadHere), enabled: canEdit)
                    menu.addItem(.separator())
                }
                add(menu, "Refresh", #selector(refresh))
                return
            }
            if items.count == 1, items[0].dir { add(menu, "Open", #selector(openItem)) }
            if items.contains(where: { $0.volume != nil }) { return } // a whole storage: open only
            if items.count == 1, !items[0].dir { add(menu, "Open on This Mac", #selector(openItem)) }
            add(menu, items.count == 1 ? "Copy to Downloads" : "Copy \(items.count) Items to Downloads", #selector(downloadItems))
            add(menu, "Copy to Mac Folder…", #selector(saveItems))
            menu.addItem(.separator())
            add(menu, "Cut", #selector(cutItems), enabled: canEdit)
            add(menu, "Copy", #selector(copyItems))
            if items.count == 1, items[0].dir { add(menu, "Paste Into Folder", #selector(pasteInto), enabled: canPaste) }
            add(menu, "Copy Path", #selector(copyPath))
            menu.addItem(.separator())
            add(menu, "Delete…", #selector(deleteItems), enabled: canEdit)
        }

        private func add(_ menu: NSMenu, _ title: String, _ action: Selector, enabled: Bool = true) {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
            i.target = self
            i.isEnabled = enabled
            menu.addItem(i)
        }

        // MARK: cut / copy / paste / delete / new folder

        private func paths(_ items: [FsEntry]) -> [String] { items.map { FilesFeature.joinPath([folder, $0.name]) } }
        private var selection: [FsEntry] { table?.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0] : nil } ?? [] }

        var canPaste: Bool { parent?.canDrop == true && PhoneFileEdits.canPaste }
        var canCopySelection: Bool { !selection.isEmpty && !selection.contains { $0.volume != nil } }
        var canEditSelection: Bool { canCopySelection && parent?.canDrop == true }
        var canPasteHere: Bool { canPaste && !folder.isEmpty }

        func copySelection(cut: Bool) { PhoneFileEdits.copy(paths(selection), cut: cut) }
        func deleteSelection() { if let p = parent { PhoneFileEdits.delete(paths(selection), p.phoneFiles) } }

        @objc func pasteHere() { if let p = parent, canPasteHere { PhoneFileEdits.paste(into: folder, p.phoneFiles, p.files) } }
        @objc private func pasteInto() {
            guard let p = parent, let e = targets().first, e.dir else { return }
            PhoneFileEdits.paste(into: FilesFeature.joinPath([folder, e.name]), p.phoneFiles, p.files)
        }
        @objc private func cutItems() { PhoneFileEdits.copy(paths(targets()), cut: true) }
        @objc private func copyItems() { PhoneFileEdits.copy(paths(targets()), cut: false) }
        @objc private func deleteItems() { if let p = parent { PhoneFileEdits.delete(paths(targets()), p.phoneFiles) } }
        @objc private func newFolder() { if let p = parent { PhoneFileEdits.newFolder(in: folder, p.phoneFiles) } }
        @objc private func refresh() { parent?.phoneFiles.list(folder) }

        @objc private func openItem() { if let e = targets().first { parent?.open(e) } }
        @objc private func downloadItems() { for e in targets() { parent?.download(e, false) } }

        @objc private func saveItems() {
            let items = targets()
            guard let p = parent, !items.isEmpty else { return }
            let selectionAtOpen = p.files.selection
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
            panel.prompt = "Copy Here"
            panel.message = "Choose where to copy \(items.count == 1 ? "“\(items[0].name)”" : "\(items.count) items") on this Mac"
            guard panel.runModal() == .OK, let dir = panel.url else { return }
            for e in items {
                let dest = dir.appendingPathComponent(FilesFeature.sanitize(e.name))
                p.phoneFiles.pull(FilesFeature.joinPath([folder, e.name]), isDir: e.dir, to: dest, selection: selectionAtOpen)
            }
        }

        @objc private func copyPath() {
            NSPasteboard.general.clearContents()
            let paths = targets().map { e -> String in
                let parts = FilesFeature.joinPath([folder, e.name]).split(separator: "/", maxSplits: 1).map(String.init)
                let rest = parts.count > 1 ? "/" + parts[1] : ""
                return (parts[0] == "primary" ? "/sdcard" : "/storage/" + parts[0]) + rest
            }
            NSPasteboard.general.setString(paths.joined(separator: "\n"), forType: .string)
        }

        @objc private func uploadHere() {
            guard let p = parent, !folder.isEmpty, p.canDrop else { return }
            let selectionAtOpen = p.files.selection
            let panel = NSOpenPanel()
            panel.allowsMultipleSelection = true; panel.canChooseDirectories = true
            panel.prompt = "Copy"
            if panel.runModal() == .OK { p.files.send(panel.urls, destDir: folder, selection: selectionAtOpen) }
        }

        // MARK: drag out (phone → Mac): a file promise per row, fulfilled by pulling it

        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
            guard rows.indices.contains(row), rows[row].volume == nil, let phoneFiles = parent?.phoneFiles else { return nil }
            let e = rows[row]
            let type = e.dir ? UTType.folder : (UTType(filenameExtension: (e.name as NSString).pathExtension) ?? .data)
            let p = NSFilePromiseProvider(fileType: type.identifier, delegate: self)
            p.userInfo = PromisedItem(path: FilesFeature.joinPath([folder, e.name]), entry: e, phoneFiles: phoneFiles)
            return p
        }

        nonisolated func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
            FilesFeature.sanitize((filePromiseProvider.userInfo as? PromisedItem)?.entry.name ?? "file")
        }

        nonisolated func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL,
                                             completionHandler: @escaping ((any Error)?) -> Void) {
            guard let item = filePromiseProvider.userInfo as? PromisedItem else {
                completionHandler(CocoaError(.fileWriteUnknown)); return
            }
            // Finder waits for the completion; the transfer shows its progress under the list meanwhile.
            item.phoneFiles.pull(item.path, isDir: item.entry.dir, to: url, selection: item.selection) { completionHandler($0) }
        }

        nonisolated func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue { promiseQueue }

        // MARK: drop in (Mac → phone)

        func tableView(_ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int,
                       proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
            guard parent?.canDrop == true, (info.draggingSource as? NSTableView) !== tableView,
                  info.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) else { return [] }
            if op == .on, rows.indices.contains(row), rows[row].dir {
                return rows[row].volume?.writable == false ? [] : .copy // into that folder / storage
            }
            if folder.isEmpty { return [] } // the storages list itself: drop onto one of them
            tableView.setDropRow(-1, dropOperation: .on) // into the folder being shown
            return .copy
        }

        func tableView(_ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
            guard let p = parent,
                  let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
                  !urls.isEmpty else { return false }
            let dest = rows.indices.contains(row) && rows[row].dir ? FilesFeature.joinPath([folder, rows[row].name]) : folder
            guard !dest.isEmpty else { return false } // must be inside a storage (§6.11)
            p.files.send(urls, destDir: dest)
            return true
        }
    }
}

/// Cut, copy, paste, delete and new folder on the phone (PROTOCOL.md §6.11). Copied phone items go on the
/// Mac's pasteboard under their own type, so whichever was copied last (phone items or Mac files) is pasted.
@MainActor
private enum PhoneFileEdits {
    private static let type = NSPasteboard.PasteboardType("com.theadidev.xync.phone-files")
    private static var pasteboard: NSPasteboard { .general }

    static var canPaste: Bool { pasteboard.availableType(from: [type, .fileURL]) != nil }

    static func copy(_ paths: [String], cut: Bool) {
        guard !paths.isEmpty else { return }
        pasteboard.clearContents()
        pasteboard.setPropertyList(["paths": paths, "cut": cut, "selection": AppModel.shared.state.selectionID.uuidString] as [String: Any], forType: type)
    }

    static func paste(into dir: String, _ phoneFiles: PhoneFilesFeature, _ files: FilesFeature) {
        if let clip = pasteboard.propertyList(forType: type) as? [String: Any], let paths = clip["paths"] as? [String] {
            guard let owner = phoneFiles.selection, clip["selection"] as? String == owner.uuidString else { return }
            let cut = clip["cut"] as? Bool ?? false
            let change = pasteboard.changeCount
            phoneFiles.copy(paths, to: dir, move: cut, selection: owner) { error in
                DispatchQueue.main.async {
                    if cut, error == nil, pasteboard.changeCount == change { pasteboard.clearContents() } // moved: can't be pasted again
                    report(error, cut ? "Couldn't move everything" : "Couldn't copy everything")
                }
            }
        } else if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            files.send(urls, destDir: dir)
        }
    }

    static func delete(_ paths: [String], _ phoneFiles: PhoneFilesFeature) {
        guard let first = paths.first else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = paths.count == 1 ? "Delete “\((first as NSString).lastPathComponent)” from your phone?" : "Delete \(paths.count) items from your phone?"
        alert.informativeText = "Folders are deleted with everything in them. You can't undo this."
        alert.addButton(withTitle: "Delete").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        alert.buttons[0].keyEquivalent = "" // Return must not delete
        alert.buttons[1].keyEquivalent = "\u{1b}"
        let owner = phoneFiles.selection
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        phoneFiles.delete(paths, selection: owner) { error in DispatchQueue.main.async { report(error, "Couldn't delete everything") } }
    }

    static func newFolder(in dir: String, _ phoneFiles: PhoneFilesFeature) {
        let alert = NSAlert()
        alert.messageText = "New Folder"
        alert.informativeText = "Name of the new folder on your phone:"
        let field = NSTextField(string: "New Folder")
        field.frame = NSRect(x: 0, y: 0, width: 240, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "Create")
        alert.addButton(withTitle: "Cancel")
        let owner = phoneFiles.selection
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        guard !name.contains("/"), name != ".", name != ".." else { report("name", "Couldn't create the folder"); return }
        phoneFiles.makeFolder(FilesFeature.joinPath([dir, name]), selection: owner) { error in
            DispatchQueue.main.async { report(error, "Couldn't create the folder") }
        }
    }

    private static func report(_ error: String?, _ title: String) {
        guard let error else { return }
        let alert = NSAlert()
        alert.messageText = title
        switch error {
        case "permission_denied": alert.informativeText = "The phone doesn't allow Xync to change files there."
        case "not_found": alert.informativeText = "It isn't on the phone anymore."
        case "exists": alert.informativeText = "There's already an item with that name."
        case "no_space": alert.informativeText = "There isn't enough free space on the phone."
        case "name": alert.informativeText = "That name can't be used."
        case "offline": alert.informativeText = "Your phone isn't connected."
        case "disconnected": alert.informativeText = "The connection was lost. Check the folder to see what was done."
        case "timeout": alert.informativeText = "The phone didn't answer. It may need the latest version of Xync."
        default: alert.informativeText = "The phone couldn't do it. A folder can't go into itself, and some system folders can't be changed."
        }
        alert.runModal()
    }
}

/// The table, with Return opening the selected item like Finder's Cmd-Down, and the Edit menu's
/// Cut / Copy / Paste (⌘X ⌘C ⌘V) and ⌘⌫ working on phone files.
private final class FileTableView: NSTableView, NSMenuItemValidation {
    weak var edits: PhoneFileTable.Coordinator?

    @objc func cut(_ sender: Any?) { edits?.copySelection(cut: true) }
    @objc func copy(_ sender: Any?) { edits?.copySelection(cut: false) }
    @objc func paste(_ sender: Any?) { edits?.pasteHere() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(cut(_:)): return edits?.canEditSelection == true
        case #selector(copy(_:)): return edits?.canCopySelection == true
        case #selector(paste(_:)): return edits?.canPasteHere == true
        default: return true
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 51, event.modifierFlags.contains(.command) {
            if edits?.canEditSelection == true { edits?.deleteSelection() }
            return
        }
        if event.keyCode == 36 || (event.keyCode == 125 && event.modifierFlags.contains(.command)), selectedRow >= 0, let a = doubleAction {
            NSApp.sendAction(a, to: target, from: self)
            return
        }
        super.keyDown(with: event)
    }
}

/// "Internal storage" instead of Android's "Internal shared storage"; cards and drives keep the phone's name for them.
func volumeName(_ v: FsVolume) -> String { v.kind == "internal" ? volumeKind(v.kind) : v.label }

func volumeSymbol(_ kind: String?) -> String {
    switch kind {
    case "internal": return "internaldrive"
    case "sdcard": return "sdcard"
    case "usb": return "externaldrive"
    default: return "externaldrive"
    }
}

func volumeKind(_ kind: String) -> String {
    switch kind {
    case "internal": return "Internal storage"
    case "sdcard": return "SD card"
    case "usb": return "USB drive"
    default: return "Storage"
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
