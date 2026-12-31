@preconcurrency import AppKit
import MyIMECore
@preconcurrency import WebKit

/// Unlike the external information panel, it takes the keys once clicked, as
/// the search box of the page is typed in
private final class MapWebTrialPanel: NSPanel {
    var onClose: (() -> Void)?
    var onPageInput: (() -> Void)?
    weak var page: NSView?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .keyDown:
            onPageInput?()
        case .leftMouseDown, .leftMouseDragged, .leftMouseUp,
             .rightMouseDown, .scrollWheel, .magnify:
            if let page, page.frame.contains(event.locationInWindow) {
                onPageInput?()
            }
        default:
            break
        }
        super.sendEvent(event)
    }

    /// Esc comes here only when neither the conversion nor the page used it
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onClose?()
        } else {
            super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        onClose?()
    }
}

private final class MapWebTrialWebView: WKWebView {
    /// The click that brings the panel forward also reaches the map
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        menu.items.removeAll {
            let identifier = $0.identifier?.rawValue ?? ""
            return identifier.contains("Download")
                || identifier.contains("NewWindow")
        }
    }
}

/// The trial of the ordinary Google Maps page, shrunk as a whole, in a panel
/// of 400×400 points (Issue #110). The page is only shown and operated by the
/// user: nothing is read from it, put into it or hidden in it. The data of
/// the page is kept in memory and goes with the process, which ends when the
/// panel closes
final class MapWebTrialController: NSObject, NSApplicationDelegate,
    WKNavigationDelegate, WKUIDelegate {
    private static let size = NSSize(width: 400, height: 400)
    private static let barHeight: CGFloat = 28
    private static let zooms: [CGFloat] = [1, 0.85, 0.7, 0.6]
    private static let initialZoom: CGFloat = 0.7
    /// Maps changes its URL some time after an operation, without loading a
    /// page. Until then the URL is that of the earlier place
    private static let operationSettleTime: TimeInterval = 2
    private static let urlSettleTime: TimeInterval = 1
    private static let copyTitle = "URLをコピー"

    private var panel: MapWebTrialPanel!
    private var webView: MapWebTrialWebView!
    private let copyButton = NSButton()
    private let zoomControl = NSSegmentedControl()
    private let failureLabel = NSTextField(labelWithString: "読み込み失敗")
    private var observations: [NSKeyValueObservation] = []
    private var settlesAt: TimeInterval = 0
    private var settleTimer: Timer?
    private var hasFailed = false
    private var isClosing = false
    /// The application last in front, returned to when the panel closes
    private var returnApplication: NSRunningApplication?

    // MARK: Opening

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = Self.makeEditMenu()
        rememberReturnApplication(NSWorkspace.shared.frontmostApplication)
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(applicationActivated(_:)),
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )
        makeWebView()
        makePanel()
        webView.load(URLRequest(url: MapWebTrial.startURL))
        panel.orderFrontRegardless()
    }

    /// Chosen in the input menu again while open
    func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {
        guard !isClosing else { return false }
        if hasFailed {
            hasFailed = false
            failureLabel.isHidden = true
            webView.isHidden = false
            panel.makeFirstResponder(webView)
            webView.load(URLRequest(url: MapWebTrial.startURL))
        }
        panel.orderFrontRegardless()
        return false
    }

    private func makeWebView() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        webView = MapWebTrialWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        // A pinch zooms the map, never the page
        webView.allowsMagnification = false
        webView.allowsBackForwardNavigationGestures = false
        webView.allowsLinkPreview = false
        webView.pageZoom = Self.initialZoom
        observations = [
            webView.observe(\.url) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.waitForURL(Self.urlSettleTime) }
            },
            webView.observe(\.isLoading) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.waitForURL(Self.urlSettleTime) }
            }
        ]
    }

    private func makePanel() {
        panel = MapWebTrialPanel(
            contentRect: NSRect(origin: .zero, size: Self.size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        panel.animationBehavior = .none
        panel.title = "Googleマップ（検証）"
        panel.level = .floating
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.hasShadow = true
        panel.onClose = { [weak self] in self?.close() }
        panel.onPageInput = { [weak self] in
            self?.waitForURL(Self.operationSettleTime)
        }

        let closeButton = NSButton(
            image: NSImage(
                systemSymbolName: "xmark",
                accessibilityDescription: "閉じる"
            ) ?? NSImage(),
            target: self,
            action: #selector(closeFromButton(_:))
        )
        closeButton.isBordered = false
        closeButton.toolTip = "閉じる"

        zoomControl.segmentCount = Self.zooms.count
        zoomControl.trackingMode = .selectOne
        zoomControl.controlSize = .small
        zoomControl.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        for (index, zoom) in Self.zooms.enumerated() {
            zoomControl.setLabel("\(Int((zoom * 100).rounded()))%", forSegment: index)
        }
        zoomControl.selectedSegment = Self.zooms.firstIndex(of: Self.initialZoom) ?? 0
        zoomControl.target = self
        zoomControl.action = #selector(changeZoom(_:))
        zoomControl.toolTip = "ページの表示倍率"
        zoomControl.setAccessibilityLabel("ページの表示倍率")

        copyButton.title = Self.copyTitle
        copyButton.bezelStyle = .rounded
        copyButton.controlSize = .small
        copyButton.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        copyButton.target = self
        copyButton.action = #selector(copyURL(_:))
        copyButton.isEnabled = false

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let bar = NSStackView(views: [closeButton, spacer, zoomControl, copyButton])
        bar.orientation = .horizontal
        bar.alignment = .centerY
        bar.spacing = 8
        bar.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)

        failureLabel.textColor = .secondaryLabelColor
        failureLabel.isHidden = true

        let root = NSView(frame: NSRect(origin: .zero, size: Self.size))
        for view in [bar, webView, failureLabel] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: root.topAnchor),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bar.heightAnchor.constraint(equalToConstant: Self.barHeight),
            // Stays as wide while it tells the result
            copyButton.widthAnchor.constraint(
                equalToConstant: ceil(copyButton.intrinsicContentSize.width)
            ),
            webView.topAnchor.constraint(equalTo: bar.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            failureLabel.centerXAnchor.constraint(equalTo: webView.centerXAnchor),
            failureLabel.centerYAnchor.constraint(equalTo: webView.centerYAnchor)
        ])
        panel.contentView = root
        panel.page = webView
        panel.initialFirstResponder = webView
        panel.setContentSize(Self.size)
        if let origin = MapWebTrial.origin(fromArguments: CommandLine.arguments) {
            panel.setFrameOrigin(origin)
        } else {
            panel.center()
        }
    }

    /// The editing commands of the search box, while the panel is in use
    private static func makeEditMenu() -> NSMenu {
        let edit = NSMenu(title: "編集")
        edit.addItem(withTitle: "取り消す", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "やり直す", action: Selector(("redo:")), keyEquivalent: "z")
            .keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "切り取り", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "コピー", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "ペースト", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "すべてを選択", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let item = NSMenuItem()
        item.submenu = edit
        let menu = NSMenu()
        menu.addItem(item)
        return menu
    }

    // MARK: Zoom of the page

    @objc private func changeZoom(_ sender: Any?) {
        guard Self.zooms.indices.contains(zoomControl.selectedSegment) else { return }
        webView.pageZoom = Self.zooms[zoomControl.selectedSegment]
        // The map is laid out again, which may change its URL
        waitForURL(Self.operationSettleTime)
    }

    // MARK: URL

    /// The URL is not taken as that of the place chosen until the time has
    /// passed. Nothing tells when Maps has finished, so a slow answer can
    /// still come later than this
    private func waitForURL(_ interval: TimeInterval) {
        let now = ProcessInfo.processInfo.systemUptime
        settlesAt = max(settlesAt, now + interval)
        settleTimer?.invalidate()
        settleTimer = Timer.scheduledTimer(
            withTimeInterval: settlesAt - now + 0.05,
            repeats: false
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateCopyButton() }
        }
        updateCopyButton()
    }

    private var copyableURL: URL? {
        guard !hasFailed, !webView.isLoading,
              ProcessInfo.processInfo.systemUptime >= settlesAt,
              let url = webView.url, MapWebTrial.isMapsPage(url) else { return nil }
        return url
    }

    private func updateCopyButton() {
        copyButton.title = Self.copyTitle
        copyButton.isEnabled = copyableURL != nil
    }

    @objc private func copyURL(_ sender: Any?) {
        guard let url = copyableURL else {
            updateCopyButton()
            return
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setString(url.absoluteString, forType: .string) else {
            copyButton.title = "コピー失敗"
            return
        }
        copyButton.title = "コピー済み"
    }

    // MARK: Navigation

    /// The panel itself shows only pages of Google Maps; frames inside them
    /// may be of other HTTPS hosts. New windows, other applications and
    /// downloads are not opened
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url,
              !navigationAction.shouldPerformDownload else { return .cancel }
        let isAllowed: Bool
        if let frame = navigationAction.targetFrame {
            isAllowed = frame.isMainFrame
                ? MapWebTrial.isMapsPage(url)
                : ["https", "about", "blob"].contains(url.scheme?.lowercased() ?? "")
        } else {
            isAllowed = false
        }
        if !isAllowed, navigationAction.navigationType == .linkActivated {
            NSSound.beep()
        }
        return isAllowed ? .allow : .cancel
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse
    ) async -> WKNavigationResponsePolicy {
        guard navigationResponse.canShowMIMEType else { return .cancel }
        guard navigationResponse.isForMainFrame else { return .allow }
        return navigationResponse.response.url.map(MapWebTrial.isMapsPage) == true
            ? .allow : .cancel
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        nil
    }

    func webView(
        _ webView: WKWebView,
        decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
        initiatedBy frame: WKFrameInfo,
        type: WKMediaCaptureType
    ) async -> WKPermissionDecision {
        .deny
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        let error = error as NSError
        // Stopped by the policy above or by a later navigation, with the
        // page shown before still there
        let isStopped = (error.domain == NSURLErrorDomain
            && error.code == NSURLErrorCancelled)
            || (error.domain == "WebKitErrorDomain" && error.code == 102)
        if !isStopped || webView.url == nil { showFailure() }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        showFailure()
    }

    private func showFailure() {
        hasFailed = true
        webView.isHidden = true
        failureLabel.isHidden = false
        // Esc no longer goes through the page
        panel.makeFirstResponder(nil)
        updateCopyButton()
    }

    // MARK: Closing

    @objc private func applicationActivated(_ notification: Notification) {
        rememberReturnApplication(
            notification.userInfo?[NSWorkspace.applicationUserInfoKey]
                as? NSRunningApplication
        )
    }

    private func rememberReturnApplication(_ application: NSRunningApplication?) {
        guard let application,
              application.processIdentifier
                != ProcessInfo.processInfo.processIdentifier else { return }
        returnApplication = application
    }

    @objc private func closeFromButton(_ sender: Any?) {
        close()
    }

    /// Goes back to the application used before, unless another one is in
    /// use already, and ends the process with everything of the page
    private func close() {
        guard !isClosing else { return }
        isClosing = true
        settleTimer?.invalidate()
        observations = []
        webView.stopLoading()
        panel.orderOut(nil)
        if NSApp.isActive, let application = returnApplication,
           !application.isTerminated {
            if #available(macOS 14.0, *) {
                NSApp.yieldActivation(to: application)
                application.activate()
            } else {
                application.activate(options: [])
            }
        }
        // Once the other application is in front
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            NSApp.terminate(nil)
        }
    }
}
