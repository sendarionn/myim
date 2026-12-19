import AppKit
import ApplicationServices
import MyIMECore
import OSLog

/// Reads a selection by copying it with ⌘C and replaces it by pasting with
/// ⌘V, for applications such as Google Docs that do not give input methods
/// the selected text: the selection put in brackets, or a reconverted
/// candidate put in its place. The clipboard is put back as it was whenever
/// the route ends; what it held is kept in memory only while the route runs,
/// and is never logged, saved or learned
/// Runs on the main thread only
final class SelectionBracketClipboardRoute {
    /// What the route is used for; each is agreed to on its own
    enum Purpose {
        case bracket
        case reconversion
    }

    enum Failure: Error {
        case cancelled
        case targetChanged
        case clipboardUnreadable
        case copyTimedOut
        case rejected(SelectionBracketClipboard.Rejection)
        case selectionChanged
        case formattingUnwrappable
        case pasteUnconfirmed
    }

    private static let logger = Logger(
        subsystem: "io.github.sendarionn.inputmethod.myime",
        category: "selection-bracket-clipboard"
    )
    private static let pollInterval: TimeInterval = 0.02
    private static let copyTimeout: TimeInterval = 1.0
    private static let pasteTimeout: TimeInterval = 2.0
    /// After the paste first reads the clipboard, the time it has to read
    /// its other formats before the clipboard is put back
    private static let pasteReadGrace: TimeInterval = 0.5
    private static let focusMonitor = AccessibilityFocusMonitor { _, _ in }

    let processIdentifier: pid_t
    private let focus: FocusedElement
    private let copiedText: String
    /// The selected text as it is pasted over, without a break the copy
    /// added at its end
    let selectedText: String
    private var isCancelled = false
    private var mouseMonitor: Any?
    /// Told when a click ends the route, so the panel closes with it
    var onCancelledByClick: (() -> Void)?

    private init(
        processIdentifier: pid_t,
        focus: FocusedElement,
        copiedText: String,
        selectedText: String
    ) {
        self.processIdentifier = processIdentifier
        self.focus = focus
        self.copiedText = copiedText
        self.selectedText = selectedText
    }

    /// Ends the route at its next step; the clipboard is still put back.
    /// A paste already sent cannot be taken back
    func cancel() {
        isCancelled = true
        removeMouseMonitor()
    }

    // MARK: Starting

    /// Whether the selection the input method was given differs from the
    /// one accessibility reads in the focused field. Nothing is said for a
    /// password field or a field accessibility cannot read
    static func selectionDiffers(
        from inputMethodText: String,
        processIdentifier: pid_t,
        completion: @escaping (Bool) -> Void
    ) {
        focusMonitor.focusedElement(processIdentifier: processIdentifier) { focus in
            completion(SelectionBracketClipboard.selectionDiffers(
                inputMethodText: inputMethodText,
                accessibilityText: focus?.selectedText,
                accessibilityCharacterCount: focus?.characterCount
            ))
        }
    }

    /// Where a reconversion reads the selection: the text the input method
    /// was given, unless it is missing or not the one accessibility reads.
    /// Nil for a password field, which is never copied
    static func reconversionSource(
        inputMethodText: String?,
        inputMethodSelectionIsEmpty: Bool,
        processIdentifier: pid_t,
        completion: @escaping (SelectionBracketClipboard.SelectionSource?) -> Void
    ) {
        focusMonitor.focusedElement(processIdentifier: processIdentifier) { focus in
            guard focus?.kind != .secureText else { return completion(nil) }
            completion(SelectionBracketClipboard.reconversionSource(
                inputMethodText: inputMethodText,
                inputMethodSelectionIsEmpty: inputMethodSelectionIsEmpty,
                accessibilityText: focus?.selectedText,
                accessibilityCharacterCount: focus?.characterCount
            ))
        }
    }

