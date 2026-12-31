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
        /// Accessibility could not read the focused element
        case focusUnreadable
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
    /// Also used to select the text just committed, without the clipboard
    static let focusMonitor = AccessibilityFocusMonitor { _ in }

    let processIdentifier: pid_t
    let purpose: Purpose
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
        purpose: Purpose,
        focus: FocusedElement,
        copiedText: String,
        selectedText: String
    ) {
        self.processIdentifier = processIdentifier
        self.purpose = purpose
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

    /// Where accessibility says the selection is drawn in the element
    /// focused when the route began, while the same application is
    /// frontmost; nil once the route is cancelled or it cannot be read.
    /// Nothing is sent to the application
    func readSelectionGeometry(
        completion: @escaping (AccessibilitySelectionGeometry?) -> Void
    ) {
        guard !isCancelled,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == processIdentifier,
              !SecureInputDetector.isEnabled else {
            return completion(nil)
        }
        Self.focusMonitor.selectionGeometry(
            processIdentifier: processIdentifier,
            focus: focus
        ) { [weak self] geometry in
            guard let self, !self.isCancelled else { return completion(nil) }
            completion(geometry)
        }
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
            let differs = SelectionBracketClipboard.selectionDiffers(
                inputMethodText: inputMethodText,
                accessibilityText: focus?.selectedText,
                accessibilityCharacterCount: focus?.characterCount
            )
            record(
                purpose: .bracket,
                stage: "selection-check",
                outcome: focus == nil ? "focus-unreadable"
                    : (differs ? "differs" : "matches-or-unknown")
            )
            completion(differs)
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
            guard focus?.kind != .secureText else {
                record(purpose: .reconversion, stage: "selection-check", outcome: "secure-text")
                return completion(nil)
            }
            let source = SelectionBracketClipboard.reconversionSource(
                inputMethodText: inputMethodText,
                inputMethodSelectionIsEmpty: inputMethodSelectionIsEmpty,
                accessibilityText: focus?.selectedText,
                accessibilityCharacterCount: focus?.characterCount
            )
            let outcome = switch source {
            case .inputMethod: "input-method"
            case .clipboard: "clipboard"
            case .noSelection: "no-selection"
            }
            record(
                purpose: .reconversion,
                stage: "selection-check",
                outcome: (focus == nil ? "focus-unreadable " : "") + outcome
            )
            completion(source)
        }
    }

    /// Copies the selection of the frontmost application to check it can be
    /// pasted over, and puts the clipboard back before the panel opens
    static func begin(
        purpose: Purpose,
        processIdentifier: pid_t,
        isCurrent: @escaping () -> Bool,
        completion originalCompletion: @escaping (Result<SelectionBracketClipboardRoute, Failure>) -> Void
    ) {
        let completion = { (result: Result<SelectionBracketClipboardRoute, Failure>) in
            switch result {
            case let .failure(failure):
                recordEnd(purpose: purpose, stage: "begin", failure: failure)
            case .success:
                recordEnd(purpose: purpose, stage: "begin", failure: nil)
            }
            originalCompletion(result)
        }
        focusMonitor.focusedElement(processIdentifier: processIdentifier) { focus in
            do {
                guard isCurrent(), isAgreed(to: purpose) else {
                    return completion(.failure(.cancelled))
                }
                guard let focus else { return completion(.failure(.focusUnreadable)) }
                guard focus.kind != .secureText,
                      focus.kind != .unavailable else {
                    return completion(.failure(.targetChanged))
                }
                copySelection(
                    processIdentifier: processIdentifier,
                    isCurrent: { isCurrent() && isAgreed(to: purpose) }
                ) { result in
                    switch result {
                    case let .failure(failure):
                        completion(.failure(failure))
                    case let .success(copy):
                        let route = SelectionBracketClipboardRoute(
                            processIdentifier: processIdentifier,
                            purpose: purpose,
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
        completion originalCompletion: @escaping (Result<Void, Failure>) -> Void
    ) {
        let purpose = purpose
        let completion = { (result: Result<Void, Failure>) in
            switch result {
            case let .failure(failure):
                Self.recordEnd(purpose: purpose, stage: "apply", failure: failure)
            case .success:
                Self.recordEnd(purpose: purpose, stage: "apply", failure: nil)
            }
            originalCompletion(result)
        }
        removeMouseMonitor()
        Self.logger.notice("selection clipboard applying")
        verifyTarget { [self] verified in
            guard verified else { return completion(.failure(.targetChanged)) }
            Self.copySelection(
                processIdentifier: processIdentifier,
                isCurrent: { [weak self] in
                    self?.isCancelled == false && Self.isAgreed(to: purpose)
                },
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
              Self.isAgreed(to: purpose),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == processIdentifier,
              !SecureInputDetector.isEnabled else {
            return completion(false)
        }
        Self.focusMonitor.focusedElement(processIdentifier: processIdentifier) { [weak self] focus in
            do {
                guard let self, !self.isCancelled, Self.isAgreed(to: self.purpose),
                      let focus else { return completion(false) }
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

    enum Readiness: Hashable {
        case ready
        case notAsked
        case declined
        /// `focus`: accessibility cannot read the focused element and its
        /// selection (`AXIsProcessTrusted`). `keyEvents`: ⌘C and ⌘V cannot
        /// be sent (`CGPreflightPostEventAccess`). Each is checked by itself
        case needsAccessibility(focus: Bool, keyEvents: Bool)
        case needsPasteAccess
    }

    /// The permission checks as this process makes them, never taken from
    /// another process
    private struct PermissionChecks {
        let accessibilityTrusted: Bool
        let postEventAccess: Bool
        let pasteAccess: String
        let pasteAllowed: Bool

        static func current() -> PermissionChecks {
            var pasteAccess = "not-applicable"
            var pasteAllowed = true
            if #available(macOS 15.4, *) {
                let behavior = NSPasteboard.general.accessBehavior
                pasteAllowed = behavior == .alwaysAllow
                pasteAccess = switch behavior {
                case .default: "default"
                case .ask: "ask"
                case .alwaysAllow: "always-allow"
                case .alwaysDeny: "always-deny"
                @unknown default: "unknown-\(behavior.rawValue)"
                }
            }
            return PermissionChecks(
                accessibilityTrusted: AXIsProcessTrusted(),
                postEventAccess: CGPreflightPostEventAccess(),
                pasteAccess: pasteAccess,
                pasteAllowed: pasteAllowed
            )
        }

        var fields: [String: String] {
            [
                "ax-is-process-trusted": String(accessibilityTrusted),
                "cg-preflight-post-event-access": String(postEventAccess),
                "paste-access-behavior": pasteAccess
            ]
        }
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

    /// Checked at every step, so taking the consent back ends a route
    /// under way too
    private static func isAgreed(to purpose: Purpose) -> Bool {
        consent(for: purpose, settings: InputFeatureSettings()) == true
    }

    /// The items of System Settings myim is still to be allowed in, for the
    /// route or, without the clipboard, for reading the focus alone
    static func missingPermissions(forClipboard: Bool) -> [String] {
        let checks = PermissionChecks.current()
        var missing: [String] = []
        if !checks.accessibilityTrusted
            || (forClipboard && !checks.postEventAccess) {
            missing.append(accessibilitySettingName)
        }
        if forClipboard, !checks.pasteAllowed {
            missing.append("ペースト")
        }
        return missing
    }

    /// Checked again at every use, so a permission granted or taken away
    /// in System Settings counts from the next use
    static func readiness(
        for purpose: Purpose,
        settings: InputFeatureSettings
    ) -> Readiness {
        let consent = consent(for: purpose, settings: settings)
        let checks = PermissionChecks.current()
        let readiness: Readiness
        switch consent {
        case nil:
            readiness = .notAsked
        case false?:
            readiness = .declined
        case true?:
            if !checks.accessibilityTrusted || !checks.postEventAccess {
                readiness = .needsAccessibility(
                    focus: !checks.accessibilityTrusted,
                    keyEvents: !checks.postEventAccess
                )
            } else if !checks.pasteAllowed {
                readiness = .needsPasteAccess
            } else {
                readiness = .ready
            }
        }
        record(
            purpose: purpose,
            stage: "readiness",
            outcome: describe(readiness),
            checks: checks,
            consent: .some(consent)
        )
        return readiness
    }

    // MARK: Diagnostics

    /// What permissions were asked of the system in this process, and what
    /// the calls returned
    private static var requestResults: [String: String] = [:]

    private static func describe(_ readiness: Readiness) -> String {
        switch readiness {
        case .ready: "ready"
        case .notAsked: "not-asked"
        case .declined: "declined"
        case let .needsAccessibility(focus, keyEvents):
            "needs-accessibility focus=\(focus) key-events=\(keyEvents)"
        case .needsPasteAccess: "needs-paste-access"
        }
    }

    private static func name(of purpose: Purpose?) -> String {
        switch purpose {
        case .bracket?: "bracket"
        case .reconversion?: "reconversion"
        case nil: "none"
        }
    }

    /// Logs and saves where the route stopped, with the checks this
    /// process made. No selected, copied or typed text is included
    private static func record(
        purpose: Purpose?,
        stage: String,
        outcome: String,
        checks: PermissionChecks = .current(),
        consent: Bool?? = nil
    ) {
        var fields = checks.fields
        fields["stage"] = stage
        fields["outcome"] = outcome
        fields["purpose"] = name(of: purpose)
        if let consent {
            fields["consent"] = consent.map { String($0) } ?? "not-asked"
        }
        fields.merge(requestResults) { _, new in new }
        let requests = requestResults
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: ",")
        logger.notice(
            "selection clipboard \(stage, privacy: .public) purpose=\(name(of: purpose), privacy: .public) outcome=\(outcome, privacy: .public) ax=\(checks.accessibilityTrusted, privacy: .public) postEvent=\(checks.postEventAccess, privacy: .public) paste=\(checks.pasteAccess, privacy: .public) requests=\(requests, privacy: .public)"
        )
        BuildIdentityReporter.writeClipboardRouteStatus(fields)
    }

    /// Where a started route ended, for the purpose it was started for
    static func recordEnd(
        purpose: Purpose,
        stage: String,
        failure: Failure?
    ) {
        record(
            purpose: purpose,
            stage: stage,
            outcome: failure.map { String(describing: $0) } ?? "success"
        )
    }

    // MARK: Guidance

    /// The System Settings item where myim is allowed to control the
    /// computer. macOS 27 before 27.3 calls it Device Control and Data
    /// Access; 27.3 splits it into two items
    static var accessibilitySettingName: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        if version.majorVersion == 27, version.minorVersion < 3 {
            return "デバイスの制御とデータへのアクセス"
        }
        return "アクセシビリティ"
    }

    private static var accessibilitySettingNote: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        guard version.majorVersion > 27
                || (version.majorVersion == 27 && version.minorVersion >= 3) else {
            return ""
        }
        return "（項目が分かれている場合は、myimが表示される項目）"
    }

    /// Kept apart for each purpose, so guidance shown for one does not
    /// leave the other with a beep alone
    private static var shownGuidance: [Purpose: Set<String>] = [:]
    /// Accessibility was asked of the system in this process
    private static var requestedAccessibility = false

    /// Explains the route the first time it would be used for the purpose
    /// and asks whether to use it; later, says once a launch what permission
    /// it still needs, and once more if it is still missing after it was
    /// asked for
    static func explain(
        _ readiness: Readiness,
        for purpose: Purpose,
        settings: InputFeatureSettings
    ) {
        let stillMissingAfterRequest: Bool
        if case .needsAccessibility = readiness {
            stillMissingAfterRequest = requestedAccessibility
        } else {
            stillMissingAfterRequest = false
        }
        let guidanceKey = describe(readiness)
            + (stillMissingAfterRequest ? " after-request" : "")
        guard readiness != .ready, readiness != .declined,
              shownGuidance[purpose, default: []].insert(guidanceKey).inserted
                || readiness == .notAsked else {
            NSSound.beep()
            return
        }
        let feature = switch purpose {
        case .bracket: "括弧囲み"
        case .reconversion: "再変換"
        }
        let setting = accessibilitySettingName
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

                使うには、システム設定の「プライバシーとセキュリティ」で、myimに「\(setting)」\(accessibilitySettingNote)と「ペースト」の許可が必要です。許可した後、もう一度選択して\(feature)を使ってください。同意は設定画面の「権限・同意」で撤回できます。
                """
            alert.addButton(withTitle: "使用する")
            alert.addButton(withTitle: "使用しない")
        case let .needsAccessibility(focus, keyEvents):
            var missing: [String] = []
            if focus { missing.append("・選択範囲とフォーカスの確認") }
            if keyEvents { missing.append("・⌘Cと⌘Vの送信") }
            let missingList = missing.joined(separator: "\n")
            alert.messageText = "myimに「\(setting)」の許可が必要です"
            if stillMissingAfterRequest {
                // The key event permission can stay denied however often
                // it is registered again in System Settings; only that
                // permission of myim is reset by hand, never automatically
                let keyEventsRecovery = keyEvents ? """


                    ⌘Cと⌘Vの送信は、システム設定でmyimを登録し直しても解消しない場合があります。Scripts/diagnose-installation.sh で署名と実行中のビルドを確認し、必要な場合だけ docs/DEVELOPMENT_INSTALLATION.md の「キー送信の許可の復旧」の手順でmyimのキー送信の許可だけをリセットしてください。
                    """ : ""
                alert.informativeText = """
                    許可を求めた後も、実行中のmyimでは次の操作が許可されていません。
                    \(missingList)

                    システム設定で許可済みと表示される場合は、許可した登録が実行中のmyimの署名と一致していない可能性があります。判定結果は ~/Library/Caches/myim/clipboard-route-status.json に記録しています。
                    """ + keyEventsRecovery
            } else {
                alert.informativeText = """
                    次の操作が許可されていません。
                    \(missingList)

                    システム設定の「プライバシーとセキュリティ」>「\(setting)」\(accessibilitySettingNote)でmyimを許可してから、もう一度\(feature)を使ってください。
                    """
            }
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
                requestPermissions(for: purpose)
            }
        } else if case .needsAccessibility = readiness, !stillMissingAfterRequest {
            requestAccessibility(for: purpose)
        }
        previous?.activate()
    }

    /// Asks the system for the permissions the route needs, each only when
    /// this process does not have it
    static func requestPermissions(for purpose: Purpose? = nil) {
        requestAccessibility(for: purpose)
        // Reading the clipboard once lists myim under Paste in System
        // Settings, where it can be allowed
        if #available(macOS 15.4, *),
           NSPasteboard.general.accessBehavior == .default {
            _ = NSPasteboard.general.types
            _ = NSPasteboard.general.string(forType: .string)
            requestResults["request-paste-listing"] = "read"
            record(purpose: purpose, stage: "request-paste", outcome: "requested")
        }
    }

    /// Reading the focus and sending keys are asked for apart: one being
    /// allowed is not taken to mean the other is
    private static func requestAccessibility(for purpose: Purpose?) {
        requestedAccessibility = true
        if !AXIsProcessTrusted() {
            let trusted = AXIsProcessTrustedWithOptions([
                kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true
            ] as CFDictionary)
            requestResults["request-ax-trusted-with-prompt"] = String(trusted)
        }
        if !CGPreflightPostEventAccess() {
            requestResults["request-post-event-access"] = String(
                CGRequestPostEventAccess()
            )
        }
        record(purpose: purpose, stage: "request-accessibility", outcome: "requested")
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
