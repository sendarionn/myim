@preconcurrency import AppKit
import MyIMECore

/// Edits the pages where no next input is offered. An address is kept
/// without its query and fragment, and one that is not HTTP or HTTPS is
/// not added
final class NextInputExclusionURLController: NSObject,
    NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private var addresses: [WebPageAddress] = []
    private let tableView = NSTableView()
    private let entryField = NSTextField()
    private let addButton = NSButton(title: "追加", target: nil, action: nil)
    private let removeButton = NSButton(title: "削除", target: nil, action: nil)
    private let messageLabel = NSTextField(labelWithString: "")

    func run(current: NextInputExclusionList) -> NextInputExclusionList? {
        addresses = current.addresses
        let alert = NSAlert()
        alert.messageText = "次入力候補を無効にするURL"
        alert.informativeText = "ChromeとFirefoxでこのURLで始まるページでは、次入力候補を表示・学習しません。クエリと#以降は使いません。判定にはmyim Bookmarks拡張機能のオプションで「現在のページを判定に使う」をオンにします"
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "キャンセル")
        alert.accessoryView = makeAccessoryView()
        tableView.reloadData()
        updateButtons()
        NSApp.activate(ignoringOtherApps: true)
        alert.window.initialFirstResponder = entryField
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        // An address typed but not yet added is added on saving
        if !entryField.stringValue.trimmingCharacters(in: .whitespaces).isEmpty {
            addEntry(nil)
        }
        return NextInputExclusionList(addresses: addresses)
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int {
        addresses.count
    }

    func tableView(
        _ tableView: NSTableView,
        viewFor tableColumn: NSTableColumn?,
        row: Int
    ) -> NSView? {
        guard addresses.indices.contains(row) else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("ExclusionURL")
        let field: NSTextField
        if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTextField {
            field = reused
        } else {
            field = NSTextField()
            field.identifier = identifier
            field.isBordered = false
            field.drawsBackground = false
            field.isEditable = true
            field.lineBreakMode = .byTruncatingMiddle
            field.target = self
            field.action = #selector(editRow(_:))
        }
        field.stringValue = addresses[row].string
        field.tag = row
        return field
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateButtons()
    }

    func controlTextDidChange(_ notification: Notification) {
        updateButtons()
    }

    /// An edit that is not an address puts the row back as it was
    @objc private func editRow(_ sender: NSTextField) {
        let row = sender.tag
        guard addresses.indices.contains(row) else { return }
        guard let address = WebPageAddress(string: sender.stringValue) else {
            sender.stringValue = addresses[row].string
            showMessage("HTTPまたはHTTPSのURLを入力してください")
            return
        }
        if let existing = addresses.firstIndex(of: address), existing != row {
            addresses.remove(at: row)
            showMessage("同じURLがあります")
        } else {
            addresses[row] = address
            showMessage("")
        }
        tableView.reloadData()
        updateButtons()
    }

    @objc private func addEntry(_ sender: Any?) {
        let text = entryField.stringValue
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        guard let address = WebPageAddress(string: text) else {
            showMessage("HTTPまたはHTTPSのURLを入力してください")
            return
        }
        entryField.stringValue = ""
        if let existing = addresses.firstIndex(of: address) {
            showMessage("同じURLがあります")
            tableView.selectRowIndexes(IndexSet(integer: existing), byExtendingSelection: false)
        } else {
            addresses.append(address)
            tableView.reloadData()
            showMessage(address.string == text.trimmingCharacters(in: .whitespaces)
                ? ""
                : "\(address.string) として追加しました")
        }
        updateButtons()
    }

    @objc private func removeSelected(_ sender: Any?) {
        let rows = tableView.selectedRowIndexes
        guard !rows.isEmpty else { return }
        addresses = addresses.enumerated().filter { !rows.contains($0.offset) }.map(\.element)
        tableView.reloadData()
        showMessage("")
        updateButtons()
    }

    private func showMessage(_ text: String) {
        messageLabel.stringValue = text
    }

    private func updateButtons() {
        removeButton.isEnabled = !tableView.selectedRowIndexes.isEmpty
        addButton.isEnabled = !entryField.stringValue
            .trimmingCharacters(in: .whitespaces).isEmpty
    }

    private func makeAccessoryView() -> NSView {
        let width: CGFloat = 520
        let container = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 300))

        entryField.frame = NSRect(x: 0, y: 268, width: width - 76, height: 24)
        entryField.placeholderString = "https://docs.google.com/spreadsheets/"
        entryField.delegate = self
        entryField.target = self
        entryField.action = #selector(addEntry(_:))
        container.addSubview(entryField)

        addButton.frame = NSRect(x: width - 70, y: 264, width: 70, height: 32)
        addButton.target = self
        addButton.action = #selector(addEntry(_:))
        container.addSubview(addButton)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("URL"))
        column.width = width - 30
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.rowHeight = 24
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.allowsMultipleSelection = true
        tableView.dataSource = self
        tableView.delegate = self

        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 64, width: width, height: 192))
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .bezelBorder
        container.addSubview(scrollView)

        removeButton.frame = NSRect(x: width - 70, y: 26, width: 70, height: 32)
        removeButton.target = self
        removeButton.action = #selector(removeSelected(_:))
        container.addSubview(removeButton)

        messageLabel.frame = NSRect(x: 0, y: 0, width: width, height: 20)
        messageLabel.textColor = .secondaryLabelColor
        messageLabel.lineBreakMode = .byTruncatingMiddle
        container.addSubview(messageLabel)
        return container
    }
}
