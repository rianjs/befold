import AppKit
import SwiftUI

/// サイドバーの一覧を `NSOutlineView` で直接描く(試作)。
///
/// `List` は一覧が変わるたびに全行の差分を取る。ここでは行を「何番目か」だけで持ち、
/// 行数の差を末尾で合わせて、作成済みのセルの中身を差し替える。行の中身は SwiftUI のまま。
struct SidebarTable: NSViewRepresentable {
    let list: FileListView
    let entries: [FileListEntry]

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let table = Table()
        table.list = list
        table.style = .sourceList
        table.rowHeight = 28
        table.intercellSpacing = NSSize(width: 3, height: 0)
        table.headerView = nil
        table.backgroundColor = .clear
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        let column = NSTableColumn(identifier: .init("name"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.outlineTableColumn = column
        table.indentationPerLevel = 0
        table.indentationMarkerFollowsCell = false
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        table.autoresizingMask = [.width]
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.documentView = table
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let table = scroll.documentView as? Table else { return }
        let coordinator = context.coordinator
        let changed = entries != coordinator.owner.entries
        coordinator.owner = self
        table.list = list
        guard changed || table.numberOfRows != entries.count else { return }
        coordinator.isUpdating = true
        defer { coordinator.isUpdating = false }
        updateRows(table)
        // 行の中身だけが入れ替わるので、選択の行番号を同じ更新の中で合わせ直す。
        let selected = list.model.selectionState.tableValue
        let row = selected.flatMap { id in entries.firstIndex { $0.id == id } } ?? -1
        guard row != table.selectedRow else { return }
        if row < 0 {
            table.deselectAll(nil)
        } else {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
    }

    private func updateRows(_ table: Table) {
        let previous = table.numberOfRows
        if entries.count > previous {
            table.insertItems(at: IndexSet(previous ..< entries.count), inParent: nil)
        } else if entries.count < previous {
            table.removeItems(at: IndexSet(entries.count ..< previous), inParent: nil)
        }
        table.enumerateAvailableRowViews { rowView, row in
            guard entries.indices.contains(row),
                  let cell = rowView.view(atColumn: 0) as? NSHostingView<FileListView.SidebarRow>,
                  cell.rootView.entry != entries[row] else { return }
            cell.rootView = FileListView.SidebarRow(list: list, entry: entries[row])
        }
    }

    final class Table: NSOutlineView {
        var list: FileListView?

        /// 保留中のフォーカス要求は、窓に載ってからでないと成立しない。
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            list?.model.tableFocuser.tableView = self
            list?.model.selectionState.restoreTableSelection()
        }

        override func keyDown(with event: NSEvent) {
            guard let list, let character = event.charactersIgnoringModifiers?.first,
                  list.handleKey(KeyEquivalent(character), modifiers: Self.modifiers(event.modifierFlags)) == .handled
            else { return super.keyDown(with: event) }
        }

        /// `NSEvent` と `EventModifiers` ではビットの位置が違うので、1 つずつ写す。
        static func modifiers(_ flags: NSEvent.ModifierFlags) -> EventModifiers {
            let pairs: [(NSEvent.ModifierFlags, EventModifiers)] = [
                (.command, .command), (.control, .control), (.option, .option), (.shift, .shift),
                (.capsLock, .capsLock), (.numericPad, .numericPad),
            ]
            return pairs.reduce(into: []) { if flags.contains($1.0) { $0.insert($1.1) } }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
        var owner: SidebarTable
        var isUpdating = false

        init(_ owner: SidebarTable) {
            self.owner = owner
        }

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            item == nil ? owner.entries.count : 0
        }

        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            NSNumber(value: index)
        }

        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
            false
        }

        func outlineView(_ table: NSOutlineView, viewFor column: NSTableColumn?, item: Any) -> NSView? {
            guard let row = item as? Int, owner.entries.indices.contains(row) else { return nil }
            let content = FileListView.SidebarRow(list: owner.list, entry: owner.entries[row])
            let identifier = NSUserInterfaceItemIdentifier("SidebarRow")
            if let cell = table.makeView(withIdentifier: identifier, owner: self)
                as? NSHostingView<FileListView.SidebarRow> {
                cell.rootView = content
                return cell
            }
            let cell = NSHostingView(rootView: content)
            cell.identifier = identifier
            cell.sizingOptions = []
            return cell
        }

        func outlineViewSelectionDidChange(_ notification: Notification) {
            guard !isUpdating, let table = notification.object as? NSTableView,
                  owner.entries.indices.contains(table.selectedRow) else { return }
            owner.list.tableSelection.wrappedValue = owner.entries[table.selectedRow].id
        }
    }
}
