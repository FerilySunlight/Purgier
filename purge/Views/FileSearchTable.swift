import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The rows of File Search. An AppKit table, because it has columns to drag and
/// sort by, and stays quick while thousands of rows change under it.
struct FileSearchTable: NSViewRepresentable {
    let model: FileSearchModel
    let page: FileSearchPage
    let searchNumber: Int

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: Context) -> NSScrollView {
        let table = context.coordinator.makeTable()
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.show(page, searchNumber: searchNumber)
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
        private let model: FileSearchModel
        private weak var table: NSTableView?
        private var files: [FoundFile] = []
        private var searchNumber = 0
        private var icons: [String: NSImage] = [:]
        private let dates: DateFormatter = {
            let formatter = DateFormatter()
            formatter.dateStyle = .short
            formatter.timeStyle = .medium
            return formatter
        }()

        init(model: FileSearchModel) { self.model = model }

        func makeTable() -> NSTableView {
            let table = FileSearchNSTableView()
            table.style = .fullWidth
            table.rowHeight = 22
            table.backgroundColor = .clear
            table.allowsMultipleSelection = true
            table.columnAutoresizingStyle = .noColumnAutoresizing
            table.autosaveName = "fileSearch.columns"
            for (sort, title, width) in [
                (FileSearchSort.name, String(localized: "Name"), 210.0),
                (.path, String(localized: "Path"), 215),
                (.size, String(localized: "Size"), 75),
                (.modified, String(localized: "Date Modified"), 155)
            ] {
                let column = NSTableColumn(identifier: .init(sort.rawValue))
                column.title = title
                column.width = width
                column.minWidth = 60
                // Biggest and newest first is what people look for.
                column.sortDescriptorPrototype = NSSortDescriptor(key: sort.rawValue, ascending: sort == .name || sort == .path)
                if sort == .size { column.headerCell.alignment = .right }
                table.addTableColumn(column)
            }
            table.autosaveTableColumns = true
            table.sortDescriptors = [NSSortDescriptor(key: model.sort.rawValue, ascending: !model.descending)]
            table.dataSource = self
            table.delegate = self
            table.target = self
            table.doubleAction = #selector(openClicked)
            table.onSpace = { [weak self] in self?.preview() }
            table.onReturn = { [weak self] in self?.openSelected() }
            let menu = NSMenu()
            menu.delegate = self
            table.menu = menu
            table.setDraggingSourceOperationMask(.copy, forLocal: false)
            self.table = table
            return table
        }

        // MARK: Rows

        func show(_ page: FileSearchPage, searchNumber: Int) {
            guard let table else { return }
            let isNewSearch = searchNumber != self.searchNumber
            guard isNewSearch || page.files != files else { return }
            self.searchNumber = searchNumber
            let selected = Set(table.selectedRowIndexes.compactMap { files.indices.contains($0) ? files[$0].path : nil })
            // Scrolled down, the row at the top of the view stays where it is
            // while newer files come in above it. At the top they simply show up.
            let firstRow = table.rows(in: table.visibleRect).location
            let anchor = !isNewSearch && firstRow > 0 && files.indices.contains(firstRow) ? files[firstRow].path : nil
            let offset = anchor == nil ? 0 : table.visibleRect.minY - table.rect(ofRow: firstRow).minY

            files = page.files
            table.reloadData()
            if !selected.isEmpty {
                table.selectRowIndexes(IndexSet(files.indices.filter { selected.contains(files[$0].path) }), byExtendingSelection: false)
            }
            if isNewSearch {
                if !files.isEmpty { table.scrollRowToVisible(0) }
            } else if let anchor, let row = files.firstIndex(where: { $0.path == anchor }), row != firstRow {
                table.scroll(NSPoint(x: table.visibleRect.minX, y: table.rect(ofRow: row).minY + offset))
            }
        }

        func numberOfRows(in tableView: NSTableView) -> Int { files.count }

        func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
            if row > files.count - 100 { DispatchQueue.main.async { [model] in model.loadMore() } }
            guard let column, files.indices.contains(row), let kind = FileSearchSort(rawValue: column.identifier.rawValue) else { return nil }
            let cell = tableView.makeView(withIdentifier: column.identifier, owner: nil) as? FileSearchCell
                ?? FileSearchCell(identifier: column.identifier, hasIcon: kind == .name)
            let file = files[row]
            let label = cell.label
            label.alignment = kind == .size ? .right : .left
            label.textColor = NSColor(kind == .name ? AppColors.textPrimary : AppColors.textSecondary)
            switch kind {
            case .name:
                label.stringValue = file.name
                cell.icon?.image = icon(for: file)
            case .path:
                label.stringValue = file.folder
            case .size:
                label.stringValue = file.isFolder ? "" : formatBytes(file.size)
            case .modified:
                label.stringValue = dates.string(from: Date(timeIntervalSince1970: Double(file.modified) / 1_000_000_000))
            }
            label.toolTip = kind == .name || kind == .path ? file.path : nil
            return cell
        }

        /// By kind of file, so listing files never opens one.
        private func icon(for file: FoundFile) -> NSImage {
            let ending = (file.name as NSString).pathExtension.lowercased()
            let key = file.isFolder ? "/" + (ending == "app" ? ending : "") : ending
            if let icon = icons[key] { return icon }
            let type: UTType = file.isFolder
                ? (ending == "app" ? .applicationBundle : .folder)
                : (ending.isEmpty ? .data : UTType(filenameExtension: ending) ?? .data)
            let icon = NSWorkspace.shared.icon(for: type)
            icon.size = NSSize(width: 16, height: 16)
            icons[key] = icon
            return icon
        }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange old: [NSSortDescriptor]) {
            guard let picked = tableView.sortDescriptors.first, let sort = picked.key.flatMap(FileSearchSort.init) else { return }
            model.sortBy(sort, descending: !picked.ascending)
        }

        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
            files.indices.contains(row) ? NSURL(fileURLWithPath: files[row].path) : nil
        }

        // MARK: Actions

        /// The right-clicked row, or the whole selection when that row is in it.
        private var targets: [URL] {
            guard let table else { return [] }
            let rows = table.clickedRow >= 0 && !table.selectedRowIndexes.contains(table.clickedRow)
                ? IndexSet(integer: table.clickedRow) : table.selectedRowIndexes
            return rows.compactMap { files.indices.contains($0) ? URL(fileURLWithPath: files[$0].path) : nil }
        }

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            // Kept with the items: the list may move on once the menu closes.
            let urls = targets
            guard !urls.isEmpty else { return }
            for (title, action) in [
                (String(localized: "Open"), #selector(openItems(_:))),
                (String(localized: "Show in Finder"), #selector(revealItems(_:))),
                (String(localized: "Quick Look"), #selector(previewItems(_:))),
                (urls.count == 1 ? String(localized: "Copy Path") : String(localized: "Copy Paths"), #selector(copyItems(_:)))
            ] {
                let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
                item.target = self
                item.representedObject = urls
                menu.addItem(item)
            }
        }

        func menuWillOpen(_ menu: NSMenu) { model.isPaused = true }
        func menuDidClose(_ menu: NSMenu) { model.isPaused = false }

        private func urls(_ item: NSMenuItem) -> [URL] { item.representedObject as? [URL] ?? [] }
        @objc private func openItems(_ item: NSMenuItem) { urls(item).forEach { NSWorkspace.shared.open($0) } }
        @objc private func copyItems(_ item: NSMenuItem) { FinderReveal.copyPaths(urls(item)) }
        @objc private func previewItems(_ item: NSMenuItem) { urls(item).first.map { QuickLookPreview.show(url: $0) } }
        /// One file only: Finder opens a window for each folder.
        @objc private func revealItems(_ item: NSMenuItem) { urls(item).first.map { FinderReveal.show($0) } }

        @objc private func openClicked() {
            guard let row = table?.clickedRow, files.indices.contains(row) else { return }
            NSWorkspace.shared.open(URL(fileURLWithPath: files[row].path))
        }

        private func openSelected() { targets.forEach { NSWorkspace.shared.open($0) } }
        private func preview() { targets.first.map { QuickLookPreview.show(url: $0) } }
    }
}

private final class FileSearchNSTableView: NSTableView {
    var onSpace: () -> Void = {}
    var onReturn: () -> Void = {}

    override func keyDown(with event: NSEvent) {
        switch event.charactersIgnoringModifiers {
        case " ": onSpace()
        case "\r", "\u{3}": onReturn()
        default: super.keyDown(with: event)
        }
    }
}

private final class FileSearchCell: NSTableCellView {
    let label = NSTextField(labelWithString: "")
    private(set) var icon: NSImageView?

    init(identifier: NSUserInterfaceItemIdentifier, hasIcon: Bool) {
        super.init(frame: .zero)
        self.identifier = identifier
        label.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        label.lineBreakMode = .byTruncatingMiddle
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(label)
        textField = label
        var leading = leadingAnchor
        if hasIcon {
            let icon = NSImageView()
            icon.translatesAutoresizingMaskIntoConstraints = false
            addSubview(icon)
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: leadingAnchor),
                icon.centerYAnchor.constraint(equalTo: centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant: 16),
                icon.heightAnchor.constraint(equalToConstant: 16)
            ])
            leading = icon.trailingAnchor
            self.icon = icon
        }
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leading, constant: hasIcon ? AppStyle.Spacing.xxSmall : 0),
            label.trailingAnchor.constraint(equalTo: trailingAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}
