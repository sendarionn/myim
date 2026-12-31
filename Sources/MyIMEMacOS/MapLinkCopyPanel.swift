@preconcurrency import AppKit

/// Tells that the URL of the map was not inserted, and copies it only when
/// its button is pressed. The URL goes with the panel
final class MapLinkCopyPanel: NSObject {
    /// Clicked while another application is in front
    private final class Button: NSButton {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }

    private static let displayTime: TimeInterval = 20

    private let panel: PassiveInputPanel
    private let label = NSTextField(labelWithString: "URLの挿入失敗")
    private let copyButton = Button()
    private let closeButton = Button()
    private var url: String?
    private var timer: Timer?

    override init() {
        panel = PassiveInputPanel(
            contentRect: NSRect(x: 0, y: 0, width: 260, height: 36),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        super.init()
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        copyButton.title = "URLをコピー"
        copyButton.bezelStyle = .rounded
        copyButton.controlSize = .small
        copyButton.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        copyButton.target = self
        copyButton.action = #selector(copyURL(_:))
        closeButton.image = NSImage(
            systemSymbolName: "xmark",
            accessibilityDescription: "閉じる"
        )
        closeButton.isBordered = false
        closeButton.toolTip = "閉じる"
        closeButton.target = self
        closeButton.action = #selector(close(_:))
        let bar = NSStackView(views: [closeButton, label, copyButton])
        bar.orientation = .horizontal
        bar.alignment = .centerY
        bar.spacing = 8
        bar.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        panel.contentView = bar
        panel.applyInputPanelStyle()
        panel.collectionBehavior = [.moveToActiveSpace, .transient, .fullScreenAuxiliary]
    }

    func show(url: String, near anchorFrame: NSRect) {
        hide()
        self.url = url
        let size = panel.contentView?.fittingSize ?? panel.frame.size
        panel.setFrame(
            InputPanelPositioning.placement(
                anchorFrame: anchorFrame,
                panelSize: size
            ).frame,
            display: false
        )
        panel.orderFrontRegardless()
        NSAccessibility.post(
            element: panel,
            notification: .announcementRequested,
            userInfo: [
                .announcement: label.stringValue,
                .priority: NSAccessibilityPriorityLevel.high.rawValue
            ]
        )
        timer = Timer.scheduledTimer(
            withTimeInterval: Self.displayTime,
            repeats: false
        ) { [weak self] _ in self?.hide() }
    }

    func hide() {
        timer?.invalidate()
        timer = nil
        url = nil
        panel.orderOut(nil)
    }

    @objc private func copyURL(_ sender: Any?) {
        guard let url else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setString(url, forType: .string) else {
            NSSound.beep()
            return
        }
        hide()
    }

    @objc private func close(_ sender: Any?) {
        hide()
    }
}
