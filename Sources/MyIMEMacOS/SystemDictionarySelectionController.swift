@preconcurrency import AppKit

/// Lists the dictionaries in use in the order they are shown; the others
/// are added from a menu
final class SystemDictionarySelectionController: NSObject,
    NSTableViewDataSource, NSTableViewDelegate {
    private var usedNames: [String] = []
    private var availableNames: [String] = []
    private var descriptions: [String: String] = [:]
    private let tableView = NSTableView()
    private let addPopup = NSPopUpButton(frame: .zero, pullsDown: true)
    private let removeButton = NSButton(title: "除外", target: nil, action: nil)
    private let moveUpButton = NSButton(title: "上へ", target: nil, action: nil)
    private let moveDownButton = NSButton(title: "下へ", target: nil, action: nil)

    func run(
        availableNames: [String],
        selectedNames: [String],
        descriptions: [String: String]
    ) -> [String]? {
        let availableSet = Set(availableNames)
        self.availableNames = availableNames
        self.descriptions = descriptions
        usedNames = selectedNames.filter(availableSet.contains)

        let alert = NSAlert()
        alert.messageText = "使用するmacOS辞書"
        alert.informativeText = "上から順に辞書パネルへ表示します"
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "キャンセル")
        alert.accessoryView = makeAccessoryView()
        reload(selecting: 0)
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return usedNames
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        usedNames.count
    }

    func tableView(
        _ tableView: NSTableView,
        viewFor tableColumn: NSTableColumn?,
        row: Int
    ) -> NSView? {
        guard usedNames.indices.contains(row) else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("DictionaryName")
        let label: NSTextField
        if let reused = tableView.makeView(
            withIdentifier: identifier,
            owner: self
        ) as? NSTextField {
            label = reused
        } else {
            label = NSTextField(labelWithString: "")
            label.identifier = identifier
            label.lineBreakMode = .byTruncatingTail
        }
        label.stringValue = title(of: usedNames[row])
        return label
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateButtons()
    }

    private func updateAddMenu() {
        guard let menu = addPopup.menu else { return }
        menu.removeAllItems()
        // The title of the button
        menu.addItem(NSMenuItem(title: "追加", action: nil, keyEquivalent: ""))
        for name in availableNames where !usedNames.contains(name) {
            let item = NSMenuItem(
                title: title(of: name),
                action: #selector(add(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = name
            menu.addItem(item)
        }
    }

    @objc private func add(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String,
              !usedNames.contains(name) else { return }
        usedNames.append(name)
        reload(selecting: usedNames.count - 1)
    }

    @objc private func remove(_ sender: Any?) {
        let row = tableView.selectedRow
        guard usedNames.indices.contains(row) else { return }
        usedNames.remove(at: row)
        reload(selecting: min(row, usedNames.count - 1))
    }

    @objc private func moveUp(_ sender: Any?) {
        moveSelectedRow(by: -1)
    }

    @objc private func moveDown(_ sender: Any?) {
        moveSelectedRow(by: 1)
    }

    private func moveSelectedRow(by offset: Int) {
        let source = tableView.selectedRow
        let destination = source + offset
        guard usedNames.indices.contains(source),
              usedNames.indices.contains(destination) else { return }
        usedNames.swapAt(source, destination)
        reload(selecting: destination)
    }

    private func reload(selecting row: Int) {
        updateAddMenu()
        tableView.reloadData()
        if usedNames.indices.contains(row) {
            tableView.selectRowIndexes(
                IndexSet(integer: row),
                byExtendingSelection: false
            )
            tableView.scrollRowToVisible(row)
        }
        updateButtons()
    }

    private func makeAccessoryView() -> NSView {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 560, height: 340))
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Dictionary"))
        column.width = dictionaryColumnWidth()
        column.resizingMask = []
        tableView.addTableColumn(column)
        tableView.columnAutoresizingStyle = .noColumnAutoresizing
        tableView.headerView = nil
        tableView.rowHeight = 28
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.allowsMultipleSelection = false
        tableView.dataSource = self
        tableView.delegate = self

        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 470, height: 340))
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .bezelBorder
        container.addSubview(scrollView)

        addPopup.frame = NSRect(x: 478, y: 302, width: 82, height: 32)
        container.addSubview(addPopup)

        for (button, action, y) in [
            (removeButton, #selector(remove(_:)), 266),
            (moveUpButton, #selector(moveUp(_:)), 230),
            (moveDownButton, #selector(moveDown(_:)), 194)
        ] {
            button.frame = NSRect(x: 478, y: y, width: 82, height: 32)
            button.target = self
            button.action = action
            container.addSubview(button)
        }
        return container
    }

    private func title(of name: String) -> String {
        "\(name)（\(descriptions[name] ?? "辞書")）"
    }

    /// Wide enough for any dictionary that may be added
    private func dictionaryColumnWidth() -> CGFloat {
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let widestTitle = availableNames.map {
            (title(of: $0) as NSString).size(withAttributes: [.font: font]).width
        }.max() ?? 0
        return max(462, ceil(widestTitle) + 20)
    }

    private func updateButtons() {
        let row = tableView.selectedRow
        addPopup.isEnabled = usedNames.count < availableNames.count
        removeButton.isEnabled = row >= 0
        moveUpButton.isEnabled = row > 0
        moveDownButton.isEnabled = row >= 0 && row < usedNames.count - 1
    }
}