    /// Copies the selection of the frontmost application to check it can be
    /// pasted over, and puts the clipboard back before the panel opens
    static func begin(
        processIdentifier: pid_t,
        isCurrent: @escaping () -> Bool,
        completion: @escaping (Result<SelectionBracketClipboardRoute, Failure>) -> Void
    ) {
        focusMonitor.focusedElement(processIdentifier: processIdentifier) { focus in
            do {
                guard isCurrent() else { return completion(.failure(.cancelled)) }
                guard let focus, focus.kind != .secureText,
                      focus.kind != .unavailable else {
                    return completion(.failure(.targetChanged))
                }
                copySelection(
                    processIdentifier: processIdentifier,
                    isCurrent: isCurrent
                ) { result in
                    switch result {
                    case let .failure(failure):
                        completion(.failure(failure))
                    case let .success(copy):
                        let route = SelectionBracketClipboardRoute(
                            processIdentifier: processIdentifier,
                            focus: focus,
                            copiedText: copy.plainText,
                            selectedText: copy.pasteSource?.plainText ?? copy.plainText
                        )
                        route.installMouseMonitor()
                        completion(.success(route))
                    }
                }
            }
        }
    }

    // MARK: Applying

    /// Copies the selection again and, when it is still the one copied at
    /// the start in the same place, pastes it back edited. Success means
    /// the application read the pasted formats
    func apply(
        _ edit: SelectionBracketClipboard.Edit,
        completion: @escaping (Result<Void, Failure>) -> Void
    ) {
        removeMouseMonitor()
        Self.logger.notice("selection clipboard applying")
        verifyTarget { [self] verified in
            guard verified else { return completion(.failure(.targetChanged)) }
            Self.copySelection(
                processIdentifier: processIdentifier,
                isCurrent: { [weak self] in self?.isCancelled == false },
                keepsCopy: true
            ) { [self] result in
                switch result {
                case let .failure(failure):
                    completion(.failure(failure))
                case let .success(copy):
                    paste(copy, by: edit, completion: completion)
                }
            }
        }
    }

