@preconcurrency import AppKit
import MyIMECore
@preconcurrency import WebKit

/// Unlike the external information panel, it takes the keys once clicked, as
/// the search box of the page is typed in
private final class GoogleMapsWindow: NSPanel {
    var onClose: (() -> Void)?
    var onPageInput: (() -> Void)?
    var shortcut: GoogleMapsPanel.Shortcut?
    weak var page: NSView?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .keyDown:
            if matchesShortcut(event) {
                onClose?()
                return
            }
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

    /// The map shortcut closes the panel wherever the focus is in the page
    private func matchesShortcut(_ event: NSEvent) -> Bool {
        guard let shortcut else { return false }
        let modifiers = event.modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad])
        guard modifiers.rawValue == shortcut.modifiers else { return false }
        return shortcut.keyCodes.isEmpty
            ? event.charactersIgnoringModifiers?.lowercased() == shortcut.character
            : shortcut.keyCodes.contains(event.keyCode)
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

private final class GoogleMapsWebView: WKWebView {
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

/// The pipes to myim, which started this process: the opening comes in by
/// the standard input, whose end tells to close, and the one result goes out
/// by the standard output
private final class GoogleMapsPanelChannel: @unchecked Sendable {
    private let output: FileHandle
    private let queue = DispatchQueue(label: "myim.googleMapsPanel.input")
    private var reader = GoogleMapsPanel.LineReader()
    private var hasOpened = false

    init() {
        signal(SIGPIPE, SIG_IGN)
        // Anything else a framework prints does not reach myim
        let descriptor = fcntl(STDOUT_FILENO, F_DUPFD_CLOEXEC, 3)
        output = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
        let null = open("/dev/null", O_WRONLY)
        if null >= 0 {
            dup2(null, STDOUT_FILENO)
            close(null)
        }
    }

    func start(
        onOpening: @escaping (GoogleMapsPanel.Opening) -> Void,
        onEnd: @escaping () -> Void
    ) {
        queue.async {
            while true {
                let data = FileHandle.standardInput.availableData
                guard !data.isEmpty else { break }
                guard !self.hasOpened, let line = self.reader.append(data) else {
                    if self.reader.isOverflowing { break }
                    continue
                }
                guard let opening = try? JSONDecoder().decode(
                    GoogleMapsPanel.Opening.self,
                    from: line
                ) else { break }
                self.hasOpened = true
                DispatchQueue.main.async { onOpening(opening) }
            }
            DispatchQueue.main.async { onEnd() }
        }
    }

    func send(_ result: GoogleMapsPanel.Result) -> Bool {
        guard let line = GoogleMapsPanel.line(result) else { return false }
        return (try? output.write(contentsOf: line)) != nil
    }
}

/// The ordinary Google Maps page, shrunk as a whole, in a panel of 400×400
/// points. The page is only shown and operated by the user: nothing is read
/// from it but its URL, and nothing is put into it or hidden in it. The data
/// of the page is kept in memory and goes with the process, which ends when
/// the panel closes
final class GoogleMapsPanelController: NSObject, NSApplicationDelegate,
    WKNavigationDelegate, WKUIDelegate {
    private static let size = NSSize(width: 400, height: 400)
    private static let barHeight: CGFloat = 28
    private static let pageZoom: CGFloat = 0.7
    /// Maps changes its URL some time after an operation, without loading a
    /// page. Until then the URL is that of the earlier place
    private static let operationSettleTime: TimeInterval = 2
    private static let urlSettleTime: TimeInterval = 1

    private let channel = GoogleMapsPanelChannel()
    private var opening: GoogleMapsPanel.Opening?
    private var panel: GoogleMapsWindow?
    private var webView: GoogleMapsWebView!
    private let insertButton = NSButton()
    private let failureView = NSStackView()
    private var observations: [NSKeyValueObservation] = []
    private var settlesAt: TimeInterval = 0
    private var settleTimer: Timer?
    private var hasFailed = false
    private var isClosing = false

    // MARK: Opening

    /// Opened by anything but myim, the process is told nothing and ends
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = Self.makeEditMenu()
        channel.start(
            onOpening: { [weak self] in self?.open($0) },
            onEnd: { [weak self] in self?.close() }
        )
    }

    private func open(_ opening: GoogleMapsPanel.Opening) {
        guard !isClosing, panel == nil else { return }
        self.opening = opening
        makeWebView()
        let panel = makePanel(opening)
        self.panel = panel
        webView.load(URLRequest(url: GoogleMapsPanel.startURL))
        panel.orderFrontRegardless()
    }

