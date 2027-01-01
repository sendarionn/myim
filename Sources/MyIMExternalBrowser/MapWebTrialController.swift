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
    /// The last click or key in the panel, by which a sign-in is known to be
    /// asked for by the user
    private(set) var lastActionTime: TimeInterval = -.infinity

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .keyDown, .leftMouseDown, .leftMouseUp:
            lastActionTime = ProcessInfo.processInfo.systemUptime
        default:
            break
        }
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

    /// On the pages of a sign-in only the system's Roman input sources are
    /// used, as in a password field, so that the account does not go through
    /// the conversion of an input method
    var isSigningIn = false {
        didSet {
            guard oldValue, !isSigningIn else { return }
            restrictedContext?.allowedInputSourceLocales = nil
            restrictedContext = nil
        }
    }
    private weak var restrictedContext: NSTextInputContext?

    /// WebKit may lift the restriction when the focus moves between fields,
    /// so it is looked at each time
    override var inputContext: NSTextInputContext? {
        let context = super.inputContext
        if isSigningIn, let context {
            let locales = [NSAllRomanInputSourcesLocaleIdentifier]
            if context.allowedInputSourceLocales != locales {
                context.allowedInputSourceLocales = locales
            }
            restrictedContext = context
        }
        return context
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        menu.items.removeAll {
            let identifier = $0.identifier?.rawValue ?? ""
            return identifier.contains("Download")
                || identifier.contains("NewWindow")
                || isSigningIn && (identifier.contains("CopyLink")
                    || identifier.contains("Share"))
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
/// the panel closes, unless the user chose to save the sign-in: then WebKit
/// keeps it on the disk, apart from that of any other application
final class GoogleMapsPanelController: NSObject, NSApplicationDelegate,
    WKNavigationDelegate, WKUIDelegate {
    private static let barHeight: CGFloat = 28
    private static let pageZoom: CGFloat = 0.7
    /// Maps changes its URL some time after an operation, without loading a
    /// page. Until then the URL is that of the earlier place
    private static let operationSettleTime: TimeInterval = 2
    private static let urlSettleTime: TimeInterval = 1
    /// From a click to the page it opens
    private static let actionTime: TimeInterval = 1
    private static let savesSignInKey = "savesSignIn"

    private let channel = GoogleMapsPanelChannel()
    private var opening: GoogleMapsPanel.Opening?
    private var panel: GoogleMapsWindow?
    private var webView: GoogleMapsWebView!
    private let insertButton = NSButton()
    private let mapButton = NSButton()
    private let eraseButton = NSButton()
    private let connectionIcon = NSImageView()
    private let connectionLabel = NSTextField(labelWithString: "")
    private let pageArea = NSView()
    private let failureLabel = NSTextField(wrappingLabelWithString: "")
    private var observations: [NSKeyValueObservation] = []
    private var settlesAt: TimeInterval = 0
    private var settleTimer: Timer?
    private var hasFailed = false
    private var isClosing = false
    private var isErasing = false
    /// The page on display, not one still to come
    private var shownURL: URL?
    /// From the way to a page of the sign-in until Google Maps is back
    private var isSigningIn = false {
        didSet {
            webView.isSigningIn = isSigningIn
            updateBar()
        }
    }
    /// For this panel only, without saving
    private var hasAcceptedSignIn = false
    private var savesSignIn = UserDefaults.standard.bool(
        forKey: GoogleMapsPanelController.savesSignInKey
    ) {
        didSet {
            UserDefaults.standard.set(savesSignIn, forKey: Self.savesSignInKey)
            updateBar()
        }
    }
    private var allowsSignIn: Bool { savesSignIn || hasAcceptedSignIn }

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
        let panel = makePanel(opening)
        self.panel = panel
        makeWebView()
        webView.load(URLRequest(url: GoogleMapsPanel.startURL))
        panel.orderFrontRegardless()
    }

    /// Also replaces the page, as its data store cannot be changed later
    private func makeWebView() {
        removeWebView()
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = savesSignIn
            ? .default() : .nonPersistent()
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
                MainActor.assumeIsolated {
                    self?.stopSignInIfRejected()
                    self?.waitForURL(Self.urlSettleTime)
                }
            },
            webView.observe(\.isLoading) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.waitForURL(Self.urlSettleTime) }
            },
            webView.observe(\.hasOnlySecureContent) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.updateBar() }
            }
        ]
        webView.frame = pageArea.bounds
        webView.autoresizingMask = [.width, .height]
        pageArea.addSubview(webView, positioned: .below, relativeTo: failureLabel)
        panel?.initialFirstResponder = webView
        shownURL = nil
        isSigningIn = false
        clearFailure()
    }

    private func removeWebView() {
        observations = []
        guard let old = webView else { return }
        old.navigationDelegate = nil
        old.uiDelegate = nil
        old.stopLoading()
        old.removeFromSuperview()
        webView = nil
    }

    private func makePanel(_ opening: GoogleMapsPanel.Opening) -> GoogleMapsWindow {
        let panel = GoogleMapsWindow(
            contentRect: NSRect(origin: .zero, size: GoogleMapsPanel.size),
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

        mapButton.title = "地図に戻る"
        mapButton.bezelStyle = .rounded
        mapButton.controlSize = .small
        mapButton.font = insertButton.font
        mapButton.target = self
        mapButton.action = #selector(returnToMap(_:))
        mapButton.refusesFirstResponder = true

        eraseButton.image = NSImage(
            systemSymbolName: "trash",
            accessibilityDescription: "地図のサイトデータを消去"
        )
        eraseButton.imagePosition = .imageOnly
        eraseButton.target = self
        eraseButton.action = #selector(confirmErasing(_:))
        eraseButton.isBordered = false
        eraseButton.toolTip = "地図のサイトデータを消去"
        eraseButton.refusesFirstResponder = true

        connectionLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        // The end of a host tells whose it is
        connectionLabel.lineBreakMode = .byTruncatingHead
        connectionLabel.setContentCompressionResistancePriority(
            .defaultLow,
            for: .horizontal
        )

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let bar = NSStackView(views: [
            closeButton, connectionIcon, connectionLabel, spacer,
            eraseButton, mapButton, insertButton
        ])
        bar.orientation = .horizontal
        bar.alignment = .centerY
        bar.spacing = 8
        bar.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)

        failureLabel.textColor = .secondaryLabelColor
        failureLabel.alignment = .center
        failureLabel.isSelectable = false
        failureLabel.isHidden = true

        let root = NSView(frame: NSRect(origin: .zero, size: GoogleMapsPanel.size))
        for view in [bar, pageArea, failureLabel] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        root.addSubview(bar)
        root.addSubview(pageArea)
        pageArea.addSubview(failureLabel)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: root.topAnchor),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bar.heightAnchor.constraint(equalToConstant: Self.barHeight),
            pageArea.topAnchor.constraint(equalTo: bar.bottomAnchor),
            pageArea.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            pageArea.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            pageArea.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            failureLabel.centerXAnchor.constraint(equalTo: pageArea.centerXAnchor),
            failureLabel.centerYAnchor.constraint(equalTo: pageArea.centerYAnchor),
            failureLabel.widthAnchor.constraint(
                lessThanOrEqualTo: pageArea.widthAnchor,
                constant: -32
            )
        ])
        panel.contentView = root
        panel.page = pageArea
        panel.setContentSize(GoogleMapsPanel.size)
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
        guard !isClosing, !hasFailed, !isErasing, !isSigningIn,
              let webView, !webView.isLoading,
              shownURL.map(GoogleMapsPanel.isMapsPage) == true,
              ProcessInfo.processInfo.systemUptime >= settlesAt,
              let url = webView.url, GoogleMapsPanel.isInsertable(url) else { return nil }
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

    private func finish(_ result: GoogleMapsPanel.Result) {
        guard !isClosing else { return }
        if !channel.send(result) { NSSound.beep() }
        close()
    }

    // MARK: Sign-in

    /// During a sign-in the bar tells whose page is on display and whether
    /// all of it came over a secure connection
    private func updateBar() {
        let host = isSigningIn && !hasFailed
            && shownURL.map(GoogleMapsPanel.isSignInPage) == true
            ? shownURL?.host : nil
        connectionIcon.isHidden = host == nil
        connectionLabel.isHidden = host == nil
        if let host {
            let isSecure = webView?.hasOnlySecureContent == true
            let state = isSecure ? "安全な接続" : "安全でない接続"
            connectionIcon.image = NSImage(
                systemSymbolName: isSecure
                    ? "lock.fill" : "exclamationmark.triangle.fill",
                accessibilityDescription: state
            )
            connectionIcon.toolTip = state
            connectionLabel.stringValue = host
            connectionLabel.toolTip = host
        }
        mapButton.isHidden = !isSigningIn
        insertButton.isHidden = isSigningIn
        eraseButton.isHidden = !savesSignIn
        eraseButton.isEnabled = !isErasing
        updateInsertButton()
    }

    private var isAskedByUser: Bool {
        guard let panel else { return false }
        return ProcessInfo.processInfo.systemUptime - panel.lastActionTime
            <= Self.actionTime
    }

    /// Before the first page of a sign-in. Saved, it goes on in a new page
    /// on the store kept on the disk; nothing is moved from the one before
    private func askForSignIn(at url: URL) {
        guard let panel, panel.attachedSheet == nil, !isClosing else { return }
        let alert = NSAlert()
        alert.messageText = "Googleにログイン"
        alert.informativeText =
            "保存すると、Cookieなどのサイトデータがこのコンピューターに残る。"
        // Saving is chosen by a click, not by Return
        alert.addButton(withTitle: "保存してログイン").keyEquivalent = ""
        alert.addButton(withTitle: "保存せずにログイン")
        alert.addButton(withTitle: "キャンセル").keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: panel) { [weak self] response in
            guard let self, !self.isClosing else { return }
            switch response {
            case .alertFirstButtonReturn:
                self.savesSignIn = true
                self.makeWebView()
            case .alertSecondButtonReturn:
                self.hasAcceptedSignIn = true
            default:
                return
            }
            self.webView.load(URLRequest(url: url))
            self.panel?.makeFirstResponder(self.webView)
        }
    }

    private func stopSignIn(_ reason: String) {
        webView.stopLoading()
        showFailure(reason)
    }

    private func stopSignInIfRejected() {
        guard !hasFailed, let url = webView?.url,
              GoogleMapsPanel.isSignInRejection(url) else { return }
        isSigningIn = true
        stopSignIn("Googleによるログインの拒否")
    }

    @objc private func returnToMap(_ sender: Any?) {
        guard !isClosing, !isErasing else { return }
        clearFailure()
        webView.load(URLRequest(url: GoogleMapsPanel.startURL))
        panel?.makeFirstResponder(webView)
    }

    @objc private func confirmErasing(_ sender: Any?) {
        guard let panel, panel.attachedSheet == nil, !isErasing else { return }
        let alert = NSAlert()
        alert.messageText = "地図のサイトデータを消去"
        alert.informativeText = "ログイン状態の保存も終了する。"
        let erase = alert.addButton(withTitle: "消去")
        erase.hasDestructiveAction = true
        erase.keyEquivalent = ""
        alert.addButton(withTitle: "キャンセル").keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: panel) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.eraseSiteData()
        }
    }

    /// Only the store of this bundle: the other panel and the browsers have
    /// their own. The choice to save stays until all is gone, so erasing cut
    /// short can be done again
    private func eraseSiteData() {
        guard !isClosing, !isErasing else { return }
        isErasing = true
        removeWebView()
        updateBar()
        WKWebsiteDataStore.default().removeData(
            ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
            modifiedSince: .distantPast
        ) { [weak self] in
            MainActor.assumeIsolated { self?.finishErasing() }
        }
    }

    private func finishErasing() {
        isErasing = false
        hasAcceptedSignIn = false
        savesSignIn = false
        if isClosing {
            NSApp.terminate(nil)
            return
        }
        makeWebView()
        webView.load(URLRequest(url: GoogleMapsPanel.startURL))
    }

    // MARK: Navigation

    /// The panel itself shows only pages of Google Maps and, once the user
    /// has asked for it, of Google's sign-in; frames inside them may be of
    /// other HTTPS hosts. New windows, other applications and downloads are
    /// not opened; a sign-in meant for a new window comes in the panel
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url,
              !navigationAction.shouldPerformDownload else { return .cancel }
        let frame = navigationAction.targetFrame
        if let frame, !frame.isMainFrame {
            return ["https", "about", "blob"]
                .contains(url.scheme?.lowercased() ?? "") ? .allow : .cancel
        }
        if frame != nil, GoogleMapsPanel.isMapsPage(url) { return .allow }
        if GoogleMapsPanel.isSignInPage(url) {
            return decideSignIn(at: url, by: navigationAction)
        }
        if navigationAction.navigationType == .linkActivated {
            NSSound.beep()
        } else if frame != nil, isSigningIn {
            // The host only; the rest may tell of the account
            stopSignIn(url.host?.lowercased() == "accounts.google.com"
                ? "対応していない認証方法"
                : "許可していない接続先\n\(url.host ?? "")")
        }
        return .cancel
    }

    private func decideSignIn(
        at url: URL,
        by action: WKNavigationAction
    ) -> WKNavigationActionPolicy {
        guard allowsSignIn else {
            if isAskedByUser { askForSignIn(at: url) }
            return .cancel
        }
        guard action.targetFrame != nil else {
            if isAskedByUser, action.request.httpMethod == "GET" {
                webView.load(URLRequest(url: url))
            }
            return .cancel
        }
        isSigningIn = true
        return .allow
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse
    ) async -> WKNavigationResponsePolicy {
        guard navigationResponse.canShowMIMEType else { return .cancel }
        guard navigationResponse.isForMainFrame else { return .allow }
        guard let url = navigationResponse.response.url else { return .cancel }
        return GoogleMapsPanel.isMapsPage(url)
            || allowsSignIn && GoogleMapsPanel.isSignInPage(url)
            ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard !hasFailed else { return }
        shownURL = webView.url
        isSigningIn = shownURL.map(GoogleMapsPanel.isMapsPage) != true
        waitForURL(Self.urlSettleTime)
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
        // The reason a sign-in was stopped for stays
        guard !hasFailed else { return }
        if !isStopped || webView.url == nil {
            showFailure()
        } else if error.code == 102,
                  shownURL.map(GoogleMapsPanel.isMapsPage) == true {
            isSigningIn = false
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        showFailure()
    }

    private func clearFailure() {
        hasFailed = false
        webView.isHidden = false
        failureLabel.isHidden = true
        updateBar()
    }

    private func showFailure(_ reason: String = "読み込み失敗") {
        guard !isClosing else { return }
        hasFailed = true
        failureLabel.stringValue = reason
        webView.isHidden = true
        failureLabel.isHidden = false
        // Esc no longer goes through the page
        panel?.makeFirstResponder(nil)
        updateBar()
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
        if let panel, let sheet = panel.attachedSheet {
            panel.endSheet(sheet, returnCode: .cancel)
        }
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
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [self] in
            // Otherwise once the site data is gone
            if !isErasing { NSApp.terminate(nil) }
        }
    }
}