    private func paste(
        _ copy: CopiedSelection,
        by edit: SelectionBracketClipboard.Edit,
        completion: @escaping (Result<Void, Failure>) -> Void
    ) {
        let pasteboard = NSPasteboard.general
        guard copy.plainText == copiedText else {
            copy.restore(to: pasteboard)
            return completion(.failure(.selectionChanged))
        }
        guard let formats = Self.editedFormats(of: copy, by: edit) else {
            copy.restore(to: pasteboard)
            return completion(.failure(.formattingUnwrappable))
        }
        verifyTarget { [self] verified in
            guard verified, !isCancelled else {
                copy.restore(to: pasteboard)
                return completion(.failure(verified ? .cancelled : .targetChanged))
            }
            let provider = PasteProvider(formats: formats)
            let item = NSPasteboardItem()
            item.setDataProvider(provider, forTypes: Array(formats.keys))
            // Clipboard managers that honour these leave the pasted text
            // out of their history
            for marker in ["org.nspasteboard.TransientType", "org.nspasteboard.ConcealedType"] {
                item.setData(Data(), forType: NSPasteboard.PasteboardType(marker))
            }
            pasteboard.clearContents()
            guard pasteboard.writeObjects([item]) else {
                copy.restore(to: pasteboard)
                return completion(.failure(.clipboardUnreadable))
            }
            let written = pasteboard.changeCount
            provider.isArmed = true
            guard Self.postCommand(keyCode: 9, to: processIdentifier) else {
                copy.restore(to: pasteboard, ifStill: written)
                return completion(.failure(.targetChanged))
            }
            Self.wait(
                until: { provider.hasDelivered },
                timeout: Self.pasteTimeout
            ) { delivered in
                // The paste reads its formats together; the clipboard goes
                // back once it has had the time to
                let delay = delivered ? Self.pasteReadGrace : 0
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    copy.restore(to: pasteboard, ifStill: written)
                    withExtendedLifetime(provider) {}
                    Self.logger.notice(
                        "selection clipboard pasted delivered=\(delivered, privacy: .public)"
                    )
                    completion(delivered ? .success(()) : .failure(.pasteUnconfirmed))
                }
            }
        }
    }

    /// The same application is frontmost with the same element focused
    private func verifyTarget(_ completion: @escaping (Bool) -> Void) {
        guard !isCancelled,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == processIdentifier,
              !SecureInputDetector.isEnabled else {
            return completion(false)
        }
        Self.focusMonitor.focusedElement(processIdentifier: processIdentifier) { [weak self] focus in
            do {
                guard let self, !self.isCancelled, let focus else { return completion(false) }
                completion(focus.isSame(as: self.focus) && focus.kind != .secureText)
            }
        }
    }

    /// A click anywhere may move the selection, which a copy of the same
    /// text elsewhere would not tell
    private func installMouseMonitor() {
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            guard let self, !self.isCancelled else { return }
            Self.logger.notice("selection clipboard ended by a click")
            self.cancel()
            self.onCancelledByClick?()
        }
    }

    private func removeMouseMonitor() {
        if let mouseMonitor {
            NSEvent.removeMonitor(mouseMonitor)
        }
        mouseMonitor = nil
    }

    // MARK: Copying

    /// A copy of the selection, and the clipboard as it was before it
    private struct CopiedSelection {
        let plainText: String
        let html: String?
        let rtf: Data?
        /// The application's own record of the selection, read from its
        /// format but never pasted
        let record: SelectionBracketClipboard.SelectionRecord?
        let snapshot: PasteboardSnapshot
        let copiedChangeCount: Int

        /// The formats the brackets go in, with the break at the end of the
        /// selection matched to the application's record of it
        var pasteSource: SelectionBracketClipboard.PasteSource? {
            SelectionBracketClipboard.pasteSource(
                plainText: plainText,
                html: html,
                hasRTF: rtf != nil,
                record: record
            )
        }

        func restore(to pasteboard: NSPasteboard) {
            restore(to: pasteboard, ifStill: copiedChangeCount)
        }

        /// Puts the clipboard back unless something else has been copied
        /// since `changeCount`, which is then kept
        func restore(to pasteboard: NSPasteboard, ifStill changeCount: Int) {
            guard pasteboard.changeCount == changeCount else {
                SelectionBracketClipboardRoute.logger.notice(
                    "clipboard not restored: changed by another copy"
                )
                return
            }
            snapshot.restore(to: pasteboard)
        }
    }

    private static func copySelection(
        processIdentifier: pid_t,
        isCurrent: @escaping () -> Bool,
        keepsCopy: Bool = false,
        completion: @escaping (Result<CopiedSelection, Failure>) -> Void
    ) {
        let pasteboard = NSPasteboard.general
        guard let snapshot = PasteboardSnapshot(pasteboard) else {
            return completion(.failure(.clipboardUnreadable))
        }
        let before = pasteboard.changeCount
        guard postCommand(keyCode: 8, to: processIdentifier) else {
            return completion(.failure(.targetChanged))
        }
        wait(
            until: { pasteboard.changeCount != before },
            timeout: copyTimeout
        ) { copied in
            guard copied else {
                // Nothing was copied, so the clipboard is as it was
                return completion(.failure(.copyTimedOut))
            }
            let copiedChangeCount = pasteboard.changeCount
            let items = pasteboard.pasteboardItems ?? []
            let types = items.flatMap { $0.types.map(\.rawValue) }
            let plainText = pasteboard.string(forType: .string)
            let html = pasteboard.data(forType: .html).flatMap {
                String(data: $0, encoding: .utf8)
            }
            let rtf = pasteboard.data(forType: .rtf)
            let record = pasteboard.data(forType: NSPasteboard.PasteboardType(
                SelectionBracketClipboard.chromiumCustomDataType
            )).flatMap(SelectionBracketClipboard.selectionRecord(fromCustomData:))
            let copy = CopiedSelection(
                plainText: plainText ?? "",
                html: html,
                rtf: rtf,
                record: record,
                snapshot: snapshot,
                copiedChangeCount: copiedChangeCount
            )
            if let rejection = SelectionBracketClipboard.rejection(of: .init(
                itemCount: items.count,
                types: types,
                plainText: plainText,
                html: html
            )) {
                copy.restore(to: pasteboard)
                return completion(.failure(.rejected(rejection)))
            }
            // A selection whose end cannot be told does not open the panel
            guard copy.pasteSource != nil else {
                copy.restore(to: pasteboard)
                return completion(.failure(.rejected(.unclearBoundary)))
            }
            guard isCurrent() else {
                copy.restore(to: pasteboard)
                return completion(.failure(.cancelled))
            }
            if !keepsCopy {
                copy.restore(to: pasteboard)
            }
            completion(.success(copy))
        }
    }

    /// Plain text, and the HTML and RTF where copied, all edited alike; nil
    /// when a format with formatting cannot be edited, rather than pasting
    /// plain text in its place
    private static func editedFormats(
        of copy: CopiedSelection,
        by edit: SelectionBracketClipboard.Edit
    ) -> [NSPasteboard.PasteboardType: Data]? {
        guard let source = copy.pasteSource,
              let plain = SelectionBracketClipboard.editedPlainText(
                source.plainText,
                by: edit
              ) else {
            return nil
        }
        var formats: [NSPasteboard.PasteboardType: Data] = [.string: Data(plain.utf8)]
        if let html = source.html {
            guard let edited = SelectionBracketClipboard.editedHTML(
                html,
                plainText: source.plainText,
                by: edit
            ) else { return nil }
            formats[.html] = Data(edited.utf8)
        }
        if let rtf = copy.rtf {
            guard let text = try? NSAttributedString(
                data: rtf,
                options: [.documentType: NSAttributedString.DocumentType.rtf],
                documentAttributes: nil
            ), let edited = SelectionBracketClipboard.editedAttributedText(
                text,
                plainText: source.plainText,
                by: edit
            ), let data = edited.rtf(
                from: NSRange(location: 0, length: edited.length),
                documentAttributes: [:]
            ) else { return nil }
            formats[.rtf] = data
        }
        return formats
    }

    // MARK: Events

    /// Sends ⌘C (8) or ⌘V (9) to the application only, without the
    /// modifier keys still held from the shortcut
    private static func postCommand(keyCode: CGKeyCode, to processIdentifier: pid_t) -> Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == processIdentifier,
              let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            return false
        }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.postToPid(processIdentifier)
        up.postToPid(processIdentifier)
        return true
    }

    /// Checks the condition every poll interval without holding up the main
    /// thread, until it holds or the time is up
    private static func wait(
        until condition: @escaping () -> Bool,
        timeout: TimeInterval,
        completion: @escaping (Bool) -> Void
    ) {
        let deadline = Date().addingTimeInterval(timeout)
        func check() {
            if condition() { return completion(true) }
            guard Date() < deadline else { return completion(false) }
            DispatchQueue.main.asyncAfter(deadline: .now() + pollInterval) {
                check()
            }
        }
        check()
    }

    // MARK: Permissions

    enum Readiness: Equatable {
        case ready
        case notAsked
        case declined
        case needsAccessibility
        case needsPasteAccess
    }

    static func consent(
        for purpose: Purpose,
        settings: InputFeatureSettings
    ) -> Bool? {
        switch purpose {
        case .bracket: settings.selectionBracketClipboardConsent
        case .reconversion: settings.selectionReconversionClipboardConsent
        }
    }

    static func setConsent(
        _ consent: Bool,
        for purpose: Purpose,
        settings: InputFeatureSettings
    ) {
        switch purpose {
        case .bracket: settings.selectionBracketClipboardConsent = consent
        case .reconversion: settings.selectionReconversionClipboardConsent = consent
        }
    }

    static func readiness(
        for purpose: Purpose,
        settings: InputFeatureSettings
    ) -> Readiness {
        switch consent(for: purpose, settings: settings) {
        case nil: return .notAsked
        case false?: return .declined
        case true?: break
        }
        guard CGPreflightPostEventAccess() else { return .needsAccessibility }
        if #available(macOS 15.4, *),
           NSPasteboard.general.accessBehavior != .alwaysAllow {
            return .needsPasteAccess
        }
        return .ready
    }

    /// Kept apart for each purpose, so guidance shown for one does not
    /// leave the other with a beep alone
    private static var shownGuidance: [Purpose: Set<Readiness>] = [:]

    /// Explains the route the first time it would be used for the purpose
    /// and asks whether to use it; later, says once a launch what permission
    /// it still needs
    static func explain(
        _ readiness: Readiness,
        for purpose: Purpose,
        settings: InputFeatureSettings
    ) {
        logger.notice(
            "selection clipboard not ready purpose=\(String(describing: purpose), privacy: .public) readiness=\(String(describing: readiness), privacy: .public)"
        )
        guard readiness != .ready, readiness != .declined,
              shownGuidance[purpose, default: []].insert(readiness).inserted
                || readiness == .notAsked else {
            NSSound.beep()
            return
        }
        let feature = switch purpose {
        case .bracket: "括弧囲み"
        case .reconversion: "再変換"
        }
        let previous = NSWorkspace.shared.frontmostApplication
        let alert = NSAlert()
        switch readiness {
        case .notAsked:
            let usage = switch purpose {
            case .bracket:
                "選択範囲を⌘Cでコピーし、括弧を付けて⌘Vで貼り付けます。"
            case .reconversion:
                "選択範囲を⌘Cでコピーして変換候補を表示し、候補を確定したときだけ⌘Vで貼り付けて選択範囲を置き換えます。"
            }
            alert.messageText = "クリップボードを使って\(feature)しますか？"
            alert.informativeText = """
                このアプリは選択文字列をmyimに渡しません。代わりに、\(usage)クリップボードの内容は終わった後に元へ戻します。

                クリップボードの同期や履歴を残すアプリには、コピーした内容が一時的に見えることがあります。

                使うには、システム設定の「プライバシーとセキュリティ」で、myimに「アクセシビリティ」と「ペースト」の許可が必要です。許可した後、もう一度選択して\(feature)を使ってください。この設定は設定画面の「クリップボードの利用」で変えられます。
                """
            alert.addButton(withTitle: "使用する")
            alert.addButton(withTitle: "使用しない")
        case .needsAccessibility:
            alert.messageText = "myimにアクセシビリティの許可が必要です"
            alert.informativeText = "システム設定の「プライバシーとセキュリティ」>「アクセシビリティ」でmyimを許可してから、もう一度\(feature)を使ってください。"
            alert.addButton(withTitle: "OK")
        case .needsPasteAccess:
            alert.messageText = "myimにペーストの許可が必要です"
            alert.informativeText = "システム設定の「プライバシーとセキュリティ」>「ペースト」でmyimを「許可」にしてから、もう一度\(feature)を使ってください。"
            alert.addButton(withTitle: "OK")
        case .ready, .declined:
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        if readiness == .notAsked {
            let agreed = response == .alertFirstButtonReturn
            setConsent(agreed, for: purpose, settings: settings)
            if agreed {
                requestPermissions()
            }
        } else if readiness == .needsAccessibility {
            _ = CGRequestPostEventAccess()
        }
        previous?.activate()
    }

    /// Asks the system for the permissions the route needs, once each
    static func requestPermissions() {
        if !CGPreflightPostEventAccess() {
            _ = CGRequestPostEventAccess()
        }
        // Reading the clipboard once lists myim under Paste in System
        // Settings, where it can be allowed
        if #available(macOS 15.4, *),
           NSPasteboard.general.accessBehavior == .default {
            _ = NSPasteboard.general.types
            _ = NSPasteboard.general.string(forType: .string)
        }
    }
}