    private func makeWebView() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        webView = GoogleMapsWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        // A pinch zooms the map, never the page
        webView.allowsMagnification = false
        webView.allowsBackForwardNavigationGestures = false
        webView.allowsLinkPreview = false
        webView.pageZoom = Self.pageZoom
        observations = [
            webView.observe(\.url) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.waitForURL(Self.urlSettleTime) }
            },
            webView.observe(\.isLoading) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.waitForURL(Self.urlSettleTime) }
            }
        ]
    }

    private func makePanel(_ opening: GoogleMapsPanel.Opening) -> GoogleMapsWindow {
        let panel = GoogleMapsWindow(
            contentRect: NSRect(origin: .zero, size: Self.size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        panel.animationBehavior = .none
        panel.title = "地図"
        panel.level = .floating
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.hasShadow = true
        panel.shortcut = opening.shortcut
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
        closeButton.refusesFirstResponder = true

        insertButton.title = "URLを挿入"
        insertButton.bezelStyle = .rounded
        insertButton.controlSize = .small
        insertButton.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        insertButton.target = self
        insertButton.action = #selector(insertURL(_:))
        insertButton.isEnabled = false
        // Return and Space stay with the page
        insertButton.refusesFirstResponder = true

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let bar = NSStackView(views: [closeButton, spacer, insertButton])
        bar.orientation = .horizontal
        bar.alignment = .centerY
        bar.spacing = 8
        bar.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)

        let failureLabel = NSTextField(labelWithString: "読み込み失敗")
        failureLabel.textColor = .secondaryLabelColor
        let mapKitButton = NSButton(
            title: "地図（MapKit）",
            target: self,
            action: #selector(openMapKit(_:))
        )
        failureView.orientation = .vertical
        failureView.spacing = 8
        failureView.addArrangedSubview(failureLabel)
        failureView.addArrangedSubview(mapKitButton)
        failureView.isHidden = true

        let root = NSView(frame: NSRect(origin: .zero, size: Self.size))
        for view in [bar, webView, failureView] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: root.topAnchor),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bar.heightAnchor.constraint(equalToConstant: Self.barHeight),
            webView.topAnchor.constraint(equalTo: bar.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            failureView.centerXAnchor.constraint(equalTo: webView.centerXAnchor),
            failureView.centerYAnchor.constraint(equalTo: webView.centerYAnchor)
        ])
        panel.contentView = root
        panel.page = webView
        panel.initialFirstResponder = webView
        panel.setContentSize(Self.size)
        panel.setFrameOrigin(NSPoint(x: opening.originX, y: opening.originY))
        return panel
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

    // MARK: URL

    /// The URL is not taken as that of the place chosen until the time has
    /// passed. Nothing tells when Maps has finished, so a slow answer can
    /// still come later than this
    private func waitForURL(_ interval: TimeInterval) {
        guard !isClosing else { return }
        let now = ProcessInfo.processInfo.systemUptime
        settlesAt = max(settlesAt, now + interval)
        settleTimer?.invalidate()
        settleTimer = Timer.scheduledTimer(
            withTimeInterval: settlesAt - now + 0.05,
            repeats: false
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateInsertButton() }
        }
        updateInsertButton()
    }

    private var insertableURL: URL? {
        guard !isClosing, !hasFailed, !webView.isLoading,
              ProcessInfo.processInfo.systemUptime >= settlesAt,
              let url = webView.url, GoogleMapsPanel.isMapsPage(url) else { return nil }
        return url
    }

    private func updateInsertButton() {
        insertButton.isEnabled = insertableURL != nil
    }

    /// The URL leaves the process only here
    @objc private func insertURL(_ sender: Any?) {
        guard let opening, let url = insertableURL else {
            updateInsertButton()
            return
        }
        finish(GoogleMapsPanel.Result(
            session: opening.session,
            action: .insertURL,
            url: url.absoluteString
        ))
    }

    @objc private func openMapKit(_ sender: Any?) {
        guard let opening else { return }
        finish(GoogleMapsPanel.Result(session: opening.session, action: .openMapKit))
    }

    private func finish(_ result: GoogleMapsPanel.Result) {
        guard !isClosing else { return }
        if !channel.send(result) { NSSound.beep() }
        close()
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
                ? GoogleMapsPanel.isMapsPage(url)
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
        return navigationResponse.response.url.map(GoogleMapsPanel.isMapsPage) == true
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
        guard !isClosing else { return }
        hasFailed = true
        webView.isHidden = true
        failureView.isHidden = false
        // Esc no longer goes through the page
        panel?.makeFirstResponder(nil)
        updateInsertButton()
    }

    // MARK: Closing

    @objc private func closeFromButton(_ sender: Any?) {
        close()
    }

    /// Goes back to the application the panel was opened from, unless
    /// another one is in use already, and ends the process with everything
    /// of the page
    private func close() {
        guard !isClosing else { return }
        isClosing = true
        settleTimer?.invalidate()
        observations = []
        webView?.stopLoading()
        panel?.orderOut(nil)
        if NSApp.isActive, let opening,
           let application = NSRunningApplication(
            processIdentifier: opening.returnProcess
           ), !application.isTerminated {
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