/// Every item and format on the clipboard, read as data so it can be put
/// back exactly; nil when any of it cannot be read
private struct PasteboardSnapshot {
    private let items: [[(NSPasteboard.PasteboardType, Data)]]

    init?(_ pasteboard: NSPasteboard) {
        var items: [[(NSPasteboard.PasteboardType, Data)]] = []
        for item in pasteboard.pasteboardItems ?? [] {
            var formats: [(NSPasteboard.PasteboardType, Data)] = []
            for type in item.types {
                guard let data = item.data(forType: type) else { return nil }
                formats.append((type, data))
            }
            items.append(formats)
        }
        self.items = items
    }

    func restore(to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        let restored = items.map { formats in
            let item = NSPasteboardItem()
            for (type, data) in formats {
                item.setData(data, forType: type)
            }
            return item
        }
        if !restored.isEmpty {
            pasteboard.writeObjects(restored)
        }
    }
}

/// Gives the pasted formats when the application reads them, which is how
/// the paste is known to have happened
private final class PasteProvider: NSObject, NSPasteboardItemDataProvider {
    private let formats: [NSPasteboard.PasteboardType: Data]
    /// Reads before ⌘V is sent do not count as the paste
    var isArmed = false
    private(set) var hasDelivered = false

    init(formats: [NSPasteboard.PasteboardType: Data]) {
        self.formats = formats
    }

    func pasteboard(
        _ pasteboard: NSPasteboard?,
        item: NSPasteboardItem,
        provideDataForType type: NSPasteboard.PasteboardType
    ) {
        guard let data = formats[type] else { return }
        item.setData(data, forType: type)
        if isArmed {
            hasDelivered = true
        }
    }
}
