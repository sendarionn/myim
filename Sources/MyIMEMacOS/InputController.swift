@preconcurrency import AppKit
@preconcurrency import InputMethodKit
import MyIMECore
import CoreServices
import NaturalLanguage
import OSLog

@objc(MyIMEInputController)
final class InputController: IMKInputController {
    private static let lifecycleLogger = Logger(
        subsystem: "com.sendarionn.myim",
        category: "input-lifecycle"
    )
    private static let diagnosticConfiguration = InputDiagnosticConfiguration(
        environment: ProcessInfo.processInfo.environment
    )
    private static weak var activeController: InputController?
    private static weak var emojiPanelController: InputController?
    private enum TranslationCandidateDestination {
        case standard
        case fuzzy(reading: String)

        var channel: TranslationCandidateChannel {
            switch self {
            case .standard: .standard
            case .fuzzy: .fuzzy
            }
        }
    }

    private static let featureSettings = InputFeatureSettings()
    private static let maximumCandidateCount = 4
    private static let initialFuzzyCandidateCount = 4
    /// Gap between the input line and the candidate panel below it
    private static let candidatePanelAnchorSpacing: CGFloat = 8
    private static let fuzzyCandidateDisplayDelay = Duration.milliseconds(120)
    private static let maximumMozcDictionaryPrefixCandidates = 2048
    private static let sharedBasicEntries = InputMethodData.loadBasicEntries()
    private static let sharedBasicConversionEngine = ConversionEngine(
        entries: sharedBasicEntries
    )
    private static let sharedSymbolConversionEngine = ConversionEngine(
        entries: InputMethodData.loadBundledEntries(resource: "symbol-dictionary")
    )
    private static let sharedMozcConversionEngine = InputMethodData.loadMozcDictionaryEngine()
    // Learning shared by every InputController; each controller only keeps
    // its own candidate session and typing context
    private static let sharedCandidateSelectionHistoryStore =
        InputMethodData.makeCandidateSelectionHistoryStore()
    private static let sharedUnselectedInputLearningStore =
        UnselectedInputLearningStore(
            history: InputMethodData.loadUnselectedInputLearningHistory(),
            writer: DeferredJSONFileWriter(
                fileURL: InputMethodData.unselectedInputLearningHistoryURL(),
                queueLabel: "myim.unselected-input-learning",
                errorHandler: {
                    NSLog(
                        "未選択確定履歴の保存に失敗: %@",
                        $0.localizedDescription
                    )
                }
            )
        )
    private static let sharedNextInputLearningStore = NextInputLearningStore(
        model: InputMethodData.loadNextInputPredictionModel(),
        writer: DeferredJSONFileWriter(
            fileURL: InputMethodData.nextInputPredictionModelURL(),
            // The whole model is rewritten each time, so commits in quick
            // succession are written together
            delay: InputMethodData.largeHistoryWriteDelay,
            queueLabel: "myim.next-input-history",
            errorHandler: {
                NSLog(
                    "次入力履歴の保存に失敗: %@",
                    $0.localizedDescription
                )
            }
        )
    )
    private static let sharedDeferredSystemCandidates = DeferredSystemCandidates(
        text: InputMethodData.loadBundledText(resource: "mozc-person-name-hints") ?? ""
    )
    /// Mozc verb classes plus the suru verbs the basic dictionary lists
    private static let sharedVerbConjugations = VerbConjugationDictionary(
        text: InputMethodData.loadBundledText(resource: "mozc-verb-classes") ?? ""
    ).addingSuruVerbs(from: sharedBasicEntries)
    private static let sharedAdjectiveDictionary = JapaneseAdjectiveDictionary(
        text: InputMethodData.loadBundledText(resource: "mozc-adjective-classes") ?? ""
    )
    /// Built on the first reconversion that needs it
    private static let sharedInflectedFormReadingResolver =
        InflectedFormReadingResolver(
            verbConjugations: sharedVerbConjugations,
            adjectiveDictionary: sharedAdjectiveDictionary
        )
    private static let sharedVerbInflectionGenerator =
        VerbInflectionCandidateGenerator(entries: sharedBasicEntries)
    private static let sharedBasicFuzzyEntries = sharedBasicEntries
        + VerbInflectionCandidateGenerator.typoSearchEntries(
            from: sharedBasicEntries,
            conjugations: sharedVerbConjugations
        )
    private static let sharedBasicFuzzyKey = "bundled-\(sharedBasicEntries.count)-\(sharedBasicFuzzyEntries.count)"
    private nonisolated(unsafe) static var sharedImportedDictionaryRuntime =
        ImportedDictionaryRuntime(
            dictionaries: InputMethodData.importedDictionaryStore.loadDictionaries()
        )
    private static let fuzzyEngineRepository = FuzzyEngineRepository()
    private static let basicDictionaryUpdateCoordinator =
        BasicDictionaryUpdateCoordinator()
    private static let javaScriptExtensionClient = JavaScriptExtensionClient()
    private static let candidateFilterIDSStore =
        CandidateFilterIDSStore.applicationSupport()
    private static var candidateFilterDatabaseCache =
        CandidateFilterDatabaseCache(
            bundledText: InputMethodData.loadBundledText(resource: "kanji-filter-data") ?? "",
            store: candidateFilterIDSStore
        )
    private static let candidateFilterChoiceGenerator =
        CandidateFilterChoiceGenerator(
            aliasDictionaryText: InputMethodData.loadBundledText(
                resource: "candidate-filter-aliases"
            ) ?? ""
        )

    private var inputBuffer: String { inputSession.input }
    private var inputCursor: Int { inputSession.cursorPosition }
    private var reconversionOriginal: String? {
        didSet {
            if reconversionOriginal == nil {
                reopenedCommit = nil
                listedReconversionOriginal = nil
            }
        }
    }
    private var listedReconversionOriginal: ListedReconversionOriginal?
    /// The commit whose candidates are open again, while
    /// `reconversionOriginal` is its text
    private var reopenedCommit: RecentCommit?
    /// Its text is being selected, or marked again but not yet known to be
    /// in its place
    private var pendingReopening: PendingReopening?
    /// A reopening ended with the text selected and nothing marked, until
    /// the cursor is back where it was
    private var cursorRestoration: PendingReopening?
    private var isMarkingRecentCommit = false
    /// The conversion just committed, which the reconversion shortcut opens
    /// again; only the last one, until anything else is done in the input
    private var recentCommit: RecentCommit?
    /// The SKK conversion being typed, begun with a capital typed with Shift
    private var skkComposition: SKKComposition?
    private var translationCandidateSession = TranslationCandidateSession()
    private var recentCommittedContext = ""
    private var secureInputPassthroughActive = false
    private var candidateSession = CandidateSession()
    private var candidateFilterCoordinator = CandidateFilterCoordinator()
    private var calendarSelectionSession = CalendarFormatSelectionSession()
    private var timeSelectionSession = TimeFormatSelectionSession()
    /// The input target the time input was opened in
    private var timeInputClient: Any?
    /// Where the format chosen goes, as it was when the time input opened
    private var timeInsertionTarget: TimeInsertionTarget?
    private var timeApplicationObserver: NSObjectProtocol?
    private var bookmarkSearchSession = BookmarkSearchSession()
    private var moraicNInputFormToggle = MoraicNInputFormToggle()
    private var bookmarkInsertionContext: BookmarkInsertionContext?
    /// The ⌥M map search; its text is typed as the bookmark search's is
    private var mapSearchSession = MapSearchSession()
    private var mapInsertionContext: BookmarkInsertionContext?
    /// The term the map search was last arranged for, and the search
    /// waiting for typing to pause
    private var mapScheduledTerm: String?
    private var mapSearchWork: DispatchWorkItem?
    /// Typing pauses this long before the map is searched
    private static let mapSearchDelay: TimeInterval = 0.5
    /// Choosing the brackets put around the selection with ⌥⇧Q
    private var selectionBracketChoice: SelectionBracketChoice?
    /// The copy and paste route of the bracket panel shown, for an
    /// application that does not give the selected text
    private var selectionBracketClipboard: SelectionBracketClipboardRoute?
    /// Counts the starts of the copy and paste route, so the copy of one
    /// that was ended since does not open the panel
    private var selectionBracketClipboardGeneration: UInt = 0
    private var isCopyingSelectionForBrackets = false
    /// The entry selected in the input history panel, while it is shown
    private var inputHistorySelection: Int?
    /// The inputs offered for the reconverted text before converting it
    private var reconversionReadingChoice: ReconversionReadingChoice?
    /// A selection the application does not give the input method,
    /// reconverted in the candidate panel alone until a candidate is pasted
    private var clipboardReconversion: ClipboardReconversion?
    /// The selected candidate shown over the selection while it can be
    private lazy var clipboardReconversionPreview = ClipboardReconversionPreview()
    /// Counts the starts of reading the selection for a reconversion, so a
    /// result of one ended since is dropped
    private var selectionReconversionGeneration: UInt = 0
    private var isReadingSelectionForReconversion = false
    /// The input and the English correction F9 or F10 last converted
    private var inputFormEnglishCorrection: (input: String, word: String, reading: String)?
    private var fuzzyCandidateSession = FuzzyCandidateSession()
    private let userDictionaryStore: UserDictionaryStore
    /// The dictionary file as last read, so typing does not read it again
    private var userDictionaryStamp: DictionaryCache.FileStamp?
    private var dictionaryRuntime: ConversionDictionaryRuntime
    /// One list for every input session, so one update dialog at a time
    private static let javaScriptExtensionSettingsController =
        JavaScriptExtensionSettingsController(
            client: javaScriptExtensionClient
        )
    private static let consentManagementController = ConsentManagementController {
        endClipboardUse(for: $0)
    }
    private let candidateSelectionHistoryStore: CandidateSelectionHistoryStore
    private let unselectedInputLearningStore: UnselectedInputLearningStore
    private var closingBracketTracker = ClosingBracketTracker()
    private var emojiSearchLearning = EmojiSearchLearning()
    private let nextInputCandidateCoordinator: NextInputCandidateCoordinator
    private let candidateSearchCoordinator = CandidateSearchCoordinator()
    private let specialConversionCandidateSource =
        SpecialConversionCandidateSource()
    private var javaScriptExtensionCandidates: [JavaScriptExtensionCandidate] = []
    private var postalAddressCandidates: [String] = []
    private var postalAddressCache: [String: [String]] = [:]
    private var dictionaryRegistrationSession: DictionaryRegistrationSession? {
        didSet {
            // Registered, cancelled or ended with the composition
            if dictionaryRegistrationSession == nil {
                panelCoordinator.dictionaryRegistrationPanel.hide()
                dictionaryRegistrationAnchor = nil
            }
        }
    }
    /// Where the registration panel stays while the entry is edited, so
    /// the candidates opening and closing beside it do not move it
    private var dictionaryRegistrationAnchor: NSRect?
    private var basicDictionaryStatus = BasicDictionaryStatus.unchecked
    private let panelCoordinator = InputPanelCoordinator()
    private let locationCoordinator = InputLocationCoordinator(
        logger: lifecycleLogger
    )
    private let definitionProvider = SystemDictionaryDefinitionProvider()
    private let romajiConverter = RomajiConverter()
    /// One settings window for every input session
    private static let settingsWindowPresenter = SettingsWindowPresenter(
        model: SettingsModel(
            actions: settingsActions,
            dateTimeFormats: DateTimeFormatSettingsModel(
                client: javaScriptExtensionClient
            ),
            extensions: javaScriptExtensionSettingsController,
            consents: consentManagementController
        ),
        finishInput: { finishSettingsInput() }
    )
    /// The session the settings were last opened from, which follows what is
    /// changed in them. Kept even once it has ended, so that the settings
    /// left open still work
    private static var settingsController: InputController?
    /// What the input menu was opened on, and the count of input sessions
    /// it is compared with
    private var panelLaunchTarget: PanelLaunchTarget?
    private var inputSessionCount: UInt = 0
    /// When a key was last handled, by `systemUptime`
    private var lastKeyDownTime: TimeInterval = 0
    private var activeInputClient: Any?
    private var activePageObserver: NSObjectProtocol?
    /// The page in front when the next input last looked; another page
    /// does not continue what was committed on this one
    private var lastNextInputPageState: ActivePageTracker.State?
    private let lifecycleCoordinator = InputLifecycleCoordinator(
        clientBundleIdentifier: nil
    )
    private var isInsertingCommittedText = false
    private let controllerID = String(UUID().uuidString.prefix(8))
    private var inputSession = InputSession()
    private var lastTracedMarkedRange = NSRange(
        location: NSNotFound,
        length: 0
    )
    private var lastTracedSelectedRange = NSRange(
        location: NSNotFound,
        length: 0
    )
    private var keyHandlingLatencyWindow = LatencySampleWindow(
        capacity: 128,
        slowThresholdMicroseconds: 50_000
    )

    private var primaryCandidatePanel: CandidatePanelController {
        panelCoordinator.primaryCandidatePanel
    }

    private var candidateFilterDraftWindow: CandidatePanelController {
        panelCoordinator.candidateFilterDraft
    }

    private var calendarWindow: CalendarWindowController {
        panelCoordinator.calendar
    }

    private var timeWindow: TimeWindowController { panelCoordinator.time }

    private var emojiWindow: EmojiWindowController {
        panelCoordinator.emoji
    }

    private var secondaryCandidatePanel: SecondaryCandidatePanelController {
        panelCoordinator.secondaryCandidatePanel
    }

    private var previewWindow: ExternalInformationWindowController {
        panelCoordinator.externalInformation
    }

    private var symbolTipsWindow: SymbolTipsWindowController {
        panelCoordinator.symbolTips
    }

    static func handleGlobalEmojiShortcut() {
        guard let controller = activeController,
              let client = controller.activeInputClient else {
            EmojiDiagnostics.logger.error(
                "global hot key has no active input controller"
            )
            return
        }
        EmojiDiagnostics.logger.notice(
            "global hot key routed to active controller"
        )
        controller.lastKeyDownTime = ProcessInfo.processInfo.systemUptime
        if !controller.isTypingInGoogleMaps { googleMapsSession?.invalidate() }
        controller.toggleEmojiWindow(client: client)
    }

    static func handleGlobalEmojiPanelCommand(
        _ command: UInt32,
        isRepeat: Bool = false
    ) {
        guard let controller = activeController ?? emojiPanelController,
              controller.emojiWindow.isVisible else {
            EmojiGlobalHotKey.shared.endPanelCapture()
            return
        }
        defer { controller.updateCandidateDeletionShortcutCapture() }
        let client: Any? = controller.activeInputClient
            ?? (controller.client() as Any?)
        switch command {
        case 4:
            controller.handleEmojiArrow(.left, client: client)
        case 5:
            controller.handleEmojiArrow(.right, client: client)
        case 6:
            controller.handleEmojiArrow(.up, client: client)
        case 7:
            controller.handleEmojiArrow(.down, client: client)
        case 8, 9:
            guard let client else { return }
            if let emoji = controller.emojiWindow.selectedEmoji {
                controller.commitSelectedEmoji(emoji, to: client)
                return
            }
            guard controller.emojiWindow.isSearchConfirmed else {
                controller.confirmEmojiSearch(client: client)
                return
            }
            return
        case 10:
            controller.handleEmojiEscape(client: client)
        case 11:
            guard controller.emojiWindow.canSelectEmoji else { return }
            controller.emojiWindow.advanceSelection(backward: false)
        case 12:
            guard controller.emojiWindow.canSelectEmoji else { return }
            controller.emojiWindow.advanceSelection(backward: true)
        case 13:
            guard let client else { return }
            controller.handleEmojiDeletion(
                unit: .character,
                isRepeat: isRepeat,
                client: client
            )
        default:
            break
        }
    }

    static func handleGlobalCandidateDeletionShortcut() {
        guard let controller = activeController,
              let client = controller.activeInputClient,
              let textClient = client as? IMKTextInput,
              InputClientRole.resolve(
                bundleIdentifier: textClient.bundleIdentifier(),
                isEditingSettings: SettingsWindow.isKey
              ).participatesInInputSessionLifecycle,
              !SecureInputDetector.isEnabled else {
            CandidateDeletionGlobalHotKey.shared.deactivate()
            return
        }
        guard controller.removeSelectedCandidate(client: client) else {
            CandidateDeletionGlobalHotKey.shared.deactivate()
            return
        }
        controller.updateCandidateDeletionShortcutCapture()
    }

    override init!(server: IMKServer!, delegate: Any!, client inputClient: Any!) {
        let cachedUserEntries = InputMethodData.loadUserEntries()
        let bundledEntries = Self.sharedBasicEntries
        let indexedMozcEngine = Self.sharedMozcConversionEngine

        userDictionaryStore = UserDictionaryStore(
            entries: cachedUserEntries,
            persist: { entries in
                let cache = try InputMethodData.userDictionaryCache()
                try cache.save(
                    dictionaryText: DictionarySerializer.text(from: entries),
                    metadata: DictionaryCacheMetadata(
                        syncedAt: Date(),
                        entryCount: entries.count
                    )
                )
            }
        )
        dictionaryRuntime = ConversionDictionaryRuntime(
            userEntries: cachedUserEntries,
            imported: Self.sharedImportedDictionaryRuntime,
            disabledImportedFilenames: Self.featureSettings
                .disabledImportedDictionaryFilenames,
            basicEntries: bundledEntries,
            basicEngine: Self.sharedBasicConversionEngine,
            verbInflectionGenerator: Self.sharedVerbInflectionGenerator,
            systemEngine: indexedMozcEngine
        )
        candidateSelectionHistoryStore = Self.sharedCandidateSelectionHistoryStore
        unselectedInputLearningStore = Self.sharedUnselectedInputLearningStore
        unselectedInputLearningStore.remove(candidates: Set(
            cachedUserEntries.flatMap(\.candidates).map {
                DictionaryCandidateRepresentation.value(from: $0)
            }
        ))
        nextInputCandidateCoordinator = NextInputCandidateCoordinator(
            store: Self.sharedNextInputLearningStore
        )
        JavaScriptExtensionClient.prepareUserExtensionDirectory()
        super.init(server: server, delegate: delegate, client: inputClient)
        lifecycleCoordinator.updateClient(
            bundleIdentifier: (inputClient as? IMKTextInput)?
                .bundleIdentifier()
        )
        previewWindow.onInteractionBegan = { [weak self] in
            self?.trace(
                "externalPanel.interaction",
                sender: self?.client(),
                detail: "phase=began"
            )
        }
        previewWindow.onInteractionEnded = { [weak self] in
            self?.trace(
                "externalPanel.interaction",
                sender: self?.client(),
                detail: "phase=ended"
            )
        }
        previewWindow.onDiagnosticEvent = { [weak self] event in
            self?.trace(event, sender: self?.client())
        }
        trace("InputController.created", sender: inputClient)

        basicDictionaryStatus = bundledEntries.isEmpty
            ? .loadFailed
            : .loaded(
                basicReadingCount: bundledEntries.count,
                mozcReadingCount: indexedMozcEngine.readingCount
            )
        rebuildFuzzyConversionEngine()
        updateBasicDictionaryIfNeeded(force: false)
        activePageObserver = NotificationCenter.default.addObserver(
            forName: BrowserActivePageMonitor.didChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.followActivePageChange()
        }
    }

    deinit {
        if let activePageObserver {
            NotificationCenter.default.removeObserver(activePageObserver)
        }
        trace("InputController.deinit", sender: nil)
    }

    /// Key handling slower than this is logged, since the client app waits
    /// for it before drawing the next character
    private static let slowKeyHandlingThreshold = Duration.milliseconds(50)
    private static let slowCandidateRefreshThreshold = Duration.milliseconds(40)

    override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        let clock = ContinuousClock()
        let start = clock.now
        let tracesNavigation = beginNavigationTrace(for: event)
        // Offers made before the page changed take no key
        if let event, event.type == .keyDown,
           nextInputCandidateCoordinator.hasCandidates {
            followActivePageChange()
        }
        let handled = handleUnmeasured(event, client: sender)
        // A key left to the application edits the text or moves the cursor
        if !handled, let event, event.type == .keyDown {
            recentCommit = nil
        }
        updateCandidateDeletionShortcutCapture()
        // Once the key is handled, so the list, the keys the panel takes,
        // and its place beside the candidates follow it
        updateBookmarkSearchPresentation()
        updateMapSearchPresentation()
        if tracesNavigation {
            endNavigationTrace(handled: handled)
        }
        let elapsed = clock.now - start
        if let event, event.type == .keyDown {
            let microseconds = Self.microseconds(elapsed)
            if let summary = keyHandlingLatencyWindow.record(
                microseconds: microseconds
            ) {
                Self.lifecycleLogger.notice(
                    "key handling distribution samples=\(summary.count, privacy: .public) totalMs=\(summary.totalMicroseconds / 1_000, privacy: .public) p50Ms=\(summary.p50Microseconds / 1_000, privacy: .public) p95Ms=\(summary.p95Microseconds / 1_000, privacy: .public) p99Ms=\(summary.p99Microseconds / 1_000, privacy: .public) maxMs=\(summary.maximumMicroseconds / 1_000, privacy: .public) over50ms=\(summary.slowSampleCount, privacy: .public) app=\(self.lifecycleCoordinator.clientBundleIdentifier ?? "unknown", privacy: .public)"
                )
            }
        }
        if elapsed >= Self.slowKeyHandlingThreshold, let event,
           event.type == .keyDown {
            let milliseconds = Self.milliseconds(elapsed)
            Self.lifecycleLogger.notice(
                "slow key handling ms=\(milliseconds, privacy: .public) keyCode=\(event.keyCode, privacy: .public) app=\(self.lifecycleCoordinator.clientBundleIdentifier ?? "unknown", privacy: .public) compositionLength=\(self.inputBuffer.count, privacy: .public) candidateCount=\(self.currentCandidateModels.count, privacy: .public)"
            )
        }
        return handled
    }

    /// Temporary diagnostics for left and right arrows, enabled with
    /// `defaults write io.github.sendarionn.inputmethod.myime NavigationDiagnosticsEnabled -bool true`;
    /// records the handling path and cursor positions, never the text
    private static let navigationDiagnosticsKey = "NavigationDiagnosticsEnabled"
    private var navigationTraceSteps: [String]?

    private func beginNavigationTrace(for event: NSEvent?) -> Bool {
        guard let event, event.type == .keyDown,
              event.keyCode == 123 || event.keyCode == 124,
              UserDefaults.standard.bool(forKey: Self.navigationDiagnosticsKey)
        else {
            return false
        }
        navigationTraceSteps = []
        Self.lifecycleLogger.notice(
            "NAVTRACE begin key=\(event.keyCode == 123 ? "left" : "right", privacy: .public) state=\(String(describing: self.interactionState), privacy: .public) \(self.navigationSnapshot, privacy: .public)"
        )
        return true
    }

    private func endNavigationTrace(handled: Bool) {
        let steps = navigationTraceSteps ?? []
        navigationTraceSteps = nil
        Self.lifecycleLogger.notice(
            "NAVTRACE end consumed=\(handled, privacy: .public) state=\(String(describing: self.interactionState), privacy: .public) \(self.navigationSnapshot, privacy: .public) steps=\(steps.isEmpty ? "none" : steps.joined(separator: " > "), privacy: .public)"
        )
    }

    private var navigationSnapshot: String {
        "standard=\(selectedCandidateIndex.map(String.init) ?? "none") fuzzy=\(selectedFuzzyCandidateIndex.map(String.init) ?? "none") cursor=\(inputCursor) inputLength=\(inputBuffer.count) primaryVisible=\(primaryCandidatePanel.isVisible) secondaryVisible=\(secondaryCandidatePanel.isVisible) \(translationSnapshot)"
    }

    /// Translation requests outlive the key that started them, so they are
    /// logged on their own while navigation diagnostics are enabled
    private func logTranslationDiagnostics(
        _ message: @autoclosure () -> String
    ) {
        guard UserDefaults.standard.bool(
            forKey: Self.navigationDiagnosticsKey
        ) else { return }
        let text = message()
        Self.lifecycleLogger.notice(
            "NAVTRACE translation \(text, privacy: .public) session=\(self.lifecycleCoordinator.globalGeneration ?? 0) revision=\(self.inputRevision) controller=\(self.controllerID) \(self.translationSnapshot, privacy: .public)"
        )
    }

    private var translationSnapshot: String {
        let shown = translationCandidateSession.visibleSource
        let current = currentTranslationSource
        return "shownChannel=\(shown.map { "\($0.channel)" } ?? "none") currentChannel=\(current.map { "\($0.channel)" } ?? "none") showsCurrent=\(current.map(translationCandidateSession.isShowingTranslations(of:)) ?? false) panels=\(panelCoordinator.visibleTranslationCandidateFrames.count)"
    }

    private func noteNavigation(_ step: @autoclosure () -> String) {
        guard navigationTraceSteps != nil else { return }
        navigationTraceSteps?.append(step())
    }

    private func handleUnmeasured(
        _ event: NSEvent!,
        client sender: Any!
    ) -> Bool {
        guard let event, let sender else {
            return false
        }
        let senderBundleIdentifier = (sender as? IMKTextInput)?
            .bundleIdentifier()
        guard InputClientRole.resolve(
            bundleIdentifier: senderBundleIdentifier,
            isEditingSettings: SettingsWindow.isKey
        ).participatesInInputSessionLifecycle else {
            return false
        }

        guard event.type == .keyDown else {
            return false
        }
        // A field of the settings activated before their window was key
        if !lifecycleCoordinator.participatesInInputSessionLifecycle {
            activateServer(sender)
        }
        lastKeyDownTime = ProcessInfo.processInfo.systemUptime
        let isReconversionKey = MyIMFeatureShortcut.reconversion.shortcut
            .matches(event)
        if holdsKeyWhileTextIsSelected(
            event,
            isReconversionKey: isReconversionKey,
            client: sender
        ) {
            return true
        }
        // Held down, the shortcut repeats; it asks for what is under way
        if pendingReopening != nil, isReconversionKey,
           !SecureInputDetector.isEnabled {
            return true
        }
        // Any other key acts on the candidates opened again, or on the
        // document with its text put back
        if let pendingReopening {
            settleReopening(pendingReopening, waits: false)
        }
        // A key typed while the selection is copied for brackets ends it;
        // the ⌘C and ⌘V sent for it are left to the application
        if isCopyingSelectionForBrackets,
           !Self.isClipboardCommand(event) {
            finishSelectionBracketChoice()
        }
        if isReadingSelectionForReconversion,
           !Self.isClipboardCommand(event) {
            finishClipboardReconversion()
        }
        trace(
            "keyDown",
            sender: sender,
            detail: "keyCode=\(event.keyCode) characters=\(event.characters ?? "")"
        )

        if SecureInputDetector.isEnabled {
            if timeSelectionSession.isActive { clearTimeSelection() }
            Self.googleMapsSession?.invalidate()
            beginSecureInputPassthroughIfNeeded(client: sender)
            return false
        }
        secureInputPassthroughActive = false
        if followGoogleMapsSession(on: event) { return true }

        if inputBuffer.isEmpty {
            logPanelSnapshot(event: "keyDown.emptyBuffer.beforeAnchor", sender: sender)
            locationCoordinator.captureCompositionAnchor(from: sender)
            logPanelSnapshot(event: "keyDown.emptyBuffer.afterAnchor", sender: sender)
        }

        if FunctionKeyEventPolicy.shouldIgnore(keyCode: event.keyCode) {
            return true
        }

        if reconversionReadingChoice != nil {
            return handleReconversionReadingKey(event, client: sender)
        }

        if clipboardReconversion != nil,
           let handled = handleClipboardReconversionKey(event, client: sender) {
            return handled
        }

        if isEmojiShortcut(event) {
            toggleEmojiWindow(client: sender)
            return true
        }

        // The calendar shortcut switches from the emoji panel, ahead of
        // the panel's own keys
        if emojiWindow.isVisible, isCalendarShortcut(event) {
            switchFromEmojiToCalendar(client: sender)
            return true
        }

        if emojiWindow.isVisible {
            return handleEmojiPanelEvent(event, client: sender)
        }

        if previewWindow.isInteractionActive {
            previewWindow.finishInteraction()
            if event.keyCode == 53 {
                return true
            }
        }

        if isSystemUndoRedoShortcut(event) {
            if timeSelectionSession.isActive { clearTimeSelection() }
            if !inputBuffer.isEmpty || dictionaryRegistrationSession != nil {
                clearCompositionForSystemPaste(in: sender)
            }
            if nextInputCandidateCoordinator.hasCandidates {
                dismissNextInputCandidates(clearMarkedTextIn: sender)
            }
            return false
        }

        if calendarWindow.isVisible {
            return calendarWindow.handleKeyEvent(event)
        }

        if calendarSelectionSession.isSelectingFormat {
            return handleCalendarFormatSelection(event, client: sender)
        }

        if timeWindow.isVisible {
            if timeWindow.handleKeyEvent(event) { return true }
            // The rail closed on a key of another feature or of the
            // application, handled next
            clearTimeSelection()
        }

        if timeSelectionSession.isSelectingFormat {
            return handleTimeFormatSelection(event, client: sender)
        }

        if bookmarkSearchSession.isActive {
            guard bookmarkInsertionContext?.matches(sender) == true else {
                clearBookmarkSearch(client: sender)
                return false
            }
            // The search text is typed and converted as usual; the panel
            // takes its keys only with nothing being converted
            if !bookmarkSearchSession.isSearching
                || (inputBuffer.isEmpty && isBookmarkPanelKey(event)) {
                return handleBookmarkSearchEvent(event, client: sender)
            }
            if MyIMFeatureShortcut.bookmarks.shortcut.matches(event) {
                return true
            }
            if let handled = handleBookmarkKeyWhileConverting(event, client: sender) {
                return handled
            }
        }

        if mapSearchSession.isActive {
            guard mapInsertionContext?.matches(sender) == true else {
                clearMapSearch(client: sender)
                return false
            }
            // Keys of the panel with nothing being converted; the search
            // text is typed and converted as usual
            if inputBuffer.isEmpty && isMapPanelKey(event) {
                return handleMapSearchEvent(event, client: sender)
            }
            // The shortcut again closes it
            if MyIMFeatureShortcut.map.shortcut.matches(event) {
                clearMapSearch(client: sender)
                return true
            }
        }

        if MyIMFeatureShortcut.bookmarks.shortcut.matches(event) {
            return beginBookmarkSearch(client: sender)
        }

        if MyIMFeatureShortcut.map.shortcut.matches(event) {
            return openGoogleMaps(client: sender)
        }

        if isCalendarShortcut(event) {
            openCalendar(client: sender)
            return true
        }

        if isTimeShortcut(event) {
            openTime(client: sender)
            return true
        }

        if selectionBracketChoice != nil,
           let handled = handleSelectionBracketKey(event, client: sender) {
            return handled
        }

        if inputHistorySelection != nil,
           let handled = handleInputHistoryKey(event, client: sender) {
            return handled
        }

        // Taken whether or not the panel opens
        if MyIMFeatureShortcut.inputHistory.shortcut.matches(event) {
            toggleInputHistory(client: sender)
            return true
        }

        if MyIMFeatureShortcut.selectionBracket.shortcut.matches(event) {
            beginSelectionBracketChoice(client: sender)
            return true
        }


        if candidateFilterCoordinator.focusedItem != nil {
            return handleCandidateFilterInput(event, client: sender)
        }

        if isFilteringCandidates,
           let offset = CandidateFilterArrowNavigation.offset(
               forKeyCode: Int(event.keyCode)
           ) {
            moveByArrowWhileFiltering(
                by: offset,
                isHorizontal: CandidateFilterArrowNavigation.isHorizontal(
                    keyCode: Int(event.keyCode)
                ),
                client: sender
            )
            return true
        }

        if isCandidateFilterShortcut(event) {
            return beginCandidateFilterInput(client: sender)
        }

        if interactionState == .registeringDictionary {
            return handleDictionaryRegistration(event, client: sender)
        }

        // The shortcut reconverts the selected text when nothing is being
        // typed; it is taken either way, so the application does not type
        // the character the key produces, such as ®
        if MyIMFeatureShortcut.reconversion.shortcut.matches(event) {
            if inputBuffer.isEmpty {
                _ = beginReconversionIfPossible(client: sender)
            }
            return true
        }

        if isUserDictionaryDeletionShortcut(event) {
            if removeSelectedCandidate(client: sender) {
                return true
            }
            if !inputBuffer.isEmpty {
                NSSound.beep()
                return true
            }
            return false
        }

        if inputBuffer.isEmpty,
           event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           let typedText = event.characters,
           let selectedNextInput = nextInputCandidateCoordinator
            .selectedCandidate,
           closingBracketTracker.shouldConsumeTypedClosing(
                typedText,
                selectedCandidate: selectedNextInput
           ) {
            commitNextInputCandidate(selectedNextInput, to: sender)
            return true
        }

        commitSelectedNextInputBeforeNewInput(event, client: sender)

        // Text deleted, in the composition or in the application, is being
        // rewritten, so what was committed before it does not lead to what
        // comes next
        if TextDeletionKey.matches(
            keyCode: event.keyCode,
            control: event.modifierFlags.contains(.control)
        ) {
            nextInputCandidateCoordinator.breakSequence()
        }

        if shouldDismissNextInputCandidates(for: event) {
            dismissNextInputCandidates(clearMarkedTextIn: sender)
        }

        if event.keyCode == 15,
           event.modifierFlags.contains([.command, .option, .control]) {
            return true
        }

        if isOpenExternalInformationShortcut(event),
           !inputBuffer.isEmpty {
            if !previewWindow.openDisplayedPageInDefaultBrowser() {
                NSSound.beep()
            }
            return true
        }

        if isWebSearchShortcut(event),
           openSelectedWebSearch(client: sender) {
            return true
        }

        if isReconvertingRange,
           let handled = handleRangeReconversionKey(event, client: sender) {
            return handled
        }

        if isDictionaryRegistrationShortcut(event),
           !inputBuffer.isEmpty {
            return beginDictionaryRegistration(client: sender)
        }

        if handleInputFormFunctionKey(event, client: sender) {
            return true
        }

        if let handled = handleTranslationCandidateSelection(
            event,
            client: sender
        ) {
            return handled
        }

        if let handled = handleFuzzyCandidateSelection(
            event,
            client: sender
        ) {
            return handled
        }

        if let handled = handleSKKKey(event, client: sender) {
            return handled
        }

        if isFuzzyCandidateEntryShortcut(event),
           !isFilteringCandidates,
           !fuzzyCandidateSession.isEmpty {
            return selectFuzzyCandidate(index: 0, client: sender)
        }

        if let handled = handleStandardKeyEvent(event, client: sender) {
            return handled
        }

        guard
            event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
            let characters = event.characters,
            !characters.isEmpty
        else {
            if !inputBuffer.isEmpty {
                commit(compositionAsTyped, to: sender)
            }
            if isPasteShortcut(event) {
                followPastedText(client: sender)
            }
            return false
        }

        if let selectedValue = selectedCandidateValue {
            let remainder = compositionSuffix
            recordSelectedCandidate()
            commit(selectedValue, to: sender, remainder: remainder)
        }

        // A capital typed with Shift starts an SKK conversion
        // only with nothing being typed, as after the candidate chosen was
        // committed above
        let startsSKK = startsSKKConversion(event, characters: characters)

        let isASCIIInput = characters.unicodeScalars.allSatisfy {
            (0x21...0x7e).contains($0.value)
        }
        guard isASCIIInput else {
            if !inputBuffer.isEmpty {
                commit(compositionAsTyped, to: sender)
            }
            return false
        }

        insertIntoInputBuffer(
            skkTypedCharacters(event, characters: characters, starts: startsSKK)
        )
        selectedCandidateIndex = nil
        previewWindow.hide()
        updateMarkedText(in: sender)
        refreshCandidates(client: sender)
        return true
    }

    /// A letter typed with Shift, which is a capital, starts an
    /// SKK conversion when nothing is being typed; one typed in a word, as
    /// the C of iCal, is a letter of it. Caps Lock alone is not Shift
    private func startsSKKConversion(_ event: NSEvent, characters: String) -> Bool {
        guard skkComposition == nil,
              inputBuffer.isEmpty,
              reconversionOriginal == nil, dictionaryRegistrationSession == nil,
              !isTypingPanelSearch,
              event.modifierFlags.contains(.shift),
              characters.count == 1, let character = characters.first,
              character.isASCII, character.isLetter, character.isUppercase
        else { return false }
        return true
    }

    /// The keys an SKK conversion takes, in lower case as romaji; the first
    /// capital after a lowercase letter marks the okurigana. A key typed elsewhere
    /// than at the end, where the mark would not stay, ends it
    private func skkTypedCharacters(_ event: NSEvent, characters: String, starts: Bool) -> String {
        if starts, let first = characters.first {
            skkComposition = SKKComposition(firstLetter: first)
            return characters.lowercased()
        }
        guard var composition = skkComposition else { return characters }
        guard characters.count == 1, let character = characters.first,
              inputCursor == inputBuffer.count, composition.romaji == inputBuffer else {
            // Going on as ordinary input, the letters keep their capitals
            if composition.romaji == inputBuffer {
                replaceInputBuffer(composition.typed, cursorPosition: inputCursor)
            }
            skkComposition = nil
            return characters
        }
        composition.type(character)
        skkComposition = composition
        return characters.lowercased()
    }

    /// The keys of the SKK conversion being typed, capitals kept
    private var skkTypedText: String? {
        skkComposition.flatMap { $0.romaji == inputBuffer ? $0.typed : nil }
    }

    /// The composition as typed, for a commit of the letters themselves:
    /// an SKK conversion keeps its capitals, which the composition holds in
    /// lower case for conversion
    private var compositionAsTyped: String {
        skkTypedText ?? inputBuffer
    }

    /// Shift-Tab goes back through the candidates of an SKK conversion
    private func handleSKKKey(_ event: NSEvent, client sender: Any) -> Bool? {
        guard skkComposition != nil, event.keyCode == 48,
              event.modifierFlags.intersection([.command, .control, .option, .shift]) == [.shift],
              !currentCandidates.isEmpty else { return nil }
        let count = currentCandidates.count
        return selectCandidate(index: ((selectedCandidateIndex ?? 0) - 1 + count) % count, client: sender)
    }

    private func handleStandardKeyEvent(
        _ event: NSEvent,
        client sender: Any
    ) -> Bool? {
        switch InputKey(keyCode: event.keyCode) {
        case .tab:
            return handleTab(event, client: sender)
        case .space:
            let space = isFullWidthSpaceShortcut(event) ? "　" : " "
            if space == " ", inputBuffer.isEmpty,
               shouldSuppressActivationSpace(event) {
                lifecycleCoordinator.clearActivationTime()
                return true
            }
            return handleSpace(space: space, client: sender)
        case .leftArrow:
            return handleHorizontalArrow(.left, client: sender)
        case .rightArrow:
            return handleHorizontalArrow(.right, client: sender)
        case .downArrow:
            return handleVerticalArrow(.down, client: sender)
        case .upArrow:
            return handleVerticalArrow(.up, client: sender)
        case .returnKey:
            return handleReturnKey(client: sender)
        case .delete:
            return deleteBackward(
                from: sender,
                unit: deletionUnit(for: event)
            )
        case .escape:
            if isFilteringCandidates {
                handleCandidateFilterEscape(client: sender)
                return true
            }
            return cancelInput(in: sender)
        case .inputFormFunction, .other:
            return nil
        }
    }

    private func handleHorizontalArrow(
        _ direction: CandidateNavigationDirection,
        client sender: Any
    ) -> Bool {
        // Moving the insertion point cancels the closing bracket offer
        if inputBuffer.isEmpty,
           nextInputCandidateCoordinator.selectedIndex == nil {
            closingBracketTracker.reset()
        }
        if inputBuffer.isEmpty, nextInputCandidateCoordinator.hasCandidates {
            noteNavigation("horizontalArrow.nextInput")
            guard nextInputCandidateCoordinator.selectedIndex != nil else {
                dismissNextInputCandidates(clearMarkedTextIn: nil)
                return false
            }
            return moveNextInputCandidate(direction, client: sender)
        }
        if selectedCandidateIndex != nil,
           shouldEnterTranslationCandidates(
                direction: direction,
                from: primaryCandidatePanel.frame
           ) {
            noteNavigation("horizontalArrow.enterTranslation")
            return enterTranslationCandidates(client: sender)
        }
        let offset = direction == .left ? -1 : 1
        noteNavigation(selectedCandidateIndex == nil
            ? "horizontalArrow.moveInputCursor"
            : "horizontalArrow.enterFuzzy")
        return selectedCandidateIndex == nil
            ? moveInputCursor(by: offset, client: sender)
            : enterFuzzyCandidatesOrConsumeArrow(client: sender)
    }

    private func handleVerticalArrow(
        _ direction: CandidateNavigationDirection,
        client sender: Any
    ) -> Bool {
        if inputBuffer.isEmpty, nextInputCandidateCoordinator.hasCandidates {
            guard nextInputCandidateCoordinator.selectedIndex != nil else {
                dismissNextInputCandidates(clearMarkedTextIn: nil)
                return false
            }
            return moveNextInputCandidate(direction, client: sender)
        }
        return selectedCandidateIndex == nil
            ? false
            : moveCandidate(direction, client: sender)
    }

    private func handleReturnKey(client sender: Any) -> Bool {
        Self.lifecycleLogger.notice(
            "SEQRETURN key inputLength=\(self.inputBuffer.count, privacy: .public) carried=\(self.inputSession.carriesRemainder, privacy: .public) split=\(self.sequentialConversionSplit != nil, privacy: .public) filtered=\(self.candidateSession.unfilteredCandidates != nil, privacy: .public) candidates=\(self.currentCandidates.count, privacy: .public)"
        )
        if inputBuffer.isEmpty, nextInputCandidateCoordinator.hasCandidates {
            if let selectedNextInput = nextInputCandidateCoordinator
                .selectedCandidate {
                commitNextInputCandidate(selectedNextInput, to: sender)
                return true
            }
            dismissNextInputCandidates(clearMarkedTextIn: sender)
            return true
        }
        if inputBuffer.isEmpty {
            nextInputCandidateCoordinator.breakSequence()
            closingBracketTracker.reset()
            recentCommittedContext = String(
                (recentCommittedContext + "\n").suffix(256)
            )
            return false
        }
        if candidateSession.unfilteredCandidates != nil,
           currentCandidates.isEmpty {
            return true
        }
        return commitFirstCandidateOrInput(to: sender)
    }

    private func handleEmojiPanelEvent(
        _ event: NSEvent,
        client sender: Any
    ) -> Bool {
        // The controller receiving the panel's keys holds its search text,
        // which may not be the controller that opened the shared panel
        if Self.emojiPanelController !== self {
            EmojiDiagnostics.logger.notice(
                "panel keys taken over owner=\(Self.emojiPanelController?.controllerID ?? "nil", privacy: .public) controller=\(self.controllerID, privacy: .public)"
            )
            Self.emojiPanelController = self
        }
        defer { updateCandidateDeletionShortcutCapture() }
        if isUserDictionaryDeletionShortcut(event),
           selectedCandidateDeletionTarget == .recentEmoji {
            removeSelectedRecentEmoji()
            return true
        }
        switch InputKey(keyCode: event.keyCode) {
        case .tab:
            if emojiWindow.canSelectEmoji {
                emojiWindow.advanceSelection(
                    backward: event.modifierFlags.contains(.shift)
                )
            } else {
                _ = handleTab(event, client: sender)
                updateEmojiSearchFromComposition()
            }
        case .leftArrow:
            handleEmojiArrow(.left, client: sender)
        case .rightArrow:
            handleEmojiArrow(.right, client: sender)
        case .downArrow:
            handleEmojiArrow(.down, client: sender)
        case .upArrow:
            handleEmojiArrow(.up, client: sender)
        case .returnKey:
            if let emoji = emojiWindow.selectedEmoji {
                commitSelectedEmoji(emoji, to: sender)
                return true
            }
            if !emojiWindow.isSearchConfirmed {
                confirmEmojiSearch(client: sender)
            }
        case .escape:
            handleEmojiEscape(client: sender)
        case .delete:
            handleEmojiDeletion(
                unit: deletionUnit(for: event),
                isRepeat: event.isARepeat,
                client: sender
            )
        case .inputFormFunction:
            if !emojiWindow.isSearchConfirmed {
                _ = handleInputFormFunctionKey(
                    event,
                    client: sender,
                    preservesEmojiWindow: true
                )
                updateEmojiSearchFromComposition()
            }
        case .space, .other:
            let modifiers = event.modifierFlags.intersection(
                [.command, .control, .option]
            )
            if !emojiWindow.isSearchConfirmed,
               modifiers.isEmpty,
               let characters = event.characters,
               !characters.isEmpty {
                insertIntoInputBuffer(characters)
                selectedCandidateIndex = nil
                selectedFuzzyCandidateIndex = nil
                previewWindow.hide()
                updateMarkedText(in: sender)
                refreshCandidates(client: sender)
                updateEmojiSearchFromComposition()
            }
        }
        return true
    }

    private func handleEmojiDeletion(
        unit: InputBufferDeletionUnit,
        isRepeat: Bool,
        client sender: Any
    ) {
        let action = EmojiPanelDeletion.action(
            searchWasEmpty: inputBuffer.isEmpty,
            isSearchConfirmed: emojiWindow.isSearchConfirmed,
            isRepeat: isRepeat
        )
        EmojiDiagnostics.logger.notice(
            "delete action=\(String(describing: action), privacy: .public) repeat=\(isRepeat, privacy: .public)"
        )
        switch action {
        case .closePanel:
            emojiWindow.hide()
            Self.emojiPanelController = nil
        case .deleteSearchCharacter:
            _ = deleteBackward(from: sender, unit: unit)
            updateEmojiSearchFromComposition()
        case .ignore:
            break
        }
    }

    private func handleEmojiArrow(
        _ direction: EmojiGridDirection,
        client sender: Any?
    ) {
        let action = EmojiSearchActivationPolicy.arrowAction(
            direction: direction,
            searchText: emojiWindow.searchText,
            isSearchConfirmed: emojiWindow.isSearchConfirmed
        )
        switch action {
        case .moveSearchCandidate:
            guard let sender else { return }
            let candidateDirection: CandidateNavigationDirection = switch direction {
            case .up: .up
            case .down: .down
            case .left: .left
            case .right: .right
            }
            _ = moveCandidate(candidateDirection, client: sender)
            updateEmojiSearchFromComposition()
        case .enterEmojiSelection:
            guard let sender else { return }
            confirmEmojiSearch(client: sender)
            emojiWindow.moveSelection(direction)
        case .moveEmojiSelection:
            emojiWindow.moveSelection(direction)
        }
    }

    private func handleEmojiEscape(client sender: Any?) {
        if emojiWindow.closeVariationsIfShown() {
            return
        }
        switch EmojiSearchActivationPolicy.escapeAction(
            isSearchConfirmed: emojiWindow.isSearchConfirmed
        ) {
        case .resumeSearchEditing:
            guard let sender else { return }
            let searchText = selectedEmojiSearchText
            emojiWindow.updateSearchText(searchText)
            setMarkedText(searchText, in: sender)
            showPrimaryCandidatePanel(client: sender)
        case .closePanel:
            if let sender {
                clearCompositionForSystemPaste(in: sender)
            }
            emojiWindow.hide()
            Self.emojiPanelController = nil
        }
    }

    override func candidates(_ sender: Any!) -> [Any]! {
        currentCandidateModels.map(\.displayText)
    }

    override func doCommand(
        by aSelector: Selector!,
        command infoDictionary: [AnyHashable: Any]!
    ) {
        if let aSelector,
           emojiWindow.isVisible,
           emojiWindow.canSelectEmoji,
           case let .moveSelection(backward) = EmojiPanelCommand(
               selectorName: NSStringFromSelector(aSelector)
           ) {
            EmojiDiagnostics.logger.notice(
                "Tab command routed to emoji panel backward=\(backward, privacy: .public)"
            )
            emojiWindow.advanceSelection(backward: backward)
            return
        }
        // Delete reaching the input method as a command would otherwise be
        // performed in the app while the panel is open
        if let aSelector,
           emojiWindow.isVisible,
           let unit = EmojiPanelDeletion.unit(
               forCommand: NSStringFromSelector(aSelector)
           ),
           let inputClient = activeInputClient ?? client() {
            EmojiDiagnostics.logger.notice(
                "delete command routed to emoji panel selector=\(NSStringFromSelector(aSelector), privacy: .public)"
            )
            // A command does not tell whether the key is repeating
            handleEmojiDeletion(unit: unit, isRepeat: false, client: inputClient)
            return
        }
        if let aSelector,
           dictionaryRegistrationSession != nil,
           let inputClient = client() {
            switch NSStringFromSelector(aSelector) {
            case "insertNewline:", "insertNewlineIgnoringFieldEditor:":
                _ = confirmDictionaryRegistration(client: inputClient)
                return
            case "cancelOperation:":
                cancelDictionaryRegistration(client: inputClient)
                return
            default:
                break
            }
        }
        if let aSelector,
           inputBuffer.isEmpty,
           !nextInputCandidateCoordinator.hasCandidates,
           ["insertNewline:", "insertNewlineIgnoringFieldEditor:"]
            .contains(NSStringFromSelector(aSelector)) {
            nextInputCandidateCoordinator.breakSequence()
            closingBracketTracker.reset()
        }
        if let aSelector,
           isFilteringCandidates,
           let inputClient = client() {
            let command = NSStringFromSelector(aSelector)
            let isEditingFilter = candidateFilterCoordinator.focusedItem != nil
            if let offset = CandidateFilterArrowNavigation.offset(
                forCommand: command
            ) {
                moveByArrowWhileFiltering(
                    by: offset,
                    isHorizontal: CandidateFilterArrowNavigation.isHorizontal(
                        command: command
                    ),
                    client: inputClient
                )
                return
            }
            switch command {
            case "cancelOperation:":
                handleCandidateFilterEscape(client: inputClient)
                return
            case "insertTab:", "insertBacktab:":
                if isEditingFilter {
                    moveInCandidateFilter(
                        by: command == "insertTab:" ? 1 : -1,
                        client: inputClient
                    )
                    return
                }
            case "deleteBackward:":
                if isEditingFilter {
                    deleteBackwardInCandidateFilter(client: inputClient)
                    return
                }
            case "insertNewline:", "insertNewlineIgnoringFieldEditor:":
                if isEditingFilter {
                    handleCandidateFilterReturn(client: inputClient)
                    return
                }
                if currentCandidates.isEmpty {
                    return
                }
            default:
                break
            }
        }
        if let aSelector,
           NSStringFromSelector(aSelector) == "cancelOperation:",
           mapSearchSession.isActive,
           inputBuffer.isEmpty {
            // Esc taken as a hot key has been handled already
            if !PanelKeyCapture.map.isCapturing,
               let inputClient = activeInputClient ?? client() {
                clearMapSearch(client: inputClient)
            }
            return
        }
        if let aSelector,
           NSStringFromSelector(aSelector) == "cancelOperation:",
           bookmarkSearchSession.isActive,
           inputBuffer.isEmpty {
            // Esc taken as a hot key has been handled already; while the
            // search text is converted, Esc cancels the conversion below
            if !PanelKeyCapture.bookmark.isCapturing,
               let inputClient = activeInputClient ?? client() {
                handleBookmarkEscape(client: inputClient)
            }
            return
        }
        // Esc taken as a hot key has been handled already
        if let aSelector,
           NSStringFromSelector(aSelector) == "cancelOperation:",
           timeSelectionSession.isActive,
           TimeKeyCapture.shared.isCapturing {
            return
        }
        if let aSelector,
           NSStringFromSelector(aSelector) == "cancelOperation:",
           let inputClient = activeInputClient ?? client(),
           handleCancelOperationCommand(client: inputClient) {
            return
        }
        if let aSelector,
           inputBuffer.isEmpty,
           ["moveLeft:", "moveRight:", "moveBackward:", "moveForward:"]
            .contains(NSStringFromSelector(aSelector)) {
            closingBracketTracker.reset()
        }
        guard let aSelector, responds(to: aSelector) else {
            super.doCommand(by: aSelector, command: infoDictionary)
            return
        }
        perform(aSelector, with: infoDictionary)
    }

    private func handleCancelOperationCommand(client sender: Any) -> Bool {
        let action = InputEscapeCommandAction.resolve(
            isPreviewActive: previewWindow.isInteractionActive,
            isEmojiVisible: emojiWindow.isVisible,
            isCalendarVisible: calendarWindow.isVisible,
            isCalendarFormatSelecting:
                calendarSelectionSession.isSelectingFormat,
            isTimeVisible: timeWindow.isVisible,
            isTimeFormatSelecting: timeSelectionSession.isSelectingFormat,
            isTranslationSelecting:
                translationCandidateSession.selectedCandidate != nil,
            interactionState: interactionState,
            hasNextInputCandidates:
                nextInputCandidateCoordinator.hasCandidates
        )
        trace(
            "cancelOperation",
            sender: sender,
            detail: "action=\(String(describing: action))"
        )
        switch action {
        case .closePreview:
            previewWindow.finishInteraction()
            return true
        case .closeEmoji:
            handleEmojiEscape(client: sender)
            return true
        case .closeCalendar:
            calendarWindow.hide()
            return true
        case .cancelCalendarFormat:
            leaveCalendarFormats(client: sender)
            return true
        case .closeTime:
            timeWindow.handleEscape()
            return true
        case .returnToTimeSelection:
            returnToTimeSelection(client: sender)
            return true
        case .leaveTranslation:
            return returnFromTranslationCandidates(client: sender)
        case .leaveFuzzyCandidate:
            return returnToStandardCandidateSelection(client: sender)
        case .cancelStandardInput:
            return cancelInput(in: sender)
        case .passThrough:
            return false
        }
    }

    override func menu() -> NSMenu! {
        panelLaunchTarget = currentPanelLaunchTarget
        return InputSourceMenuBuilder.make(
            panels: [
                (.calendar, #selector(openCalendarFromMenu(_:))),
                (.time, #selector(openTimeFromMenu(_:))),
                (.emoji, #selector(openEmojiFromMenu(_:))),
                (.bookmarks, #selector(openBookmarksFromMenu(_:))),
                (.inputHistory, #selector(openInputHistoryFromMenu(_:))),
                (.map, #selector(openMapFromMenu(_:)))
            ],
            openMapKit: #selector(openMapKitFromMenu(_:)),
            openSettings: #selector(openSettingsWindow(_:))
        )
    }

    // MARK: Panels from the input menu

    /// The input target and session the input menu belongs to
    private struct PanelLaunchTarget: Equatable {
        let client: ObjectIdentifier
        let session: UInt
        let application: pid_t?
    }

    /// Nil unless this controller has the input
    private var currentPanelLaunchTarget: PanelLaunchTarget? {
        guard Self.activeController === self,
              lifecycleCoordinator.isActive,
              lifecycleCoordinator.participatesInInputSessionLifecycle,
              let client = activeInputClient else { return nil }
        return PanelLaunchTarget(
            client: ObjectIdentifier(client as AnyObject),
            session: inputSessionCount,
            application: NSWorkspace.shared.frontmostApplication?
                .processIdentifier
        )
    }

    // The menu's sender describes the menu command and is not the input
    // client, so it is not used

    @objc private func openCalendarFromMenu(_ sender: Any?) {
        launchPanelFromMenu(.calendar)
    }

    @objc private func openTimeFromMenu(_ sender: Any?) {
        launchPanelFromMenu(.time)
    }

    @objc private func openEmojiFromMenu(_ sender: Any?) {
        launchPanelFromMenu(.emoji)
    }

    @objc private func openBookmarksFromMenu(_ sender: Any?) {
        launchPanelFromMenu(.bookmarks)
    }

    @objc private func openInputHistoryFromMenu(_ sender: Any?) {
        launchPanelFromMenu(.inputHistory)
    }

    @objc private func openMapFromMenu(_ sender: Any?) {
        launchPanelFromMenu(.map)
    }

    @objc private func openMapKitFromMenu(_ sender: Any?) {
        launchFromMenu { $0.launchPanel(.map, usesMapKit: true, client: $1) }
    }

    private func launchPanelFromMenu(_ feature: MyIMFeatureShortcut) {
        launchFromMenu { $0.launchPanel(feature, client: $1) }
    }

    /// Opens the panel once the menu has ended, only where the input is
    /// still what the menu was opened on
    private func launchFromMenu(
        _ launch: @escaping (InputController, Any) -> Void
    ) {
        // A shortcut key also sent as the menu's command was handled as a key
        guard ProcessInfo.processInfo.systemUptime - lastKeyDownTime > 0.2 else {
            return
        }
        guard let target = panelLaunchTarget else {
            NSSound.beep()
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self,
                  self.currentPanelLaunchTarget == target,
                  let client = self.activeInputClient,
                  !SecureInputDetector.isEnabled else {
                NSSound.beep()
                return
            }
            launch(self, client)
            self.updateCandidateDeletionShortcutCapture()
            self.updateBookmarkSearchPresentation()
            self.updateMapSearchPresentation()
        }
    }

    /// Does what the feature's shortcut does in `handleUnmeasured`, in the
    /// same order of the panels already open
    private func launchPanel(
        _ feature: MyIMFeatureShortcut,
        usesMapKit: Bool = false,
        client sender: Any
    ) {
        if let session = Self.googleMapsSession {
            if feature == .map {
                if usesMapKit, isTypingInGoogleMaps {
                    session.returnForMapKit()
                    return
                }
                session.cancel()
                guard usesMapKit else { return }
            } else if !isTypingInGoogleMaps {
                session.invalidate()
            }
        }
        if feature == .map, isTypingInGoogleMaps {
            NSSound.beep()
            return
        }
        if isCopyingSelectionForBrackets { finishSelectionBracketChoice() }
        if isReadingSelectionForReconversion { finishClipboardReconversion() }
        if inputBuffer.isEmpty {
            locationCoordinator.captureCompositionAnchor(from: sender)
        }
        guard reconversionReadingChoice == nil else { return }
        if clipboardReconversion != nil { finishClipboardReconversion() }

        if feature == .emoji {
            toggleEmojiWindow(client: sender)
            return
        }
        if emojiWindow.isVisible {
            if feature == .calendar { switchFromEmojiToCalendar(client: sender) }
            return
        }
        if previewWindow.isInteractionActive {
            previewWindow.finishInteraction()
        }
        if calendarWindow.isVisible {
            calendarWindow.hide()
            return
        }
        guard !calendarSelectionSession.isSelectingFormat else { return }
        if timeWindow.isVisible {
            guard feature != .time else { return }
            clearTimeSelection()
        }
        guard !timeSelectionSession.isSelectingFormat else { return }
        if bookmarkSearchSession.isActive {
            guard bookmarkInsertionContext?.matches(sender) == true else {
                clearBookmarkSearch(client: sender)
                return
            }
            guard feature != .bookmarks else { return }
        }
        if mapSearchSession.isActive {
            guard mapInsertionContext?.matches(sender) == true,
                  feature != .map else {
                clearMapSearch(client: sender)
                return
            }
        }
        switch feature {
        case .bookmarks: _ = beginBookmarkSearch(client: sender)
        case .map:
            _ = usesMapKit
                ? beginMapSearch(client: sender)
                : openGoogleMaps(client: sender)
        case .calendar: openCalendar(client: sender)
        case .time: openTime(client: sender)
        case .inputHistory:
            if selectionBracketChoice != nil { finishSelectionBracketChoice() }
            toggleInputHistory(client: sender)
        default: break
        }
    }

    // MARK: Settings

    @objc
    private func openSettingsWindow(_ sender: Any?) {
        let inputFrame = activeInputClient.map { inputLocation(for: $0) }
            ?? .zero
        // Opened again while typing in the settings, they stay with the
        // session of the application they were opened from
        if !lifecycleCoordinator.servesSettings
            || Self.settingsController == nil {
            Self.settingsController = self
        }
        Self.settingsWindowPresenter.show(near: inputFrame)
    }

    /// Commits what is typed in a field of the settings while the field is
    /// still there. The fields of a window share one text view, so a later
    /// commit would go into the next field
    private static func finishSettingsInput() {
        guard let controller = activeController,
              controller.lifecycleCoordinator.servesSettings,
              let client = controller.activeInputClient else { return }
        controller.clearTimeSelection()
        controller.clearBookmarkSearch(client: client)
        controller.clearMapSearch(client: client)
        controller.finishControllerSession(
            client: client,
            commitsComposition: true,
            closesController: false
        )
    }

    private static var settingsActions: SettingsModel.Actions {
        SettingsModel.Actions(
            translationLanguageIdentifiers: {
                Set(featureSettings.translationTargetLanguages.map(\.identifier))
            },
            useTranslationLanguage: { useTranslationLanguage($0, $1) },
            systemDictionaryNames: { names in
                featureSettings.systemDictionaryNames {
                    let available = Set(names)
                    return SystemDictionaryDefinitionProvider.defaultDictionaryNames
                        .filter { available.contains($0) }
                }
            },
            setSystemDictionaryNames: { setSystemDictionaryNames($0) },
            importedDictionaries: {
                ImportedDictionaryChecklist.items(
                    dictionaries: sharedImportedDictionaryRuntime.dictionaries,
                    disabledFilenames: featureSettings
                        .disabledImportedDictionaryFilenames
                )
            },
            useImportedDictionary: { useImportedDictionary($0, $1) },
            importSKKDictionaries: { importSKKDictionaries() },
            idsDirectory: { candidateFilterIDSStore?.directoryURL },
            downloadIDS: { downloadCandidateFilterIDS() },
            openIDSDirectory: { openCandidateFilterIDSDirectory() },
            setUpChromeSync: { setUpChromeBookmarks() },
            inputHistoryCount: { inputHistory.entries.count },
            clearInputHistory: { clearInputHistory() },
            clearNextInputHistory: { clearNextInputPredictionHistory() },
            showStatus: { showStatus() }
        )
    }

    private static func importSKKDictionaries() {
        let panel = NSOpenPanel()
        panel.title = "SKK辞書をインポート"
        panel.prompt = "インポート"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true

        let completion: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK else { return }
            do {
                let summary = try InputMethodData.importedDictionaryStore.importSKKFiles(
                    panel.urls
                ) {
                    featureSettings.setImportedDictionary(
                        $0.fileURL.lastPathComponent,
                        enabled: true
                    )
                }
                sharedImportedDictionaryRuntime = ImportedDictionaryRuntime(
                    dictionaries: InputMethodData.importedDictionaryStore.loadDictionaries()
                )
                loadedSKKOkuriAriCandidates = nil
                settingsController?.applyImportedDictionaries()
                settingsWindowPresenter.model.refresh(.skkDictionaries)
                let alert = NSAlert()
                alert.messageText = "SKK辞書をインポートしました"
                alert.informativeText = summary.description
                alert.runModal()
            } catch {
                let alert = NSAlert(error: error)
                alert.messageText = "SKK辞書をインポートできません"
                alert.runModal()
            }
        }
        settingsWindowPresenter.run(panel, completion: completion)
    }

    /// A dictionary left out of the conversion keeps its file
    private static func useImportedDictionary(_ filename: String, _ isUsed: Bool) {
        featureSettings.setImportedDictionary(filename, enabled: isUsed)
        loadedSKKOkuriAriCandidates = nil
        settingsController?.applyImportedDictionaries()
    }

    private func applyImportedDictionaries() {
        sequentialSplitCache = nil
        dictionaryRuntime.replaceImported(
            Self.sharedImportedDictionaryRuntime,
            userEntries: userDictionaryStore.entries,
            disabledImportedFilenames: Self.featureSettings
                .disabledImportedDictionaryFilenames
        )
        rebuildFuzzyConversionEngine()
    }

    private static func openCandidateFilterIDSDirectory() {
        guard let store = candidateFilterIDSStore else {
            JavaScriptExtensionDirectoryPresenter.showError(
                title: "IDSデータフォルダを開けません",
                message: "Application Supportフォルダが見つかりません"
            )
            return
        }
        do {
            try store.prepareDirectory()
            JavaScriptExtensionDirectoryPresenter.open(store.directoryURL)
        } catch {
            JavaScriptExtensionDirectoryPresenter.showError(
                title: "IDSデータフォルダを開けません",
                message: error.localizedDescription
            )
        }
    }

    private static func downloadCandidateFilterIDS() {
        let model = settingsWindowPresenter.model
        guard !model.isDownloadingIDS else { return }
        let confirmation = NSAlert()
        confirmation.messageText = "CJKVI IDSデータをダウンロード"
        confirmation.informativeText = """
        取得元: github.com/cjkvi/cjkvi-ids
        対象: ids.txt
        ライセンス: CHISE由来で配布元の条件が適用

        データはApplication Supportへ保存され、myim本体には同梱されません
        既にダウンロード済みの場合は同じファイルを置き換えます
        配布元のライセンスに従って利用してください
        """
        confirmation.addButton(withTitle: "ダウンロード")
        confirmation.addButton(withTitle: "キャンセル")
        guard confirmation.runModal() == .alertFirstButtonReturn else { return }

        model.isDownloadingIDS = true
        Task { @MainActor in
            let title: String
            let message: String
            do {
                let data = try await OptionalIDSDataClient().fetch()
                guard let store = candidateFilterIDSStore else {
                    throw OptionalIDSDataError.invalidData
                }
                try store.saveCJKVIIDS(data, downloadedAt: Date())
                let cache = candidateFilterDatabaseCache
                let database = await Task.detached(priority: .utility) {
                    cache.loadDatabase()
                }.value
                candidateFilterDatabaseCache.replace(with: database)
                title = "ダウンロード完了"
                message = "次の候補フィルターから構成要素検索へ反映されます"
            } catch {
                title = "ダウンロードできませんでした"
                message = error.localizedDescription
            }
            model.isDownloadingIDS = false
            model.refresh(.candidateFilter)
            showCandidateFilterIDSDownloadResult(title: title, message: message)
        }
    }

    private static func showCandidateFilterIDSDownloadResult(
        title: String,
        message: String
    ) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "閉じる")
        alert.runModal()
    }

    /// Text being composed in the session in front, which the update
    /// dialog must not take the focus from
    static var isComposingText: Bool {
        activeController?.hasMarkedComposition == true
    }

    static var isPresentingExtensionUpdates: Bool {
        javaScriptExtensionSettingsController.isPresentingUpdates
    }

    static func offerDefaultExtensionUpdates() {
        javaScriptExtensionSettingsController.offerUpdates()
    }

    private static func showStatus() {
        guard let controller = settingsController else {
            NSSound.beep()
            return
        }
        controller.showStatus()
    }

    private func showStatus() {
        PasswordInputSourceRecoveryController.shared.refreshConfiguration()
        let alert = NSAlert()
        alert.messageText = "myimの状態"
        alert.informativeText = [
            "ユーザー辞書: \(userDictionaryStore.count)読み",
            "TKGJE更新: \(basicDictionaryStatus.description)",
            "保護入力: \(secureInputStatusDescription)",
            "パスワード後の復帰: \(PasswordInputSourceRecoveryController.shared.status.description)"
        ].joined(separator: "\n")
        alert.addButton(withTitle: "閉じる")
        if basicDictionaryStatus == .checkFailed {
            alert.addButton(withTitle: "TKGJEの更新を再試行")
        }
        alert.window.level = .floating
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertSecondButtonReturn {
            updateBasicDictionaryIfNeeded(force: true)
        }
    }

    override func candidateSelectionChanged(_ candidateString: NSAttributedString!) {
        guard let candidateText = candidateString?.string else {
            previewWindow.hide()
            return
        }

        guard let index = CandidateSelectionProjection.index(
            for: candidateText,
            preferredIndex: selectedCandidateIndex,
            in: currentCandidateModels
        ) else { return }
        selectedCandidateIndex = index
        let candidate = currentCandidateModels[index]
        if let inputClient = client() {
            showSelectedCandidateInComposition(candidate, in: inputClient)
        }
        showPreview(for: candidate.storageText)
    }

    override func candidateSelected(_ candidateString: NSAttributedString!) {
        guard let candidateText = candidateString?.string else {
            return
        }

        let resolvedIndex = CandidateSelectionProjection.index(
            for: candidateText,
            preferredIndex: selectedCandidateIndex,
            in: currentCandidateModels
        )
        let storedCandidate: Candidate
        if let resolvedIndex {
            selectedCandidateIndex = resolvedIndex
            storedCandidate = currentCandidateModels[resolvedIndex]
        } else if currentCandidateModels.contains(where: {
            $0.displayText == candidateText || $0.storageText == candidateText
        }) {
            NSSound.beep()
            return
        } else {
            storedCandidate = Candidate(storageText: candidateText)
        }
        // Confirming the emoji search records the chosen candidate once
        if emojiWindow.isVisible {
            confirmEmojiSearch(client: client() as Any)
            return
        }
        recordCandidateSelectionForCurrentInput(storedCandidate)
        let historyValue = CalculationInputHistory.value(
            input: inputBuffer,
            selectedCandidate: storedCandidate.storageText,
            generatedCandidates: cachedJavaScriptCalculationCandidates
        )
        let punctuation = compositionSuffix
        commit(
            storedCandidate.commitText(appendingConversionSuffix: conversionSuffix),
            to: client() as Any,
            remainder: punctuation,
            historyValue: historyValue
        )
    }

    override func commitComposition(_ sender: Any!) {
        guard lifecycleCoordinator.participatesInInputSessionLifecycle else {
            super.commitComposition(sender)
            return
        }
        trace("commitComposition.request", sender: sender)
        // The time input puts nothing in the document before its format
        if timeSelectionSession.isActive {
            return
        }
        guard let sender else {
            return
        }
        if let pendingReopening {
            // While the text is only selected there is nothing to commit
            guard pendingReopening.isMarked else { return }
            if isMarkingRecentCommit {
                // Followed once the application has taken the marked text
                pendingReopening.isCommitRequested = true
            } else {
                endPendingReopening(.systemCommit)
            }
            return
        }
        if bookmarkSearchSession.isActive {
            clearBookmarkSearch(client: sender)
            return
        }
        if mapSearchSession.isActive {
            clearMapSearch(client: sender)
            return
        }
        guard !isInsertingCommittedText else {
            Self.lifecycleLogger.notice(
                "suppressed reentrant system commit during insertText"
            )
            return
        }

        if lifecycleCoordinator.consumeSystemCommitSuppression(
            hasComposition: hasMarkedComposition
        ) {
            Self.lifecycleLogger.notice(
                "suppressed transient system commit bufferLength=\(self.inputBuffer.count, privacy: .public)"
            )
            // Text being reconverted stays marked as it is, not as its input
            if reconversionOriginal == nil { updateMarkedText(in: sender) }
            return
        }

        if dictionaryRegistrationSession != nil {
            showDictionaryRegistration(client: sender)
            return
        }
        if reconversionOriginal != nil {
            if reopenedCommit != nil {
                Self.lifecycleLogger.notice("reopened candidates ended reason=systemCommit")
            }
            restoreReconversionOriginal(client: sender)
            return
        }
        if inputBuffer.isEmpty {
            if closingBracketTracker
                .shouldPreserveCandidatesDuringEmptySystemCommit(
                    hasCandidates: nextInputCandidateCoordinator.hasCandidates
                ) {
                Self.lifecycleLogger.notice(
                    "preserved structural next-input candidate after empty system commit"
                )
                return
            }
            dismissNextInputCandidates(clearMarkedTextIn: sender)
            return
        }

        trace("commitComposition.execute", sender: sender)
        commitCurrentCompositionFromSystem(to: sender)
    }

    private func commitCurrentCompositionFromSystem(to sender: Any) {
        // An SKK conversion with no candidate chosen goes as typed, capitals
        // kept, and is not learned
        if candidateSession.selectedCandidate == nil, let typed = skkTypedText {
            commit(typed, to: sender)
            return
        }
        let plan = SystemCompositionCommitPlan.resolve(
            originalInput: inputBuffer,
            selectedCandidate: candidateSession.selectedCandidate,
            conversionSuffix: conversionSuffix,
            compositionSuffix: compositionSuffix
        )
        if let selectedCandidate = plan.selectedCandidate {
            recordCandidateSelectionForCurrentInput(selectedCandidate)
        }
        let unselectedReading = candidateSelectionReading
        commit(plan.committedText, to: sender)
        recordUnselectedCommit(
            plan.unselectedInputLearningEntry,
            reading: unselectedReading
        )
        learnUnselectedInput(plan.unselectedInputLearningEntry)
    }

    override func cancelComposition() {
        guard lifecycleCoordinator.participatesInInputSessionLifecycle else {
            super.cancelComposition()
            return
        }
        trace("cancelComposition", sender: client())
        super.cancelComposition()
    }

    override func activateServer(_ sender: Any!) {
        let activatingBundleIdentifier = (sender as? IMKTextInput)?
            .bundleIdentifier()
        let activatingRole = lifecycleCoordinator.updateClient(
            bundleIdentifier: activatingBundleIdentifier
        )
        guard activatingRole.participatesInInputSessionLifecycle else {
            super.activateServer(sender)
            Self.lifecycleLogger.notice(
                "ignored auxiliary activation client=\(activatingBundleIdentifier ?? "unknown", privacy: .public)"
            )
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        let activation = lifecycleCoordinator.activate(
            now: now,
            hasComposition: hasMarkedComposition
        )
        let resumesTransientDeactivation = activation
            .resumesTransientDeactivation
        if !resumesTransientDeactivation {
            locationCoordinator.forgetPreviousLocation()
            inputSessionCount &+= 1
        }
        activeInputClient = sender
        recentCommit = nil
        inputSession.activate(sessionGeneration: activation.globalGeneration)
        followReactivationWhileReopening(client: sender)
        endInformationPanelWorkOnReturn()
        Self.activeController = self
        // The keys taken for a time input elsewhere are not taken here
        if let owner = Self.timePanelController, owner !== self {
            owner.clearTimeSelection()
        }
        PasswordInputSourceRecoveryController.shared.refreshConfiguration()
        updateCandidateDeletionShortcutCapture()
        EmojiGlobalHotKey.shared.activate()
        super.activateServer(sender)
        if let clientBundleIdentifier = lifecycleCoordinator
            .clientBundleIdentifier {
            BuildIdentityReporter.writeInputSessionStatus(
                clientBundleIdentifier: clientBundleIdentifier,
                controllerID: controllerID,
                sessionGeneration: activation.globalGeneration
            )
        }
        let build = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleVersion"
        ) as? String ?? "unknown"
        let commit = Bundle.main.object(
            forInfoDictionaryKey: "MyIMGitCommit"
        ) as? String ?? "unknown"
        Self.lifecycleLogger.notice(
            "activated client=\(self.lifecycleCoordinator.clientBundleIdentifier ?? "unknown", privacy: .public) pid=\(ProcessInfo.processInfo.processIdentifier, privacy: .public) build=\(build, privacy: .public) commit=\(commit, privacy: .public) controller=\(self.controllerID, privacy: .public) sessionGeneration=\(activation.globalGeneration, privacy: .public) bufferLength=\(self.inputBuffer.count, privacy: .public) resumed=\(resumesTransientDeactivation, privacy: .public) deactivationDuration=\(activation.deactivationDuration ?? -1, privacy: .public) appGeneration=\(self.lifecycleCoordinator.applicationGeneration ?? 0, privacy: .public)"
        )
        trace("activateServer", sender: sender)
    }

    /// Back in the input, work in the dictionary or external information
    /// panel is over; panels left for input that has ended close now
    private func endInformationPanelWorkOnReturn() {
        let action = InformationPanelInteractionPolicy.activationAction(
            isPresentingInformation: previewWindow.isVisible,
            isInteractionActive: previewWindow.isInteractionActive,
            hasComposition: !inputBuffer.isEmpty,
            hasNextInputCandidates: nextInputCandidateCoordinator.hasCandidates,
            hasPanelSearch: bookmarkSearchSession.isActive
                || mapSearchSession.isActive
        )
        switch action {
        case .keep:
            return
        case .finishInteraction:
            previewWindow.finishInteraction()
        case .dismiss:
            candidateSearchCoordinator.cancel(.dictionaryDefinition)
            previewWindow.hide()
        }
        Self.lifecycleLogger.notice(
            "information panels on activation action=\(String(describing: action), privacy: .public) controller=\(self.controllerID, privacy: .public)"
        )
    }

    /// With the settings, myim in front does not mean that one of its
    /// information panels is being used
    private var isMovingWithinSettings: Bool {
        lifecycleCoordinator.servesSettings || SettingsWindow.isKey
    }

    override func deactivateServer(_ sender: Any!) {
        guard lifecycleCoordinator.participatesInInputSessionLifecycle else {
            Self.lifecycleLogger.notice(
                "ignored auxiliary deactivation client=\(self.lifecycleCoordinator.clientBundleIdentifier ?? "unknown", privacy: .public)"
            )
            super.deactivateServer(sender)
            return
        }
        trace("deactivateServer", sender: sender)
        recentCommit = nil
        endPendingReopening(.deactivated)
        clearTimeSelection()
        clearBookmarkSearch()
        clearMapSearch()
        let deactivation = lifecycleCoordinator.beginDeactivation(
            hasComposition: hasMarkedComposition
        )
        CandidateDeletionGlobalHotKey.shared.deactivate()
        EmojiGlobalHotKey.shared.deactivate()
        finishSelectionBracketChoice()
        finishClipboardReconversion()
        finishInputHistory()
        if Self.activeController === self {
            Self.activeController = nil
        }
        let frontmostBundleIdentifier = NSWorkspace.shared
            .frontmostApplication?.bundleIdentifier
        let preservesExternalInformation = previewWindow
            .shouldPreserveForExternalInteraction(
                frontmostBundleIdentifier: isMovingWithinSettings
                    ? nil : frontmostBundleIdentifier
            )
        let panelPolicy = InputPanelDismissalPolicy.deactivation(
            isExternalInformationInteractionActive: preservesExternalInformation,
            isCalendarInteractionActive: calendarSelectionSession.isActive
        )
        dismissInputSessionPanels(using: panelPolicy)
        if preservesExternalInformation {
            Self.lifecycleLogger.notice(
                "preserved composition for information panel interaction bufferLength=\(self.inputBuffer.count, privacy: .public) frontmost=\(frontmostBundleIdentifier ?? "unknown", privacy: .public)"
            )
            activeInputClient = nil
            super.deactivateServer(sender)
            return
        }
        if calendarSelectionSession.isActive {
            activeInputClient = nil
            super.deactivateServer(sender)
            return
        }
        lifecycleCoordinator.deferDeactivation(deactivation) { [weak self] outcome in
            guard let self else { return }
            switch outcome {
            case .ignored:
                return
            case .superseded:
                Self.lifecycleLogger.notice(
                    "discarded stale deactivation client=\(deactivation.application ?? "unknown", privacy: .public) appGeneration=\(deactivation.applicationGeneration ?? 0, privacy: .public) globalGeneration=\(deactivation.globalGeneration, privacy: .public) bufferLength=\(self.inputBuffer.count, privacy: .public)"
                )
                self.retireSupersededControllerUI()
            case .transientFollowUp:
                Self.lifecycleLogger.notice(
                    "discarded transient follow-up deactivation client=\(deactivation.application ?? "unknown", privacy: .public) frontmost=\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "unknown", privacy: .public) bufferLength=\(self.inputBuffer.count, privacy: .public)"
                )
            case .commit:
                Self.lifecycleLogger.notice(
                    "deactivation committed after grace period bufferLength=\(self.inputBuffer.count, privacy: .public)"
                )
                self.finishControllerSession(
                    client: sender,
                    commitsComposition: true,
                    closesController: false
                )
                self.activeInputClient = nil
            }
        }
        Self.lifecycleLogger.notice(
            "deactivation deferred bufferLength=\(self.inputBuffer.count, privacy: .public)"
        )
        super.deactivateServer(sender)
    }

    override func inputControllerWillClose() {
        guard lifecycleCoordinator.participatesInInputSessionLifecycle else {
            Self.lifecycleLogger.notice(
                "ignored auxiliary controller close client=\(self.lifecycleCoordinator.clientBundleIdentifier ?? "unknown", privacy: .public)"
            )
            super.inputControllerWillClose()
            return
        }
        trace("InputController.willClose", sender: client())
        endPendingReopening(.closed)
        let closure = lifecycleCoordinator.close()
        if Self.activeController === self {
            CandidateDeletionGlobalHotKey.shared.deactivate()
            Self.activeController = nil
        }
        activeInputClient = nil
        Self.lifecycleLogger.notice(
            "input controller closing bufferLength=\(self.inputBuffer.count, privacy: .public) pendingDeactivation=\(closure.deactivationWasPending, privacy: .public) superseded=\(closure.sessionWasSuperseded, privacy: .public)"
        )
        if closure.sessionWasSuperseded {
            trace("asyncResult.rejectedAsStale", sender: client(), detail: "source=willClose")
            retireSupersededControllerUI()
            super.inputControllerWillClose()
            return
        }
        if previewWindow.shouldPreserveForExternalInteraction(
            frontmostBundleIdentifier: isMovingWithinSettings
                ? nil
                : NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        ) {
            dismissInputSessionPanels(using: .deactivation(
                isExternalInformationInteractionActive: true,
                isCalendarInteractionActive: false
            ))
            super.inputControllerWillClose()
            return
        }
        finishControllerSession(
            client: client(),
            commitsComposition: closure.commitsComposition,
            closesController: true
        )
        super.inputControllerWillClose()
    }

    private func finishControllerSession(
        client sender: Any!,
        commitsComposition: Bool,
        closesController: Bool
    ) {
        // The text marked while its input is chosen is put back too
        if commitsComposition, hasMarkedComposition {
            if reconversionOriginal != nil {
                restoreReconversionOriginal(client: sender as Any)
            } else {
                commitCurrentCompositionFromSystem(to: sender as Any)
            }
        }
        resetTransientInteractionState()
        nextInputCandidateCoordinator.breakSequence()
        closingBracketTracker.reset()
        if closesController {
            candidateSearchCoordinator.cancel(.fuzzyIndexBuild)
        }
        flushPendingHistoryWrites()
    }

    private func retireSupersededControllerUI() {
        lifecycleCoordinator.clearPendingDeactivation()
        activeInputClient = nil
        resetTransientInteractionState()
        flushPendingHistoryWrites()
    }

    /// Ends a copy under way and closes the panel opened from one, in
    /// whichever session they are
    private static func endClipboardUse(
        for purpose: SelectionBracketClipboardRoute.Purpose
    ) {
        switch purpose {
        case .bracket:
            for controller in [activeController, selectionBracketController].compactMap({ $0 })
            where controller.isCopyingSelectionForBrackets
                || controller.selectionBracketClipboard != nil {
                controller.finishSelectionBracketChoice()
            }
        case .reconversion:
            for controller in [activeController, clipboardReconversionController].compactMap({ $0 })
            where controller.isReadingSelectionForReconversion
                || controller.clipboardReconversion != nil {
                controller.finishClipboardReconversion()
            }
        }
    }

    /// The bundled English words for Japanese readings, read when first
    /// used
    private static let japaneseEnglishDictionary = JapaneseEnglishDictionary(
        text: InputMethodData.loadBundledText(resource: "japanese-english-dictionary") ?? ""
    )

    private static func useTranslationLanguage(_ identifier: String, _ isUsed: Bool) {
        guard TranslationTargetLanguage.language(forIdentifier: identifier)
                != nil else { return }
        var identifiers = Set(featureSettings.translationTargetLanguages.map(\.identifier))
        if isUsed {
            identifiers.insert(identifier)
        } else {
            identifiers.remove(identifier)
        }
        featureSettings.translationLanguageIdentifiers = identifiers
        settingsController?.followTranslationLanguageChange()
    }

    private func followTranslationLanguageChange() {
        cancelCandidateTranslation()
        if let inputClient = client(), !inputBuffer.isEmpty {
            showPrimaryCandidatePanel(client: inputClient)
        }
    }

    private static func setSystemDictionaryNames(_ names: [String]) {
        featureSettings.setSystemDictionaryNames(names)
        settingsController?.followSystemDictionaryChange()
    }

    private func followSystemDictionaryChange() {
        candidateSearchCoordinator.cancel(.dictionaryDefinition)
        definitionProvider.clearCache()
        refreshExperimentalPreview()
    }

    private func refreshExperimentalPreview() {
        previewWindow.hide()
        guard !inputBuffer.isEmpty, let inputClient = client() else {
            return
        }
        if let selectedCandidateIndex,
           currentCandidates.indices.contains(selectedCandidateIndex) {
            showPreview(for: currentCandidates[selectedCandidateIndex])
        } else {
            showInputPreview(client: inputClient)
        }
    }

    /// Cancel is the default, so Return or Esc leaves the history
    private static func confirmNextInputHistoryRemoval() -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "次入力候補の履歴を削除しますか？"
        alert.informativeText = "学習した次入力候補の履歴がすべて削除されます。この操作は取り消せません。"
        let cancel = alert.addButton(withTitle: "キャンセル")
        let remove = alert.addButton(withTitle: "削除")
        cancel.keyEquivalent = "\r"
        remove.keyEquivalent = ""
        remove.hasDestructiveAction = true
        // NSAlert gives Esc only to a button titled Cancel in English
        let escape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 53, event.window == alert.window else {
                return event
            }
            NSApp.stopModal(withCode: .alertFirstButtonReturn)
            return nil
        }
        defer { escape.map(NSEvent.removeMonitor) }
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertSecondButtonReturn
    }

    /// Sets up Chrome bookmark sync again with the setup that comes with
    /// myim: the extension is put in its folder, the host registered, and
    /// Chrome's extensions page and the folder opened
    private static func setUpChromeBookmarks() {
        runBookmarkSetup(script: "setup-chrome-bookmarks", browser: "Chrome")
    }

    /// Runs the bundled setup, opening its pages whatever was done before
    private static func runBookmarkSetup(script name: String, browser: String) {
        guard let script = Bundle.main.url(forResource: name, withExtension: "sh") else {
            NSSound.beep()
            return
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = [script.path, "--app", Bundle.main.bundlePath, "--open"]
        process.standardOutput = FileHandle.nullDevice
        process.terminationHandler = { finished in
            guard finished.terminationStatus != 0 else { return }
            DispatchQueue.main.async {
                let alert = NSAlert()
                alert.messageText = "\(browser)ブックマーク同期をセットアップできません"
                alert.informativeText = "myimを再インストールしてから、もう一度試してください"
                alert.runModal()
            }
        }
        do {
            try process.run()
        } catch {
            NSSound.beep()
        }
    }

    private static func clearInputHistory() {
        inputHistoryController?.finishInputHistory()
        inputHistory.clear()
    }

    private static func clearNextInputPredictionHistory() {
        guard let controller = settingsController else {
            NSSound.beep()
            return
        }
        controller.clearNextInputPredictionHistory()
    }

    private func clearNextInputPredictionHistory() {
        guard Self.confirmNextInputHistoryRemoval() else { return }
        dismissNextInputCandidates(clearMarkedTextIn: client())
        do {
            try nextInputCandidateCoordinator.removeAllLearning()
        } catch {
            NSLog(
                "次入力履歴の削除に失敗: %@",
                error.localizedDescription
            )
            NSSound.beep()
        }
    }

    /// Checked by itself when an input session is created; `force` is the
    /// retry of a failed check
    private func updateBasicDictionaryIfNeeded(force: Bool) {
        guard !basicDictionaryStatus.isChecking else {
            return
        }

        basicDictionaryStatus = .checking
        Task { @MainActor [weak self] in
            do {
                guard let snapshot = try await Self
                    .basicDictionaryUpdateCoordinator
                    .fetchIfNeeded(force: force) else {
                    guard let self else {
                        return
                    }
                    basicDictionaryStatus = .checked(
                        readingCount: dictionaryRuntime.basicEntries.count
                    )
                    return
                }
                let updater = BasicDictionaryUpdater(
                    cache: try InputMethodData.basicDictionaryCache(),
                    bundledRevision: InputMethodData.bundledBasicDictionaryRevision()
                )
                let result = try updater.apply(snapshot, syncedAt: Date())
                guard let self else {
                    return
                }
                switch result {
                case .alreadyLatest:
                    if dictionaryRuntime.basicEntries.isEmpty {
                        applyBasicDictionarySnapshot(snapshot)
                    }
                    basicDictionaryStatus = .latest(
                        readingCount: snapshot.entries.count
                    )
                case .updated:
                    applyBasicDictionarySnapshot(snapshot)
                    basicDictionaryStatus = .updated(
                        readingCount: snapshot.entries.count
                    )
                    if !inputBuffer.isEmpty, let inputClient = client() {
                        // A reconversion keeps what is marked selected
                        if reconversionOriginal == nil {
                            selectedCandidateIndex = nil
                        }
                        previewWindow.hide()
                        refreshCandidates(client: inputClient)
                    }
                }
            } catch {
                self?.basicDictionaryStatus = .checkFailed
                NSLog("TKGJE基本辞書の更新に失敗: %@", error.localizedDescription)
            }
        }
    }

    private func applyBasicDictionarySnapshot(
        _ snapshot: TKGDictionarySnapshot
    ) {
        dictionaryRuntime.replaceBasicEntries(
            InputMethodData.addingBundledRequiredEntries(to: snapshot.entries)
        )
        rebuildConversionEngine()
    }

    private func handleSpace(space: String, client sender: Any) -> Bool {
        guard !inputBuffer.isEmpty else {
            if let value = nextInputCandidateCoordinator.selectedCandidate {
                commitNextInputCandidate(
                    value,
                    appending: space,
                    replacingMarkedText: false,
                    to: sender
                )
                return true
            }
            guard space == "　" else {
                nextInputCandidateCoordinator.appendSeparatorToLastInput(space)
                return false
            }
            commit(space, to: sender)
            return true
        }
        if selectedCandidateIndex == nil,
           isCalculationExpressionDraft {
            insertIntoInputBuffer(space)
            refreshCandidates(client: sender)
            return true
        }
        // The keys of an SKK conversion go as typed and are not learned
        let unselectedInputLearningEntry = skkTypedText == nil
            ? UnselectedInputLearningPolicy.entry(
                originalInput: inputBuffer,
                hasSelectedCandidate: selectedCandidateValue != nil,
                remainder: compositionSuffix
            )
            : nil
        let step = SequentialConversionSplit.returnCommit(
            input: compositionAsTyped,
            split: sequentialConversionSplit,
            selectedValue: selectedCandidateValue
        )
        let committedValue = step.text + (step.remainder.isEmpty ? space : "")
        let unselectedReading = candidateSelectionReading
        recordSelectedCandidate()
        // Punctuation after the text takes the place of the space
        commit(
            committedValue,
            to: sender,
            remainder: step.remainder,
            historyValue: committedValue
        )
        recordUnselectedCommit(
            unselectedInputLearningEntry,
            reading: unselectedReading
        )
        learnUnselectedInput(unselectedInputLearningEntry)
        return true
    }

    private func isFullWidthSpaceShortcut(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(
            [.command, .control, .option, .shift]
        )
        return flags == [.shift]
    }

    private func handleInputFormFunctionKey(
        _ event: NSEvent,
        client sender: Any,
        preservesEmojiWindow: Bool = false
    ) -> Bool {
        guard !inputBuffer.isEmpty else { return false }
        let form: InputForm
        switch event.keyCode {
        case 97:
            form = .hiragana
        case 98:
            form = .fullWidthKatakana
        case 100:
            form = .halfWidthKatakana
        case 101:
            form = .fullWidthAlphanumeric
        case 109:
            form = .halfWidthUppercaseAlphanumeric
        default:
            return false
        }
        let selectedText = selectedCandidateIndex.flatMap {
            currentCandidates.indices.contains($0) ? currentCandidates[$0] : nil
        }
        let englishCorrection = form == .fullWidthAlphanumeric
            || form == .halfWidthUppercaseAlphanumeric
            ? englishCorrectionForInputForm()
            : nil
        let candidate: String
        if let englishCorrection {
            // The corrected word is converted, never the misspelled input
            guard let converted = InputFormConverter.convert(
                englishCorrection.word,
                to: form
            ) else { return true }
            candidate = converted
        } else {
            // Only the part converted changes; the input typed stays as it is
            let reading = moraicNInputFormToggle.reading(
                for: form,
                of: conversionInput,
                selectedText: selectedText
            )
            guard let converted = InputFormConverter.convert(reading, to: form) else {
                moraicNInputFormToggle.reset()
                return true
            }
            moraicNInputFormToggle.didShow(converted)
            candidate = converted
        }
        let model = Candidate(
            storageText: candidate,
            source: .specialConversion,
            reading: englishCorrection?.reading ?? conversionReading,
            attributes: [.replacesWholeConversionUnit],
            contextualMetadata: englishCorrection.map {
                [Candidate.correctedReadingMetadataKey: $0.reading]
            } ?? [:]
        )
        // The converted input is shown without the candidate panels, so an
        // open filter ends
        if isFilteringCandidates {
            _ = candidateSession.restoreUnfilteredCandidates()
            resetCandidateFilters()
        }
        let index: Int
        if let existingIndex = currentCandidates.firstIndex(of: candidate) {
            currentCandidateModels[existingIndex] = englishCorrection == nil
                ? currentCandidateModels[existingIndex].mergingOrigins(from: model)
                : model.mergingOrigins(from: currentCandidateModels[existingIndex])
            index = existingIndex
        } else {
            candidateSession.insert(model, at: 0)
            index = 0
        }
        selectedFuzzyCandidateIndex = nil
        selectedCandidateIndex = index
        cancelAuxiliaryCandidateSearches()
        primaryCandidatePanel.hide()
        secondaryCandidatePanel.hide()
        if !preservesEmojiWindow {
            emojiWindow.hide()
        }
        previewWindow.hide()
        setMarkedText(
            compositionPrefix + candidate + compositionSuffix,
            in: sender,
            selectionOffset: (compositionPrefix + candidate).utf16.count
        )
        return true
    }

    /// The English correction F9 and F10 convert: the one chosen in the
    /// second panel, or the one a previous F9 or F10 converted, so pressing
    /// them again never goes back to the misspelled input
    private func englishCorrectionForInputForm() -> (word: String, reading: String)? {
        if let index = selectedFuzzyCandidateIndex,
           fuzzyCandidateSession.candidates.indices.contains(index) {
            let fuzzy = fuzzyCandidateSession.candidates[index]
            guard fuzzy.origin == .englishCorrection else {
                inputFormEnglishCorrection = nil
                return nil
            }
            inputFormEnglishCorrection = (
                conversionInput, fuzzy.storageText, fuzzy.reading
            )
            return (fuzzy.storageText, fuzzy.reading)
        }
        guard let stored = inputFormEnglishCorrection,
              stored.input == conversionInput,
              let index = selectedCandidateIndex,
              currentCandidateModels.indices.contains(index),
              currentCandidateModels[index].correctedReading == stored.reading
        else {
            inputFormEnglishCorrection = nil
            return nil
        }
        return (stored.word, stored.reading)
    }

    private func shouldDismissNextInputCandidates(
        for event: NSEvent
    ) -> Bool {
        guard nextInputCandidateCoordinator.hasCandidates else {
            return false
        }
        let nextInputControlKeyCodes: Set<UInt16> = [
            36, 48, 49, 53, 76, 123, 124, 125, 126
        ]
        return !nextInputControlKeyCodes.contains(event.keyCode)
    }

    private func commitSelectedNextInputBeforeNewInput(
        _ event: NSEvent,
        client sender: Any
    ) {
        guard
            shouldDismissNextInputCandidates(for: event),
            let selectedNextInput = nextInputCandidateCoordinator
                .selectedCandidate,
            event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
            let characters = event.characters,
            !characters.isEmpty
        else {
            return
        }
        commitNextInputCandidate(selectedNextInput, to: sender)
    }

    private func handleTab(_ event: NSEvent, client sender: Any) -> Bool {
        let flags = event.modifierFlags.intersection(
            [.command, .control, .option, .shift]
        )
        if flags == [.shift] {
            return true
        }
        if inputBuffer.isEmpty {
            if nextInputCandidateCoordinator.selectedIndex != nil,
               flags.isEmpty {
                return selectNextInputCandidate(offset: 1, client: sender)
            }
            if flags.isEmpty, nextInputCandidateCoordinator.hasCandidates {
                return selectNextInputCandidate(offset: 1, client: sender)
            }
            return false
        }

        guard flags.isEmpty else { return false }
        guard !currentCandidates.isEmpty else {
            // Fuzzy candidates are then the only candidates to choose
            if !fuzzyCandidateSession.isEmpty {
                return selectFuzzyCandidate(index: 0, client: sender)
            }
            return true
        }
        let nextIndex = (
            (selectedCandidateIndex ?? -1)
                + 1
                + currentCandidates.count
        ) % currentCandidates.count
        return selectCandidate(index: nextIndex, client: sender)
    }

    /// An application can give the input method a selection other than the
    /// one shown, or none: Google Docs gives white space or the text copied
    /// last. The selection is first compared with the one accessibility
    /// reads; a missing or different one is reconverted through the
    /// clipboard, which asks for its use and permissions when they are
    /// missing. Without the accessibility permission a given selection is
    /// reconverted as given
    ///
    /// With nothing selected, the candidates of the conversion just
    /// committed are opened again instead
    private func beginReconversionIfPossible(client sender: Any) -> Bool {
        // The text selected to open its candidates again is not a selection
        // of the user
        guard pendingReopening == nil, cursorRestoration == nil else { return true }
        finishClipboardReconversion()
        // A next input previewed in the text is not part of what was
        // committed; it goes before the text is compared
        if recentCommit != nil,
           nextInputCandidateCoordinator.selectedIndex != nil {
            dismissNextInputCandidates(clearMarkedTextIn: sender)
        }
        let inputMethodText = selectedText(from: sender)
        guard let application = NSWorkspace.shared.frontmostApplication,
              application.processIdentifier
                != ProcessInfo.processInfo.processIdentifier else {
            guard let inputMethodText else { return false }
            startReconversion(of: inputMethodText, client: sender)
            return true
        }
        let generation = selectionReconversionGeneration
        // A key typed meanwhile ends the check, as it ends the copy
        isReadingSelectionForReconversion = true
        let inputMethodRange = (sender as? IMKTextInput)?.selectedRange()
        SelectionBracketClipboardRoute.reconversionSource(
            inputMethodText: inputMethodText,
            inputMethodSelectionIsEmpty: inputMethodRange.map {
                $0.location != NSNotFound && $0.length == 0
            } ?? false,
            processIdentifier: application.processIdentifier
        ) { [weak self] source in
            guard let self,
                  self.selectionReconversionGeneration == generation else {
                return
            }
            self.isReadingSelectionForReconversion = false
            let client = self.activeInputClient ?? sender
            switch source {
            case let .inputMethod(text):
                // The selection changed, or typing began, while it was
                // checked
                guard self.inputBuffer.isEmpty,
                      self.reconversionOriginal == nil,
                      self.selectedText(from: client) == text else {
                    return
                }
                self.startReconversion(of: text, client: client)
            case .clipboard:
                Self.lifecycleLogger.notice(
                    "reconversion selection read through the clipboard"
                )
                self.beginClipboardReconversion(client: client)
            case .noSelection:
                guard !self.reopenRecentCommit(client: client) else { return }
                Self.lifecycleLogger.notice("reconversion not started reason=noSelection")
            case nil:
                Self.lifecycleLogger.notice("reconversion not started reason=secureText")
            }
        }
        return true
    }

    // MARK: Reconversion of the text just committed

    /// What a commit of `value` can be opened again from: the candidate
    /// selected in either panel, committed as it is for the whole input.
    /// Anything added to it, such as a space, a translation, or a
    /// calculation, whose formula is learned from results no longer kept,
    /// is left out
    private func reopenableConversion(
        committing value: String,
        remainder: String
    ) -> RecentCommit.Conversion? {
        guard remainder.isEmpty, !value.isEmpty, !inputBuffer.isEmpty,
              conversionInput == inputBuffer,
              dictionaryRegistrationSession == nil,
              !emojiWindow.isVisible,
              !isCalculationExpressionDraft,
              translationCandidateSession.selectedCandidate == nil,
              !SecureInputDetector.isEnabled else { return nil }
        var candidates = candidateSession
        if let fuzzyCandidate = fuzzyCandidateSession.selectedCandidate {
            guard value == fuzzyCandidate.storageText + fuzzySuffix else { return nil }
        } else {
            guard candidates.selectedCandidate != nil,
                  value == selectedCandidateValue else { return nil }
        }
        // The candidates before they were filtered, as the filter ends with
        // the commit
        let selected = candidates.selectedCandidate
        if candidates.restoreUnfilteredCandidates() {
            let index = selected.flatMap { candidates.candidates.firstIndex(of: $0) }
            candidates.selectedIndex = index
            candidates.clearFilterBackup()
            guard index != nil || fuzzyCandidateSession.selectedCandidate != nil else {
                return nil
            }
        }
        return RecentCommit.Conversion(
            input: inputBuffer,
            skkComposition: skkComposition,
            candidates: candidates,
            fuzzyCandidates: fuzzyCandidateSession,
            listedOriginal: listedReconversionOriginal
        )
    }

    /// The text of a commit, from asking for its selection until it is
    /// known to be marked in its place, or the cursor is back after it
    private final class PendingReopening {
        let commit: RecentCommit
        let client: any IMKTextInput
        let isFollowedBySameText: Bool
        /// Follows an activation of the same target again
        var snapshot: InputSessionSnapshot
        let request = AccessibilitySelectionRequest()
        /// Set once the selection was asked of the application
        var selection: AccessibilityTextSelection?
        /// Set once nothing is known to have been selected
        var refusal: AccessibilitySelectionRequest.Refusal?
        /// What each side read of the selection when last asked, for the log
        var accessibilityCheck: AccessibilityTextSelection.Check?
        var isSelectedInInputMethod: Bool?
        /// The document was asked to mark the text
        private(set) var isMarked = false
        /// The system asked for a commit while the text was being marked
        var isCommitRequested = false
        var isCursorRestored = false
        let start: TimeInterval
        /// Of the step under way
        private(set) var deadline: TimeInterval
        var checkCount = 0

        private static let duration: TimeInterval = 0.5

        var elapsedMilliseconds: Int {
            Int((ProcessInfo.processInfo.systemUptime - start) * 1_000)
        }

        var hasTimeLeft: Bool {
            ProcessInfo.processInfo.systemUptime < deadline
        }

        var selectionState: String {
            if let refusal { return refusal.rawValue }
            return selection == nil ? "waiting" : "made"
        }

        var checkState: String {
            let inputMethod = isSelectedInInputMethod.map { $0 ? "same" : "different" }
            return "axCheck=\(accessibilityCheck?.rawValue ?? "none") imeCheck=\(inputMethod ?? "none")"
        }

        func beginMarking() {
            isMarked = true
            beginStep()
        }

        func beginStep() {
            deadline = ProcessInfo.processInfo.systemUptime + Self.duration
        }

        init(
            commit: RecentCommit,
            client: any IMKTextInput,
            isFollowedBySameText: Bool,
            snapshot: InputSessionSnapshot
        ) {
            self.commit = commit
            self.client = client
            self.isFollowedBySameText = isFollowedBySameText
            self.snapshot = snapshot
            start = ProcessInfo.processInfo.systemUptime
            deadline = start + Self.duration
        }
    }

    /// Why the candidates were not opened again, for the log
    private enum ReopeningEnd: String {
        case key, systemCommit, secureInput, inputChanged, sessionChanged,
             deactivated, closed, reset, notSelected, selectionUnconfirmed,
             rangeNotReplaced, timeout
    }

    private static let reopeningCheckInterval: TimeInterval = 0.03

    private var canReopenRecentCommit: Bool {
        Self.activeController === self && lifecycleCoordinator.isActive
            && inputBuffer.isEmpty && reconversionOriginal == nil
            && dictionaryRegistrationSession == nil
            && !isOperationPanelOpen && !SecureInputDetector.isEnabled
    }

    /// Selects the text just committed and marks it in place of the
    /// selection, as a reconversion of selected text does, to show the
    /// candidates it was chosen from with nothing looked up or generated
    /// anew. An application need not follow a range given with the marked
    /// text, so none is given. The document is left alone unless the text
    /// is known to be where it was committed, and to be what is selected
    private func reopenRecentCommit(client sender: Any) -> Bool {
        guard let commit = recentCommit,
              let textClient = sender as? IMKTextInput,
              commit.inputRevision == inputRevision,
              canReopenRecentCommit else { return false }
        // The next input ends first, with its timers and late results, so
        // that none of them clears the text marked below
        dismissNextInputCandidates(clearMarkedTextIn: sender)
        // The application can send the next key while it is asked about the
        // text, so the state of the input is looked at after it
        guard commit.isUnchanged(in: textClient) else {
            let state = commit.diagnosticState(in: textClient)
            Self.lifecycleLogger.notice(
                "reopening not started target=\(commit.isSameInput(textClient), privacy: .public) \(state, privacy: .public)"
            )
            return false
        }
        let isFollowedBySameText = commit.isFollowedBySameText(in: textClient)
        guard recentCommit === commit,
              commit.inputRevision == inputRevision,
              canReopenRecentCommit,
              !nextInputCandidateCoordinator.hasCandidates,
              let processIdentifier = commit.processIdentifier,
              processIdentifier != ProcessInfo.processInfo.processIdentifier,
              let snapshot = currentInputSessionSnapshot() else { return false }
        let pending = PendingReopening(
            commit: commit,
            client: textClient,
            isFollowedBySameText: isFollowedBySameText,
            snapshot: snapshot
        )
        pendingReopening = pending
        // The controller is kept until the cursor is back, if it has to be
        SelectionBracketClipboardRoute.focusMonitor.selectText(
            commit.text,
            beforeCursorIn: processIdentifier,
            request: pending.request
        ) { outcome in
            self.followSelection(outcome, of: pending)
        }
        return true
    }

    private func followSelection(
        _ outcome: AccessibilitySelectionRequest.Outcome,
        of pending: PendingReopening
    ) {
        switch outcome {
        case let .notMade(refusal):
            pending.refusal = refusal
            if cursorRestoration === pending { cursorRestoration = nil }
            if pendingReopening === pending { endPendingReopening(.notSelected) }
        case let .made(selection):
            pending.selection = selection
            if pendingReopening === pending {
                confirmSelection(of: pending)
            } else {
                restoreCursor(of: pending)
            }
        }
    }

    /// Marks the text once both accessibility and the input method read
    /// exactly it selected in the same input. Either can still tell the
    /// state from before, so they are asked again for a while
    private func confirmSelection(of pending: PendingReopening) {
        guard pendingReopening === pending, let selection = pending.selection else {
            return
        }
        pending.checkCount += 1
        SelectionBracketClipboardRoute.focusMonitor.checkSelection(selection) { check in
            guard self.pendingReopening === pending else { return }
            pending.accessibilityCheck = check
            guard pending.commit.isSameInput(pending.client) else {
                self.endPendingReopening(.inputChanged)
                return
            }
            let isSelectedInInputMethod = pending.commit.isSelected(in: pending.client)
            pending.isSelectedInInputMethod = isSelectedInInputMethod
            let isConfirmed = check == .same && isSelectedInInputMethod
            // A key can be handled while the application is asked
            guard self.continuesReopening(pending) else { return }
            if isConfirmed {
                self.markRecentCommit(of: pending)
            } else if pending.hasTimeLeft {
                DispatchQueue.main.asyncAfter(
                    deadline: .now() + Self.reopeningCheckInterval
                ) {
                    self.confirmSelection(of: pending)
                }
            } else {
                self.endPendingReopening(.selectionUnconfirmed)
            }
        }
    }

    private func markRecentCommit(of pending: PendingReopening) {
        recentCommit = nil
        pending.beginMarking()
        isMarkingRecentCommit = true
        setMarkedText(pending.commit.text, in: pending.client)
        isMarkingRecentCommit = false
        guard !pending.isCommitRequested else {
            if pendingReopening === pending { endPendingReopening(.systemCommit) }
            return
        }
        settleReopening(pending, waits: true)
    }

    /// Whether the reopening is still under way with the input as it was
    /// when it began; ended here when the input is not
    private func continuesReopening(_ pending: PendingReopening) -> Bool {
        guard pendingReopening === pending else { return false }
        guard canReopenRecentCommit else {
            endPendingReopening(.inputChanged)
            return false
        }
        guard inputSession.accepts(
            pending.snapshot,
            controllerID: controllerID,
            isActive: lifecycleCoordinator.isActive
        ) else {
            endPendingReopening(.sessionChanged)
            return false
        }
        return true
    }

    /// While the text is selected and not marked, a key typed would replace
    /// it, so the key is taken and goes nowhere; Esc also ends the
    /// reopening. A key that comes before anything was selected ends it and
    /// is handled as usual
    private func holdsKeyWhileTextIsSelected(
        _ event: NSEvent,
        isReconversionKey: Bool,
        client sender: Any
    ) -> Bool {
        if SecureInputDetector.isEnabled {
            if pendingReopening?.isMarked == false {
                endPendingReopening(.secureInput)
            }
            return false
        }
        if let cursorRestoration {
            return sender as AnyObject === cursorRestoration.client as AnyObject
        }
        guard let pending = pendingReopening, !pending.isMarked else { return false }
        if isReconversionKey { return true }
        if pending.request.cancel() {
            endPendingReopening(.key)
            return false
        }
        if event.keyCode == 53 { endPendingReopening(.key) }
        return true
    }

    /// Puts the cursor back after text that was selected but not marked,
    /// only in the same input with nothing clicked since and exactly that
    /// text still selected. The selection can show late, so it is tried
    /// again for a while
    private func restoreCursor(of pending: PendingReopening) {
        guard cursorRestoration === pending, let selection = pending.selection else {
            return
        }
        guard pending.commit.isSameInput(pending.client) else {
            finishCursorRestoration(of: pending)
            return
        }
        SelectionBracketClipboardRoute.focusMonitor.restoreCursor(of: selection) { isRestored in
            guard self.cursorRestoration === pending else { return }
            if isRestored { pending.isCursorRestored = true }
            let isStillSelected = pending.client.selectedRange() == pending.commit.range
            if pending.hasTimeLeft, !pending.isCursorRestored || isStillSelected {
                DispatchQueue.main.asyncAfter(
                    deadline: .now() + Self.reopeningCheckInterval
                ) {
                    self.restoreCursor(of: pending)
                }
            } else {
                self.finishCursorRestoration(of: pending)
            }
        }
    }

    private func finishCursorRestoration(of pending: PendingReopening) {
        guard cursorRestoration === pending else { return }
        cursorRestoration = nil
        Self.lifecycleLogger.notice(
            "reopening cursor restored=\(pending.isCursorRestored, privacy: .public) elapsedMs=\(pending.elapsedMilliseconds, privacy: .public)"
        )
    }

    /// Opens the candidates once the text is marked in its place, and puts
    /// it back when it is not. An application that takes the text later
    /// tells its place later, or one from before, so it is asked again for
    /// a while unless `waits` is false
    private func settleReopening(_ pending: PendingReopening, waits: Bool) {
        guard pendingReopening === pending else { return }
        pending.checkCount += 1
        let marking = pending.commit.marking(
            in: pending.client,
            isFollowedBySameText: pending.isFollowedBySameText
        )
        guard continuesReopening(pending) else { return }
        switch marking {
        case .inPlace:
            pendingReopening = nil
            openCandidates(of: pending.commit, client: pending.client)
            let isOpen = reopenedCommit === pending.commit
            let isPanelVisible = primaryCandidatePanel.isVisible
            Self.lifecycleLogger.notice(
                "reopening settled open=\(isOpen, privacy: .public) panel=\(isPanelVisible, privacy: .public) elapsedMs=\(pending.elapsedMilliseconds, privacy: .public) checks=\(pending.checkCount, privacy: .public)"
            )
        case .unsettled where waits && pending.hasTimeLeft:
            DispatchQueue.main.asyncAfter(
                deadline: .now() + Self.reopeningCheckInterval
            ) { [weak self] in
                self?.settleReopening(pending, waits: true)
            }
        case .added:
            endPendingReopening(.rangeNotReplaced)
        case .unsettled:
            endPendingReopening(waits ? .timeout : .key)
        }
    }

    /// The same target activated again without a deactivation is a new
    /// session in number only; the text is still checked
    private func followReactivationWhileReopening(client sender: Any?) {
        guard let pendingReopening, let sender,
              sender as AnyObject === pendingReopening.client as AnyObject,
              pendingReopening.snapshot.inputRevision == inputRevision,
              pendingReopening.commit.isSameInput(pendingReopening.client),
              let snapshot = currentInputSessionSnapshot() else { return }
        pendingReopening.snapshot = snapshot
    }

    /// Leaves the committed text in the document once: a second one the
    /// application added is removed, and otherwise the text goes over
    /// itself, which ends its marking. Neither is learned or recorded.
    /// Before it was marked nothing was written, and only the cursor goes
    /// back
    private func endPendingReopening(_ reason: ReopeningEnd) {
        guard let pending = pendingReopening else { return }
        pendingReopening = nil
        let commit = pending.commit
        // Keys are held from here until the cursor is back
        let restoresCursor = !pending.isMarked && pending.refusal == nil
            && !pending.request.cancel()
        if restoresCursor { cursorRestoration = pending }
        let state = commit.diagnosticState(in: pending.client)
        Self.lifecycleLogger.notice(
            "reopening ended reason=\(reason.rawValue, privacy: .public) selection=\(pending.selectionState, privacy: .public) \(pending.checkState, privacy: .public) wroteMark=\(pending.isMarked, privacy: .public) \(state, privacy: .public) elapsedMs=\(pending.elapsedMilliseconds, privacy: .public) checks=\(pending.checkCount, privacy: .public)"
        )
        guard pending.isMarked else {
            if restoresCursor {
                pending.beginStep()
                restoreCursor(of: pending)
            }
            return
        }
        if case .added = commit.marking(
            in: pending.client,
            isFollowedBySameText: pending.isFollowedBySameText
        ) {
            // Goes over the text marked now, which is the one added
            setMarkedText("", in: pending.client)
            return
        }
        if let range = commit.rangeToPutBack(in: pending.client) {
            putBack(commit, over: range, in: pending.client)
        }
    }

    private func putBack(
        _ commit: RecentCommit,
        over range: NSRange,
        in textClient: any IMKTextInput
    ) {
        isInsertingCommittedText = true
        textClient.insertText(commit.text, replacementRange: range)
        isInsertingCommittedText = false
    }

    /// From here it is a reconversion: a candidate replaces the text, and
    /// Esc, focus moving away and the end of the session put it back
    private func openCandidates(of commit: RecentCommit, client sender: Any) {
        let conversion = commit.conversion
        reconversionOriginal = commit.text
        reopenedCommit = commit
        listedReconversionOriginal = conversion.listedOriginal
        replaceInputBuffer(conversion.input, cursorPosition: conversion.input.count)
        skkComposition = conversion.skkComposition
        candidateSession = conversion.candidates
        fuzzyCandidateSession = conversion.fuzzyCandidates
        updateCandidateDeletionShortcutCapture()
        showReopenedCandidates(client: sender)
    }

    /// The range a candidate, or the text put back, replaces while the
    /// candidates of a commit are open again: the marked text, or the place
    /// it was emptied from, as by a dictionary registration. Nil when the
    /// application has ended the marking itself, as the text would then be
    /// added to the one in the document
    private func replacementRange(
        of commit: RecentCommit,
        in textClient: any IMKTextInput
    ) -> NSRange? {
        RecentCommit.markedRange(in: textClient)
            ?? (commit.isRemoved(in: textClient)
                ? NSRange(location: commit.range.location, length: 0) : nil)
    }

    /// Ends the candidates opened again without touching the document
    private func abandonReopenedCommit() {
        Self.lifecycleLogger.notice("reopened candidates ended reason=notMarked")
        cancelInputCandidateSearches()
        cancelCandidateTranslation()
        clearInputBuffer()
        reconversionOriginal = nil
        dictionaryRegistrationSession = nil
        clearCandidateState(includingFuzzy: true)
        hideConversionPanels()
        previewWindow.hide()
        nextInputCandidateCoordinator.breakSequence()
    }

    /// The panels as they are for the candidate selected; the text is
    /// marked already
    private func showReopenedCandidates(client sender: Any) {
        // The next key can be handled while the place of the panel is asked
        let snapshot = currentInputSessionSnapshot()
        let selectedIndex = selectedCandidateIndex
        let selectedFuzzyIndex = selectedFuzzyCandidateIndex
        showPrimaryCandidatePanel(client: sender)
        guard snapshot == currentInputSessionSnapshot(), reopenedCommit != nil,
              selectedIndex == selectedCandidateIndex,
              selectedFuzzyIndex == selectedFuzzyCandidateIndex else { return }
        if let index = selectedFuzzyCandidateIndex,
           let candidate = fuzzyCandidateSession.selectedCandidate {
            primaryCandidatePanel.clearSelection()
            showFuzzyCandidatePage(selectedIndex: index, client: sender)
            showPreview(for: candidate.storageText)
            updateTranslationCandidates(
                for: candidate.storageText,
                sources: [.fuzzyCandidate],
                destination: .fuzzy(reading: candidate.reading)
            )
        } else if let candidate = candidateSession.selectedCandidate {
            showPreview(for: candidate.storageText)
            updateTranslationCandidates(
                for: candidate.commitText,
                sources: candidate.sources,
                languageIdentifier: candidate.languageIdentifier,
                destination: .standard
            )
        }
    }

    /// A date or time is offered in its other formats, and any other text
    /// goes on to its readings. The document is not touched while the
    /// formats are made, and only the same selection is reconverted then
    private func startReconversion(of text: String, client sender: Any) {
        guard JavaScriptExtensionClient.canBeDateTime(text) else {
            _ = beginReconversion(of: text, client: sender)
            return
        }
        let range = (sender as? IMKTextInput)?.selectedRange()
        readDateTime(in: text) { [weak self] isCurrent, dateTime in
            guard isCurrent, let self else { return }
            let client = self.activeInputClient ?? sender
            guard self.inputBuffer.isEmpty,
                  self.reconversionOriginal == nil,
                  (client as? IMKTextInput)?.selectedRange() == range,
                  self.selectedText(from: client) == text else { return }
            if let dateTime {
                self.beginDateTimeReconversion(
                    dateTime,
                    original: text,
                    client: client
                )
            } else {
                _ = self.beginReconversion(of: text, client: client)
            }
        }
    }

    /// Reads selected text as a date or time; `isCurrent` is false when what
    /// ends reading the selection, such as a key, came before the answer
    private func readDateTime(
        in text: String,
        completion: @escaping (
            _ isCurrent: Bool,
            _ dateTime: JavaScriptExtensionClient.DateTimeReconversion?
        ) -> Void
    ) {
        guard !SecureInputDetector.isEnabled,
              let snapshot = currentInputSessionSnapshot() else {
            completion(false, nil)
            return
        }
        let generation = selectionReconversionGeneration
        isReadingSelectionForReconversion = true
        Task { @MainActor [weak self] in
            let dateTime = await Self.javaScriptExtensionClient
                .dateTimeReconversion(of: text)
            guard let self,
                  self.selectionReconversionGeneration == generation else {
                completion(false, nil)
                return
            }
            self.isReadingSelectionForReconversion = false
            let isCurrent = !SecureInputDetector.isEnabled
                && self.acceptsAsyncResult(
                    snapshot,
                    source: "dateTimeReconversion",
                    sender: self.client()
                )
            completion(isCurrent, isCurrent ? dateTime : nil)
        }
    }

    /// Ordered and learned as the formats of the same value typed are, and
    /// those of a range as in the calendar and on the time rail: by the
    /// fixed ID of the format, without the value. The selected text is not
    /// among them
    private func dateTimeReconversionCandidates(
        for dateTime: JavaScriptExtensionClient.DateTimeReconversion
    ) -> [Candidate] {
        let formats = dateTime.formats
        guard let input = dateTime.input else {
            return CandidateRecencyOrderer.orderedIndices(
                formats.map { $0.preferenceID ?? "" },
                ranks: Self.diagnosticConfiguration.enables(.learning)
                    ? candidateSelectionHistoryStore.snapshot.ranks
                    : [:]
            ).map { index in
                Candidate(
                    storageText: formats[index].value,
                    source: .dateTime,
                    attributes: [.replacesWholeConversionUnit],
                    contextualMetadata: formats[index].preferenceID.map {
                        [Candidate.dynamicPreferenceIDMetadataKey: $0]
                    } ?? [:]
                )
            }
        }
        return CandidateRecencyOrderer.ordered(
            formats.map(\.value),
            ranks: candidateSelectionRanks(for: input)
        ).map {
            Candidate(
                storageText: $0,
                source: .javaScriptExtension,
                reading: input
            )
        }
    }

    /// The candidates are the formats of a selected range, also when they
    /// are opened again; no ordinary conversion gives these IDs
    private var isReconvertingRange: Bool {
        guard reconversionOriginal != nil else { return false }
        let candidates = candidateSession.unfilteredCandidates
            ?? currentCandidateModels
        return candidates.contains {
            guard let id = $0.dynamicPreferenceID else { return false }
            return id.hasPrefix("dynamic_calendar:range:")
                || id.hasPrefix("time_ui:range:")
        }
    }

    /// The text of a range was not typed, so it is not edited, converted or
    /// committed as an input is, which would learn it and give it to the
    /// user's extensions: the keys doing so put it back. Nil goes on with
    /// the key
    private func handleRangeReconversionKey(
        _ event: NSEvent,
        client sender: Any
    ) -> Bool? {
        if isDictionaryRegistrationShortcut(event) {
            NSSound.beep()
            return true
        }
        let hasSelection = selectedCandidateIndex != nil
            || translationCandidateSession.selectedCandidate != nil
        switch InputKey(keyCode: event.keyCode) {
        case .delete, .inputFormFunction:
            restoreReconversionOriginal(client: sender)
            return true
        case .returnKey, .space:
            guard !hasSelection else { return nil }
            restoreReconversionOriginal(client: sender)
            return true
        case .other:
            if !hasSelection { restoreReconversionOriginal(client: sender) }
            return nil
        case .tab, .leftArrow, .rightArrow, .downArrow, .upArrow, .escape:
            return nil
        }
    }

    private func beginDateTimeReconversion(
        _ dateTime: JavaScriptExtensionClient.DateTimeReconversion,
        original: String,
        client sender: Any
    ) {
        let candidates = dateTimeReconversionCandidates(for: dateTime)
        guard !candidates.isEmpty else { return }
        dismissNextInputCandidates(clearMarkedTextIn: nil)
        reconversionOriginal = original
        beginReconversionCandidates(
            of: original,
            for: dateTime.input ?? original,
            client: sender
        )
        replaceCurrentCandidates(with: candidates)
        _ = selectCandidate(index: 0, client: sender)
    }

    /// Every reconversion marked in the document begins its candidates
    /// here: the text stays marked as it was, and is the first of the
    /// candidates then made for the input, to be selected first
    private func beginReconversionCandidates(
        of original: String,
        for input: String,
        client sender: Any
    ) {
        listedReconversionOriginal = .init(text: original, input: input)
        replaceInputBuffer(input, cursorPosition: input.count)
        selectedCandidateIndex = nil
        setMarkedText(original, in: sender)
    }

    private func beginReconversion(of candidate: String, client sender: Any) -> Bool {
        let start = ReconversionReadingChoice.start(
            readings: reconversionReadings(for: candidate)
        )
        guard start != .none else { return false }

        // Next input candidates shown before do not stay over the
        // reconversion
        dismissNextInputCandidates(clearMarkedTextIn: nil)
        reconversionOriginal = candidate
        switch start {
        case .none:
            return false
        case let .reconvert(reading):
            return reconvert(candidate, reading: reading, client: sender)
        case let .choose(choice):
            beginReconversionReadingChoice(choice, original: candidate, client: sender)
            return true
        }
    }

    /// Converts the input chosen for the reconverted text, which stays
    /// marked in place of the selection until a candidate is committed
    private func reconvert(
        _ original: String,
        reading: String,
        client sender: Any
    ) -> Bool {
        beginReconversionCandidates(of: original, for: reading, client: sender)
        refreshCandidates(client: sender)
        guard !currentCandidates.isEmpty else {
            restoreReconversionOriginal(client: sender)
            return true
        }
        return selectCandidate(index: 0, client: sender)
    }

    private func reconversionReadings(for candidate: String) -> [String] {
        // A kana-only text is its own reading, offered first; dictionary
        // readings follow, then those restored for an inflected verb or
        // adjective or a noun joined to an ending, and duplicates are
        // removed by the choice
        let direct = ReconversionReadingChoice.kanaReading(of: candidate)
            .map { [$0] } ?? []
        let source = makeStandardConversionCandidateSource()
        let inflected = Self.sharedInflectedFormReadingResolver.readings(
            for: candidate,
            nounReadings: dictionaryRuntime.readings(for:),
            generatedTexts: source.generatedInflectionTexts(for:)
        )
        return direct + dictionaryRuntime.readings(for: candidate) + inflected
    }

    // MARK: Reconversion input choice

    /// Text is marked in the document: what is typed, or the reconverted
    /// text while its input is chosen
    private var hasMarkedComposition: Bool {
        !inputBuffer.isEmpty || reconversionReadingChoice != nil
            || pendingReopening?.isMarked == true
    }

    /// The selected text is marked as it is, so Esc, focus moving away and
    /// the end of the session put it back as any reconversion does, and
    /// the typed inputs are offered in the candidate panel; nothing is
    /// converted or learned until one is chosen
    private func beginReconversionReadingChoice(
        _ choice: ReconversionReadingChoice,
        original: String,
        client sender: Any
    ) {
        reconversionReadingChoice = choice
        setMarkedText(original, in: sender)
        showReconversionReadingChoice(client: sender)
    }

    private func showReconversionReadingChoice(client sender: Any) {
        guard let choice = reconversionReadingChoice else { return }
        let pageRange = LinearCandidateNavigator.pageRange(
            containing: choice.selectedIndex,
            pageSize: Self.maximumCandidateCount,
            candidateCount: choice.readings.count
        )
        primaryCandidatePanel.show(
            candidates: Array(choice.readings[pageRange]),
            selectedIndex: choice.selectedIndex - pageRange.lowerBound,
            near: inputLocation(for: sender),
            // A click chooses the input clicked
            onRowClick: { [weak self] row in
                guard let self, let client = self.currentInputClient,
                      self.reconversionReadingChoice?.readings == choice.readings,
                      self.reconversionReadingChoice?.select(
                        pageRange.lowerBound + row
                      ) == true else { return }
                self.applyReconversionReadingChoice(client: client)
            },
            onPageScroll: { [weak self] offset in
                guard let self, let client = self.currentInputClient,
                      let current = self.reconversionReadingChoice,
                      let index = Self.indexTurningPage(
                        from: current.selectedIndex,
                        by: offset,
                        count: current.readings.count
                      ),
                      self.reconversionReadingChoice?.select(index) == true
                else { return }
                self.showReconversionReadingChoice(client: client)
            }
        )
    }

    /// The input target clicks and scrolls on the panels act on
    private var currentInputClient: Any? {
        activeInputClient ?? (client() as Any?)
    }

    /// The candidate a scroll moves the selection to, on the page before or
    /// after; nil at either end
    private static func indexTurningPage(
        from index: Int?,
        by offset: Int,
        count: Int
    ) -> Int? {
        LinearCandidateNavigator.index(
            turningPageFrom: index,
            by: offset,
            pageSize: maximumCandidateCount,
            candidateCount: count
        )
    }

    /// Only the keys choosing an input act; Esc puts the text back, and a
    /// shortcut of the application does so before the application acts
    private func handleReconversionReadingKey(
        _ event: NSEvent,
        client sender: Any
    ) -> Bool {
        if event.modifierFlags.contains(.command) {
            restoreReconversionOriginal(client: sender)
            return false
        }
        let shift = event.modifierFlags.contains(.shift)
        switch event.keyCode {
        case 48:
            reconversionReadingChoice?.move(by: shift ? -1 : 1)
        case 124, 125:
            reconversionReadingChoice?.move(by: 1)
        case 123, 126:
            reconversionReadingChoice?.move(by: -1)
        case 36, 76:
            applyReconversionReadingChoice(client: sender)
            return true
        case 53:
            restoreReconversionOriginal(client: sender)
            return true
        default:
            return true
        }
        showReconversionReadingChoice(client: sender)
        return true
    }

    private func applyReconversionReadingChoice(client sender: Any) {
        guard let reading = reconversionReadingChoice?.selectedReading,
              let original = reconversionOriginal else {
            return
        }
        finishReconversionReadingChoice()
        _ = reconvert(original, reading: reading, client: sender)
    }

    /// Ends the choice however the reconversion goes on or ends
    private func finishReconversionReadingChoice() {
        guard reconversionReadingChoice != nil else { return }
        reconversionReadingChoice = nil
        primaryCandidatePanel.hide()
    }

    // MARK: Reconversion through the clipboard

    /// The selection copied for a reconversion, its input while one is
    /// chosen, and then its candidates
    private final class ClipboardReconversion {
        let route: SelectionBracketClipboardRoute
        let original: String
        var readingChoice: ReconversionReadingChoice?
        var reading = ""
        var candidates: [Candidate] = []
        var selectedIndex = 0

        init(route: SelectionBracketClipboardRoute, original: String) {
            self.route = route
            self.original = original
        }
    }

    /// The controller whose reconversion the captured keys operate
    private static weak var clipboardReconversionController: InputController?

    /// Copies the selection to read it; the clipboard is put back before
    /// the candidates are shown. The document is not touched until a
    /// candidate is committed
    private func beginClipboardReconversion(client sender: Any) {
        guard inputBuffer.isEmpty,
              reconversionOriginal == nil,
              dictionaryRegistrationSession == nil,
              sender is IMKTextInput,
              !SecureInputDetector.isEnabled,
              let application = NSWorkspace.shared.frontmostApplication,
              application.processIdentifier
                != ProcessInfo.processInfo.processIdentifier else {
            NSSound.beep()
            return
        }
        let readiness = SelectionBracketClipboardRoute.readiness(
            for: .reconversion,
            settings: Self.featureSettings
        )
        guard readiness == .ready else {
            // Shown once the key has been handled
            DispatchQueue.main.async {
                SelectionBracketClipboardRoute.explain(
                    readiness,
                    for: .reconversion,
                    settings: Self.featureSettings
                )
            }
            return
        }
        selectionReconversionGeneration &+= 1
        let generation = selectionReconversionGeneration
        isReadingSelectionForReconversion = true
        SelectionBracketClipboardRoute.begin(
            purpose: .reconversion,
            processIdentifier: application.processIdentifier,
            isCurrent: { [weak self] in
                self?.selectionReconversionGeneration == generation
            }
        ) { [weak self] result in
            guard let self,
                  self.selectionReconversionGeneration == generation else {
                if case let .success(route) = result { route.cancel() }
                return
            }
            self.isReadingSelectionForReconversion = false
            switch result {
            case let .failure(failure):
                Self.lifecycleLogger.notice(
                    "clipboard reconversion not started reason=\(String(describing: failure), privacy: .public)"
                )
                NSSound.beep()
            case let .success(route):
                self.showClipboardReconversion(
                    route,
                    client: self.activeInputClient ?? sender
                )
            }
        }
    }

    /// A date or time is read first, as in a reconversion marked in the
    /// document
    private func showClipboardReconversion(
        _ route: SelectionBracketClipboardRoute,
        client sender: Any
    ) {
        let original = route.selectedText
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard JavaScriptExtensionClient.canBeDateTime(original) else {
            showClipboardReconversion(
                route,
                original: original,
                dateTime: nil,
                client: sender
            )
            return
        }
        // A click ends the route while the text is read too
        route.onCancelledByClick = { [weak self] in
            self?.finishClipboardReconversion()
        }
        readDateTime(in: original) { [weak self] isCurrent, dateTime in
            guard isCurrent, let self else {
                route.cancel()
                return
            }
            self.showClipboardReconversion(
                route,
                original: original,
                dateTime: dateTime,
                client: self.activeInputClient ?? sender
            )
        }
    }

    /// Offers the formats of a date or time, the inputs of any other copied
    /// text, or its candidates when it has one input, in the candidate panel
    /// with its keys taken
    private func showClipboardReconversion(
        _ route: SelectionBracketClipboardRoute,
        original: String,
        dateTime: JavaScriptExtensionClient.DateTimeReconversion?,
        client sender: Any
    ) {
        let dateTimeCandidates = dateTime.map {
            dateTimeReconversionCandidates(for: $0)
        } ?? []
        // A selection over several lines is not one word to reconvert
        let readings = dateTime != nil || original.contains(where: \.isNewline)
            ? []
            : reconversionReadings(for: original)
        let start = ReconversionReadingChoice.start(readings: readings)
        guard start != .none || !dateTimeCandidates.isEmpty,
              inputBuffer.isEmpty,
              reconversionOriginal == nil else {
            route.cancel()
            NSSound.beep()
            return
        }
        dismissNextInputCandidates(clearMarkedTextIn: sender)
        finishSelectionBracketChoice()
        // A bracket panel another controller opened takes the same keys
        if let owner = Self.selectionBracketController, owner !== self {
            owner.finishSelectionBracketChoice()
        }
        finishInputHistory()
        // The emoji, bookmark and map panels take the same keys while shown
        if emojiWindow.isVisible {
            toggleEmojiWindow(client: sender)
        }
        clearBookmarkSearch()
        clearMapSearch()
        guard PanelKeyCapture.clipboardReconversion.begin() else {
            route.cancel()
            NSSound.beep()
            return
        }
        let session = ClipboardReconversion(route: route, original: original)
        clipboardReconversion = session
        Self.clipboardReconversionController = self
        route.onCancelledByClick = { [weak self] in
            self?.finishClipboardReconversion()
        }
        clipboardReconversionPreview.start(route: route, text: route.selectedText)
        if let dateTime {
            showClipboardReconversionCandidates(
                dateTimeCandidates,
                for: dateTime.input ?? original,
                client: sender
            )
            return
        }
        switch start {
        case .none:
            finishClipboardReconversion()
        case let .reconvert(reading):
            showClipboardReconversionCandidates(
                clipboardReconversionCandidates(for: reading),
                for: reading,
                client: sender
            )
        case let .choose(choice):
            session.readingChoice = choice
            showClipboardReconversionPanel(client: sender)
        }
    }

    /// The candidates converted from the input as a reconversion marked in
    /// the document would offer them after the text itself
    private func clipboardReconversionCandidates(for reading: String) -> [Candidate] {
        reloadUserDictionaryFromDiskIfNeeded()
        let candidates = makeStandardConversionCandidateSource().candidates(for: .init(
            input: reading,
            conversionReading: reading,
            englishCandidates: englishCompletions(for: reading),
            japaneseEnglishCandidates: Self.japaneseEnglishDictionary.words(for: reading),
            selectionHistory: candidateSelectionHistoryStore.snapshot,
            learningEnabled: Self.diagnosticConfiguration.enables(.learning)
        ))
        return EmojiSearchCandidateFilter.withoutEmoji(candidates)
    }

    private func showClipboardReconversionCandidates(
        _ candidates: [Candidate],
        for reading: String,
        client sender: Any
    ) {
        guard let session = clipboardReconversion else { return }
        guard !candidates.isEmpty else {
            finishClipboardReconversion()
            NSSound.beep()
            return
        }
        session.readingChoice = nil
        session.reading = reading
        session.candidates = Candidate.listing(
            reconversionOriginal: session.original,
            firstIn: candidates
        )
        session.selectedIndex = 0
        showClipboardReconversionPanel(client: sender)
    }

    /// A page of the inputs or candidates holding the selected one
    private func showClipboardReconversionPanel(client sender: Any) {
        guard let session = clipboardReconversion else { return }
        let labels: [String]
        let selectedIndex: Int
        if let choice = session.readingChoice {
            labels = choice.readings
            selectedIndex = choice.selectedIndex
        } else {
            labels = session.candidates.map(\.displayText)
            selectedIndex = session.selectedIndex
        }
        let pageRange = LinearCandidateNavigator.pageRange(
            containing: selectedIndex,
            pageSize: Self.maximumCandidateCount,
            candidateCount: labels.count
        )
        primaryCandidatePanel.show(
            candidates: Array(labels[pageRange]),
            selectedIndex: selectedIndex - pageRange.lowerBound,
            near: inputLocation(for: sender),
            onRowClick: { [weak self, weak session] row in
                self?.operateClipboardReconversion(
                    session,
                    at: pageRange.lowerBound + row,
                    showing: labels,
                    applies: true
                )
            },
            onPageScroll: { [weak self, weak session] offset in
                guard let index = Self.indexTurningPage(
                    from: selectedIndex,
                    by: offset,
                    count: labels.count
                ) else { return }
                self?.operateClipboardReconversion(
                    session,
                    at: index,
                    showing: labels,
                    applies: false
                )
            }
        )
        // Not while an input is chosen, which is not what is committed
        clipboardReconversionPreview.show(
            candidate: session.readingChoice == nil
                && session.candidates.indices.contains(session.selectedIndex)
                ? session.candidates[session.selectedIndex].commitText
                : nil
        )
    }

    /// Selects the input or candidate clicked or scrolled to in the list
    /// still shown, and goes on with it as Return does when `applies`
    private func operateClipboardReconversion(
        _ session: ClipboardReconversion?,
        at index: Int,
        showing labels: [String],
        applies: Bool
    ) {
        guard let session, session === clipboardReconversion,
              let client = currentInputClient else { return }
        if session.readingChoice != nil {
            guard session.readingChoice?.readings == labels,
                  session.readingChoice?.select(index) == true else { return }
        } else {
            guard session.candidates.map(\.displayText) == labels,
                  labels.indices.contains(index) else { return }
            session.selectedIndex = index
        }
        if applies {
            handleClipboardReconversionCommand(.apply, client: client)
        } else {
            showClipboardReconversionPanel(client: client)
        }
    }

    /// Keys taken as hot keys reach here instead of the application
    static func handleClipboardReconversionCommand(_ key: PanelKeyCommand) {
        guard let controller = clipboardReconversionController,
              controller.clipboardReconversion != nil,
              let client = controller.activeInputClient
                ?? (controller.client() as Any?) else {
            PanelKeyCapture.clipboardReconversion.end()
            return
        }
        controller.handleClipboardReconversionCommand(key, client: client)
    }

    private func handleClipboardReconversionCommand(
        _ key: PanelKeyCommand,
        client sender: Any
    ) {
        guard let session = clipboardReconversion else { return }
        let offset: Int
        switch key {
        case .previous, .left, .backTab:
            offset = -1
        case .next, .right, .tab:
            offset = 1
        case .apply:
            if let reading = session.readingChoice?.selectedReading {
                showClipboardReconversionCandidates(
                    clipboardReconversionCandidates(for: reading),
                    for: reading,
                    client: sender
                )
            } else {
                commitClipboardReconversion()
            }
            return
        case .cancel:
            finishClipboardReconversion()
            return
        case .deleteBackward:
            return
        }
        if session.readingChoice != nil {
            session.readingChoice?.move(by: offset)
        } else if !session.candidates.isEmpty {
            let count = session.candidates.count
            session.selectedIndex = (session.selectedIndex + offset + count) % count
        }
        showClipboardReconversionPanel(client: sender)
    }

    /// The panel's keys that reach here rather than the hot keys are
    /// handled the same way; the shortcut again is taken, and any other key
    /// ends the reconversion, leaving the document as it was, and is
    /// handled as usual
    private func handleClipboardReconversionKey(
        _ event: NSEvent,
        client sender: Any
    ) -> Bool? {
        let shift = event.modifierFlags.contains(.shift)
        let command: PanelKeyCommand? = switch event.keyCode {
        case 123, 126: .previous
        case 124, 125: .next
        case 48, 49: shift ? .previous : .next
        case 36, 76: .apply
        case 53: .cancel
        default: nil
        }
        if let command,
           event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
            handleClipboardReconversionCommand(command, client: sender)
            return true
        }
        if MyIMFeatureShortcut.reconversion.shortcut.matches(event) {
            return true
        }
        finishClipboardReconversion()
        return nil
    }

    /// Pastes the candidate over the selection once the same selection is
    /// copied again in the same place; it is learned as a reconverted
    /// candidate is, only once the application has read what was pasted.
    /// The same text as selected is not pasted, and is learned only where
    /// it was generated
    private func commitClipboardReconversion() {
        guard let session = clipboardReconversion,
              session.candidates.indices.contains(session.selectedIndex) else {
            return
        }
        let candidate = session.candidates[session.selectedIndex]
        let value = candidate.commitText
        let reading = CandidateSelectionReading.resolve(
            conversionReading: session.reading,
            originalInput: session.reading
        )
        let route = session.route
        finishClipboardReconversion(cancelsRoute: false)
        let learn = { [weak self] in
            guard let self else { return }
            self.recordCandidateSelectionForCurrentInput(candidate, reading: reading)
            if !candidate.isKeptReconversionOriginal,
               !SecureInputDetector.isEnabled, !self.isTypingInGoogleMaps {
                Self.inputHistory.record(text: value)
            }
            // A reconversion replaces text already in the document, so no
            // next input is offered or learned after it
            self.nextInputCandidateCoordinator.breakSequence()
        }
        guard !value.utf16.elementsEqual(session.original.utf16) else {
            route.cancel()
            learn()
            return
        }
        route.apply(.replace(value)) { result in
            switch result {
            case .success:
                learn()
            case let .failure(failure):
                Self.lifecycleLogger.notice(
                    "clipboard reconversion not applied reason=\(String(describing: failure), privacy: .public)"
                )
                NSSound.beep()
            }
        }
    }

    /// Every way the reconversion ends releases the captured keys, and a
    /// copy still under way ends too; the document is left as it was
    private func finishClipboardReconversion(cancelsRoute: Bool = true) {
        selectionReconversionGeneration &+= 1
        isReadingSelectionForReconversion = false
        guard let session = clipboardReconversion else { return }
        clipboardReconversion = nil
        clipboardReconversionPreview.stop()
        if cancelsRoute {
            session.route.cancel()
        }
        PanelKeyCapture.clipboardReconversion.end()
        if Self.clipboardReconversionController === self {
            Self.clipboardReconversionController = nil
        }
        primaryCandidatePanel.hide()
    }

    /// Ends a reconversion through the clipboard whichever controller
    /// started it, so its keys are not still taken when the bracket panel
    /// takes the same keys
    private func finishClipboardReconversionOfAnyController() {
        finishClipboardReconversion()
        if let owner = Self.clipboardReconversionController, owner !== self {
            owner.finishClipboardReconversion()
        }
        PanelKeyCapture.clipboardReconversion.end()
    }

    private func selectedText(from sender: Any) -> String? {
        guard let textClient = sender as? IMKTextInput else { return nil }
        let range = textClient.selectedRange()
        guard range.location != NSNotFound, range.length > 0,
              let value = textClient.attributedSubstring(from: range)?.string,
              !value.isEmpty else {
            return nil
        }
        return value
    }

    /// The selected range and text when nothing is being composed; the
    /// document is left alone otherwise, and when the selection is white
    /// space alone, as Google Docs reports any selection
    private func bracketableSelection(
        in sender: Any
    ) -> (range: NSRange, text: NSAttributedString)? {
        guard inputBuffer.isEmpty,
              dictionaryRegistrationSession == nil,
              let textClient = sender as? IMKTextInput else { return nil }
        let range = textClient.selectedRange()
        guard range.location != NSNotFound, range.length > 0,
              let text = textClient.attributedSubstring(from: range),
              SelectionBracketWrapper.canWrap(text.string) else {
            return nil
        }
        return (range, text)
    }

    /// Replaces the selection with itself in brackets in one insertion, so
    /// the application undoes it as one step. It is not a commit: nothing is
    /// learned, and next input or closing bracket candidates are not shown
    private func wrapSelection(
        for choice: SelectionBracketChoice,
        in pair: SelectionBracketPair,
        client sender: Any
    ) -> Bool {
        guard let textClient = sender as? IMKTextInput,
              let selection = bracketableSelection(in: sender),
              choice.appliesTo(
                applicationIdentifier: Self.frontmostApplicationIdentifier,
                range: selection.range,
                text: selection.text.string
              ),
              let wrapped = SelectionBracketWrapper.wrapped(
                selection.text,
                in: pair
              ) else {
            return false
        }
        let expectedRange = SelectionBracketWrapper.expectedCaretRange(
            afterReplacing: selection.range,
            wrappedLength: wrapped.length
        )
        isInsertingCommittedText = true
        textClient.insertText(
            wrapped,
            replacementRange: SelectionBracketWrapper
                .currentSelectionReplacementRange
        )
        isInsertingCommittedText = false
        let selectedRange = textClient.selectedRange()
        let markedRange = textClient.markedRange()
        if selectedRange != expectedRange
            || (markedRange.location != NSNotFound && markedRange.length > 0) {
            let application = textClient.bundleIdentifier() ?? "unknown"
            Self.lifecycleLogger.notice(
                "selection bracket post-insert app=\(application, privacy: .public) expected=\(NSStringFromRange(expectedRange), privacy: .public) selected=\(NSStringFromRange(selectedRange), privacy: .public) marked=\(NSStringFromRange(markedRange), privacy: .public)"
            )
        }
        return true
    }

    private static func isClipboardCommand(_ event: NSEvent) -> Bool {
        (event.keyCode == 8 || event.keyCode == 9)
            && event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command
    }

    private static var frontmostApplicationIdentifier: String? {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    }

    /// The controller whose bracket panel the captured keys operate
    private static weak var selectionBracketController: InputController?

    private func beginSelectionBracketChoice(
        client sender: Any,
        checkedText: String? = nil
    ) {
        dismissNextInputCandidates(clearMarkedTextIn: sender)
        finishSelectionBracketChoice()
        finishClipboardReconversionOfAnyController()
        finishInputHistory()
        guard let selection = bracketableSelection(in: sender) else {
            beginSelectionBracketClipboardChoice(client: sender)
            return
        }
        guard let checkedText else {
            checkSelectionBracketSelection(selection.text.string, client: sender)
            return
        }
        // The selection changed while it was checked
        guard checkedText == selection.text.string else {
            NSSound.beep()
            return
        }
        // The emoji and bookmark panels take the same keys while shown
        if emojiWindow.isVisible {
            toggleEmojiWindow(client: sender)
        }
        clearBookmarkSearch()
        clearMapSearch()
        guard PanelKeyCapture.selectionBracket.begin() else {
            NSSound.beep()
            return
        }
        selectionBracketChoice = SelectionBracketChoice(
            applicationIdentifier: Self.frontmostApplicationIdentifier,
            selectedRange: selection.range,
            selectedText: selection.text.string,
            pairs: SelectionBracketPreference().orderedPairs
        )
        Self.selectionBracketController = self
        showSelectionBracketChoice(client: sender)
    }

    /// An application can give the input method a selection other than the
    /// one shown: Google Docs gives the text copied last, or the text
    /// without its formatting. The selection is first compared with the one
    /// accessibility reads; a different one is never wrapped as given but
    /// left to the clipboard route, which asks for its use and permissions
    /// when they are missing. Without the accessibility permission nothing
    /// can be compared, and the selection is wrapped as given
    private func checkSelectionBracketSelection(_ text: String, client sender: Any) {
        guard !SecureInputDetector.isEnabled,
              let application = NSWorkspace.shared.frontmostApplication,
              application.processIdentifier
                != ProcessInfo.processInfo.processIdentifier else {
            beginSelectionBracketChoice(client: sender, checkedText: text)
            return
        }
        selectionBracketClipboardGeneration &+= 1
        let generation = selectionBracketClipboardGeneration
        // A key typed meanwhile ends the check, as it ends the copy
        isCopyingSelectionForBrackets = true
        SelectionBracketClipboardRoute.selectionDiffers(
            from: text,
            processIdentifier: application.processIdentifier
        ) { [weak self] differs in
            guard let self,
                  self.selectionBracketClipboardGeneration == generation else {
                return
            }
            self.isCopyingSelectionForBrackets = false
            let client = self.activeInputClient ?? sender
            if differs {
                Self.lifecycleLogger.notice(
                    "selection bracket selection differs from accessibility"
                )
                self.beginSelectionBracketClipboardChoice(client: client)
            } else {
                self.beginSelectionBracketChoice(client: client, checkedText: text)
            }
        }
    }

    /// Closes the panels that take the same keys, and takes the keys, as
    /// the panel opened from a selection read from the application does
    private func prepareSelectionBracketPanel(client sender: Any) -> Bool {
        finishClipboardReconversionOfAnyController()
        if emojiWindow.isVisible {
            toggleEmojiWindow(client: sender)
        }
        clearBookmarkSearch()
        clearMapSearch()
        return PanelKeyCapture.selectionBracket.begin()
    }

    /// For an application that does not give the selected text, such as
    /// Google Docs, copies the selection to check it and opens the same
    /// panel. Nothing is typed, the input method can type into the
    /// application, and the use and permissions of the route are settled
    private func beginSelectionBracketClipboardChoice(client sender: Any) {
        guard inputBuffer.isEmpty,
              dictionaryRegistrationSession == nil,
              sender is IMKTextInput,
              !SecureInputDetector.isEnabled,
              let application = NSWorkspace.shared.frontmostApplication,
              application.processIdentifier
                != ProcessInfo.processInfo.processIdentifier else {
            NSSound.beep()
            return
        }
        let readiness = SelectionBracketClipboardRoute.readiness(
            for: .bracket,
            settings: Self.featureSettings
        )
        guard readiness == .ready else {
            // Shown once the key has been handled
            DispatchQueue.main.async {
                SelectionBracketClipboardRoute.explain(
                    readiness,
                    for: .bracket,
                    settings: Self.featureSettings
                )
            }
            return
        }
        selectionBracketClipboardGeneration &+= 1
        let generation = selectionBracketClipboardGeneration
        isCopyingSelectionForBrackets = true
        SelectionBracketClipboardRoute.begin(
            purpose: .bracket,
            processIdentifier: application.processIdentifier,
            isCurrent: { [weak self] in
                self?.selectionBracketClipboardGeneration == generation
            }
        ) { [weak self] result in
            guard let self,
                  self.selectionBracketClipboardGeneration == generation else {
                if case let .success(route) = result { route.cancel() }
                return
            }
            self.isCopyingSelectionForBrackets = false
            switch result {
            case let .failure(failure):
                Self.lifecycleLogger.notice(
                    "selection bracket clipboard not started reason=\(String(describing: failure), privacy: .public)"
                )
                NSSound.beep()
            case let .success(route):
                let client = self.activeInputClient ?? sender
                guard self.prepareSelectionBracketPanel(client: client) else {
                    route.cancel()
                    NSSound.beep()
                    return
                }
                self.selectionBracketChoice = SelectionBracketChoice(
                    applicationIdentifier: application.bundleIdentifier,
                    selectedRange: NSRange(location: NSNotFound, length: 0),
                    selectedText: "",
                    pairs: SelectionBracketPreference().orderedPairs
                )
                self.selectionBracketClipboard = route
                route.onCancelledByClick = { [weak self] in
                    self?.finishSelectionBracketChoice()
                }
                Self.selectionBracketController = self
                self.showSelectionBracketChoice(client: client)
            }
        }
    }

    /// Pastes the selection back in brackets; the bracket is remembered
    /// only once the application has read what was pasted
    private func applySelectionBracketClipboard(
        _ route: SelectionBracketClipboardRoute,
        pair: SelectionBracketPair
    ) {
        route.apply(.wrap(pair)) { result in
            switch result {
            case .success:
                SelectionBracketPreference().remember(pair)
            case let .failure(failure):
                Self.lifecycleLogger.notice(
                    "selection bracket clipboard not applied reason=\(String(describing: failure), privacy: .public)"
                )
                NSSound.beep()
            }
        }
    }

    /// A page of the candidates' rows holding the selected pair
    private func showSelectionBracketChoice(client sender: Any) {
        guard let choice = selectionBracketChoice else { return }
        let labels = choice.labels
        let pageRange = LinearCandidateNavigator.pageRange(
            containing: choice.selectedIndex,
            pageSize: Self.maximumCandidateCount,
            candidateCount: labels.count
        )
        primaryCandidatePanel.show(
            candidates: Array(labels[pageRange]),
            selectedIndex: choice.selectedIndex - pageRange.lowerBound,
            near: inputLocation(for: sender),
            onRowClick: { [weak self] row in
                self?.operateSelectionBrackets(
                    at: pageRange.lowerBound + row,
                    showing: choice.pairs,
                    applies: true
                )
            },
            onPageScroll: { [weak self] offset in
                guard let index = Self.indexTurningPage(
                    from: choice.selectedIndex,
                    by: offset,
                    count: choice.pairs.count
                ) else { return }
                self?.operateSelectionBrackets(
                    at: index,
                    showing: choice.pairs,
                    applies: false
                )
            }
        )
    }

    /// Selects the brackets clicked or scrolled to, and puts them around the
    /// selection as Return does when `applies`
    private func operateSelectionBrackets(
        at index: Int,
        showing pairs: [SelectionBracketPair],
        applies: Bool
    ) {
        guard selectionBracketChoice?.pairs == pairs,
              pairs.indices.contains(index),
              let client = currentInputClient else { return }
        selectionBracketChoice?.select(index)
        if applies {
            handleSelectionBracketCommand(.apply, client: client)
        } else {
            showSelectionBracketChoice(client: client)
        }
    }

    /// Keys taken as hot keys reach here instead of the application
    static func handleSelectionBracketCommand(_ key: PanelKeyCommand) {
        let command: SelectionBracketCommand
        switch key {
        case .previous, .left, .backTab: command = .previous
        case .next, .right, .tab: command = .next
        case .apply: command = .apply
        case .cancel: command = .cancel
        case .deleteBackward: return
        }
        guard let controller = selectionBracketController,
              controller.selectionBracketChoice != nil,
              let client = controller.activeInputClient
                ?? (controller.client() as Any?) else {
            PanelKeyCapture.selectionBracket.end()
            return
        }
        controller.handleSelectionBracketCommand(command, client: client)
    }

    private func handleSelectionBracketCommand(
        _ command: SelectionBracketCommand,
        client sender: Any
    ) {
        guard var choice = selectionBracketChoice else { return }
        switch choice.handle(command) {
        case .moved:
            selectionBracketChoice = choice
            showSelectionBracketChoice(client: sender)
        case let .apply(pair):
            // The route chosen at the start is kept to the end: one that
            // inserts through the input method never pastes
            let clipboardRoute = selectionBracketClipboard
            selectionBracketClipboard = nil
            finishSelectionBracketChoice()
            if let clipboardRoute {
                applySelectionBracketClipboard(clipboardRoute, pair: pair)
            } else if wrapSelection(for: choice, in: pair, client: sender) {
                SelectionBracketPreference().remember(pair)
            } else {
                NSSound.beep()
            }
        case .cancel:
            finishSelectionBracketChoice()
        }
    }

    /// The panel's keys that reach here rather than the hot keys are
    /// handled the same way, since a hot key is not delivered here too; any
    /// other key closes the panel and is handled as usual
    private func handleSelectionBracketKey(_ event: NSEvent, client sender: Any) -> Bool? {
        let command: SelectionBracketCommand? = switch event.keyCode {
        case 123, 126: .previous
        case 124, 125: .next
        case 48: event.modifierFlags.contains(.shift) ? .previous : .next
        case 36, 76: .apply
        case 53: .cancel
        default: nil
        }
        if let command {
            handleSelectionBracketCommand(command, client: sender)
            return true
        }
        finishSelectionBracketChoice()
        return nil
    }

    /// Every way the panel closes releases the captured keys
    private func finishSelectionBracketChoice() {
        // A copy still under way, or the route of the panel, ends too
        selectionBracketClipboardGeneration &+= 1
        isCopyingSelectionForBrackets = false
        selectionBracketClipboard?.cancel()
        selectionBracketClipboard = nil
        PanelKeyCapture.selectionBracket.end()
        if Self.selectionBracketController === self {
            Self.selectionBracketController = nil
        }
        guard selectionBracketChoice != nil else { return }
        selectionBracketChoice = nil
        primaryCandidatePanel.hide()
    }

    // MARK: Input history

    /// What myim committed, shared by every controller of the process and
    /// gone when it ends
    static let inputHistory = InputHistoryStore()

    /// The controller whose input history panel the captured keys operate
    private static weak var inputHistoryController: InputController?

    /// Opens the input history with nothing being typed, and closes it; what
    /// is being typed is left as it is
    private func toggleInputHistory(client sender: Any) {
        if inputHistorySelection != nil {
            finishInputHistory()
        } else if inputBuffer.isEmpty {
            beginInputHistory(client: sender)
        }
    }

    private func beginInputHistory(client sender: Any) {
        dismissNextInputCandidates(clearMarkedTextIn: sender)
        finishSelectionBracketChoice()
        finishClipboardReconversion()
        // The emoji and bookmark panels take the same keys while shown
        if emojiWindow.isVisible {
            toggleEmojiWindow(client: sender)
        }
        clearBookmarkSearch()
        clearMapSearch()
        hideConversionPanels()
        Self.inputHistoryController?.finishInputHistory()
        guard !Self.inputHistory.entries.isEmpty,
              PanelKeyCapture.inputHistory.begin() else {
            NSSound.beep()
            return
        }
        inputHistorySelection = 0
        Self.inputHistoryController = self
        showInputHistory(client: sender)
    }

    /// Every entry, newest first; there are no more than the panel's rows
    private func showInputHistory(client sender: Any) {
        guard let selection = inputHistorySelection else { return }
        let entries = Self.inputHistory.entries
        primaryCandidatePanel.show(
            candidates: entries
                .map { $0.replacingOccurrences(of: "\n", with: " ") },
            selectedIndex: selection,
            near: inputLocation(for: sender),
            // A click inserts the entry clicked
            onRowClick: { [weak self] row in
                guard let self, self.inputHistorySelection != nil,
                      Self.inputHistory.entries == entries,
                      let client = self.currentInputClient else { return }
                self.inputHistorySelection = row
                self.handleInputHistoryCommand(.apply, client: client)
            }
        )
    }

    /// Keys taken as hot keys reach here instead of the application
    static func handleInputHistoryCommand(_ key: PanelKeyCommand) {
        guard let controller = inputHistoryController,
              controller.inputHistorySelection != nil,
              let client = controller.activeInputClient
                ?? (controller.client() as Any?) else {
            PanelKeyCapture.inputHistory.end()
            return
        }
        controller.handleInputHistoryCommand(key, client: client)
    }

    private func handleInputHistoryCommand(_ key: PanelKeyCommand, client sender: Any) {
        guard let selection = inputHistorySelection else { return }
        let entries = Self.inputHistory.entries
        switch key {
        case .previous, .left, .backTab:
            inputHistorySelection = max(selection - 1, 0)
            showInputHistory(client: sender)
        case .next, .right, .tab:
            inputHistorySelection = min(selection + 1, entries.count - 1)
            showInputHistory(client: sender)
        case .apply:
            finishInputHistory()
            guard entries.indices.contains(selection),
                  let textClient = sender as? IMKTextInput else { return }
            // Inserted as it was kept, not converted or kept again
            isInsertingCommittedText = true
            textClient.insertText(
                entries[selection],
                replacementRange: NSRange(location: NSNotFound, length: NSNotFound)
            )
            isInsertingCommittedText = false
        case .cancel:
            finishInputHistory()
        case .deleteBackward:
            break
        }
    }

    /// The panel's keys that reach here rather than the hot keys are
    /// handled the same way, since a hot key is not delivered here too; any
    /// other key closes the panel and is handled as usual
    private func handleInputHistoryKey(_ event: NSEvent, client sender: Any) -> Bool? {
        let shift = event.modifierFlags.contains(.shift)
        let command: PanelKeyCommand? = switch event.keyCode {
        case 123, 126: .previous
        case 124, 125: .next
        case 48: shift ? .backTab : .tab
        case 36, 76: .apply
        case 53: .cancel
        default: nil
        }
        if let command {
            handleInputHistoryCommand(command, client: sender)
            return true
        }
        if MyIMFeatureShortcut.inputHistory.shortcut.matches(event) {
            return nil
        }
        finishInputHistory()
        return nil
    }

    /// Every way the panel closes releases the captured keys
    private func finishInputHistory() {
        if Self.inputHistoryController === self {
            PanelKeyCapture.inputHistory.end()
            Self.inputHistoryController = nil
        }
        guard inputHistorySelection != nil else { return }
        inputHistorySelection = nil
        primaryCandidatePanel.hide()
    }

    private func restoreReconversionOriginal(client sender: Any) {
        guard let original = reconversionOriginal else { return }
        commit(original, to: sender, replacingMarkedText: true, recordsInputHistory: false)
        // Put back, it is not a conversion committed anew
        recentCommit = nil
    }

    private func beginDictionaryRegistration(client sender: Any) -> Bool {
        guard let reading = UserDictionaryRegistrationReading.resolve(
            conversionReading: conversionReading,
            originalInput: inputBuffer
        ) else {
            NSSound.beep()
            return true
        }
        let registration = DictionaryRegistrationSession(
            originalInput: inputBuffer,
            reading: reading
        )
        dictionaryRegistrationSession = registration
        clearRegistrationInput()
        previewWindow.hide()
        setMarkedText("", in: sender)
        showDictionaryRegistration(client: sender)
        return true
    }

    private func isDictionaryRegistrationShortcut(_ event: NSEvent) -> Bool {
        MyIMFeatureShortcut.dictionaryRegistration.shortcut.matches(event)
    }

    private func handleDictionaryRegistration(
        _ event: NSEvent,
        client sender: Any
    ) -> Bool {
        guard var registration = dictionaryRegistrationSession else {
            return false
        }

        if isDictionaryRegistrationShortcut(event) {
            return toggleDictionaryRegistrationField(
                registration: &registration,
                client: sender
            )
        }

        if handleInputFormFunctionKey(event, client: sender) {
            return true
        }

        switch event.keyCode {
        case 36, 76:
            return confirmDictionaryRegistration(client: sender)
        case 49:
            if inputBuffer.isEmpty,
               registration.pastedCandidate == nil {
                registration.appendSpace()
                dictionaryRegistrationSession = registration
                setMarkedText(registration.confirmedCandidate ?? "", in: sender)
                showDictionaryRegistration(client: sender)
                return true
            }
            let currentCandidate = registration.pastedCandidate
                ?? selectedRegistrationValue
                ?? inputBuffer
            if registration.pastedCandidate == nil {
                recordSelectedRegistrationCandidate()
            }
            registration.appendConfirmed(
                currentCandidate,
                trailingSpace: true
            )
            dictionaryRegistrationSession = registration
            clearRegistrationInput()
            setMarkedText(registration.confirmedCandidate ?? "", in: sender)
            showDictionaryRegistration(client: sender)
            return true
        case 48:
            return handleTab(event, client: sender)
        // From a corrected candidate scrolled to, the arrows move as in
        // ordinary conversion
        case 123, 124:
            if selectedFuzzyCandidateIndex != nil {
                return returnToStandardCandidateSelection(client: sender)
            }
            let movesRight = event.keyCode == 124
            return selectedCandidateIndex == nil
                ? moveInputCursor(by: movesRight ? 1 : -1, client: sender)
                : moveCandidate(movesRight ? .right : .left, client: sender)
        case 125, 126:
            let movesDown = event.keyCode == 125
            if selectedFuzzyCandidateIndex != nil {
                guard let next = fuzzyCandidateSession
                    .index(after: movesDown ? 1 : -1) else { return true }
                return selectFuzzyCandidate(index: next, client: sender)
            }
            return selectedCandidateIndex == nil
                ? false
                : moveCandidate(movesDown ? .down : .up, client: sender)
        case 51:
            if inputBuffer.isEmpty,
               registration.pastedCandidate == nil,
               registration.deleteBackwardFromConfirmed(
                   unit: deletionUnit(for: event)
               ) {
                dictionaryRegistrationSession = registration
                setMarkedText(
                    registration.confirmedCandidate ?? "",
                    in: sender
                )
                showDictionaryRegistration(client: sender)
                return true
            }
            registration.discardPendingPaste()
            dictionaryRegistrationSession = registration
            if inputBuffer.isEmpty {
                return true
            }
            return deleteBackward(
                from: sender,
                unit: deletionUnit(for: event)
            )
        case 53:
            cancelDictionaryRegistration(client: sender)
            return true
        default:
            break
        }

        if isPasteShortcut(event) {
            let pasted = NSPasteboard.general.string(forType: .string) ?? ""
            guard !pasted.isEmpty else {
                NSSound.beep()
                return true
            }
            registration.replacePendingPaste(with: pasted)
            dictionaryRegistrationSession = registration
            clearRegistrationInput()
            setMarkedText(
                (registration.confirmedCandidate ?? "") + pasted,
                in: sender
            )
            showDictionaryRegistration(client: sender)
            return true
        }

        guard let characters = event.characters,
              UserDictionaryInputPolicy.accepts(
                  characters,
                  hasCommandModifier: event.modifierFlags.contains(.command),
                  hasControlModifier: event.modifierFlags.contains(.control)
              ) else {
            return true
        }
        registration.absorbPendingPaste()
        if let selectedValue = selectedRegistrationValue {
            recordSelectedRegistrationCandidate()
            registration.appendConfirmed(selectedValue)
            clearRegistrationInput()
        }
        dictionaryRegistrationSession = registration
        insertIntoInputBuffer(characters)
        selectedCandidateIndex = nil
        setMarkedText(
            (registration.confirmedCandidate ?? "") + inputBuffer,
            in: sender,
            selectionOffset: (registration.confirmedCandidate ?? "")
                .utf16.count + inputCursor
        )
        refreshCandidates(client: sender)
        return true
    }

    private func confirmDictionaryRegistration(client sender: Any) -> Bool {
        guard var registration = dictionaryRegistrationSession else {
            return false
        }
        let currentCandidate = selectedRegistrationValue
            ?? inputBuffer.nilIfEmpty
        if currentCandidate == nil,
           let completion = registration.completionAbsorbingPendingPaste() {
            do {
                try saveUserDictionaryEntry(
                    reading: completion.reading,
                    candidate: completion.output,
                    display: completion.display
                )
                dictionaryRegistrationSession = nil
                commit(
                    completion.output,
                    to: sender,
                    replacingMarkedText: true
                )
            } catch {
                NSLog(
                    "ユーザー辞書の保存に失敗: %@",
                    error.localizedDescription
                )
                NSSound.beep()
            }
            return true
        }
        guard let currentCandidate else {
            dictionaryRegistrationSession = registration
            setMarkedText(registration.confirmedCandidate ?? "", in: sender)
            showDictionaryRegistration(client: sender)
            NSSound.beep()
            return true
        }
        recordSelectedRegistrationCandidate()
        addToDictionaryRegistration(currentCandidate, client: sender)
        return true
    }

    /// Text chosen goes to the entry being registered, not to the document
    private func addToDictionaryRegistration(_ text: String, client sender: Any) {
        guard var registration = dictionaryRegistrationSession else { return }
        registration.appendConfirmed(text)
        dictionaryRegistrationSession = registration
        clearRegistrationInput()
        setMarkedText(registration.confirmedCandidate ?? "", in: sender)
        showDictionaryRegistration(client: sender)
    }

    /// What was typed for the entry and its candidates in every panel
    private func clearRegistrationInput() {
        cancelFuzzyCandidateSearch()
        cancelCandidateTranslation()
        clearInputBuffer()
        clearCandidateState(includingFuzzy: true)
    }

    /// The candidate selected for the entry, in either candidate panel
    private var selectedRegistrationValue: String? {
        fuzzyCandidateSession.selectedCandidate.map { $0.storageText + fuzzySuffix }
            ?? selectedCandidateValue
    }

    private func recordSelectedRegistrationCandidate() {
        if let candidate = fuzzyCandidateSession.selectedCandidate {
            learnFuzzyCandidate(candidate)
        } else if selectedCandidateValue != nil {
            recordSelectedCandidate()
        }
    }

    private func cancelDictionaryRegistration(client sender: Any) {
        guard let registration = dictionaryRegistrationSession else { return }
        dictionaryRegistrationSession = nil
        replaceInputBuffer(
            registration.originalInput,
            cursorPosition: registration.originalInput.count
        )
        clearCandidateState()
        selectedFuzzyCandidateIndex = nil
        updateMarkedText(in: sender)
        refreshCandidates(client: sender)
    }

    private func toggleDictionaryRegistrationField(
        registration: inout DictionaryRegistrationSession,
        client sender: Any
    ) -> Bool {
        let pending = registration.pastedCandidate
            ?? selectedRegistrationValue
            ?? inputBuffer.nilIfEmpty
        if registration.pastedCandidate == nil {
            recordSelectedRegistrationCandidate()
        }
        registration.toggleInputField(absorbing: pending)
        dictionaryRegistrationSession = registration
        clearRegistrationInput()
        setMarkedText(registration.confirmedCandidate ?? "", in: sender)
        showDictionaryRegistration(client: sender)
        return true
    }

    private func showDictionaryRegistration(client sender: Any) {
        guard let registration = dictionaryRegistrationSession else {
            return
        }
        // A candidate chosen shows in the field it will go to
        let pending = registration.pastedCandidate
            ?? selectedRegistrationValue
            ?? inputBuffer.nilIfEmpty
        let fields: [(DictionaryRegistrationInputField, String, String)] = [
            (.displayText, "表示", registration.displayText(pending: pending)),
            (
                .insertedText,
                "挿入",
                registration.visibleInsertedText(pending: pending)
            )
        ]
        let activeRow = fields.firstIndex {
            $0.0 == registration.activeInputField
        }
        let registrationPanel = panelCoordinator.dictionaryRegistrationPanel
        if !registrationPanel.isVisible || dictionaryRegistrationAnchor == nil {
            dictionaryRegistrationAnchor = inputLocation(for: sender)
        }
        registrationPanel.show(
            candidates: ["読み: \(registration.reading)"] + fields.map {
                "\($0.1): \($0.2)"
            },
            inputCaretIndicators: [false] + fields.map {
                $0.0 == registration.activeInputField
            },
            selectedIndex: activeRow.map { $0 + 1 },
            near: dictionaryRegistrationAnchor ?? inputLocation(for: sender),
            isAccented: true
        )
        // Candidates of text already added to the entry, or of the input
        // before registering began, do not stay beside it
        if currentCandidates.isEmpty {
            primaryCandidatePanel.hide()
            secondaryCandidatePanel.hide()
        }
        placeCandidatesBesideDictionaryRegistration()
    }

    /// While registering, the conversion candidates go beside the entry,
    /// which keeps its place
    private func placeCandidatesBesideDictionaryRegistration() {
        let registrationPanel = panelCoordinator.dictionaryRegistrationPanel
        guard dictionaryRegistrationSession != nil,
              registrationPanel.isVisible,
              primaryCandidatePanel.isVisible else { return }
        primaryCandidatePanel.placeBeside(
            registrationPanel.frame,
            keepingRoomOnRight: secondaryCandidatePanel.isVisible
                ? secondaryCandidatePanel.panelWidth
                    + secondaryCandidatePanel.spacingFromCandidatePanel
                : 0
        )
        panelCoordinator.alignSecondaryCandidatePanelToPrimary()
    }

    private func shouldSuppressActivationSpace(_ event: NSEvent) -> Bool {
        let switchModifiers: NSEvent.ModifierFlags = [
            .command, .control, .option
        ]
        if !event.modifierFlags.intersection(switchModifiers).isEmpty {
            return true
        }
        return lifecycleCoordinator.isWithinActivationKeyWindow()
    }

    private func moveCandidate(
        _ direction: CandidateNavigationDirection,
        client sender: Any
    ) -> Bool {
        guard !inputBuffer.isEmpty else {
            return moveNextInputCandidate(direction, client: sender)
        }

        return moveDisplayedCandidate(direction, client: sender)
    }

    private func moveDisplayedCandidate(
        _ direction: CandidateNavigationDirection,
        client sender: Any
    ) -> Bool {

        guard !currentCandidates.isEmpty else {
            return true
        }

        guard let selectedCandidateIndex else {
            return selectCandidate(index: 0, client: sender)
        }

        let fallbackOffset: Int
        switch direction {
        case .left:
            fallbackOffset = -1
        case .right:
            fallbackOffset = 1
        case .up:
            fallbackOffset = -1
        case .down:
            fallbackOffset = 1
        }
        guard let nextIndex = LinearCandidateNavigator.index(
            from: selectedCandidateIndex,
            offset: fallbackOffset,
            candidateCount: currentCandidates.count
        ) else { return true }
        return selectCandidate(index: nextIndex, client: sender)
    }

    private func selectCandidate(index: Int, client sender: Any) -> Bool {
        guard currentCandidates.indices.contains(index) else {
            return true
        }
        let candidate = currentCandidateModels[index]
        selectedCandidateIndex = index
        selectedFuzzyCandidateIndex = nil
        showPrimaryCandidatePanel(client: sender)
        showSelectedCandidateInComposition(candidate, in: sender)
        showPreview(for: candidate.storageText)
        updateTranslationCandidates(
            for: candidate.commitText,
            sources: candidate.sources,
            languageIdentifier: candidate.languageIdentifier,
            destination: .standard
        )
        return true
    }

    private func enterFuzzyCandidatesOrConsumeArrow(client sender: Any) -> Bool {
        guard let index = fuzzyCandidateSession
            .indexAlignedWithStandardCandidate(
                standardSelectedIndex: selectedCandidateIndex,
                maximumCount: Self.maximumCandidateCount
            ) else {
            noteNavigation("enterFuzzy.consumedWithoutFuzzyCandidates")
            return true
        }
        noteNavigation("enterFuzzy index=\(index)")
        return selectFuzzyCandidate(
            index: index,
            client: sender
        )
    }

    private func isCandidateFilterShortcut(_ event: NSEvent) -> Bool {
        MyIMFeatureShortcut.candidateFilter.shortcut.matches(event)
    }

    private func isCalendarShortcut(_ event: NSEvent) -> Bool {
        MyIMFeatureShortcut.calendar.shortcut.matches(event)
    }

    private func isTimeShortcut(_ event: NSEvent) -> Bool {
        MyIMFeatureShortcut.time.shortcut.matches(event)
    }

    private func isEmojiShortcut(_ event: NSEvent) -> Bool {
        MyIMFeatureShortcut.matchesEmoji(event)
    }

    private func toggleEmojiWindow(client sender: Any) {
        // From the calendar, its modal session ends first and the emoji
        // panel opens once it has; the panels never stack
        if calendarWindow.isVisible {
            calendarWindow.switchToEmoji()
            return
        }
        // Every panel takes the same keys while shown
        if timeSelectionSession.isActive { clearTimeSelection() }
        finishSelectionBracketChoice()
        finishClipboardReconversion()
        finishInputHistory()
        clearBookmarkSearch()
        clearMapSearch()
        if emojiWindow.isVisible {
            EmojiDiagnostics.logger.notice("hiding emoji panel")
            clearCompositionForSystemPaste(in: sender)
            emojiWindow.hide()
            Self.emojiPanelController = nil
            return
        }
        EmojiDiagnostics.logger.notice("showing emoji panel")
        // The emoji panel takes the keys the filter panel would
        if isFilteringCandidates {
            restoreUnfilteredCandidatesAfterRemovingFilters(client: sender)
        }
        endNextInputBeforeSeparatePanel(client: sender)
        previewWindow.hide()
        emojiSearchLearning.reset()
        emojiWindow.show(
            near: inputLocation(for: sender),
            ownsClick: { point in
                Self.emojiPanelController?.panelCoordinator
                    .ownsCandidateClick(at: point) ?? false
            },
            onEmojiClicked: { [weak self] emoji in
                guard let self,
                      Self.emojiPanelController === self else { return }
                self.commitSelectedEmoji(emoji, to: sender)
            }
        )
        Self.emojiPanelController = self
        updateEmojiSearchFromComposition()
        if EmojiSearchActivationPolicy.startsInSelectionMode(
            searchText: emojiWindow.searchText
        ) {
            emojiWindow.confirmSearch()
        }
    }

    /// The composition is the search text of the emoji panel this
    /// controller opened
    private var isEditingEmojiSearch: Bool {
        emojiWindow.isVisible && Self.emojiPanelController === self
    }

    /// The candidate selected in either candidate panel, or what is typed
    private var selectedEmojiSearchText: String {
        fuzzyCandidateSession.selectedCandidate?.storageText
            ?? selectedCandidateIndex.flatMap { index in
                currentCandidates.indices.contains(index)
                    ? candidateDisplayValue(currentCandidates[index])
                    : nil
            }
            ?? inputBuffer
    }

    private func updateEmojiSearchFromComposition() {
        let searchText = selectedEmojiSearchText
        emojiSearchLearning.searchChanged(to: searchText)
        emojiWindow.updateSearchText(searchText)
    }

    /// Commits the emoji, registering it under the letters typed for the
    /// search like a learnable candidate chosen in ordinary conversion
    private func commitSelectedEmoji(_ emoji: String, to sender: Any) {
        if let reading = EmojiSearchRegistration.reading(
            typedInput: inputBuffer,
            conversionReading: conversionReading,
            isRecentEmoji: emojiWindow.selectedRecentEmoji != nil
        ) {
            recordCandidateSelection(
                emoji,
                reading: reading,
                isLearnable: true
            )
        }
        emojiWindow.recordUsage(emoji)
        emojiWindow.hide()
        commit(emoji, to: sender, replacingMarkedText: true)
    }

    /// `translation` is one clicked, searched instead of what is selected
    private func confirmEmojiSearch(
        translation: String? = nil,
        client sender: Any
    ) {
        let choosesStandard = translation == nil
            && fuzzyCandidateSession.selectedCandidate == nil
        let chosenCandidate = choosesStandard
            ? candidateSession.selectedCandidate
            : nil
        let searchText = translation ?? selectedEmojiSearchText
        // A search chosen from the conversion candidates is learned as the
        // same commit of that candidate would be
        if emojiSearchLearning.learns(
            confirming: searchText,
            choseCandidate: chosenCandidate != nil
        ), let chosenCandidate {
            recordCandidateSelectionForCurrentInput(chosenCandidate)
        }
        emojiWindow.updateSearchText(searchText)
        setMarkedText(searchText, in: sender)
        hideConversionPanels()
        emojiWindow.confirmSearch()
    }

    private func openCalendar(client sender: Any) {
        let anchorFrame = inputLocation(for: sender)
        let returnApplication = NSWorkspace.shared.frontmostApplication
        DispatchQueue.main.async { [weak self] in
            _ = self?.beginCalendarSelection(
                client: sender,
                anchorFrame: anchorFrame,
                returnApplication: returnApplication
            )
        }
    }

    /// The emoji search being typed is discarded, not inserted, and the
    /// panel lets its keys go before the calendar opens
    private func switchFromEmojiToCalendar(client sender: Any) {
        toggleEmojiWindow(client: sender)
        openCalendar(client: sender)
    }

    private func beginCalendarSelection(
        client sender: Any,
        anchorFrame: NSRect,
        returnApplication: NSRunningApplication?
    ) -> Bool {
        guard inputBuffer.isEmpty,
              dictionaryRegistrationSession == nil else {
            return true
        }
        endNextInputBeforeSeparatePanel(client: sender)
        emojiWindow.hide()
        previewWindow.hide()
        symbolTipsWindow.hide()
        candidateSearchCoordinator.cancel(.calendarFormat)
        calendarSelectionSession.beginCalendarSelection()
        let result = panelCoordinator.beginCalendarSelection(
            near: anchorFrame,
            returnTo: returnApplication
        )
        handleCalendarPanelResult(result, client: sender)
        return true
    }

    private func handleCalendarPanelResult(
        _ result: CalendarPanelResult?,
        client sender: Any
    ) {
        guard let result else {
            trace("calendar.dateCancelled", sender: sender)
            clearCalendarSelection()
            primaryCandidatePanel.hide()
            // The emoji shortcut ended the calendar without a date
            if calendarWindow.takeEmojiSwitchRequest() {
                toggleEmojiWindow(client: sender)
            }
            return
        }
        loadCalendarFormats(for: result, client: sender)
    }

    /// The formats of a day or of a range come from `datetime.js`; formats
    /// arriving after going back to the calendar or closing are discarded
    private func loadCalendarFormats(
        for target: CalendarPanelResult,
        client sender: Any
    ) {
        candidateSearchCoordinator.cancel(.calendarFormat)
        let query: String
        let operation: @Sendable () async -> [CalendarFormatCandidate]
        switch target {
        case let .date(date):
            calendarSelectionSession.beginFormatLoading(for: date)
            query = String(date.timeIntervalSinceReferenceDate)
            operation = {
                await Self.javaScriptExtensionClient.calendarCandidates(for: date)
            }
        case let .range(range):
            calendarSelectionSession.beginFormatLoading(for: range)
            let parameters = range.parameters(calendar: .current)
            query = "range:\(parameters["start"] ?? "")-\(parameters["end"] ?? "")"
            operation = {
                await Self.javaScriptExtensionClient
                    .calendarRangeCandidates(for: range)
            }
        }
        primaryCandidatePanel.hide()
        trace(
            "calendar.formats.start",
            sender: sender,
            detail: "controller=\(ObjectIdentifier(self).hashValue)"
        )
        candidateSearchCoordinator.start(
            .calendarFormat,
            query: query,
            operation: operation,
            validate: { [weak self] in
                guard let self else { return false }
                let accepts = switch target {
                case let .date(date):
                    self.calendarSelectionSession.accepts(formatsFor: date)
                case let .range(range):
                    self.calendarSelectionSession.accepts(formatsFor: range)
                }
                guard accepts else {
                    self.trace(
                        "calendar.formats.rejected",
                        sender: sender,
                        detail: "reason=sessionInactive"
                    )
                    return false
                }
                return true
            },
            apply: { [weak self] candidates in
                guard let self else { return }
                self.trace(
                    "calendar.formats.complete",
                    sender: sender,
                    detail: "count=\(candidates.count)"
                )
                self.calendarSelectionSession.replaceCandidates(
                    candidates,
                    ranks: self.candidateSelectionHistoryStore.snapshot.ranks
                )
                self.showCalendarFormatCandidates(client: sender)
                guard let orderedCandidates = self.calendarSelectionSession
                    .candidates,
                      !orderedCandidates.isEmpty else {
                    self.clearCalendarSelection()
                    return
                }
                let outcome = self.panelCoordinator.runCalendarFormatSelection(
                    candidateCount: orderedCandidates.count,
                    fallbackLocation: self.inputLocation(for: sender),
                    directionalSelection: { [weak self] index, direction in
                        self?.calendarFormatSelectionIndex(
                            from: index,
                            direction: direction,
                            candidateCount: orderedCandidates.count
                        )
                    },
                    selectionChanged: { [weak self] index in
                        guard let self else { return }
                        self.calendarSelectionSession.select(index: index)
                        self.showCalendarFormatCandidates(client: sender)
                    }
                )
                guard case let .selected(selectedIndex) = outcome,
                      orderedCandidates.indices.contains(selectedIndex),
                      // Ended meanwhile, nothing is inserted
                      self.calendarSelectionSession.candidates == orderedCandidates else {
                    // Esc on the formats goes back to the calendar at the
                    // day or range they were made for
                    if outcome == .returnToCalendar {
                        self.returnToCalendarSelection(client: sender)
                    } else {
                        self.clearCalendarSelection()
                        self.primaryCandidatePanel.hide()
                    }
                    return
                }
                let candidate = orderedCandidates[selectedIndex]
                self.recordCalendarFormatSelection(candidate)
                self.clearCalendarSelection()
                self.commit(candidate.value, to: sender, isGeneratedValue: true)
            },
            retainQueryAfterCompletion: false
        )
    }

    /// Goes back from the formats to the calendar at the day or range chosen
    /// before; formats still loading are discarded
    private func returnToCalendarSelection(client sender: Any) {
        candidateSearchCoordinator.cancel(.calendarFormat)
        // The calendar's modal session starts before the deferred hide runs
        primaryCandidatePanel.hideImmediately()
        guard let previous = calendarSelectionSession.returnToCalendarSelection() else {
            clearCalendarSelection()
            return
        }
        let result = panelCoordinator.resumeCalendarSelection(
            at: previous,
            fallback: inputLocation(for: sender)
        )
        handleCalendarPanelResult(result, client: sender)
    }

    /// Esc while the formats load or are chosen, received here rather than
    /// by the panel taking the keys; the calendar opens after the key
    private func leaveCalendarFormats(client sender: Any) {
        if calendarWindow.isSelectingFormat {
            calendarWindow.leaveFormats()
            return
        }
        primaryCandidatePanel.hide()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.calendarSelectionSession.isSelectingFormat,
                  !self.calendarWindow.isVisible else { return }
            self.returnToCalendarSelection(client: sender)
        }
    }

    private func handleCalendarFormatSelection(
        _ event: NSEvent,
        client sender: Any
    ) -> Bool {
        guard let candidates = calendarSelectionSession.candidates else {
            return false
        }
        if calendarWindow.isSelectingFormat {
            calendarWindow.handleFormatKey(event)
            return true
        }
        switch event.keyCode {
        case 48:
            guard !candidates.isEmpty else { return true }
            let offset = event.modifierFlags.contains(.shift) ? -1 : 1
            calendarSelectionSession.moveSelection(by: offset)
            showCalendarFormatCandidates(client: sender)
        case 123, 124, 125, 126:
            guard !candidates.isEmpty else { return true }
            let direction: CandidateNavigationDirection = switch event.keyCode {
            case 123: .left
            case 124: .right
            case 125: .down
            default: .up
            }
            calendarSelectionSession.select(index: calendarFormatSelectionIndex(
                from: calendarSelectionSession.selectedIndex,
                direction: direction,
                candidateCount: candidates.count
            ))
            showCalendarFormatCandidates(client: sender)
        case 36, 76:
            guard let index = calendarSelectionSession.selectedIndex,
                  candidates.indices.contains(index) else {
                return true
            }
            let candidate = candidates[index]
            recordCalendarFormatSelection(candidate)
            clearCalendarSelection()
            commit(candidate.value, to: sender, isGeneratedValue: true)
        case 53:
            leaveCalendarFormats(client: sender)
        default:
            break
        }
        return true
    }

    private func calendarFormatSelectionIndex(
        from selectedIndex: Int?,
        direction: CandidateNavigationDirection,
        candidateCount: Int
    ) -> Int? {
        guard candidateCount > 0 else { return nil }
        guard let selectedIndex else { return 0 }
        let pageStart = selectedIndex
            / Self.maximumCandidateCount
            * Self.maximumCandidateCount
        let localIndex = selectedIndex - pageStart
        if let localNextIndex = primaryCandidatePanel.adjacentIndex(
            from: localIndex,
            direction: direction
        ) {
            return pageStart + localNextIndex
        }
        let offset: Int = switch direction {
        case .left: -1
        case .right: 1
        case .up: -Self.maximumCandidateCount
        case .down: Self.maximumCandidateCount
        }
        return (
            (selectedIndex + offset) % candidateCount + candidateCount
        ) % candidateCount
    }

    private func showCalendarFormatCandidates(client sender: Any) {
        guard let candidates = calendarSelectionSession.candidates else {
            return
        }
        guard !candidates.isEmpty else {
            primaryCandidatePanel.hide()
            return
        }
        let pageRange = calendarSelectionSession.pageRange(
            pageSize: Self.maximumCandidateCount
        )
        primaryCandidatePanel.show(
            candidates: candidates[pageRange].map(\.value),
            selectedIndex: calendarSelectionSession.selectedIndex.map {
                $0 - pageRange.lowerBound
            },
            near: calendarInputLocation(for: sender),
            onRowClick: { [weak self] row in
                guard let self,
                      self.calendarSelectionSession.candidates == candidates else { return }
                self.calendarWindow.confirmFormat(at: pageRange.lowerBound + row)
            },
            onPageScroll: { [weak self] offset in
                guard let self,
                      self.calendarSelectionSession.candidates == candidates,
                      let index = Self.indexTurningPage(
                        from: self.calendarSelectionSession.selectedIndex,
                        by: offset,
                        count: candidates.count
                      ) else { return }
                self.calendarWindow.selectFormat(at: index)
            }
        )
    }

    private func clearCalendarSelection(caller: String = #function) {
        if calendarSelectionSession.isActive {
            trace("calendar.clear", sender: client(), detail: "caller=\(caller)")
        }
        candidateSearchCoordinator.cancel(.calendarFormat)
        calendarSelectionSession.reset()
        panelCoordinator.clearCalendarPresentation()
    }

    private func recordCalendarFormatSelection(
        _ candidate: CalendarFormatCandidate
    ) {
        guard Self.diagnosticConfiguration.enables(.learning),
              let preferenceID = candidate.preferenceID else {
            return
        }
        candidateSelectionHistoryStore.record(preferenceID, readings: [])
    }

    private func calendarInputLocation(for sender: Any) -> NSRect {
        panelCoordinator.calendarInputLocation(
            fallback: inputLocation(for: sender)
        )
    }

    /// The controller whose time input the captured keys operate
    private static weak var timePanelController: InputController?

    /// Opened after the shortcut's own key event has ended
    private func openTime(client sender: Any) {
        let anchorFrame = inputLocation(for: sender)
        DispatchQueue.main.async { [weak self] in
            self?.beginTimeSelection(client: sender, anchorFrame: anchorFrame)
        }
    }

    private func beginTimeSelection(client sender: Any, anchorFrame: NSRect) {
        guard !timeSelectionSession.isActive,
              inputBuffer.isEmpty,
              dictionaryRegistrationSession == nil,
              !SecureInputDetector.isEnabled,
              Self.activeController == nil || Self.activeController === self else {
            return
        }
        // Their searches hold the same keys, and the marked text
        guard !bookmarkSearchSession.isActive, !mapSearchSession.isActive else {
            NSSound.beep()
            return
        }
        endNextInputBeforeSeparatePanel(client: sender)
        emojiWindow.hide()
        previewWindow.hide()
        symbolTipsWindow.hide()
        clearCalendarSelection()
        finishSelectionBracketChoice()
        finishClipboardReconversion()
        finishInputHistory()
        Self.timePanelController?.clearTimeSelection()
        guard let target = TimeInsertionTarget(client: sender),
              TimeKeyCapture.shared.begin() else {
            NSSound.beep()
            return
        }
        Self.timePanelController = self
        timeInputClient = sender
        timeInsertionTarget = target
        timeSelectionSession.beginTimeSelection()
        observeApplicationForTimeInput()
        panelCoordinator.beginTimeSelection(
            near: anchorFrame,
            actions: TimeWindowController.Actions(
                completed: { [weak self] result in
                    self?.loadTimeFormats(for: result, client: sender)
                },
                cancelled: { [weak self] in self?.clearTimeSelection() },
                ownsClick: { [weak self] point in
                    self?.primaryCandidatePanel.contains(screenPoint: point)
                        ?? false
                }
            )
        )
    }

    /// Keys taken as hot keys reach here instead of the application
    static func handleTimeKey(_ event: NSEvent) {
        guard let controller = timePanelController,
              controller.timeSelectionSession.isActive,
              let client = controller.timeInputClient else {
            TimeKeyCapture.shared.end()
            return
        }
        guard !SecureInputDetector.isEnabled else {
            controller.clearTimeSelection()
            return
        }
        if controller.timeWindow.isVisible {
            _ = controller.timeWindow.handleKeyEvent(event)
        } else {
            _ = controller.handleTimeFormatSelection(event, client: client)
        }
    }

    /// Switching to another application ends the time input
    private func observeApplicationForTimeInput() {
        let applicationID = NSWorkspace.shared.frontmostApplication?
            .processIdentifier
        timeApplicationObserver = NSWorkspace.shared.notificationCenter
            .addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                let activated = (notification.userInfo?[
                    NSWorkspace.applicationUserInfoKey
                ] as? NSRunningApplication)?.processIdentifier
                guard let activated, activated != applicationID else { return }
                self?.clearTimeSelection()
            }
    }

    /// Inserts the chosen format once; nothing is inserted or recorded where
    /// the input target is no longer as it was when the time input opened
    private func commitTimeFormat(_ candidate: TimeFormatCandidate) {
        guard timeSelectionSession.isActive else { return }
        let target = timeInsertionTarget
        clearTimeSelection()
        guard let target, target.isUnchanged,
              Self.activeController == nil || Self.activeController === self else {
            NSSound.beep()
            return
        }
        recordTimeFormatSelection(candidate)
        commit(candidate.value, to: target.client, isGeneratedValue: true)
    }

    /// The formats of a time or of a range come from `time.js` and are
    /// chosen in the time panel; formats arriving after going back or
    /// closing are discarded
    private func loadTimeFormats(
        for target: TimePanelResult,
        client sender: Any
    ) {
        candidateSearchCoordinator.cancel(.timeFormat)
        let query: String
        let operation: @Sendable () async -> [TimeFormatCandidate]
        switch target {
        case let .time(time):
            timeSelectionSession.beginFormatLoading(for: time)
            query = time.digitalText
            operation = {
                await Self.javaScriptExtensionClient.timeCandidates(
                    hour: time.hour,
                    minute: time.minute
                )
            }
        case let .range(range):
            timeSelectionSession.beginFormatLoading(for: range)
            query = "\(range.start)-\(range.end)"
            operation = {
                await Self.javaScriptExtensionClient.timeRangeFormats(range)
            }
        }
        primaryCandidatePanel.hide()
        candidateSearchCoordinator.start(
            .timeFormat,
            query: query,
            operation: operation,
            validate: { [weak self] in
                guard let self else { return false }
                return switch target {
                case let .time(time):
                    self.timeSelectionSession.accepts(formatsFor: time)
                case let .range(range):
                    self.timeSelectionSession.accepts(formatsFor: range)
                }
            },
            apply: { [weak self] candidates in
                guard let self else { return }
                self.timeSelectionSession.replaceCandidates(
                    candidates,
                    ranks: self.candidateSelectionHistoryStore.snapshot.ranks
                )
                guard !candidates.isEmpty else {
                    self.clearTimeSelection()
                    return
                }
                // Shown in the candidate panel, as the calendar's formats are
                self.showTimeFormatCandidates(client: sender)
            },
            retainQueryAfterCompletion: false
        )
    }

    private func handleTimeFormatSelection(
        _ event: NSEvent,
        client sender: Any
    ) -> Bool {
        guard let candidates = timeSelectionSession.candidates else { return false }
        switch event.keyCode {
        case 48:
            guard !candidates.isEmpty else { return true }
            timeSelectionSession.moveSelection(
                by: event.modifierFlags.contains(.shift) ? -1 : 1
            )
            showTimeFormatCandidates(client: sender)
        case 123, 124, 125, 126:
            guard !candidates.isEmpty else { return true }
            let direction: CandidateNavigationDirection = switch event.keyCode {
            case 123: .left
            case 124: .right
            case 125: .down
            default: .up
            }
            timeSelectionSession.select(index: calendarFormatSelectionIndex(
                from: timeSelectionSession.selectedIndex,
                direction: direction,
                candidateCount: candidates.count
            ))
            showTimeFormatCandidates(client: sender)
        case 36, 76:
            guard let index = timeSelectionSession.selectedIndex,
                  candidates.indices.contains(index) else { return true }
            commitTimeFormat(candidates[index])
        case 53:
            // Esc while the formats load or are shown goes back to the rail
            returnToTimeSelection(client: sender)
        default:
            break
        }
        return true
    }

    private func showTimeFormatCandidates(client sender: Any) {
        guard let candidates = timeSelectionSession.candidates,
              !candidates.isEmpty else {
            primaryCandidatePanel.hide()
            return
        }
        let pageRange = timeSelectionSession.pageRange(
            pageSize: Self.maximumCandidateCount
        )
        primaryCandidatePanel.show(
            candidates: candidates[pageRange].map(\.value),
            selectedIndex: timeSelectionSession.selectedIndex.map {
                $0 - pageRange.lowerBound
            },
            near: panelCoordinator.timeInputLocation(
                fallback: inputLocation(for: sender)
            ),
            onRowClick: { [weak self] row in
                let index = pageRange.lowerBound + row
                guard let self, candidates.indices.contains(index),
                      self.timeSelectionSession.candidates == candidates else { return }
                self.commitTimeFormat(candidates[index])
            },
            onPageScroll: { [weak self] offset in
                guard let self,
                      self.timeSelectionSession.candidates == candidates,
                      let index = Self.indexTurningPage(
                        from: self.timeSelectionSession.selectedIndex,
                        by: offset,
                        count: candidates.count
                      ) else { return }
                self.timeSelectionSession.select(index: index)
                self.showTimeFormatCandidates(client: sender)
            }
        )
    }

    private func recordTimeFormatSelection(_ candidate: TimeFormatCandidate) {
        guard Self.diagnosticConfiguration.enables(.learning),
              let preferenceID = candidate.preferenceID else {
            return
        }
        candidateSelectionHistoryStore.record(preferenceID, readings: [])
    }

    /// Goes back from the formats to the rail at the time or range chosen
    /// before; formats still loading are discarded
    private func returnToTimeSelection(client sender: Any) {
        candidateSearchCoordinator.cancel(.timeFormat)
        primaryCandidatePanel.hideImmediately()
        let previous: TimePanelResult
        if let range = timeSelectionSession.returnToRangeSelection() {
            previous = .range(range)
        } else if let time = timeSelectionSession.returnToTimeSelection() {
            previous = .time(time)
        } else {
            clearTimeSelection()
            return
        }
        panelCoordinator.resumeTimeSelection(
            at: previous,
            fallback: inputLocation(for: sender)
        )
    }

    /// Every way the time input ends releases its keys; the document was
    /// not touched
    private func clearTimeSelection() {
        if Self.timePanelController === self
            || Self.timePanelController == nil {
            TimeKeyCapture.shared.end()
            Self.timePanelController = nil
        }
        if let observer = timeApplicationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            timeApplicationObserver = nil
        }
        if timeSelectionSession.isSelectingFormat {
            primaryCandidatePanel.hide()
        }
        timeInputClient = nil
        timeInsertionTarget = nil
        candidateSearchCoordinator.cancel(.timeFormat)
        timeSelectionSession.reset()
        panelCoordinator.clearTimePresentation()
    }

    private func beginBookmarkSearch(client sender: Any) -> Bool {
        guard inputBuffer.isEmpty,
              dictionaryRegistrationSession == nil else {
            NSSound.beep()
            return true
        }
        // A chosen next input is marked text, which the context refuses
        endNextInputBeforeSeparatePanel(client: sender)
        let anchorFrame = inputLocation(for: sender)
        // Selected text stays as it is during the search and the URL
        // replaces it
        guard let context = BookmarkInsertionContext(
            client: sender,
            anchorFrame: anchorFrame
        ) else {
            NSSound.beep()
            return true
        }
        hideConversionPanels()
        emojiWindow.hide()
        previewWindow.hide()
        symbolTipsWindow.hide()
        clearCalendarSelection()
        clearTimeSelection()
        finishSelectionBracketChoice()
        finishClipboardReconversion()
        finishInputHistory()
        clearBookmarkSearch()
        clearMapSearch()
        if let owner = Self.bookmarkPanelController, owner !== self {
            owner.clearBookmarkSearch()
        }
        guard PanelKeyCapture.bookmark.begin() else {
            NSSound.beep()
            return true
        }
        Self.bookmarkPanelController = self
        bookmarkInsertionContext = context
        bookmarkConversionAnchor = nil
        bookmarkSearchSession.begin()
        showBookmarkCandidates()

        loadBookmarkIndex(client: sender)
        watchSyncedBrowserData(client: sender)
        return true
    }

    /// The lists the Chrome extension last synced, readable while Chrome
    /// is closed; Chrome's own profile files are not read. The index is
    /// shared with earlier searches and rebuilt off the main thread only
    /// when the synced files changed, so the list never shows pages of
    /// files removed since
    private func loadBookmarkIndex(client sender: Any) {
        let store = BrowserSearchIndexStore.shared
        candidateSearchCoordinator.start(
            .bookmarkLoad,
            query: UUID().uuidString,
            operation: { () async -> BrowserSearchIndex in
                await Task.detached(priority: .userInitiated) {
                    store.currentIndex()
                }.value
            },
            validate: { [weak self] in
                guard let self else { return false }
                return self.bookmarkSearchSession.isSearching
                    && self.bookmarkInsertionContext?.matches(sender) == true
            },
            apply: { [weak self] index in
                guard let self else { return }
                self.bookmarkSearchSession.replaceIndex(index)
                self.searchBookmarks()
            },
            retainQueryAfterCompletion: false
        )
    }

    /// The request of the search running now, so the same one is not
    /// started again while it runs
    private var runningBookmarkSearch: BookmarkSearchSession.Request?

    /// Searches what is typed now off the main thread, once for each
    /// search text and version of the data; a newer search cancels the
    /// running one, and pages that come back for an earlier search text,
    /// earlier data or a search that ended are dropped. The files are
    /// checked too, so a sync or removal is searched as it is
    private func searchBookmarks() {
        guard let search = bookmarkSearchSession.pendingSearch else {
            if bookmarkSearchSession.isListCurrent {
                candidateSearchCoordinator.cancel(.bookmarkSearch)
                runningBookmarkSearch = nil
            }
            return
        }
        guard runningBookmarkSearch != search.request else { return }
        runningBookmarkSearch = search.request
        let store = BrowserSearchIndexStore.shared
        let cancellation = SearchCancellation()
        candidateSearchCoordinator.start(
            .bookmarkSearch,
            query: UUID().uuidString,
            operation: { () async throws
                -> (index: BrowserSearchIndex, request: BookmarkSearchSession.Request,
                    pages: BrowserSearchResults) in
                try await withTaskCancellationHandler {
                    try await Task.detached(priority: .userInitiated) {
                        let index = store.currentIndex()
                        let search = search.rebased(on: index)
                        guard let pages = search.run(isCancelled: {
                            cancellation.isCancelled
                        }) else {
                            throw CancellationError()
                        }
                        return (index, search.request, pages)
                    }.value
                } onCancel: {
                    cancellation.cancel()
                }
            },
            validate: { [weak self] in
                self?.bookmarkSearchSession.isSearching == true
            },
            apply: { [weak self] result in
                guard let self else { return }
                self.runningBookmarkSearch = nil
                self.bookmarkSearchSession.replaceIndex(result.index)
                if self.bookmarkSearchSession.applySearchResults(
                    result.pages,
                    for: result.request
                ) {
                    self.showBookmarkCandidates()
                    self.updateBookmarkPreview()
                }
                // What was typed meanwhile is searched next
                self.searchBookmarks()
            },
            retainQueryAfterCompletion: false,
            onCancel: { [weak self] in
                if self?.runningBookmarkSearch == search.request {
                    self?.runningBookmarkSearch = nil
                }
            }
        )
    }

    /// Lists the pages for what is searched now before a key acts on the
    /// list, so Return or an arrow never acts on pages of an earlier
    /// search text that is still being searched
    private func finishBookmarkSearchNow() {
        guard bookmarkSearchSession.stage == .searching,
              !bookmarkSearchSession.isListCurrent else { return }
        candidateSearchCoordinator.cancel(.bookmarkSearch)
        runningBookmarkSearch = nil
        bookmarkSearchSession.searchNow()
        showBookmarkCandidates()
    }

    /// Before Return inserts a page: the files are checked, and when a
    /// sync or removal changed them the lists are found again from them. A
    /// page gone from the list it was selected in is not inserted, even
    /// when the other list has the same page; false then
    private func confirmSelectedBookmarkIsCurrent() -> Bool {
        guard bookmarkSearchSession.stage == .searching else { return false }
        let store = BrowserSearchIndexStore.shared
        // The page is known to the user when it was listed for what is
        // typed now, or when the user went to it
        let isPageMeant = bookmarkSearchSession.isListCurrent
            || bookmarkSearchSession.isSelectionChosen
        let selectedList = bookmarkSearchSession.activeList
        let selectedURL = bookmarkSearchSession.selectedBookmark?.url
        if let index = bookmarkSearchSession.index, !store.isCurrent(index) {
            bookmarkSearchSession.replaceIndex(store.currentIndex())
        }
        guard !bookmarkSearchSession.isListCurrent else { return true }
        finishBookmarkSearchNow()
        guard isPageMeant else { return true }
        guard let selectedList, let selectedURL,
              bookmarkSearchSession.selectBookmark(
                  url: selectedURL,
                  in: selectedList
              ) else {
            updateBookmarkPreview()
            return false
        }
        return true
    }

    /// Watches the synced files while the list is open, so a sync or a
    /// removal of the history shows without a key; the files themselves
    /// are compared before anything is read again
    private var syncedDataWatchers: [DispatchSourceFileSystemObject] = []

    private func watchSyncedBrowserData(client sender: Any) {
        stopWatchingSyncedBrowserData()
        let store = BrowserSearchIndexStore.shared
        let directories = [store.bookmarkDirectory, store.historyDirectory]
            .compactMap { $0 }
        // The parent too, for a directory made by the first sync
        let watched = directories + Set(directories.map {
            $0.deletingLastPathComponent()
        })
        for directory in watched {
            let descriptor = open(directory.path, O_EVTONLY)
            guard descriptor >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: descriptor,
                eventMask: [.write, .delete, .rename, .extend],
                queue: .main
            )
            source.setEventHandler { [weak self] in
                guard let self, self.bookmarkSearchSession.isSearching else { return }
                self.loadBookmarkIndex(client: sender)
            }
            source.setCancelHandler { close(descriptor) }
            source.resume()
            syncedDataWatchers.append(source)
        }
    }

    private func stopWatchingSyncedBrowserData() {
        syncedDataWatchers.forEach { $0.cancel() }
        syncedDataWatchers = []
    }

    /// The controller whose bookmark panel the captured keys operate
    private static weak var bookmarkPanelController: InputController?

    /// Keys taken as hot keys reach here instead of the application, only
    /// while the input target the search began in is unchanged
    static func handleBookmarkPanelCommand(_ command: PanelKeyCommand) {
        guard let controller = bookmarkPanelController,
              controller.bookmarkSearchSession.isActive else {
            PanelKeyCapture.bookmark.end()
            return
        }
        guard let client = controller.activeInputClient
                ?? (controller.client() as Any?),
              controller.bookmarkInsertionContext?.matches(client) == true else {
            controller.clearBookmarkSearch()
            return
        }
        controller.handleBookmarkCommand(command, client: client)
    }

    /// Keys for the two lists, from the hot keys while nothing is being
    /// converted and from the lists' own handling while they are operated
    /// during a conversion; other keys reach the normal handling instead
    private func handleBookmarkCommand(
        _ command: PanelKeyCommand,
        client sender: Any,
        isRepeat: Bool = false
    ) {
        defer { updateBookmarkSearchPresentation() }
        switch command {
        case .cancel:
            handleBookmarkEscape(client: sender)
        case .apply:
            // Return inserts the selected page's URL, of the pages found
            // for what is typed now and of the files as they are now
            if bookmarkSearchSession.stage == .searching {
                guard confirmSelectedBookmarkIsCurrent() else {
                    NSSound.beep()
                    return
                }
                commitSelectedBookmarkURL(client: sender)
            }
        case .previous, .backTab:
            moveBookmarkSelection(by: -1)
        case .next, .tab:
            moveBookmarkSelection(by: 1)
        case .left:
            crossBookmarkPanels(movingRight: false, client: sender)
        case .right:
            crossBookmarkPanels(movingRight: true, client: sender)
        case .deleteBackward:
            handleBookmarkDelete(client: sender, isRepeat: isRepeat)
        }
    }

    /// Delete edits the search text; with none left it closes the search
    /// as Esc does. A held key only edits, so it never closes the search
    /// on its own
    private func handleBookmarkDelete(client sender: Any, isRepeat: Bool) {
        if bookmarkSearchSession.isSearching,
           !bookmarkSearchSession.query.isEmpty {
            bookmarkSearchSession.deleteBackward()
            showBookmarkSearchText(in: sender)
            return
        }
        guard !isRepeat else { return }
        handleBookmarkEscape(client: sender)
    }

    private func isBookmarkPanelKey(_ event: NSEvent) -> Bool {
        [36, 76, 48, 51, 53, 123, 124, 125, 126].contains(event.keyCode)
    }

    /// While the search text is typed and converted, keys go through the
    /// normal handling and only the panel keys with nothing being converted
    /// come here; formats take every key
    private func handleBookmarkSearchEvent(
        _ event: NSEvent,
        client sender: Any
    ) -> Bool {
        // A key taken as a hot key never reaches here, so a key that does
        // was not handled yet, such as an arrow the hot key missed
        switch event.keyCode {
        case 53:
            handleBookmarkCommand(.cancel, client: sender)
        case 36, 76:
            handleBookmarkCommand(.apply, client: sender)
        case 48:
            handleBookmarkCommand(
                event.modifierFlags.contains(.shift) ? .backTab : .tab,
                client: sender
            )
        case 123:
            handleBookmarkCommand(.left, client: sender)
        case 124:
            handleBookmarkCommand(.right, client: sender)
        case 125:
            handleBookmarkCommand(.next, client: sender)
        case 126:
            handleBookmarkCommand(.previous, client: sender)
        case 51:
            handleBookmarkCommand(
                .deleteBackward,
                client: sender,
                isRepeat: event.isARepeat
            )
        default:
            break
        }
        return true
    }

    private func handleBookmarkEscape(client sender: Any) {
        clearBookmarkSearch(client: sender)
    }

    private func moveBookmarkSelection(by offset: Int) {
        guard bookmarkSearchSession.stage == .searching else { return }
        finishBookmarkSearchNow()
        bookmarkSearchSession.moveBookmarkSelection(by: offset)
        showBookmarkCandidates()
    }

    // MARK: Keys across the conversion panels and the two lists

    /// A panel the left and right arrows go to during the ⌥B search
    private enum BookmarkSearchPanel: Equatable {
        case standard
        case fuzzy
        case translation(Int)
        case filter
        case list(BrowserSearchList)
    }

    /// Keys while search text is converted. Left and right go across every
    /// panel shown; the others work on the panel gone to, and one a list
    /// does not take goes back to the conversion, where it works as usual
    private func handleBookmarkKeyWhileConverting(
        _ event: NSEvent,
        client sender: Any
    ) -> Bool? {
        guard bookmarkSearchSession.isSearching, !inputBuffer.isEmpty,
              dictionaryRegistrationSession == nil else { return nil }
        let key = InputKey(keyCode: event.keyCode)
        let operatesLists = bookmarkSearchSession.operatesListsWhileComposing
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
            if key != .other || isCandidateFilterShortcut(event) {
                leaveBookmarkLists()
            }
            return nil
        }
        switch key {
        case .leftArrow, .rightArrow:
            // Within a row of the filter panel its own items come first
            guard operatesLists || candidateFilterCoordinator.focusedItem == nil else {
                return nil
            }
            crossBookmarkPanels(movingRight: key == .rightArrow, client: sender)
            return true
        case .upArrow, .downArrow:
            if operatesLists {
                handleBookmarkCommand(key == .upArrow ? .previous : .next, client: sender)
                return true
            }
            guard selectedCandidateIndex == nil, selectedFuzzyCandidateIndex == nil,
                  translationCandidateSession.selection == nil,
                  !isFilteringCandidates else { return nil }
            if currentCandidates.isEmpty, !fuzzyCandidateSession.isEmpty {
                return selectFuzzyCandidate(index: 0, client: sender)
            }
            return moveDisplayedCandidate(key == .upArrow ? .up : .down, client: sender)
        case .tab where operatesLists:
            handleBookmarkCommand(
                event.modifierFlags.contains(.shift) ? .backTab : .tab,
                client: sender
            )
            return true
        case .returnKey where operatesLists:
            handleBookmarkCommand(.apply, client: sender)
            return true
        default:
            leaveBookmarkLists()
            return nil
        }
    }

    /// The panels with something to select, where they stand now
    private var selectableBookmarkSearchPanels: [(panel: BookmarkSearchPanel, frame: NSRect)] {
        var panels: [(panel: BookmarkSearchPanel, frame: NSRect)] = []
        if !inputBuffer.isEmpty {
            if primaryCandidatePanel.isVisible, !currentCandidates.isEmpty {
                panels.append((.standard, primaryCandidatePanel.frame))
            }
            if let frame = secondaryCandidatePanel.rowsFrame, !fuzzyCandidateSession.isEmpty {
                panels.append((.fuzzy, frame))
            }
            if let source = currentTranslationSource,
               translationCandidateSession.isShowingTranslations(of: source) {
                panels += panelCoordinator.translationCandidateRowsFrames.enumerated()
                    .map { (.translation($0.offset), $0.element) }
            }
            if isFilteringCandidates,
               let frame = panelCoordinator.candidateFilterPanel.visibleFrame {
                panels.append((.filter, frame))
            }
        }
        for list in BrowserSearchList.allCases
        where !bookmarkSearchSession.results[list].isEmpty {
            if let frame = bookmarkPanel.rowsFrame(of: list) {
                panels.append((.list(list), frame))
            }
        }
        return panels
    }

    /// The panel the keys act on and the row selected in it; the first
    /// conversion panel while no candidate is selected
    private var operatedBookmarkSearchPanel: (panel: BookmarkSearchPanel, row: Int) {
        if bookmarkSearchSession.operatesLists, let list = bookmarkSearchSession.activeList {
            let page = bookmarkSearchSession.pageRange(
                in: list,
                pageSize: Self.maximumCandidateCount
            )
            let index = bookmarkSearchSession.highlightedIndex(in: list) ?? page.lowerBound
            return (.list(list), index - page.lowerBound)
        }
        if let selection = translationCandidateSession.selection {
            return (.translation(selection.groupIndex), selection.candidateIndex)
        }
        if let item = candidateFilterCoordinator.focusedItem {
            return (.filter, item.row)
        }
        if let index = selectedFuzzyCandidateIndex {
            return (.fuzzy, index % Self.maximumCandidateCount)
        }
        guard primaryCandidatePanel.isVisible, !currentCandidates.isEmpty else {
            return (.fuzzy, 0)
        }
        return (.standard, (selectedCandidateIndex ?? 0) % Self.maximumCandidateCount)
    }

    /// To the panel beside, at the same row or the nearest one it has. The
    /// search text is neither committed nor changed by it
    private func crossBookmarkPanels(movingRight: Bool, client sender: Any) {
        guard bookmarkSearchSession.isSearching else { return }
        finishBookmarkSearchNow()
        let row = operatedBookmarkSearchPanel.row
        // What is typed in the filter can change the candidates and so
        // where the panels are
        if candidateFilterCoordinator.focusedItem != nil {
            confirmCandidateFilterInput(client: sender)
        }
        let current = operatedBookmarkSearchPanel.panel
        let panels = selectableBookmarkSearchPanels
        guard let position = panels.firstIndex(where: { $0.panel == current }),
              let next = BookmarkPanelLayout.neighbor(
                  of: position,
                  in: panels.map(\.frame),
                  movingRight: movingRight
              ) else { return }
        noteNavigation("crossBookmarkPanels to=\(panels[next].panel)")
        switch panels[next].panel {
        case .standard:
            let page = displayedCandidatePageRange
            operateStandardCandidate(
                at: min(page.lowerBound + row, page.upperBound - 1),
                client: sender
            )
        case .fuzzy:
            let start = (selectedFuzzyCandidateIndex ?? 0)
                / Self.maximumCandidateCount * Self.maximumCandidateCount
            operateFuzzyCandidate(
                at: min(start + row, fuzzyCandidateSession.candidates.count - 1),
                client: sender
            )
        case let .translation(group):
            let count = translationCandidateSession.visibleGroups.indices.contains(group)
                ? translationCandidateSession.visibleGroups[group].candidates.count : 0
            operateTranslationCandidate(
                TranslationCandidateSelection(
                    groupIndex: group,
                    candidateIndex: min(row, max(count - 1, 0))
                ),
                client: sender
            )
        case .filter:
            leaveBookmarkLists()
            endTranslationSelection(client: sender)
            focusCandidateFilterItem(
                .endItem(inRow: row, onRight: !movingRight),
                client: sender
            )
        case let .list(list):
            let page = bookmarkSearchSession.pageRange(
                in: list,
                pageSize: Self.maximumCandidateCount
            )
            operateBookmarkList(
                list,
                at: min(page.lowerBound + row, page.upperBound - 1),
                client: sender
            )
        }
    }

    private func operateStandardCandidate(at index: Int, client sender: Any) {
        leaveBookmarkLists()
        candidateFilterCoordinator.endEditing()
        translationCandidateSession.clearSelection()
        panelCoordinator.clearTranslationCandidateSelection()
        selectedFuzzyCandidateIndex = nil
        // Translations of the fuzzy candidate left have no source now
        if translationCandidateSession.visibleChannel == .fuzzy {
            cancelCandidateTranslation()
            hideTranslationCandidatePanels()
        }
        secondaryCandidatePanel.clearSelection()
        _ = selectCandidate(index: index, client: sender)
    }

    private func operateFuzzyCandidate(at index: Int, client sender: Any) {
        leaveBookmarkLists()
        translationCandidateSession.clearSelection()
        panelCoordinator.clearTranslationCandidateSelection()
        _ = selectFuzzyCandidate(index: index, client: sender)
    }

    private func operateTranslationCandidate(
        _ selection: TranslationCandidateSelection,
        client sender: Any
    ) {
        leaveBookmarkLists()
        guard let candidate = translationCandidateSession.select(
            selection,
            returningToFuzzy: selectedFuzzyCandidateIndex != nil
        ) else { return }
        _ = showTranslationCandidateSelection(candidate, client: sender)
    }

    /// The keys go to a page of the list. A candidate selected in the
    /// conversion stays in the input position and is gone back to
    private func operateBookmarkList(
        _ list: BrowserSearchList,
        at index: Int,
        client sender: Any
    ) {
        let operatedLists = bookmarkSearchSession.operatesLists
        bookmarkSearchSession.selectBookmark(at: index, in: list)
        if !inputBuffer.isEmpty, !operatedLists {
            endTranslationSelection(client: sender)
            if candidateFilterCoordinator.focusedItem != nil {
                candidateFilterCoordinator.endEditing()
                showCandidateFilterPanel(client: sender)
            }
            bookmarkSearchSession.setOperatesListsWhileComposing(true)
            primaryCandidatePanel.clearSelection()
            secondaryCandidatePanel.clearSelection()
            // The one preview goes from the candidate to the page
            candidateSearchCoordinator.cancel(.dictionaryDefinition)
            previewWindow.hide()
            updateCandidateDeletionShortcutCapture()
        }
        showBookmarkCandidates()
        updateBookmarkPreview()
    }

    /// From a translation back to the candidate translated, which is shown
    /// in the input position again
    private func endTranslationSelection(client sender: Any) {
        guard translationCandidateSession.selection != nil else { return }
        translationCandidateSession.clearSelection()
        panelCoordinator.clearTranslationCandidateSelection()
        if let candidate = fuzzyCandidateSession.selectedCandidate {
            setMarkedText(
                candidate.storageText + fuzzySuffix + compositionSuffix,
                in: sender
            )
        } else if let selectedCandidateIndex,
                  currentCandidateModels.indices.contains(selectedCandidateIndex) {
            showSelectedCandidateInComposition(
                currentCandidateModels[selectedCandidateIndex],
                in: sender
            )
        }
    }

    /// The keys go back to the conversion, at the candidate selected there
    private func leaveBookmarkLists() {
        guard bookmarkSearchSession.operatesListsWhileComposing else { return }
        bookmarkSearchSession.setOperatesListsWhileComposing(false)
        closeBookmarkPreview()
        if let selectedFuzzyCandidateIndex {
            secondaryCandidatePanel.select(
                index: selectedFuzzyCandidateIndex % Self.maximumCandidateCount
            )
        } else if let selectedCandidateIndex {
            primaryCandidatePanel.select(
                index: selectedCandidateIndex % Self.maximumCandidateCount
            )
        }
        updateCandidateDeletionShortcutCapture()
    }

    /// The candidate highlighted in a conversion panel; none while the keys
    /// go to the lists, so only one row of all the panels is highlighted
    private func highlightedConversionRow(_ row: Int?) -> Int? {
        bookmarkSearchSession.operatesListsWhileComposing ? nil : row
    }

    /// A row clicked in a list of the search takes the keys there, without
    /// inserting it
    private func operateByClick(_ action: (Any) -> Void) {
        guard bookmarkSearchSession.isSearching,
              dictionaryRegistrationSession == nil,
              !emojiWindow.isVisible,
              let client = activeInputClient ?? (client() as Any?),
              bookmarkInsertionContext?.matches(client) == true else { return }
        action(client)
        updateBookmarkSearchPresentation()
        updateCandidateDeletionShortcutCapture()
    }

    // MARK: Mouse on the conversion candidates

    /// What a click or a scroll on the candidates does, only while they are
    /// those of the input shown and the input target is unchanged
    private func operateCandidatesByMouse(
        shownFor snapshot: InputSessionSnapshot?,
        _ action: (Any) -> Void
    ) {
        guard let snapshot, !inputBuffer.isEmpty,
              inputSession.accepts(
                snapshot,
                controllerID: controllerID,
                isActive: lifecycleCoordinator.isActive
              ),
              !SecureInputDetector.isEnabled,
              let client = activeInputClient as? IMKTextInput else { return }
        if bookmarkSearchSession.isActive,
           bookmarkInsertionContext?.matches(client) != true { return }
        if mapSearchSession.isActive,
           mapInsertionContext?.matches(client) != true { return }
        // With the emoji panel open, the candidates are of its search text
        if emojiWindow.isVisible,
           !isEditingEmojiSearch || emojiWindow.isSearchConfirmed { return }
        action(client)
        if isEditingEmojiSearch, !emojiWindow.isSearchConfirmed {
            updateEmojiSearchFromComposition()
        }
        updateBookmarkSearchPresentation()
        updateMapSearchPresentation()
        updateCandidateDeletionShortcutCapture()
    }

    /// Confirms a candidate as Return does: into the document, a search
    /// text, or the entry being registered
    private func confirmStandardCandidate(at index: Int, client sender: Any) {
        leaveBookmarkLists()
        translationCandidateSession.clearSelection()
        selectedFuzzyCandidateIndex = nil
        selectedCandidateIndex = index
        if emojiWindow.isVisible {
            confirmEmojiSearch(client: sender)
        } else if dictionaryRegistrationSession != nil {
            _ = confirmDictionaryRegistration(client: sender)
        } else {
            _ = handleReturnKey(client: sender)
        }
    }

    private func confirmFuzzyCandidate(at index: Int, client sender: Any) {
        leaveBookmarkLists()
        translationCandidateSession.clearSelection()
        guard let candidate = fuzzyCandidateSession.select(index: index) else {
            return
        }
        if emojiWindow.isVisible {
            confirmEmojiSearch(client: sender)
        } else if dictionaryRegistrationSession != nil {
            _ = confirmDictionaryRegistration(client: sender)
        } else {
            _ = acceptFuzzyCandidate(candidate, suffix: "", client: sender)
        }
    }

    private func confirmTranslationCandidate(
        _ candidate: Candidate,
        client sender: Any
    ) {
        if emojiWindow.isVisible {
            confirmEmojiSearch(translation: candidate.storageText, client: sender)
        } else if dictionaryRegistrationSession != nil {
            addToDictionaryRegistration(candidate.storageText, client: sender)
        } else {
            commit(
                candidate.storageText,
                to: sender,
                remainder: compositionSuffix
            )
        }
    }

    private func turnStandardCandidatePage(by offset: Int, client sender: Any) {
        func nextIndex() -> Int? {
            Self.indexTurningPage(
                from: selectedCandidateIndex,
                by: offset,
                count: currentCandidateModels.count
            )
        }
        guard nextIndex() != nil else { return }
        // What is typed in the filter is applied first, as when the arrows
        // leave the filter, which can change the candidates
        if candidateFilterCoordinator.focusedItem != nil {
            confirmCandidateFilterInput(client: sender)
        }
        guard let index = nextIndex() else { return }
        operateStandardCandidate(at: index, client: sender)
    }

    private func setFuzzyCandidateMouseActions(for page: FuzzyCandidatePage) {
        let snapshot = currentInputSessionSnapshot()
        let shown = fuzzyCandidateSession.candidates
        secondaryCandidatePanel.onRowClick = { [weak self] row in
            guard let self, self.fuzzyCandidateSession.candidates == shown,
                  page.candidates.indices.contains(row),
                  let index = shown.firstIndex(of: page.candidates[row])
            else { return }
            self.operateCandidatesByMouse(shownFor: snapshot) { client in
                self.confirmFuzzyCandidate(at: index, client: client)
            }
        }
        secondaryCandidatePanel.onPageScroll = { [weak self] offset in
            guard let self, self.fuzzyCandidateSession.candidates == shown,
                  let index = Self.indexTurningPage(
                    from: self.selectedFuzzyCandidateIndex,
                    by: offset,
                    count: shown.count
                  ) else { return }
            self.operateCandidatesByMouse(shownFor: snapshot) { client in
                self.operateFuzzyCandidate(at: index, client: client)
            }
        }
    }

    /// The selected page's URL, as plain text, replaces the search text in
    /// the input position; bookmarks and history pages alike
    private func commitSelectedBookmarkURL(client sender: Any) {
        guard let context = bookmarkInsertionContext,
              context.matches(sender),
              let textClient = sender as? IMKTextInput,
              let url = bookmarkSearchSession.selectedBookmark?.url,
              !url.isEmpty else {
            NSSound.beep()
            return
        }
        symbolTipsWindow.hide()
        // The selection the search began on, when it is still the same text;
        // otherwise nothing is put anywhere
        if context.replacesSelection {
            guard context.stillSelects(sender) else {
                clearBookmarkSearch(client: sender)
                NSSound.beep()
                return
            }
            clearBookmarkSearch(client: sender)
            isInsertingCommittedText = true
            textClient.insertText(url, replacementRange: context.selectedRange)
            isInsertingCommittedText = false
            return
        }
        let markedRange = textClient.markedRange()
        let replacementRange = markedRange.location != NSNotFound
            && markedRange.length > 0
            ? markedRange
            : NSRange(location: NSNotFound, length: 0)
        // Search text still being converted goes too, neither committed
        // nor learned; the URL takes its place
        if !inputBuffer.isEmpty {
            cancelInputCandidateSearches()
            cancelCandidateTranslation()
            candidateSearchCoordinator.cancel(.dictionaryDefinition)
            clearInputBuffer()
            reconversionOriginal = nil
            clearCandidateState(includingFuzzy: true)
            hideConversionPanels()
        }
        clearBookmarkSearch()
        clearMapSearch()
        isInsertingCommittedText = true
        textClient.insertText(url, replacementRange: replacementRange)
        isInsertingCommittedText = false
    }

    private var bookmarkPanel: BookmarkPanelController {
        panelCoordinator.bookmarkPanel
    }

    /// What the conversion panels cover now, so the map panel opens beside
    /// them instead of over them
    private var occupiedConversionFrame: NSRect? {
        var frames = [
            primaryCandidatePanel.visibleFrame,
            secondaryCandidatePanel.visibleFrame,
            panelCoordinator.candidateFilterPanel.visibleFrame
        ].compactMap { $0 }
        frames += panelCoordinator.visibleTranslationCandidateFrames
        guard var result = frames.first else { return nil }
        for frame in frames.dropFirst() { result = result.union(frame) }
        return result
    }

    /// Where the conversion panels were last placed for, while the search
    /// text is converted
    private var bookmarkConversionAnchor: NSRect?

    /// The input position, which no panel of the search covers
    private var bookmarkInputFrames: [NSRect] {
        [
            bookmarkInsertionContext?.anchorFrame,
            inputBuffer.isEmpty ? nil : bookmarkConversionAnchor
        ].compactMap { $0 }
    }

    /// The lists with something to show, with the conversion panels on
    /// screen; one the search found nothing in has no panel
    private func showBookmarkCandidates() {
        guard let context = bookmarkInsertionContext else { return }
        // With no page left in either list, the keys go back to the
        // conversion
        if bookmarkSearchSession.activeList == nil { leaveBookmarkLists() }
        // On selected text, the search text is not in the input position;
        // it is shown once, under the first list, or alone with no list
        let typedSearch = bookmarkSearchSession.query + compositionAsTyped
        let shownSearch = context.replacesSelection && !typedSearch.isEmpty
            ? typedSearch : nil
        let shownLists = BrowserSearchList.allCases
            .filter(bookmarkSearchSession.isListShown)
        func content(_ list: BrowserSearchList) -> BookmarkPanelController.Content? {
            guard shownLists.contains(list) else { return nil }
            return bookmarkListContent(
                list,
                caption: list == shownLists.first ? shownSearch : nil
            )
        }
        panelCoordinator.showBookmarkLists(
            BookmarkPanelController.Contents(
                lists: BrowserSearchLists(
                    bookmarks: content(.bookmarks),
                    history: content(.history)
                ),
                searchText: shownLists.isEmpty ? shownSearch : nil
            ),
            inputFrames: bookmarkInputFrames,
            translationsOnLeft: translationCandidateSession.visibleChannel?
                .extendsLeft ?? true
        )
    }

    private func bookmarkListContent(
        _ list: BrowserSearchList,
        caption: String?
    ) -> BookmarkPanelController.Content {
        let pageRange = bookmarkSearchSession.pageRange(
            in: list,
            pageSize: Self.maximumCandidateCount
        )
        let pages = Array(bookmarkSearchSession.results[list][pageRange])
        // A message row has no icon and nothing to select
        let message = bookmarkSearchSession.loadErrorMessage(in: list)
        return BookmarkPanelController.Content(
            // The title only, after the icon of its kind
            rows: message.map { [$0] }
                ?? pages.map { $0.title.isEmpty ? $0.url : $0.title },
            icons: message == nil ? pages.map(CandidateRowIcon.init) : [],
            caption: caption,
            selectedIndex: bookmarkSearchSession.highlightedIndex(in: list).map {
                $0 - pageRange.lowerBound
            },
            reservesEmptyRow: bookmarkSearchSession.isAwaitingFirstResults,
            onRowClick: { [weak self] row in
                guard pages.indices.contains(row) else { return }
                self?.selectClickedPage(pages[row].url, in: list)
            },
            onRowDoubleClick: { [weak self] row in
                guard pages.indices.contains(row) else { return }
                self?.insertDoubleClickedPage(pages[row].url, in: list)
            },
            onPageScroll: { [weak self] offset in
                self?.turnBookmarkPage(by: offset, in: list)
            }
        )
    }

    /// A page clicked is selected; Return or a double click inserts it. A
    /// page clicked on a list still being searched again is found on the new
    /// one, and nothing is selected when it is not there
    private func selectClickedPage(_ url: String, in list: BrowserSearchList) {
        operateByClick { client in
            finishBookmarkSearchNow()
            guard let index = bookmarkSearchSession.results[list].firstIndex(where: {
                $0.url == url
            }) else { return }
            operateBookmarkList(list, at: index, client: client)
        }
    }

    /// The first click selected the page, and the second inserts it as
    /// Return does, unless another page is in its place by then
    private func insertDoubleClickedPage(_ url: String, in list: BrowserSearchList) {
        operateByClick { client in
            guard bookmarkSearchSession.operatesLists,
                  bookmarkSearchSession.activeList == list,
                  bookmarkSearchSession.selectedBookmark?.url == url else { return }
            handleBookmarkCommand(.apply, client: client)
        }
    }

    private func turnBookmarkPage(by offset: Int, in list: BrowserSearchList) {
        operateByClick { client in
            finishBookmarkSearchNow()
            let current = bookmarkSearchSession.highlightedIndex(in: list)
                ?? bookmarkSearchSession.pageRange(
                    in: list,
                    pageSize: Self.maximumCandidateCount
                ).lowerBound
            guard let index = Self.indexTurningPage(
                from: current,
                by: offset,
                count: bookmarkSearchSession.results[list].count
            ) else { return }
            operateBookmarkList(list, at: index, client: client)
        }
    }

    /// Shows the search text, the committed query and what is being typed,
    /// in the input position; nothing of it is in the document, and the
    /// URL inserted replaces it
    private func showBookmarkSearchText(in sender: Any) {
        if inputBuffer.isEmpty {
            setMarkedText(bookmarkSearchSession.query, in: sender)
        } else {
            updateMarkedText(in: sender)
        }
    }

    /// The conversions offered now are searched before one is chosen
    private func followBookmarkSearchComposition() {
        guard bookmarkSearchSession.isSearching else { return }
        bookmarkSearchSession.setComposition(
            inputBuffer,
            conversions: Array(currentCandidates.prefix(Self.maximumCandidateCount))
        )
    }

    /// After every key while searching: the lists follow what is typed,
    /// keys are taken from the application only while nothing is being
    /// converted, and the lists stay beside the conversion candidates
    private func updateBookmarkSearchPresentation() {
        guard bookmarkSearchSession.isActive else { return }
        followBookmarkSearchComposition()
        let capturesKeys = inputBuffer.isEmpty
        if capturesKeys, !PanelKeyCapture.bookmark.isCapturing {
            _ = PanelKeyCapture.bookmark.begin()
        } else if !capturesKeys, PanelKeyCapture.bookmark.isCapturing {
            PanelKeyCapture.bookmark.end()
        }
        searchBookmarks()
        showBookmarkCandidates()
        updateBookmarkPreview()
    }

    /// Lays all the panels of the search out again after a conversion panel
    /// opened, closed or changed its size, such as the second panel of
    /// corrected candidates
    private func realignBookmarkPanel() {
        guard bookmarkSearchSession.isActive else { return }
        followBookmarkSearchComposition()
        showBookmarkCandidates()
        updateBookmarkPreview()
    }

    /// The URL the bookmark preview shows now, nil while it is closed
    private var bookmarkPreviewURL: URL?

    /// What the preview keeps off during the search; empty otherwise
    private var previewAvoidedFrames: [NSRect] {
        bookmarkSearchSession.isActive
            ? panelCoordinator.occupiedFrames + bookmarkInputFrames
            : []
    }

    /// The selected page beside its list, opened directly without a search
    /// engine and without the default browser. There is one preview for all
    /// the panels: while the keys are in the conversion, it belongs to the
    /// conversion candidates and is only moved. Bookmarks and history pages
    /// are previewed alike
    private func updateBookmarkPreview() {
        guard bookmarkSearchSession.isActive,
              bookmarkSearchSession.operatesLists,
              let list = bookmarkSearchSession.activeList,
              let bookmark = bookmarkSearchSession.selectedBookmark,
              let url = URL(string: bookmark.url),
              url.scheme?.lowercased() == "https",
              let panelFrame = bookmarkPanel.visibleFrame(of: list) else {
            closeBookmarkPreview()
            if bookmarkSearchSession.isActive, !bookmarkSearchSession.operatesLists,
               let conversionFrame = conversionPreviewFrame {
                previewWindow.moveInformationPanel(
                    beside: conversionFrame,
                    avoiding: previewAvoidedFrames
                )
            }
            return
        }
        // Only a new page is loaded; panels that moved move it only
        guard url != bookmarkPreviewURL else {
            previewWindow.moveInformationPanel(
                beside: panelFrame,
                avoiding: previewAvoidedFrames
            )
            return
        }
        bookmarkPreviewURL = url
        _ = previewWindow.show(
            url: url,
            panelTitle: url.host ?? bookmark.title,
            definitions: [],
            definitionsPending: false,
            showExternalInformation: true,
            presentsDefinitionPanel: false,
            presentsExternalInformationPanel: true,
            beside: panelFrame,
            avoiding: previewAvoidedFrames
        )
    }

    private func closeBookmarkPreview() {
        guard bookmarkPreviewURL != nil else { return }
        bookmarkPreviewURL = nil
        previewWindow.hide()
    }

    /// `client` removes the search text from the input position; without
    /// it the search ends where the client is no longer reachable
    private func clearBookmarkSearch(client sender: Any? = nil) {
        let wasActive = bookmarkSearchSession.isActive
            || bookmarkInsertionContext != nil
        let hadSearchText = !bookmarkSearchSession.searchText.isEmpty
        let keptSelection = bookmarkInsertionContext?.replacesSelection == true
        candidateSearchCoordinator.cancel(.bookmarkLoad)
        candidateSearchCoordinator.cancel(.bookmarkSearch)
        runningBookmarkSearch = nil
        stopWatchingSyncedBrowserData()
        // The shared index stays for the next search; only this one's
        // state ends
        bookmarkSearchSession.reset()
        bookmarkInsertionContext = nil
        bookmarkConversionAnchor = nil
        // Another controller's open panel keeps its keys
        if Self.bookmarkPanelController === self
            || Self.bookmarkPanelController == nil {
            PanelKeyCapture.bookmark.end()
            Self.bookmarkPanelController = nil
        }
        guard wasActive else { return }
        closeBookmarkPreview()
        bookmarkPanel.hide()
        // Nothing of a search on selected text was put in the document, so
        // nothing is taken out of it, and what was being typed is dropped
        // without reaching it
        if keptSelection {
            clearInputBuffer()
            clearCandidateState(includingFuzzy: true)
            cancelInputCandidateSearches()
            hideConversionPanels()
            return
        }
        if let sender, hadSearchText || !inputBuffer.isEmpty {
            // The document is left as it was before the search
            clearCompositionForSystemPaste(in: sender)
        }
    }

    // MARK: Map

    /// Search text typed for the bookmark or the map panel, which is not
    /// learned or predicted
    private var isTypingPanelSearch: Bool {
        bookmarkSearchSession.isSearching || mapSearchSession.isActive
    }

    /// The input is in the page of the Google Maps panel. What is typed
    /// there is converted as in any application, but is not learned, kept in
    /// the input history, looked up on the web or logged
    private var isTypingInGoogleMaps: Bool {
        lifecycleCoordinator.clientBundleIdentifier
            == GoogleMapsPanel.bundleIdentifier
    }

    /// The Google Maps panel open, one for every input session
    private static var googleMapsSession: GoogleMapsSession?
    private static let mapLinkCopyPanel = MapLinkCopyPanel()

    /// ⌥M opens Google Maps beside the input, whose text, cursor and
    /// selection are left as they are and are not told to the panel; again,
    /// it closes it. Nothing is opened under Secure Input
    private func openGoogleMaps(client sender: Any) -> Bool {
        if let session = Self.googleMapsSession {
            session.cancel()
            return true
        }
        guard inputBuffer.isEmpty,
              reconversionReadingChoice == nil,
              dictionaryRegistrationSession == nil,
              !SecureInputDetector.isEnabled,
              !isTypingInGoogleMaps,
              let application = NSWorkspace.shared.frontmostApplication,
              application.bundleIdentifier != GoogleMapsPanel.bundleIdentifier else {
            NSSound.beep()
            return true
        }
        endNextInputBeforeSeparatePanel(client: sender)
        let anchorFrame = inputLocation(for: sender)
        hideConversionPanels()
        emojiWindow.hide()
        previewWindow.hide()
        symbolTipsWindow.hide()
        clearCalendarSelection()
        clearTimeSelection()
        finishSelectionBracketChoice()
        finishClipboardReconversion()
        finishInputHistory()
        clearBookmarkSearch(client: sender)
        clearMapSearch(client: sender)
        Self.mapLinkCopyPanel.hide()
        let process = application.processIdentifier
        var target: MapInsertionTarget?
        if let textClient = client() {
            target = MapInsertionTarget(
                controller: self,
                client: textClient,
                anchorFrame: anchorFrame,
                applicationProcess: process
            )
        }
        let session = GoogleMapsSession(
            controller: self,
            target: target,
            applicationProcess: process,
            anchorFrame: anchorFrame,
            actions: GoogleMapsSession.Actions(
                attempt: { Self.attemptGoogleMapsReturn(of: $0, for: $1) },
                isUnchanged: { Self.isGoogleMapsTargetUnchanged($0) },
                ended: { Self.googleMapsSessionEnded($0, failedURL: $1) }
            )
        )
        Self.googleMapsSession = session
        session.start(shortcut: MyIMFeatureShortcut.map.shortcut)
        return true
    }

    /// Before a key is handled: the shortcut closes the panel, and any other
    /// key outside the panel may change the input it was opened from.
    /// Returns whether the key was the shortcut
    private func followGoogleMapsSession(on event: NSEvent) -> Bool {
        guard let session = Self.googleMapsSession else { return false }
        if MyIMFeatureShortcut.map.shortcut.matches(event) {
            session.cancel()
            return true
        }
        if !isTypingInGoogleMaps { session.invalidate() }
        return false
    }

    private static func googleMapsSessionEnded(
        _ session: GoogleMapsSession,
        failedURL: String?
    ) {
        if googleMapsSession === session { googleMapsSession = nil }
        if let failedURL {
            mapLinkCopyPanel.show(url: failedURL, near: session.anchorFrame)
        }
    }

    private static func isGoogleMapsTargetUnchanged(_ session: GoogleMapsSession) -> Bool {
        // Nothing is inserted without a target, so nothing can go astray
        guard let target = session.target else { return true }
        // Back in the panel already; compared when the URL is inserted
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier
                == session.applicationProcess else { return true }
        guard !SecureInputDetector.isEnabled,
              target.isKnownByText,
              let controller = activeController,
              let client = controller.client() else { return false }
        return target.isUnchanged(in: controller, client: client)
    }

    /// Whether the input the panel was opened from is back, being typed in
    /// by nothing else, and for a URL still as it was
    private static func attemptGoogleMapsReturn(
        of session: GoogleMapsSession,
        for purpose: GoogleMapsSession.Purpose
    ) -> GoogleMapsSession.Attempt {
        guard !SecureInputDetector.isEnabled else { return .refused }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier
                == session.applicationProcess,
              let controller = activeController,
              controller === session.controller,
              controller.lifecycleCoordinator.isActive,
              let client = controller.client() else { return .waiting }
        guard controller.inputBuffer.isEmpty,
              !controller.isOperationPanelOpen,
              controller.reconversionReadingChoice == nil,
              controller.dictionaryRegistrationSession == nil else { return .refused }
        switch purpose {
        case let .insertURL(url):
            guard let target = session.target else { return .refused }
            guard target.isUnchanged(in: controller, client: client) else {
                return .waiting
            }
            return .ready {
                controller.insertGoogleMapsURL(url, at: target.context, client: client)
            }
        case .openMapKit:
            return .ready {
                _ = controller.beginMapSearch(
                    client: controller.activeInputClient ?? client
                )
            }
        }
    }

    /// The URL as the page has it, at the cursor or over the selection just
    /// compared; it is not learned or kept
    private func insertGoogleMapsURL(
        _ url: String,
        at context: BookmarkInsertionContext,
        client: any IMKTextInput
    ) {
        isInsertingCommittedText = true
        client.insertText(
            url,
            replacementRange: context.replacesSelection
                ? context.selectedRange
                : NSRange(location: NSNotFound, length: 0)
        )
        isInsertingCommittedText = false
    }

    private var mapPanel: MapPanelController { panelCoordinator.map }

    /// The controller whose map panel the captured keys operate
    private static weak var mapPanelController: InputController?

    /// The MapKit panel, kept beside Google Maps while that is tried in
    /// daily use; selected text becomes the search text and the link
    /// replaces it. Nothing is opened under Secure Input
    private func beginMapSearch(client sender: Any) -> Bool {
        guard inputBuffer.isEmpty,
              dictionaryRegistrationSession == nil,
              !SecureInputDetector.isEnabled else {
            NSSound.beep()
            return true
        }
        // A chosen next input is marked text, which the context refuses
        endNextInputBeforeSeparatePanel(client: sender)
        let anchorFrame = inputLocation(for: sender)
        guard let context = BookmarkInsertionContext(
            client: sender,
            anchorFrame: anchorFrame
        ) else {
            NSSound.beep()
            return true
        }
        hideConversionPanels()
        emojiWindow.hide()
        previewWindow.hide()
        symbolTipsWindow.hide()
        clearCalendarSelection()
        clearTimeSelection()
        finishSelectionBracketChoice()
        finishClipboardReconversion()
        finishInputHistory()
        clearBookmarkSearch()
        clearMapSearch()
        if let owner = Self.mapPanelController, owner !== self {
            owner.clearMapSearch()
        }
        guard PanelKeyCapture.map.begin() else {
            NSSound.beep()
            return true
        }
        Self.mapPanelController = self
        mapInsertionContext = context
        mapSearchSession.begin(query: context.selectedText ?? "")
        mapPanel.onSelectPlace = { [weak self] index in
            self?.selectMapPlace(at: index)
        }
        mapPanel.onOutsideClick = { [weak self] in
            guard let self, self.mapSearchSession.isActive else { return }
            self.clearMapSearch(client: self.activeInputClient ?? (self.client() as Any?))
        }
        mapPanel.show(near: anchorFrame, avoiding: [])
        showMapSearchText(in: sender)
        updateMapSearchPresentation()
        return true
    }

    /// Keys taken as hot keys reach here instead of the application, only
    /// while the input target the map opened in is unchanged
    static func handleMapPanelCommand(_ command: PanelKeyCommand) {
        guard let controller = mapPanelController,
              controller.mapSearchSession.isActive else {
            PanelKeyCapture.map.end()
            return
        }
        guard let client = controller.activeInputClient
                ?? (controller.client() as Any?),
              controller.mapInsertionContext?.matches(client) == true else {
            controller.clearMapSearch()
            return
        }
        controller.handleMapCommand(command, client: client)
    }

    private func isMapPanelKey(_ event: NSEvent) -> Bool {
        [36, 76, 48, 51, 53, 123, 124, 125, 126].contains(event.keyCode)
    }

    /// Panel keys that were not taken as hot keys, with nothing converted
    private func handleMapSearchEvent(_ event: NSEvent, client sender: Any) -> Bool {
        switch event.keyCode {
        case 53: handleMapCommand(.cancel, client: sender)
        case 36, 76: handleMapCommand(.apply, client: sender)
        case 48:
            handleMapCommand(event.modifierFlags.contains(.shift) ? .backTab : .tab,
                             client: sender)
        case 125, 124: handleMapCommand(.next, client: sender)
        case 123, 126: handleMapCommand(.previous, client: sender)
        case 51: handleMapCommand(.deleteBackward, client: sender, isRepeat: event.isARepeat)
        default: break
        }
        return true
    }

    /// Return inserts the link of the committed text, without waiting for
    /// the map; the arrows and Tab go through the places found to check
    /// them; Delete edits the text and, with none left, closes the map as
    /// Esc does
    private func handleMapCommand(
        _ command: PanelKeyCommand,
        client sender: Any,
        isRepeat: Bool = false
    ) {
        switch command {
        case .cancel:
            clearMapSearch(client: sender)
            return
        case .apply:
            switch mapSearchSession.returnAction {
            case let .insert(text):
                insertMapLink(text, client: sender)
                return
            case .none:
                NSSound.beep()
            }
        case .previous, .left, .backTab:
            moveMapPlaceSelection(by: -1)
        case .next, .right, .tab:
            moveMapPlaceSelection(by: 1)
        case .deleteBackward:
            if !mapSearchSession.query.isEmpty {
                mapSearchSession.deleteBackward()
                showMapSearchText(in: sender)
            } else if !isRepeat {
                clearMapSearch(client: sender)
                return
            }
        }
        updateMapSearchPresentation()
    }

    /// The term changed: what was arranged or sent for the old one goes,
    /// and the new one is searched once typing pauses. Spaces alone clear
    /// the map's places and send nothing
    private func followMapSearchTerm() {
        let term = mapSearchSession.searchTerm
        guard term != mapScheduledTerm else { return }
        mapScheduledTerm = term
        mapSearchWork?.cancel()
        mapSearchWork = nil
        if mapSearchSession.pendingSearch == nil {
            mapPanel.cancelSearch()
        }
        mapPanel.showPlaces(mapSearchSession.places)
        guard mapSearchSession.needsSearch else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.startMapSearch(for: term)
        }
        mapSearchWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.mapSearchDelay, execute: work)
    }

    /// Sent to Apple's map service while the panel is open, only for a
    /// term still current in the same input target; an answer is taken
    /// only for the latest search of it. A failure, such as the service
    /// limiting searches, is not tried again on its own
    private func startMapSearch(for term: String) {
        mapSearchWork = nil
        guard mapSearchSession.isActive,
              mapSearchSession.searchTerm == term,
              let client = activeInputClient ?? (client() as Any?),
              mapInsertionContext?.matches(client) == true,
              let search = mapSearchSession.beginSearch() else { return }
        mapPanel.showPlaces([])
        mapPanel.search(search.term) { [weak self] result in
            DispatchQueue.main.async {
                guard let self,
                      self.mapSearchSession.pendingSearch == search.id,
                      self.mapSearchSession.searchedTerm == search.term else { return }
                switch result {
                case let .success(places):
                    guard self.mapSearchSession.acceptResults(places, for: search.id) else { return }
                    // The places kept, which the pin chosen refers to
                    self.mapPanel.showPlaces(self.mapSearchSession.places)
                case .failure:
                    self.mapSearchSession.failSearch(search.id)
                    self.mapPanel.showPlaces([])
                }
                self.updateMapSearchPresentation()
            }
        }
        updateMapSearchPresentation()
    }

    private func selectMapPlace(at index: Int) {
        guard mapSearchSession.isActive else { return }
        mapSearchSession.selectPlace(at: index)
        updateMapSearchPresentation()
    }

    private func moveMapPlaceSelection(by offset: Int) {
        guard !mapSearchSession.places.isEmpty else { return }
        mapSearchSession.movePlaceSelection(by: offset)
    }

    /// The Google Maps link of the search text, as plain text, replaces the
    /// search text, or the selection the map opened on when it is still
    /// the same text. Nothing the map search found goes into it
    private func insertMapLink(_ text: String, client sender: Any) {
        guard let context = mapInsertionContext,
              context.matches(sender),
              let textClient = sender as? IMKTextInput else {
            NSSound.beep()
            return
        }
        let link = GoogleMapsURL.string(forQuery: text)
        if context.replacesSelection {
            guard context.stillSelects(sender) else {
                clearMapSearch(client: sender)
                NSSound.beep()
                return
            }
            clearMapSearch(client: sender)
            isInsertingCommittedText = true
            textClient.insertText(link, replacementRange: context.selectedRange)
            isInsertingCommittedText = false
            return
        }
        let markedRange = textClient.markedRange()
        let replacementRange = markedRange.location != NSNotFound
            && markedRange.length > 0
            ? markedRange
            : NSRange(location: NSNotFound, length: 0)
        clearMapSearch()
        isInsertingCommittedText = true
        textClient.insertText(link, replacementRange: replacementRange)
        isInsertingCommittedText = false
    }

    /// The committed search text in the input position, as the bookmark
    /// search shows it; on selected text nothing is put there
    private func showMapSearchText(in sender: Any) {
        if inputBuffer.isEmpty {
            setMarkedText(mapSearchSession.query, in: sender)
        } else {
            updateMarkedText(in: sender)
        }
    }

    /// After every key: what is being typed, the keys taken only while
    /// nothing is converted, and the panel kept off the conversion panels
    private func updateMapSearchPresentation() {
        guard mapSearchSession.isActive, let context = mapInsertionContext else { return }
        // The kana of what is typed; looking through the candidates does
        // not change it
        mapSearchSession.setComposition(
            RomajiConverter().hiragana(from: inputBuffer, preservingUnconverted: true)
                ?? inputBuffer
        )
        followMapSearchTerm()
        let capturesKeys = inputBuffer.isEmpty
        if capturesKeys, !PanelKeyCapture.map.isCapturing {
            _ = PanelKeyCapture.map.begin()
        } else if !capturesKeys, PanelKeyCapture.map.isCapturing {
            PanelKeyCapture.map.end()
        }
        let selected = mapSearchSession.selectedPlace.map { mapSearchSession.places[$0] }
        var status: String?
        if mapSearchSession.pendingSearch != nil {
            status = "検索中…"
        } else if mapSearchSession.outcome == .notFound {
            status = "見つかりませんでした"
        } else if mapSearchSession.outcome == .failed {
            status = "検索できませんでした"
        }
        // On selected text nothing is shown in the input position, so the
        // search text is shown over the map instead
        let typed = context.replacesSelection && !mapSearchSession.searchText.isEmpty
            ? mapSearchSession.searchText : nil
        let note = [typed, status].compactMap { $0 }.joined(separator: "　")
        mapPanel.update(
            selection: selected?.coordinate,
            note: note.isEmpty ? nil : note
        )
        mapPanel.place(
            near: context.anchorFrame,
            avoiding: [occupiedConversionFrame].compactMap { $0 }
        )
    }

    private func discardMapSearchComposition(in sender: Any) {
        cancelInputCandidateSearches()
        cancelCandidateTranslation()
        clearInputBuffer()
        clearCandidateState(includingFuzzy: true)
        hideConversionPanels()
        previewWindow.hide()
        showMapSearchText(in: sender)
        updateMapSearchPresentation()
    }

    private func commitToMapSearch(_ value: String, client sender: Any) {
        cancelInputCandidateSearches()
        cancelCandidateTranslation()
        clearInputBuffer()
        reconversionOriginal = nil
        clearCandidateState(includingFuzzy: true)
        hideConversionPanels()
        previewWindow.hide()
        mapSearchSession.setComposition("")
        mapSearchSession.appendToQuery(value)
        showMapSearchText(in: sender)
        updateMapSearchPresentation()
    }

    /// `client` removes the search text from the input position. Nothing
    /// of the search, its places or the point is kept
    private func clearMapSearch(client sender: Any? = nil) {
        let wasActive = mapSearchSession.isActive || mapInsertionContext != nil
        let hadSearchText = !mapSearchSession.searchText.isEmpty
        let keptSelection = mapInsertionContext?.replacesSelection == true
        mapSearchSession.reset()
        mapInsertionContext = nil
        mapSearchWork?.cancel()
        mapSearchWork = nil
        mapScheduledTerm = nil
        if Self.mapPanelController === self || Self.mapPanelController == nil {
            PanelKeyCapture.map.end()
            Self.mapPanelController = nil
        }
        guard wasActive else { return }
        mapPanel.onSelectPlace = nil
        mapPanel.onOutsideClick = nil
        mapPanel.hide()
        if keptSelection {
            clearInputBuffer()
            clearCandidateState(includingFuzzy: true)
            cancelInputCandidateSearches()
            hideConversionPanels()
            return
        }
        if let sender, hadSearchText || !inputBuffer.isEmpty {
            clearCompositionForSystemPaste(in: sender)
        }
    }

    private func beginCandidateFilterInput(client sender: Any) -> Bool {
        guard !inputBuffer.isEmpty,
              isFilteringCandidates || !currentCandidates.isEmpty else {
            return false
        }
        if !isFilteringCandidates {
            candidateSession.beginFiltering()
            Self.candidateFilterDatabaseCache.refreshIfChanged()
            cancelInputCandidateSearches()
            cancelCandidateTranslation()
            hideTranslationCandidatePanels()
            secondaryCandidatePanel.hide()
            previewWindow.hide()
            selectedFuzzyCandidateIndex = nil
            selectedCandidateIndex = nil
            updateMarkedText(in: sender)
        }
        candidateFilterCoordinator.focus(
            candidateFilterCoordinator.lastFocusedItem
        )
        showPrimaryCandidatePanel(client: sender)
        showCandidateFilterPanel(client: sender)
        return true
    }

    /// The filter is open, with or without conditions
    private var isFilteringCandidates: Bool {
        candidateSession.unfilteredCandidates != nil
    }

    private func handleCandidateFilterInput(
        _ event: NSEvent,
        client sender: Any
    ) -> Bool {
        // The shortcut that opened the panel also goes back to the candidates
        if isCandidateFilterShortcut(event) {
            confirmCandidateFilterInput(client: sender)
            endCandidateFilterEditing(client: sender)
            return true
        }
        switch event.keyCode {
        case 36, 76:
            handleCandidateFilterReturn(client: sender)
            return true
        case 48:
            moveInCandidateFilter(
                by: event.modifierFlags.contains(.shift) ? -1 : 1,
                client: sender
            )
            return true
        case 123, 124, 125, 126:
            if let offset = CandidateFilterArrowNavigation.offset(
                forKeyCode: Int(event.keyCode)
            ) {
                moveByArrowWhileFiltering(
                    by: offset,
                    isHorizontal: CandidateFilterArrowNavigation.isHorizontal(
                        keyCode: Int(event.keyCode)
                    ),
                    client: sender
                )
            }
            return true
        case 51:
            deleteBackwardInCandidateFilter(client: sender)
            return true
        case 53:
            handleCandidateFilterEscape(client: sender)
            return true
        default:
            break
        }

        let flags = event.modifierFlags.intersection([.command, .control, .option])
        guard flags.isEmpty,
              let characters = event.characters,
              !characters.isEmpty,
              // Function keys come as private characters
              characters.unicodeScalars.allSatisfy({
                  $0.value >= 0x20 && $0.value != 0x7f
                      && !(0xf700...0xf8ff).contains($0.value)
              }) else {
            return true
        }
        typeInCandidateFilter(characters, client: sender)
        return true
    }

    private func typeInCandidateFilter(
        _ characters: String,
        client sender: Any
    ) {
        switch candidateFilterCoordinator.focusedItem {
        case .characterCount:
            if candidateFilterCoordinator.typeCharacterCount(characters) {
                showFilteredCandidates(client: sender)
            } else {
                showCandidateFilterPanel(client: sender)
            }
        case .contains:
            // Typing on after choosing a conversion confirms it, as in
            // ordinary conversion
            if candidateFilterCoordinator.draft?.selectedIndex != nil {
                confirmCandidateFilterInput(client: sender)
            }
            candidateFilterCoordinator.appendToDraft(characters)
            updateCandidateFilterChoices(client: sender)
        case let item?:
            if characters == " " {
                toggleCandidateFilterType(item, client: sender)
            }
        case nil:
            break
        }
    }

    /// Return confirms what is typed; with nothing typed it goes back to
    /// the candidates and never commits one
    private func handleCandidateFilterReturn(client sender: Any) {
        if candidateFilterCoordinator.hasUnconfirmedInput {
            confirmCandidateFilterInput(client: sender)
        } else {
            endCandidateFilterEditing(client: sender)
        }
    }

    /// An arrow while the filter is open, wherever the keys go: up and down
    /// stay in the panel they go to, left and right also cross to the other
    private func moveByArrowWhileFiltering(
        by offset: Int,
        isHorizontal: Bool,
        client sender: Any
    ) {
        let isEditingFilter = candidateFilterCoordinator.focusedItem != nil
        switch (isEditingFilter, isHorizontal) {
        case (true, true):
            moveHorizontallyInCandidateFilter(by: offset, client: sender)
        case (true, false):
            moveInCandidateFilter(by: offset, acrossRows: true, client: sender)
        case (false, true):
            enterCandidateFilterFromCandidates(by: offset, client: sender)
        case (false, false):
            _ = moveCandidate(offset > 0 ? .down : .up, client: sender)
        }
    }

    /// To the item beside in the same row, and from the end on the side of
    /// the candidates to the candidate in that row
    private func moveHorizontallyInCandidateFilter(
        by offset: Int,
        client sender: Any
    ) {
        if candidateFilterCoordinator.hasConversionChoices {
            moveInCandidateFilter(by: offset, client: sender)
            return
        }
        guard let item = candidateFilterCoordinator.focusedItem else { return }
        if let neighbor = item.movedWithinRow(by: offset) {
            focusCandidateFilterItem(neighbor, client: sender)
            return
        }
        if bookmarkSearchSession.isSearching {
            crossBookmarkPanels(movingRight: offset > 0, client: sender)
            return
        }
        guard (offset < 0)
            == panelCoordinator.isCandidateFilterRightOfCandidates else {
            return
        }
        confirmCandidateFilterInput(client: sender)
        // What is confirmed can change the candidates and their page
        let page = displayedCandidatePageRange
        guard !page.isEmpty else { return }
        candidateFilterCoordinator.endEditing()
        _ = selectCandidate(
            index: min(page.lowerBound + item.row, page.upperBound - 1),
            client: sender
        )
    }

    /// To the nearest item in the row of the candidate selected
    private func enterCandidateFilterFromCandidates(
        by offset: Int,
        client sender: Any
    ) {
        let isFilterOnRight = panelCoordinator.isCandidateFilterRightOfCandidates
        guard (offset > 0) == isFilterOnRight else { return }
        let page = displayedCandidatePageRange
        let row = (selectedCandidateIndex ?? page.lowerBound) - page.lowerBound
        focusCandidateFilterItem(
            .endItem(inRow: row, onRight: !isFilterOnRight),
            client: sender
        )
    }

    /// Among the conversions while there are any, otherwise among the
    /// items of the panel
    private func moveInCandidateFilter(
        by offset: Int,
        acrossRows: Bool = false,
        client sender: Any
    ) {
        if candidateFilterCoordinator.hasConversionChoices {
            _ = candidateFilterCoordinator.moveDraftSelection(by: offset)
            showCandidateFilterPanel(client: sender)
            return
        }
        guard let item = candidateFilterCoordinator.focusedItem else { return }
        focusCandidateFilterItem(
            acrossRows
                ? item.movedAcrossRows(by: offset)
                : item.moved(by: offset),
            client: sender
        )
    }

    private func focusCandidateFilterItem(
        _ item: CandidateFilterItem,
        client sender: Any
    ) {
        if candidateFilterCoordinator.focusedItem != item {
            confirmCandidateFilterInput(client: sender)
        }
        candidateFilterCoordinator.focus(item)
        showCandidateFilterPanel(client: sender)
    }

    /// With no candidate left the keys stay in the panel, where the
    /// conditions can be changed
    private func endCandidateFilterEditing(client sender: Any) {
        guard !currentCandidates.isEmpty else {
            NSSound.beep()
            return
        }
        candidateFilterCoordinator.endEditing()
        showCandidateFilterPanel(client: sender)
    }

    private func deleteBackwardInCandidateFilter(client sender: Any) {
        if candidateFilterCoordinator.deleteBackwardInFocusedItem() {
            showFilteredCandidates(client: sender)
        } else {
            updateCandidateFilterChoices(client: sender)
        }
    }

    private func toggleCandidateFilterType(
        _ item: CandidateFilterItem,
        client sender: Any
    ) {
        guard candidateFilterCoordinator.toggleCharacterType(item) else {
            return
        }
        showFilteredCandidates(client: sender)
    }

    /// A field clicked takes the keys; a character type clicked is switched
    /// and leaves the keys where they are
    private func handleCandidateFilterItemClick(_ item: CandidateFilterItem) {
        guard isFilteringCandidates, lifecycleCoordinator.isActive,
              !emojiWindow.isVisible,
              let client = activeInputClient ?? (client() as Any?) else { return }
        if item.characterTypeCondition == nil {
            focusCandidateFilterItem(item, client: client)
        } else {
            toggleCandidateFilterType(item, client: client)
        }
        updateCandidateDeletionShortcutCapture()
    }

    private func handleCandidateFilterEscape(client sender: Any) {
        switch candidateFilterCoordinator.cancelInputOrRemoveLastCondition(
            hasUnfilteredCandidates: isFilteringCandidates
        ) {
        case .refreshDraftChoices:
            updateCandidateFilterChoices(client: sender)
        case .showFilteredCandidates:
            showFilteredCandidates(client: sender)
        case .restoreUnfilteredCandidates:
            restoreUnfilteredCandidatesAfterRemovingFilters(client: sender)
        case .cancelDraft:
            break
        }
    }

    private func restoreUnfilteredCandidatesAfterRemovingFilters(
        client sender: Any
    ) {
        _ = candidateSession.restoreUnfilteredCandidates()
        selectedCandidateIndex = nil
        resetCandidateFilters()
        updateMarkedText(in: sender)
        showPrimaryCandidatePanel(client: sender)
    }

    private func updateCandidateFilterChoices(client sender: Any) {
        candidateFilterCoordinator.refreshChoices(
            queryVariants: { [self] input in
                candidateFilterQueryVariants(for: input)
            }
        )
        showCandidateFilterPanel(client: sender)
    }

    /// The conversions of the text, then the components its reading names
    private func candidateFilterQueryVariants(for input: String) -> [String] {
        CandidateFilterQuerySource(
            userEngine: dictionaryRuntime.userEngine,
            basicEngine: dictionaryRuntime.basicEngine,
            systemEngine: dictionaryRuntime.systemEngine
        ).candidates(
            for: input,
            selectionHistory: candidateSelectionHistoryStore.snapshot
        ) + Self.candidateFilterChoiceGenerator.components(for: input)
    }

    private var candidateFilterPanelContent:
        CandidateFilterPanelController.Content {
        .init(
            characterCountText: candidateFilterCoordinator.characterCountText,
            containsText: candidateFilterCoordinator.containsText,
            selectedCharacterTypes:
                candidateFilterCoordinator.selectedCharacterTypes,
            focusedItem: candidateFilterCoordinator.focusedItem
        )
    }

    /// Shows the panel beside the candidates in its current state, with the
    /// conversions of the text being typed under it
    private func showCandidateFilterPanel(client sender: Any) {
        guard isFilteringCandidates else { return }
        let panel = panelCoordinator.candidateFilterPanel
        panel.onItemClick = { [weak self] item in
            self?.handleCandidateFilterItemClick(item)
        }
        panelCoordinator.showCandidateFilter(
            candidateFilterPanelContent,
            // The client is asked only when nothing on screen gives a place
            near: primaryCandidatePanel.isVisible || panel.isVisible
                ? .zero
                : inputLocation(for: sender)
        )
        guard candidateFilterCoordinator.hasConversionChoices,
              let page = candidateFilterCoordinator.visibleDraftPage(
                  maximumCount: Self.maximumCandidateCount
              ) else {
            candidateFilterDraftWindow.hide()
            return
        }
        let input = candidateFilterCoordinator.draft?.input
        candidateFilterDraftWindow.show(
            candidates: page.choices,
            selectedIndex: page.selectedIndex,
            near: panel.frame,
            onRowClick: { [weak self] row in
                guard let self, page.choices.indices.contains(row),
                      self.candidateFilterCoordinator.draft?.input == input,
                      let client = self.currentInputClient else { return }
                self.confirmCandidateFilterInput(
                    choosing: page.choices[row],
                    client: client
                )
            },
            onPageScroll: { [weak self] offset in
                guard let self,
                      let draft = self.candidateFilterCoordinator.draft,
                      draft.input == input,
                      let index = Self.indexTurningPage(
                        from: draft.selectedIndex,
                        by: offset,
                        count: draft.choices.count
                      ),
                      let client = self.currentInputClient else { return }
                self.moveInCandidateFilter(
                    // With none selected, one step goes to the first
                    by: index - (draft.selectedIndex ?? -1),
                    client: client
                )
            }
        )
    }

    /// Applies what is typed as the condition of its field
    private func confirmCandidateFilterInput(
        choosing choice: String? = nil,
        client sender: Any
    ) {
        guard candidateFilterCoordinator.hasUnconfirmedInput else { return }
        let confirmation = candidateFilterCoordinator.confirmInput(
            choosing: choice
        )
        // A component is not a word its name is converted to
        if let conversion = confirmation.conversion,
           let reading = CandidateFilterLearning.reading(
               for: conversion.reading
           ),
           !Self.candidateFilterChoiceGenerator.components(for: reading)
            .contains(conversion.value) {
            recordCandidateSelection(conversion.value, reading: reading)
        }
        if confirmation.conditionsChanged {
            showFilteredCandidates(client: sender)
        } else {
            showCandidateFilterPanel(client: sender)
        }
    }

    /// Filters all the candidates again by the conditions there are now,
    /// with the character count being typed
    private func applyCandidateFilterConditions() {
        guard let unfilteredCandidates = candidateSession.unfilteredCandidates
        else { return }
        guard !candidateFilterCoordinator.effectiveConditions.isEmpty else {
            _ = candidateSession.restoreUnfilteredCandidates()
            return
        }
        candidateSession.applyFilteredTexts(
            candidateFilterCoordinator.filteredCandidates(
                unfilteredCandidates.map(\.storageText),
                using: CandidateFilter(
                    kanjiDatabase: Self.candidateFilterDatabaseCache.database
                )
            )
        )
        // Without candidates to go to, the keys go to the panel
        if currentCandidates.isEmpty,
           candidateFilterCoordinator.focusedItem == nil {
            candidateFilterCoordinator.focus(
                candidateFilterCoordinator.lastFocusedItem
            )
        }
    }

    private func showFilteredCandidates(client sender: Any) {
        guard isFilteringCandidates else { return }
        applyCandidateFilterConditions()
        selectedCandidateIndex = nil
        cancelCandidateTranslation()
        hideTranslationCandidatePanels()
        previewWindow.hide()
        updateMarkedText(in: sender)
        showPrimaryCandidatePanel(client: sender)
        showCandidateFilterPanel(client: sender)
    }

    private func resetCandidateFilters() {
        candidateSession.clearFilterBackup()
        candidateFilterCoordinator.reset()
        panelCoordinator.hideCandidateFilter()
    }

    private func refreshCandidates(client sender: Any) {
        let performanceClock = ContinuousClock()
        let refreshStart = performanceClock.now
        var reloadDuration = Duration.zero
        var englishDuration = Duration.zero
        var sourceDuration = Duration.zero
        var presentationDuration = Duration.zero
        trace("candidateGeneration.start", sender: sender)
        defer {
            trace(
                "candidateGeneration.complete",
                sender: sender,
                detail: "candidateCount=\(currentCandidates.count)"
            )
            let totalDuration = performanceClock.now - refreshStart
            if totalDuration >= Self.slowCandidateRefreshThreshold {
                Self.lifecycleLogger.notice(
                    "slow candidate refresh totalMs=\(Self.milliseconds(totalDuration), privacy: .public) reloadMs=\(Self.milliseconds(reloadDuration), privacy: .public) englishMs=\(Self.milliseconds(englishDuration), privacy: .public) sourceMs=\(Self.milliseconds(sourceDuration), privacy: .public) presentationMs=\(Self.milliseconds(presentationDuration), privacy: .public) candidateCount=\(self.currentCandidateModels.count, privacy: .public)"
                )
            }
        }
        // The formats of a selected range are not made from the input
        guard !isReconvertingRange else {
            showPrimaryCandidatePanel(client: sender)
            return
        }
        guard !inputBuffer.isEmpty else {
            if emojiWindow.isVisible {
                EmojiDiagnostics.logger.notice(
                    "search emptied owner=\(Self.emojiPanelController?.controllerID ?? "nil", privacy: .public) controller=\(self.controllerID, privacy: .public) keepsPanel=\(self.isEditingEmojiSearch, privacy: .public)"
                )
            }
            clearCandidateState(includingFuzzy: true)
            dismissInputSessionPanels(
                using: isEditingEmojiSearch
                    ? .emojiSearchBecameEmpty
                    : .inputBecameEmpty
            )
            return
        }
        let reloadStart = performanceClock.now
        reloadUserDictionaryFromDiskIfNeeded()
        reloadDuration = performanceClock.now - reloadStart
        let input = conversionInput
        if !Self.diagnosticConfiguration.minimalMode {
            updatePostalAddressCandidatesIfNeeded(for: input)
        }
        let extensionInput = input
        let scriptCandidates = candidateSearchCoordinator.query(
            for: .javaScriptExtensions
        ) == extensionInput
            ? javaScriptExtensionCandidates
            : []
        defer {
            if Self.diagnosticConfiguration.enables(.jsExtensions) {
                updateJavaScriptExtensionCandidatesIfNeeded(
                    for: extensionInput
                )
            }
        }
        let specialContext = SpecialConversionCandidateContext(
            input: input,
            javaScriptCandidates: scriptCandidates,
            calculationHistoryCandidates: candidateSelectionHistoryStore
                .completions(for: input),
            postalAddressCandidates: candidateSearchCoordinator.query(
                for: .postalAddress
            ) == input ? postalAddressCandidates : []
        )
        if let result = specialConversionCandidateSource.result(
            for: specialContext
        ) {
            // A bracket typed as a symbol follows the last choice of either
            // side of its pair
            replaceCurrentCandidates(with: result.orderedCandidates(
                recencyRanks: Self.diagnosticConfiguration.enables(.learning)
                    ? candidateSelectionHistoryStore.ranksPairingBrackets(
                        for: CandidateSelectionReading.historyReadings(
                            for: candidateSelectionReading
                        ),
                        reading: candidateSelectionReading
                    )
                    : [:]
            ))
            showPrimaryCandidatePanel(client: sender)
            if result.showsSymbolTips {
                showSymbolTipsForCurrentInput(client: sender)
            }
            return
        }

        let englishStart = performanceClock.now
        // Completed from the keys as typed, capitals and all: an SKK
        // conversion holds its letters in lower case for converting
        let englishCandidates = englishCompletions(for: skkTypedText ?? conversionReading)
        englishDuration = performanceClock.now - englishStart
        let contextualCandidates = Self.diagnosticConfiguration.enables(.nextInput)
            && followActivePage().availability == .available
            ? nextInputCandidateCoordinator.candidatesAfterLastInput(
                limit: NextInputPredictionModel.maximumFollowersPerContext
            )
            : []
        let standardSource = makeStandardConversionCandidateSource()
        let sourceStart = performanceClock.now
        let standardContext = StandardConversionCandidateContext(
            input: input,
            conversionReading: conversionReading,
            javaScriptCandidates: scriptCandidates,
            englishCandidates: englishCandidates,
            japaneseEnglishCandidates: Self.japaneseEnglishDictionary
                .words(for: conversionReading),
            selectionHistory: candidateSelectionHistoryStore.snapshot,
            contextualCandidates: contextualCandidates,
            learningEnabled: Self.diagnosticConfiguration.enables(.learning),
            // An SKK conversion offers only what reads as it was typed
            exactReadingOnly: skkTypedText != nil
        )
        let orderedCandidates = standardSource.candidates(for: standardContext)
        // Learned alphanumerics, as ChatGPT, are completed apart from the
        // okurigana a capital in them would mark
        let learnedAlphanumerics = skkTypedText != nil
            ? standardSource.learnedAlphanumericCandidates(for: standardContext)
            : []
        sourceDuration = performanceClock.now - sourceStart
        let presentationStart = performanceClock.now
        var conversionCandidates = skkCandidates(standard: orderedCandidates)
        // The Japanese candidates of an SKK conversion read exactly as typed
        // and leave English out; the learned alphanumerics and English
        // completions follow them
        if skkTypedText != nil {
            conversionCandidates = SKKCandidateComposer.appendingLearnedAlphanumerics(
                learnedAlphanumerics,
                to: conversionCandidates,
                recencyRanks: candidateSelectionRanks(for: candidateSelectionReading)
            )
            conversionCandidates = SKKCandidateComposer.appendingEnglish(
                englishCandidates,
                to: conversionCandidates,
                reading: inputBuffer,
                recencyRanks: candidateSelectionRanks(for: candidateSelectionReading)
            )
        }
        replaceCurrentCandidates(with: conversionCandidates)

        guard !currentCandidates.isEmpty else {
            selectedCandidateIndex = nil
            primaryCandidatePanel.hide()
            showCandidateFilterPanel(client: sender)
            // A typo can leave no standard candidate, which is where
            // fuzzy candidates are needed most
            if secondaryCandidatePanel.isVisible {
                showInitialFuzzyCandidates()
            }
            updateFuzzyCandidatesIfNeeded()
            showInputPreview(client: sender)
            realignBookmarkPanel()
            presentationDuration = performanceClock.now - presentationStart
            return
        }

        showPrimaryCandidatePanel(client: sender)
        updateFuzzyCandidatesIfNeeded()
        showInputPreview(client: sender)
        realignBookmarkPanel()
        presentationDuration = performanceClock.now - presentationStart
    }

    private func showSelectedCandidateInComposition(_ candidate: Candidate, in sender: Any) {
        setMarkedText(
            CandidateSelectionProjection.markedText(
                for: candidate,
                prefix: dictionaryRegistrationSession?.confirmedCandidate ?? compositionPrefix,
                conversionSuffix: conversionSuffix,
                suffix: compositionSuffix
            ),
            in: sender
        )
    }

    /// The candidates of an SKK conversion: with okurigana, those that
    /// convert the stem and end in the typed okurigana
    private func skkCandidates(standard: [Candidate]) -> [Candidate] {
        guard let skkComposition, skkComposition.romaji == inputBuffer else { return standard }
        return SKKCandidateComposer.candidates(
            input: inputBuffer,
            composition: skkComposition,
            standard: standard,
            recencyRanks: candidateSelectionRanks(for: candidateSelectionReading),
            okuriAri: { key in
                let entries = Self.skkOkuriAriCandidates[key] ?? []
                // Whether okuri-ari entries are loaded at all and found for
                // the key, as counts only, never the text typed
                Self.lifecycleLogger.notice(
                    "SKK okuri-ari lookup loadedKeys=\(Self.skkOkuriAriCandidates.count, privacy: .public) found=\(entries.count, privacy: .public)"
                )
                return entries
            }
        )
    }

    /// Okuri-ari entries of the imported SKK dictionaries, read when an SKK
    /// conversion first needs them and again after an import
    private static var loadedSKKOkuriAriCandidates: [String: [String]]?

    private static var skkOkuriAriCandidates: [String: [String]] {
        if let loadedSKKOkuriAriCandidates { return loadedSKKOkuriAriCandidates }
        let candidates = InputMethodData.importedDictionaryStore
            .loadOkuriAriCandidates(
                excludingFilenames: featureSettings.disabledImportedDictionaryFilenames
            )
        loadedSKKOkuriAriCandidates = candidates
        return candidates
    }

    /// The first panel's candidate generation; the second panel orders the
    /// candidates of a corrected reading with the same one
    private func makeStandardConversionCandidateSource()
        -> StandardConversionCandidateSource {
        StandardConversionCandidateSource(
            userEngine: dictionaryRuntime.userDictionaryEngine,
            importedEngine: dictionaryRuntime.importedEngine,
            basicEngine: dictionaryRuntime.basicEngine,
            symbolEngine: Self.sharedSymbolConversionEngine,
            systemEngine: dictionaryRuntime.systemEngine,
            verbInflectionGenerator: dictionaryRuntime.verbInflectionGenerator,
            deferredSystemCandidates: Self.sharedDeferredSystemCandidates,
            verbConjugations: Self.sharedVerbConjugations,
            adjectiveDictionary: Self.sharedAdjectiveDictionary,
            maximumSystemPrefixCandidates:
                Self.maximumMozcDictionaryPrefixCandidates
        )
    }

    private func replaceCurrentCandidates(with candidates: [String]) {
        replaceCurrentCandidates(with: candidates.map {
            Candidate(storageText: $0)
        })
    }

    private func replaceCurrentCandidates(with candidates: [Candidate]) {
        let hadSelection = selectedCandidateIndex != nil
        // Emoji are left to the emoji panel, before the candidates are paged
        let presentedCandidates = EmojiSearchCandidateFilter.withoutEmoji(candidates)
        let original = dictionaryRegistrationSession == nil
            && listedReconversionOriginal?.input == conversionInput
            ? listedReconversionOriginal?.text
            : nil
        candidateSession.replace(
            with: presentedCandidates,
            input: conversionInput,
            reading: conversionReading,
            reconversionOriginal: original,
            conversionSuffix: original == nil ? "" : conversionSuffix
        )
        // A result arriving with the filter open is filtered too
        if isFilteringCandidates {
            let selected = candidateSession.selectedCandidate
            candidateSession.rebaseFiltering()
            applyCandidateFilterConditions()
            candidateSession.selectedIndex = selected.flatMap(
                currentCandidateModels.firstIndex(of:)
            )
        }
        if hadSelection {
            trace(
                "candidateSelection.changed",
                sender: client(),
                detail: "standard=\(selectedCandidateIndex.map(String.init) ?? "none")"
            )
        }
        updateCandidateDeletionShortcutCapture()
    }

    private func updateFuzzyCandidatesIfNeeded() {
        // An SKK conversion says what it converts; Shift-Tab goes back
        // through its candidates
        guard Self.diagnosticConfiguration.enables(.fuzzyCandidate),
              skkComposition == nil,
              !fuzzyQuery.isEmpty else {
            candidateSearchCoordinator.cancel(.fuzzy)
            secondaryCandidatePanel.hide()
            fuzzyCandidateSession.reset()
            selectedFuzzyCandidateIndex = nil
            return
        }
        let query = fuzzyQuery
        guard candidateSearchCoordinator.query(for: .fuzzy) != query else {
            return
        }
        candidateSearchCoordinator.cancel(.fuzzy)
        let visibleCandidates = FuzzyQueryResolver.duplicateCandidates(
            standardCandidates: currentCandidates,
            query: query,
            conversionReading: conversionReading
        )
        let learnedCompounds = nextInputCandidateCoordinator
            .learnedCompoundPredictions(
                matchingPrefix: query,
                excluding: visibleCandidates
            )
        let includesTypoCorrections = query.count >= 2
        guard includesTypoCorrections || !learnedCompounds.isEmpty else {
            candidateSearchCoordinator.cancel(.fuzzy)
            secondaryCandidatePanel.hide()
            fuzzyCandidateSession.reset()
            selectedFuzzyCandidateIndex = nil
            return
        }
        let source = FuzzyCandidateSource(
            query: query,
            visibleCandidates: visibleCandidates,
            userDictionary: dictionaryRuntime.userDictionaryEngine,
            importedDictionary: dictionaryRuntime.importedEngine,
            basicDictionary: dictionaryRuntime.basicEngine,
            mozcDictionary: dictionaryRuntime.systemEngine,
            fuzzyRepository: Self.fuzzyEngineRepository,
            learnedCompounds: learnedCompounds,
            ranking: FuzzyCandidateRanking(
                standardSource: makeStandardConversionCandidateSource(),
                selectionHistory: candidateSelectionHistoryStore.snapshot,
                learningEnabled: Self.diagnosticConfiguration.enables(.learning)
            )
        )
        guard let asyncSnapshot = currentInputSessionSnapshot() else {
            return
        }
        // English is corrected only for a word typed as letters alone, with
        // the case it was typed in
        let englishInput = conversionInput
        let correctsEnglish = includesTypoCorrections
            && englishInput.lowercased() == query.lowercased()
            && EnglishTypoCorrection.accepts(englishInput)
        trace("candidateGeneration.start", sender: client(), detail: "source=fuzzy")
        candidateSearchCoordinator.start(
            .fuzzy,
            query: query,
            operation: {
                if includesTypoCorrections {
                    try await Task.sleep(for: .milliseconds(80))
                }
                let englishCorrections = correctsEnglish
                    ? EnglishTypoCorrection.matches(
                        typedInput: englishInput,
                        guesses: Self.englishSpellingGuesses(for: englishInput),
                        excluding: visibleCandidates
                    )
                    : []
                let matchTiers = await source.matchTiers(
                    includesTypoCorrections: includesTypoCorrections,
                    englishCorrections: englishCorrections
                )
                if includesTypoCorrections {
                    try await Task.sleep(for: Self.fuzzyCandidateDisplayDelay)
                }
                return matchTiers
            },
            validate: { [weak self] in
                guard let self else { return false }
                return self.fuzzyQuery == query
                    && self.acceptsAsyncResult(
                        asyncSnapshot,
                        source: "fuzzy",
                        sender: self.client()
                    )
            },
            apply: { [weak self] matchTiers in
                guard let self else { return }
                self.trace(
                    "candidateGeneration.complete",
                    sender: self.client(),
                    detail: "source=fuzzy"
                )
                self.applyFuzzyCandidates(matchTiers)
            },
            onCancel: { [weak self] in
                self?.trace(
                    "candidateGeneration.cancel",
                    sender: self?.client(),
                    detail: "source=fuzzy"
                )
            },
            onError: { error in
                NSLog("誤入力補完に失敗: %@", error.localizedDescription)
            }
        )
    }

    private func applyFuzzyCandidates(
        _ matchTiers: [[FuzzyConversionMatch]]
    ) {
        let changed = fuzzyCandidateSession.replace(
            matchTiers: EmojiSearchCandidateFilter.withoutEmoji(matchTiers),
            recencyRanks: candidateSelectionRanks(for: fuzzyQuery),
            preserveSelectionWhenUnchanged: secondaryCandidatePanel.isVisible
        )
        updateCandidateDeletionShortcutCapture()
        if !changed, secondaryCandidatePanel.isVisible {
            return
        }
        trace(
            "candidateSelection.changed",
            sender: client(),
            detail: "fuzzy=none"
        )
        guard !fuzzyCandidateSession.isEmpty else {
            secondaryCandidatePanel.hide()
            realignBookmarkPanel()
            return
        }
        showInitialFuzzyCandidates()
        if let inputClient = client() {
            showInputPreview(client: inputClient)
        }
    }

    private func showInitialFuzzyCandidates() {
        // The filter panel takes their place until the filter ends
        guard !isFilteringCandidates else { return }
        guard let page = fuzzyCandidateSession.initialPage(
                  maximumCount: Self.initialFuzzyCandidateCount
              ) else {
            secondaryCandidatePanel.hide()
            return
        }
        guard primaryCandidatePanel.visibleFrame != nil else {
            showFuzzyCandidatesWithoutStandardCandidates(page)
            return
        }
        setFuzzyCandidateMouseActions(for: page)
        secondaryCandidatePanel.show(
            candidates: page.candidates,
            selectedIndex: highlightedConversionRow(page.selectedIndex),
            near: primaryCandidatePanel.frame,
            avoidingFrames: [primaryCandidatePanel.frame]
                + primaryCandidatePanel.auxiliaryFrames,
            isAccented: false,
            prepareAnchor: prepareAnchorForSecondaryCandidatePanel
        )
        // The second panel opens after the bookmark lists were placed
        realignBookmarkPanel()
    }

    /// Without standard candidates the secondary panel takes the primary panel's
    /// place below the input instead of leaving nothing on screen
    private func showFuzzyCandidatesWithoutStandardCandidates(
        _ page: FuzzyCandidatePage
    ) {
        guard let sender = client(),
              let inputFrame = locationCoordinator.candidateAnchor(
                for: sender
              ).location else {
            secondaryCandidatePanel.hide()
            return
        }
        let spacing = secondaryCandidatePanel.spacingFromCandidatePanel
        var top = inputFrame.minY - Self.candidatePanelAnchorSpacing
        if bookmarkSearchSession.isSearching {
            bookmarkConversionAnchor = inputFrame
            // The lists beside it have the same top, and four rows
            let rowsHeight = CandidatePanelItemStyle.height(
                ofRows: Self.maximumCandidateCount
            )
            let bottom = top - rowsHeight
                - (panelCoordinator.bookmarkListNeighbors?.captionHeight ?? 0)
            if let visibleFrame = NSScreen.inputScreen(containing: inputFrame)?.visibleFrame,
               bottom < visibleFrame.minY {
                top = inputFrame.maxY + Self.candidatePanelAnchorSpacing + rowsHeight
            }
        }
        setFuzzyCandidateMouseActions(for: page)
        secondaryCandidatePanel.show(
            candidates: page.candidates,
            selectedIndex: highlightedConversionRow(page.selectedIndex),
            near: NSRect(
                x: inputFrame.minX - spacing,
                y: top,
                width: 0,
                height: 0
            ),
            avoidingFrames: [inputFrame],
            isAccented: false
        )
        // The second panel opens after the bookmark lists were placed
        realignBookmarkPanel()
    }

    private func handleFuzzyCandidateSelection(
        _ event: NSEvent,
        client sender: Any
    ) -> Bool? {
        guard interactionState == .selectingFuzzyCandidate,
              let selectedCandidate = fuzzyCandidateSession
                .selectedCandidate else {
            return nil
        }
        switch event.keyCode {
        case 36, 76:
            return acceptFuzzyCandidate(
                selectedCandidate,
                suffix: "",
                client: sender
            )
        case 48, 125:
            guard let next = fuzzyCandidateSession.index(after: 1)
            else { return true }
            return selectFuzzyCandidate(index: next, client: sender)
        case 49:
            return acceptFuzzyCandidate(
                selectedCandidate,
                suffix: " ",
                client: sender
            )
        case 126:
            guard let next = fuzzyCandidateSession.index(after: -1)
            else { return true }
            return selectFuzzyCandidate(index: next, client: sender)
        case 123:
            noteNavigation("fuzzySelection.left")
            if shouldEnterTranslationCandidates(
                direction: .left,
                from: secondaryCandidatePanel.visibleFrame ?? primaryCandidatePanel.frame
            ) {
                return enterTranslationCandidates(client: sender)
            }
            return returnToStandardCandidateSelection(client: sender)
        case 124:
            noteNavigation("fuzzySelection.right")
            if shouldEnterTranslationCandidates(
                direction: .right,
                from: secondaryCandidatePanel.visibleFrame ?? primaryCandidatePanel.frame
            ) {
                return enterTranslationCandidates(client: sender)
            }
            return returnToStandardCandidateSelection(client: sender)
        case 53:
            return returnToStandardCandidateSelection(client: sender)
        case 51:
            self.selectedFuzzyCandidateIndex = nil
            secondaryCandidatePanel.hide()
            return nil
        default:
            let flags = event.modifierFlags.intersection([
                .command, .control, .option
            ])
            guard flags.isEmpty,
                  let characters = event.characters,
                  !characters.isEmpty else {
                return false
            }
            _ = acceptFuzzyCandidate(
                selectedCandidate,
                suffix: "",
                client: sender
            )
            return nil
        }
    }

    private func returnToStandardCandidateSelection(client sender: Any) -> Bool {
        if let standardIndex = fuzzyCandidateSession
            .standardCandidateIndexAlignedWithSelection(
                standardCandidateCount: currentCandidates.count,
                currentNormalIndex: selectedCandidateIndex,
                maximumCount: Self.maximumCandidateCount
            ) {
            selectedCandidateIndex = standardIndex
        }
        selectedFuzzyCandidateIndex = nil
        // Translations of the fuzzy candidate open on the other side and no
        // longer have a source, even when the candidate is not translated
        if translationCandidateSession.visibleChannel == .fuzzy {
            cancelCandidateTranslation()
            hideTranslationCandidatePanels()
        }
        if let selectedCandidateIndex,
           currentCandidateModels.indices.contains(selectedCandidateIndex) {
            // Selected as in the primary panel, which also makes it the
            // translation source and the preview
            _ = selectCandidate(index: selectedCandidateIndex, client: sender)
        } else {
            updateMarkedText(in: sender)
            showPrimaryCandidatePanel(client: sender)
        }
        // Whatever is still shown must translate the candidate selected now
        // or be on its way to it; otherwise it belongs to another candidate
        if translationCandidateSession.hasVisibleCandidates,
           !(currentTranslationSource.map(
                translationCandidateSession.isShowingTranslations(of:)
           ) ?? false),
           candidateSearchCoordinator.query(for: .translation)
                != currentTranslationSource?.text {
            noteNavigation("returnToStandard.closeStaleTranslations")
            hideTranslationCandidatePanels()
        }
        // The secondary panel keeps its rows until it is shown again, so it
        // is redrawn without the highlight; it is placed only beside a
        // primary panel already on screen and otherwise waits for the
        // primary panel, which shows it again once the input location is known
        if primaryCandidatePanel.visibleFrame != nil {
            showInitialFuzzyCandidates()
        } else {
            secondaryCandidatePanel.hide()
        }
        noteNavigation(
            "returnToStandard standard=\(selectedCandidateIndex.map(String.init) ?? "none") secondaryVisible=\(secondaryCandidatePanel.isVisible)"
        )
        return true
    }

    private func isFuzzyCandidateEntryShortcut(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(
            [.command, .control, .option, .shift]
        )
        return event.keyCode == 48 && flags == [.shift]
    }

    private func learnFuzzyCandidate(_ fuzzyCandidate: FuzzyCandidate) {
        guard !isTypingInGoogleMaps else { return }
        if let entry = fuzzyCandidate.userDictionaryEntry {
            do {
                try saveUserDictionaryEntry(
                    reading: entry.reading,
                    candidate: entry.candidate
                )
            } catch {
                NSLog(
                    "曖昧候補のユーザー辞書登録に失敗: %@",
                    error.localizedDescription
                )
            }
        }
        if fuzzyCandidate.isLearnable {
            candidateSelectionHistoryStore.record(
                fuzzyCandidate.storageText,
                readings: FuzzySelectionLearning.historyReadings(
                    for: fuzzyCandidate,
                    query: fuzzyQuery
                )
            )
        }
    }

    private func acceptFuzzyCandidate(
        _ fuzzyCandidate: FuzzyCandidate,
        suffix: String,
        client sender: Any
    ) -> Bool {
        learnFuzzyCandidate(fuzzyCandidate)
        let value = fuzzyCandidate.storageText + fuzzySuffix
        let punctuation = compositionSuffix
        let sourceTokens = fuzzyCandidate.sourceTokens.isEmpty
            ? nil
            : fuzzyCandidate.sourceTokens
        // The space committed with the candidate is part of what was typed,
        // as with the standard candidates; text after the candidate keeps
        // it from following the candidate directly
        let learnedSeparator = fuzzySuffix.isEmpty ? suffix : ""
        let historyTokens = learnedSeparator.isEmpty
            ? sourceTokens
            : NextInputLearningToken.texts(
                sourceTokens ?? [fuzzyCandidate.storageText],
                followedBy: learnedSeparator
            )
        commit(
            value + suffix,
            to: sender,
            remainder: punctuation,
            historyValue: fuzzyCandidate.storageText,
            historyTokens: historyTokens,
            historyReadings: sourceTokens == nil
                ? nil
                : fuzzyCandidate.sourceReadings,
            historyReading: fuzzyCandidate.reading,
            historyLearningSource: sourceTokens == nil
                ? .directInput
                : .acceptedCandidate
        )
        return true
    }

    private func removeSelectedFuzzyCandidateFromUserDictionary(
        client sender: Any
    ) {
        guard let fuzzyCandidate = fuzzyCandidateSession.selectedCandidate
        else {
            NSSound.beep()
            return
        }
        if !fuzzyCandidate.isLearnable, !fuzzyCandidate.sourceTokens.isEmpty {
            do {
                try nextInputCandidateCoordinator.suppressLearnedCandidate(
                    fuzzyCandidate.storageText
                )
                candidateSelectionHistoryStore.remove([fuzzyCandidate.storageText])
                unselectedInputLearningStore.remove(
                    candidate: fuzzyCandidate.storageText
                )
                candidateSearchCoordinator.cancel(.fuzzy)
                fuzzyCandidateSession.reset()
                selectedFuzzyCandidateIndex = nil
                updateMarkedText(in: sender)
                refreshCandidates(client: sender)
            } catch {
                NSLog(
                    "学習済み連結候補の削除保存に失敗: %@",
                    error.localizedDescription
                )
                NSSound.beep()
            }
            return
        }
        guard userDictionaryStore.canRemove(
            candidate: fuzzyCandidate.storageText,
            matchingReadings: [fuzzyCandidate.reading]
        ) else {
            NSSound.beep()
            return
        }
        do {
            try userDictionaryStore.remove(
                candidate: fuzzyCandidate.storageText,
                matchingReadings: [fuzzyCandidate.reading]
            )
            unselectedInputLearningStore.remove(
                candidate: fuzzyCandidate.storageText
            )
            rebuildConversionEngine()
            candidateSelectionHistoryStore.remove([fuzzyCandidate.storageText])
            self.selectedFuzzyCandidateIndex = nil
            updateMarkedText(in: sender)
            refreshCandidates(client: sender)
        } catch {
            NSLog(
                "曖昧候補のユーザー辞書削除に失敗: %@",
                error.localizedDescription
            )
            userDictionaryStore.restore(InputMethodData.loadUserEntries())
            rebuildConversionEngine()
            NSSound.beep()
        }
    }

    private func selectFuzzyCandidate(index: Int, client sender: Any) -> Bool {
        guard let fuzzyCandidate = fuzzyCandidateSession.select(index: index),
              let resolvedIndex = fuzzyCandidateSession.selectedIndex
        else { return true }
        trace(
            "candidateSelection.changed",
            sender: client(),
            detail: "fuzzy=\(resolvedIndex)"
        )
        updateCandidateDeletionShortcutCapture()
        primaryCandidatePanel.clearSelection()
        let displayValue = compositionPrefix + fuzzyCandidate.storageText
            + fuzzySuffix + compositionSuffix
        setMarkedText(
            displayValue,
            in: sender
        )
        showFuzzyCandidatePage(selectedIndex: resolvedIndex, client: sender)
        showPreview(for: fuzzyCandidate.storageText)
        updateTranslationCandidates(
            for: fuzzyCandidate.storageText,
            sources: [.fuzzyCandidate],
            destination: .fuzzy(reading: fuzzyCandidate.reading)
        )
        return true
    }

    private func showFuzzyCandidatePage(
        selectedIndex: Int,
        client sender: Any
    ) {
        guard fuzzyCandidateSession.selectedIndex == selectedIndex,
              let page = fuzzyCandidateSession.selectedPage(
                  maximumCount: Self.maximumCandidateCount
              ) else { return }
        guard primaryCandidatePanel.visibleFrame != nil else {
            showFuzzyCandidatesWithoutStandardCandidates(page)
            return
        }
        setFuzzyCandidateMouseActions(for: page)
        secondaryCandidatePanel.show(
            candidates: page.candidates,
            selectedIndex: highlightedConversionRow(page.selectedIndex),
            near: primaryCandidatePanel.frame,
            avoidingFrames: [primaryCandidatePanel.frame]
                + primaryCandidatePanel.auxiliaryFrames,
            isAccented: false,
            prepareAnchor: prepareAnchorForSecondaryCandidatePanel
        )
        // The second panel opens after the bookmark lists were placed
        realignBookmarkPanel()
    }

    private func prepareAnchorForSecondaryCandidatePanel(
        width: CGFloat,
        spacing: CGFloat
    ) -> NSRect {
        panelCoordinator.prepareAnchorForSecondaryCandidatePanel(
            width: width,
            spacing: spacing
        )
    }

    private func alignSecondaryCandidatePanelToPrimary() {
        // Beside the entry being registered, both are placed together
        if dictionaryRegistrationSession != nil,
           panelCoordinator.dictionaryRegistrationPanel.isVisible,
           primaryCandidatePanel.isVisible {
            placeCandidatesBesideDictionaryRegistration()
            return
        }
        panelCoordinator.alignSecondaryCandidatePanelToPrimary()
    }

    /// The spelling service answers in milliseconds, and the same input is
    /// asked again whenever a later result refreshes the candidates
    private static let englishCompletionCache = RecentValueCache<String, [String]>(
        capacity: 64
    )

    private static let englishSpellingGuessCache = RecentValueCache<String, [String]>(
        capacity: 64
    )

    /// Words the spelling service offers for a misspelled word; none for a
    /// word it knows, so a correct word is not corrected
    ///
    /// The service also learns words from what the user types and then
    /// offers them, as `appplee` for `appple`; a guess is kept only when a
    /// dictionary of Dictionary.app has it as a whole term
    private static func englishSpellingGuesses(for input: String) -> [String] {
        let word = input.lowercased()
        return englishSpellingGuessCache.value(for: word) {
            let checker = NSSpellChecker.shared
            let range = NSRange(location: 0, length: word.utf16.count)
            let misspelled = checker.checkSpelling(
                of: word,
                startingAt: 0,
                language: "en",
                wrap: false,
                inSpellDocumentWithTag: 0,
                wordCount: nil
            )
            guard misspelled.location != NSNotFound else { return [] }
            return (checker.guesses(
                forWordRange: range,
                in: word,
                language: "en",
                inSpellDocumentWithTag: 0
            ) ?? []).filter(isDictionaryTerm)
        }
    }

    private static func isDictionaryTerm(_ word: String) -> Bool {
        let length = word.utf16.count
        let range = DCSGetTermRangeInString(nil, word as CFString, 0)
        return range.location == 0 && range.length == length
    }

    private func englishCompletions(for input: String) -> [String] {
        guard
            !input.isEmpty,
            input.unicodeScalars.allSatisfy({
                CharacterSet.letters.contains($0) && $0.isASCII
            })
        else {
            return []
        }

        let lookupInput = input.lowercased()
        let candidates = Self.englishCompletionCache.value(for: lookupInput) {
            NSSpellChecker.shared.completions(
                forPartialWordRange: NSRange(
                    location: 0,
                    length: lookupInput.utf16.count
                ),
                in: lookupInput,
                language: "en",
                inSpellDocumentWithTag: 0
            ) ?? []
        }
        return candidates.map {
            EnglishCandidateCaseRestorer.restore(
                typedInput: input,
                in: $0
            )
        }
    }

    private func updateJavaScriptExtensionCandidatesIfNeeded(for input: String) {
        guard Self.diagnosticConfiguration.enables(.jsExtensions),
              !input.isEmpty,
              candidateSearchCoordinator.query(for: .javaScriptExtensions)
                != input else {
            return
        }
        guard let asyncSnapshot = currentInputSessionSnapshot() else {
            return
        }
        javaScriptExtensionCandidates = []
        candidateSearchCoordinator.start(
            .javaScriptExtensions,
            query: input,
            operation: {
                await Self.javaScriptExtensionClient.candidates(for: input)
            },
            validate: { [weak self] in
                guard let self else { return false }
                return self.inputBuffer == input
                    && self.acceptsAsyncResult(
                        asyncSnapshot,
                        source: "jsExtensions",
                        sender: self.client()
                    )
            },
            apply: { [weak self] candidates in
                guard let self else { return }
                guard CandidateResultUpdatePolicy.changes(
                    current: self.javaScriptExtensionCandidates,
                    updated: candidates
                ) else {
                    return
                }
                self.javaScriptExtensionCandidates = candidates
                if let inputClient = self.client() {
                    self.refreshCandidates(client: inputClient)
                }
            }
        )
    }

    private func updatePostalAddressCandidatesIfNeeded(for input: String) {
        guard !Self.diagnosticConfiguration.minimalMode else { return }
        guard let postalCode = PostalCodeNormalizer.normalize(input) else {
            candidateSearchCoordinator.cancel(.postalAddress)
            postalAddressCandidates = []
            return
        }
        guard candidateSearchCoordinator.query(for: .postalAddress) != input else {
            return
        }
        guard let asyncSnapshot = currentInputSessionSnapshot() else {
            return
        }
        if let cached = postalAddressCache[postalCode] {
            candidateSearchCoordinator.activate(
                .postalAddress,
                query: input
            )
            postalAddressCandidates = cached
            return
        }
        postalAddressCandidates = []
        candidateSearchCoordinator.start(
            .postalAddress,
            query: input,
            operation: {
                (try? await PostalAddressCandidateClient()
                    .candidates(for: postalCode)) ?? []
            },
            validate: { [weak self] in
                guard let self else { return false }
                return self.inputBuffer == input
                    && self.acceptsAsyncResult(
                        asyncSnapshot,
                        source: "postalAddress",
                        sender: self.client()
                    )
            },
            apply: { [weak self] candidates in
                guard let self else { return }
                self.postalAddressCache[postalCode] = candidates
                guard CandidateResultUpdatePolicy.changes(
                    current: self.postalAddressCandidates,
                    updated: candidates
                ) else {
                    return
                }
                self.postalAddressCandidates = candidates
                if let inputClient = self.client() {
                    self.refreshCandidates(client: inputClient)
                }
            }
        )
    }

    /// Which way `text` is translated: a candidate in the first language
    /// into the configured languages, one in another language into the
    /// first language; nil where its language is not known well enough
    private func translationDirection(
        for text: String,
        sources: Set<CandidateSourceKind>,
        languageIdentifier: String? = nil
    ) -> TranslationDirection? {
        TranslationDirection.resolve(
            sourceIdentifier: CandidateLanguage.identifier(
                for: text,
                sources: sources,
                languageIdentifier: languageIdentifier,
                isEnglishWord: Self.isEnglishWord,
                recognize: Self.recognizeLanguage
            ),
            firstLanguageIdentifier: TranslationDirection.firstLanguageIdentifier(),
            configuredTargets: Self.featureSettings.translationTargetLanguages.map(\.identifier)
        )
    }

    /// Spelled as an English word or words, by the spelling dictionary the
    /// English completions come from
    private static func isEnglishWord(_ text: String) -> Bool {
        guard text.unicodeScalars.allSatisfy({ $0.isASCII }) else { return false }
        let misspelled = NSSpellChecker.shared.checkSpelling(
            of: text,
            startingAt: 0,
            language: "en",
            wrap: false,
            inSpellDocumentWithTag: 0,
            wordCount: nil
        )
        return misspelled.location == NSNotFound
    }

    private static func recognizeLanguage(_ text: String) -> (identifier: String, confidence: Double)? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let best = recognizer.languageHypotheses(withMaximum: 1).max(by: { $0.value < $1.value })
        else { return nil }
        return (best.key.rawValue, best.value)
    }

    private func updateTranslationCandidates(
        for source: String,
        sources: Set<CandidateSourceKind> = [],
        languageIdentifier: String? = nil,
        destination: TranslationCandidateDestination
    ) {
        cancelCandidateTranslation()
        candidateSearchCoordinator.cancel(.javaScriptExtensions)
        if case .fuzzy = destination {
            candidateSearchCoordinator.cancel(.fuzzy)
        }
        let enabled = Self.diagnosticConfiguration.enables(.translation)
        let direction = enabled
            ? translationDirection(for: source, sources: sources, languageIdentifier: languageIdentifier)
            : nil
        let translates = direction != nil
        if translationCandidateSession.transition(
            toSourceIn: destination.channel,
            translates: translates
        ) == .close {
            logTranslationDiagnostics(
                "close previous=\(translationCandidateSession.visibleChannel.map { "\($0)" } ?? "none") next=\(destination.channel)"
            )
            hideTranslationCandidatePanels()
        }
        guard let direction else {
            logTranslationDiagnostics(
                "skip reason=\(enabled ? "unresolvedDirection" : "disabled") channel=\(destination.channel) origins=\(sources.map(\.rawValue).sorted())"
            )
            return
        }
        guard let asyncSnapshot = currentInputSessionSnapshot() else {
            logTranslationDiagnostics("skip reason=noSession channel=\(destination.channel)")
            return
        }
        logTranslationDiagnostics("selected channel=\(destination.channel) from=\(direction.sourceIdentifier) targets=\(direction.targetIdentifiers) origins=\(sources.map(\.rawValue).sorted())")
        let standardCandidate = selectedCandidateIndex.flatMap {
            currentCandidateModels.indices.contains($0) ? currentCandidateModels[$0] : nil
        }
        let isCurrent: @MainActor @Sendable () -> Bool = { [weak self] in
            guard let self else { return false }
            let selectionMatches: Bool
            switch destination {
            case .standard:
                selectionMatches = self.selectedCandidateIndex.flatMap {
                    self.currentCandidateModels.indices.contains($0)
                        ? self.currentCandidateModels[$0] : nil
                } == standardCandidate
            case .fuzzy(let reading):
                selectionMatches = self.fuzzyCandidateSession.selectedCandidate?.reading == reading
            }
            let matches = selectionMatches
                && self.currentTranslationSource == TranslationSource(
                    text: source, channel: destination.channel
                )
            let sameDirection = self.translationDirection(
                for: source, sources: sources, languageIdentifier: languageIdentifier
            ) == direction
            let sameSession = self.inputSession.accepts(
                asyncSnapshot,
                controllerID: self.controllerID,
                isActive: self.lifecycleCoordinator.isActive
            )
            self.logTranslationDiagnostics("validate selection=\(matches) direction=\(sameDirection) session=\(sameSession)")
            return matches && sameDirection && sameSession
        }
        candidateSearchCoordinator.start(
            .translation,
            query: source,
            operation: { [weak self] in
                let targets = try await AppleTranslationCandidateSource.installedTargets(
                    for: direction
                ) { target, status in
                    self?.logTranslationDiagnostics("availability from=\(direction.sourceIdentifier) to=\(target) status=\(status)")
                }
                try Task.checkCancellation()
                guard let self, isCurrent(), !targets.isEmpty else {
                    return (groups: [TranslationCandidateGroup](), languageCount: 0)
                }
                self.panelCoordinator.reserveTranslationCandidateSpace(
                    languageCount: targets.count,
                    onLeft: destination.channel.extendsLeft
                )
                self.realignBookmarkPanel()
                self.logTranslationDiagnostics("request from=\(direction.sourceIdentifier) targets=\(targets)")
                let groups = try await AppleTranslationCandidateSource(
                    sourceIdentifier: direction.sourceIdentifier,
                    targetIdentifiers: targets
                ).groups(for: source)
                self.logTranslationDiagnostics("response from=\(direction.sourceIdentifier) targets=\(groups.map(\.targetIdentifier)) count=\(groups.map { $0.candidates.count })")
                return (groups: groups, languageCount: targets.count)
            },
            validate: isCurrent,
            apply: { [weak self] result in
                guard let self else { return }
                let groups = result.groups
                guard !groups.isEmpty else {
                    self.logTranslationDiagnostics("panel closed reason=\(result.languageCount == 0 ? "noInstalledPair" : "emptyResponse")")
                    self.hideTranslationCandidatePanels()
                    self.realignBookmarkPanel()
                    return
                }
                let channel = destination.channel
                // Kept by the language too, as the same text may be
                // translated another way
                self.translationCandidateSession.store(
                    groups,
                    for: "\(direction.sourceIdentifier)\u{1F}\(source)",
                    channel: channel
                )
                switch destination {
                case .standard:
                    guard self.primaryCandidatePanel.visibleFrame != nil else {
                        self.hideTranslationCandidatePanels()
                        return
                    }
                    let sourceRow = self.selectedCandidateIndex.map {
                        $0 % Self.maximumCandidateCount
                    } ?? 0
                    self.showTranslationCandidatePanels(
                        groups,
                        for: source,
                        beside: self.primaryCandidatePanel.rowFrame(at: sourceRow)
                            ?? self.primaryCandidatePanel.frame,
                        channel: channel,
                        languageCount: result.languageCount
                    )
                case .fuzzy:
                    guard self.secondaryCandidatePanel.visibleFrame != nil else {
                        self.hideTranslationCandidatePanels()
                        return
                    }
                    self.showTranslationCandidatePanels(
                        groups,
                        for: source,
                        beside: self.selectedFuzzyCandidateIndex.flatMap {
                            self.secondaryCandidatePanel.rowFrame(
                                at: $0 % Self.maximumCandidateCount
                            )
                        } ?? self.secondaryCandidatePanel.visibleFrame
                            ?? self.primaryCandidatePanel.frame,
                        channel: channel,
                        languageCount: result.languageCount
                    )
                }
                self.logTranslationDiagnostics("panel count=\(self.panelCoordinator.visibleTranslationCandidateFrames.count)")
            },
            retainQueryAfterCompletion: false
        )
    }

    private func cancelCandidateTranslation() {
        if candidateSearchCoordinator.query(for: .translation) != nil {
            logTranslationDiagnostics("cancel")
        }
        candidateSearchCoordinator.cancel(.translation)
    }

    /// Shows one panel per language in setting order; a source without
    /// translations closes the previous source's panels
    private func showTranslationCandidatePanels(
        _ groups: [TranslationCandidateGroup],
        for source: String,
        beside sourceFrame: NSRect,
        channel: TranslationCandidateChannel,
        languageCount: Int
    ) {
        let visibleGroups = groups.map {
            $0.prefix(Self.maximumCandidateCount)
        }
        // All the panels of the ⌥B search have the same top, so a row leads
        // to the row beside it
        let searchesBookmarks = bookmarkSearchSession.isSearching
        let panelFrame = channel == .standard
            ? primaryCandidatePanel.frame
            : secondaryCandidatePanel.rowsFrame
        let sourceFrame = searchesBookmarks ? panelFrame ?? sourceFrame : sourceFrame
        let clickSnapshot = currentInputSessionSnapshot()
        let shownCount = panelCoordinator.showTranslationCandidates(
            TranslationPanelContent.panels(
                for: visibleGroups,
                configuredLanguageCount: languageCount
            ).map {
                (candidates: $0.candidates, caption: $0.caption)
            },
            beside: sourceFrame,
            onLeft: channel.extendsLeft,
            near: sourceFrame,
            onRowClick: { [weak self] selection in
                // The translations of a candidate left stay until those of
                // the one selected now arrive, and are not committed for it
                guard let self,
                      visibleGroups.indices.contains(selection.groupIndex),
                      visibleGroups[selection.groupIndex].candidates.indices
                        .contains(selection.candidateIndex),
                      let current = self.currentTranslationSource,
                      current == TranslationSource(text: source, channel: channel),
                      self.translationCandidateSession
                        .isShowingTranslations(of: current) else { return }
                let candidate = visibleGroups[selection.groupIndex]
                    .candidates[selection.candidateIndex]
                self.operateCandidatesByMouse(shownFor: clickSnapshot) { client in
                    self.confirmTranslationCandidate(candidate, client: client)
                }
            }
        )
        translationCandidateSession.show(
            Array(visibleGroups.prefix(shownCount)),
            channel: channel,
            source: source
        )
        realignBookmarkPanel()
    }

    private func hideTranslationCandidatePanels() {
        translationCandidateSession.show([], channel: .standard)
        panelCoordinator.hideTranslationCandidates()
    }

    private func shouldEnterTranslationCandidates(
        direction: CandidateNavigationDirection,
        from sourceFrame: NSRect
    ) -> Bool {
        // Only translations of the candidate selected now are entered;
        // panels left from another candidate are never a destination
        guard let source = currentTranslationSource,
              translationCandidateSession.isShowingTranslations(of: source),
              let nearestFrame = panelCoordinator
                .visibleTranslationCandidateFrames.first else {
            noteNavigation(
                "shouldEnterTranslation=false showsCurrentSource=\(currentTranslationSource.map(translationCandidateSession.isShowingTranslations(of:)) ?? false)"
            )
            return false
        }
        return nearestFrame.midX < sourceFrame.midX
            ? direction == .left
            : direction == .right
    }

    /// The candidate selected now: the fuzzy candidate while the secondary
    /// panel is selected, otherwise the standard candidate
    private var currentTranslationSource: TranslationSource? {
        if let fuzzy = fuzzyCandidateSession.selectedCandidate {
            return TranslationSource(text: fuzzy.storageText, channel: .fuzzy)
        }
        guard let selectedCandidateIndex,
              currentCandidateModels.indices.contains(selectedCandidateIndex)
        else {
            return nil
        }
        return TranslationSource(
            text: currentCandidateModels[selectedCandidateIndex].commitText,
            channel: .standard
        )
    }

    /// Entering from the source starts at the top of the nearest panel
    private func enterTranslationCandidates(client sender: Any) -> Bool {
        guard let candidate = translationCandidateSession.select(
            TranslationCandidateSelection(groupIndex: 0, candidateIndex: 0),
            returningToFuzzy: selectedFuzzyCandidateIndex != nil
        ) else {
            return true
        }
        return showTranslationCandidateSelection(candidate, client: sender)
    }

    private func showTranslationCandidateSelection(
        _ candidate: Candidate,
        client sender: Any
    ) -> Bool {
        // The source stays selected internally so returning restores it
        primaryCandidatePanel.clearSelection()
        secondaryCandidatePanel.clearSelection()
        if let selection = translationCandidateSession.selection {
            panelCoordinator.selectTranslationCandidate(selection)
        }
        setMarkedText(candidate.storageText + compositionSuffix, in: sender)
        return true
    }

    private func handleTranslationCandidateSelection(
        _ event: NSEvent,
        client sender: Any
    ) -> Bool? {
        guard let selectedCandidate =
                translationCandidateSession.selectedCandidate else {
            return nil
        }
        switch InputKey(keyCode: event.keyCode) {
        case .returnKey:
            confirmTranslationCandidate(selectedCandidate, client: sender)
            return true
        case .tab, .downArrow:
            return translationCandidateSession.moveVertically(by: 1).map {
                showTranslationCandidateSelection($0, client: sender)
            } ?? true
        case .upArrow:
            return translationCandidateSession.moveVertically(by: -1).map {
                showTranslationCandidateSelection($0, client: sender)
            } ?? true
        case let key where key == .leftArrow || key == .rightArrow:
            noteNavigation("translationSelection.horizontal")
            switch translationCandidateSession.moveHorizontally(
                movingLeft: key == .leftArrow
            ) {
            case let .selected(candidate):
                return showTranslationCandidateSelection(
                    candidate,
                    client: sender
                )
            case .returnedToSource:
                return returnFromTranslationCandidates(client: sender)
            case .unchanged:
                return true
            }
        case .escape:
            return returnFromTranslationCandidates(client: sender)
        case .space:
            let remainder = compositionSuffix
            commit(
                selectedCandidate.storageText + (remainder.isEmpty ? " " : ""),
                to: sender,
                remainder: remainder
            )
            return true
        default:
            return false
        }
    }

    private func returnFromTranslationCandidates(client sender: Any) -> Bool {
        translationCandidateSession.clearSelection()
        panelCoordinator.clearTranslationCandidateSelection()
        if translationCandidateSession.returnWasFuzzy,
           let selectedFuzzyCandidateIndex {
            return selectFuzzyCandidate(
                index: selectedFuzzyCandidateIndex,
                client: sender
            )
        }
        if let selectedCandidateIndex {
            return selectCandidate(index: selectedCandidateIndex, client: sender)
        }
        return true
    }

    private func clearSessionTranslationCandidates() {
        cancelCandidateTranslation()
        translationCandidateSession.reset()
        panelCoordinator.hideTranslationCandidates()
    }

    private func isWebSearchShortcut(_ event: NSEvent) -> Bool {
        MyIMFeatureShortcut.webSearch.shortcut.matches(event)
    }

    private func isOpenExternalInformationShortcut(
        _ event: NSEvent
    ) -> Bool {
        MyIMFeatureShortcut.externalInformation.shortcut.matches(event)
    }

    private func openSelectedWebSearch(client sender: Any) -> Bool {
        guard let selectedCandidateIndex,
              currentCandidates.indices.contains(selectedCandidateIndex) else {
            return false
        }
        let candidate = currentCandidates[selectedCandidateIndex]
        guard let template = try? SearchURLTemplate(webSearchTemplate),
              let url = try? template.url(for: candidate) else {
            return false
        }
        let model = currentCandidateModels[selectedCandidateIndex]
        // A generated date or time is learned only as its format, and text
        // kept for a reconversion not at all
        if !model.allowsSelectionHistory {
            recordCandidateSelectionForCurrentInput(model)
        } else {
            recordCandidateSelection(candidate)
        }
        commit(model.commitText, to: sender)
        NSWorkspace.shared.open(url)
        return true
    }

    private func saveUserDictionaryEntry(
        reading: String,
        candidate: String,
        display: String? = nil
    ) throws {
        try userDictionaryStore.add(
            reading: reading,
            candidate: candidate,
            display: display
        )
        unselectedInputLearningStore.remove(candidate: candidate)
        rebuildConversionEngine()
    }

    private func removeSelectedUserDictionaryCandidate(client sender: Any) {
        guard
            let selectedCandidateIndex,
            currentCandidates.indices.contains(selectedCandidateIndex)
        else {
            NSSound.beep()
            return
        }
        let candidate = currentCandidates[selectedCandidateIndex]
        let historyCandidates: Set<String> = [
            candidate,
            candidateDisplayValue(candidate),
            candidateValueForCommit(candidate)
        ]
        // Only the registration of the reading typed goes; the same text
        // registered under another reading stays, and one that cannot be
        // told apart is not removed
        let dictionaryReadings = UserDictionaryEditor.sourceReadings(
            of: candidate,
            typedReading: UserDictionaryLookupReading.resolve(
                conversionReading: conversionReading,
                originalInput: inputBuffer
            ),
            in: userDictionaryStore.entries
        )
        let removesDictionaryEntry = Set(dictionaryReadings.map {
            RomajiCanonicalizer.canonicalInput(from: $0)
        }).count == 1
        let removesHistory = candidateSelectionHistoryStore.containsAny(
            historyCandidates
        )
        // A candidate made from a word the user registered, as 検討した from
        // 検討する, goes with the registration it is made from; one made
        // from more than one registration removes none of them
        let model = currentCandidateModels.indices.contains(selectedCandidateIndex)
            ? currentCandidateModels[selectedCandidateIndex]
            : nil
        let sourceEntries = removesDictionaryEntry
            ? []
            : model.map {
                DerivedCandidateOrigin.sourceEntries(of: $0, in: userDictionaryStore.entries)
            } ?? []
        let sourceEntry = sourceEntries.count == 1 ? sourceEntries.first : nil
        guard removesDictionaryEntry || removesHistory || sourceEntry != nil else {
            NSSound.beep()
            return
        }
        // Made from several registrations, none of them is removed; the beep
        // says so even when what was learned of the candidate goes
        if sourceEntries.count > 1 || (!removesDictionaryEntry && dictionaryReadings.count > 1) {
            NSSound.beep()
        }

        do {
            if let sourceEntry {
                try userDictionaryStore.remove(
                    candidate: sourceEntry.candidate,
                    matchingReadings: [sourceEntry.reading]
                )
                // What was learned of the registered word goes with it; the
                // same word in other dictionaries is still offered
                let word = DictionaryCandidateRepresentation.value(from: sourceEntry.candidate)
                candidateSelectionHistoryStore.remove([word, sourceEntry.candidate], inflectionBases: [])
                unselectedInputLearningStore.remove(candidates: [word, sourceEntry.candidate])
                rebuildConversionEngine()
            }
            if removesDictionaryEntry {
                try userDictionaryStore.remove(
                    candidate: candidate,
                    matchingReadings: dictionaryReadings
                )
                do {
                    try nextInputCandidateCoordinator.suppressLearnedCandidate(
                        candidateValueForCommit(candidate)
                    )
                } catch {
                    NSLog(
                        "削除した連結候補の再学習抑制に失敗: %@",
                        error.localizedDescription
                    )
                }
                rebuildConversionEngine()
            }
            let inflectionBases = currentCandidateModels.indices.contains(
                selectedCandidateIndex
            ) ? Set(currentCandidateModels[selectedCandidateIndex]
                .uniqueInflectionBase.map { [$0] } ?? []) : []
            candidateSelectionHistoryStore.remove(
                historyCandidates,
                inflectionBases: inflectionBases
            )
            unselectedInputLearningStore.remove(candidates: historyCandidates)
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(
                candidateValueForCommit(candidate),
                forType: .string
            )
            self.selectedCandidateIndex = nil
            updateMarkedText(in: sender)
            refreshCandidates(client: sender)
        } catch {
            NSLog(
                "ユーザー辞書候補の削除に失敗: %@",
                error.localizedDescription
            )
            userDictionaryStore.restore(InputMethodData.loadUserEntries())
            rebuildConversionEngine()
            NSSound.beep()
        }
    }

    private var selectedCandidateDeletionTarget: CandidateDeletionTarget? {
        // The candidate kept while the keys are in the ⌥B lists is not the
        // one highlighted
        guard !bookmarkSearchSession.operatesListsWhileComposing else { return nil }
        return CandidateDeletionCommandPolicy.target(
            hasInput: !inputBuffer.isEmpty,
            hasStandardSelection: selectedCandidateIndex != nil,
            hasFuzzySelection: selectedFuzzyCandidateIndex != nil,
            hasNextInputSelection:
                nextInputCandidateCoordinator.selectedIndex != nil,
            hasRecentEmojiSelection: isEditingEmojiSearch
                && emojiWindow.selectedRecentEmoji != nil
        )
    }

    @discardableResult
    private func removeSelectedCandidate(client sender: Any) -> Bool {
        guard let target = selectedCandidateDeletionTarget else {
            return false
        }
        switch target {
        case .standardCandidate:
            removeSelectedUserDictionaryCandidate(client: sender)
        case .fuzzyCandidate:
            removeSelectedFuzzyCandidateFromUserDictionary(client: sender)
        case .nextInputCandidate:
            removeSelectedNextInputCandidate(client: sender)
        case .recentEmoji:
            removeSelectedRecentEmoji()
        }
        return true
    }

    /// Removes the emoji from the recent history only; it stays in search
    /// results and nothing is committed
    private func removeSelectedRecentEmoji() {
        guard let emoji = emojiWindow.removeSelectedRecentEmoji() else {
            NSSound.beep()
            return
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(emoji, forType: .string)
        updateCandidateDeletionShortcutCapture()
    }

    private func updateCandidateDeletionShortcutCapture() {
        guard Self.activeController === self else { return }
        guard activeInputClient != nil,
              selectedCandidateDeletionTarget != nil,
              !SecureInputDetector.isEnabled else {
            CandidateDeletionGlobalHotKey.shared.deactivate()
            return
        }
        CandidateDeletionGlobalHotKey.shared.activate()
    }

    private func clearCompositionForSystemPaste(in sender: Any) {
        guard let textClient = sender as? IMKTextInput else {
            return
        }
        // Text of the document opened again is put back, not cleared
        if let reopenedCommit {
            if let range = replacementRange(of: reopenedCommit, in: textClient) {
                putBack(reopenedCommit, over: range, in: textClient)
            }
        } else {
            textClient.setMarkedText(
                "",
                selectionRange: NSRange(location: 0, length: 0),
                replacementRange: NSRange(location: NSNotFound, length: NSNotFound)
            )
        }
        clearInputBuffer()
        reconversionOriginal = nil
        finishReconversionReadingChoice()
        dictionaryRegistrationSession = nil
        clearCandidateState(includingFuzzy: true)
        cancelInputCandidateSearches()
        hideConversionPanels()
    }

    private func beginSecureInputPassthroughIfNeeded(client sender: Any) {
        guard !secureInputPassthroughActive else { return }
        secureInputPassthroughActive = true
        lifecycleCoordinator.clearActivationTime()
        NSLog("myim: Secure Event Inputを検知し、キー処理を停止")
        discardComposition(in: sender)
        nextInputCandidateCoordinator.breakSequence()
        closingBracketTracker.reset()
    }

    private var secureInputStatusDescription: String {
        if SecureInputDetector.isEnabled {
            return "検知中（myim処理停止）"
        }
        return secureInputPassthroughActive ? "直前に検知" : "通常"
    }

    private func isSystemUndoRedoShortcut(_ event: NSEvent) -> Bool {
        let flags = event.shortcutModifiers
        guard flags == [.command] || flags == [.command, .shift] else {
            return false
        }
        return event.keyCode == 6
            || event.charactersIgnoringModifiers?.lowercased() == "z"
    }

    private func isPasteShortcut(
        _ event: NSEvent
    ) -> Bool {
        let deviceIndependentFlags = event.shortcutModifiers
        guard deviceIndependentFlags == [.command] else {
            return false
        }
        return event.keyCode == 9
            || event.charactersIgnoringModifiers?.lowercased() == "v"
    }

    private func isUserDictionaryDeletionShortcut(_ event: NSEvent) -> Bool {
        let deviceIndependentFlags = event.shortcutModifiers
        guard deviceIndependentFlags == [.command] else {
            return false
        }
        return event.keyCode == 7
            || event.charactersIgnoringModifiers?.lowercased() == "x"
    }

    /// The candidates of the page shown in the primary panel
    private var displayedCandidatePageRange: Range<Int> {
        LinearCandidateNavigator.pageRange(
            containing: selectedCandidateIndex ?? 0,
            pageSize: Self.maximumCandidateCount,
            candidateCount: currentCandidateModels.count
        )
    }

    private func showPrimaryCandidatePanel(client sender: Any) {
        guard !currentCandidates.isEmpty else {
            primaryCandidatePanel.hide()
            return
        }

        let isAccentedInput = CandidatePanelAccentPolicy.isAccented(
            isDictionaryRegistration: dictionaryRegistrationSession != nil
        )
        // Asking the client for the location can handle the next key event
        // before it returns, so the page is read from the candidates after it
        let revisionBeforeAnchor = inputRevision
        let anchor = locationCoordinator.candidateAnchor(for: sender)
        if revisionBeforeAnchor != inputRevision,
           UserDefaults.standard.bool(forKey: "PanelDiagnosticsEnabled") {
            Self.lifecycleLogger.notice(
                "PANELDIAG reentered during location query revision=\(revisionBeforeAnchor, privacy: .public)->\(self.inputRevision, privacy: .public) controller=\(self.controllerID, privacy: .public)"
            )
        }
        // A placeholder in the middle of a composition does not take away
        // the panel already shown for it: it stays where this composition
        // was found while the location is asked for again. A panel not yet
        // shown waits for a real location
        let keptAnchor = anchor.shouldRetry && primaryCandidatePanel.isVisible
            ? locationCoordinator.compositionAnchor
            : nil
        guard let anchorFrame = anchor.location ?? keptAnchor else {
            primaryCandidatePanel.hide()
            if anchor.shouldRetry {
                scheduleCandidateLocationRetry(for: sender)
            }
            Self.lifecycleLogger.notice(
                "deferred candidate panel until current input location is available"
            )
            return
        }
        // A place kept after a placeholder is asked for again
        if anchor.shouldRetry {
            scheduleCandidateLocationRetry(for: sender)
        } else {
            cancelCandidateLocationRetry()
        }
        let pageRange = displayedCandidatePageRange
        guard !pageRange.isEmpty else {
            primaryCandidatePanel.hide()
            return
        }
        let pageStart = pageRange.lowerBound
        let pageCandidates = Array(currentCandidateModels[pageRange])
        let clickSnapshot = currentInputSessionSnapshot()
        let searchesBookmarks = bookmarkSearchSession.isSearching
        if searchesBookmarks { bookmarkConversionAnchor = anchorFrame }
        primaryCandidatePanel.show(
            candidates: pageCandidates.map(\.displayText),
            alternateCommitIndicators: pageCandidates.map(
                \.hasDistinctCommitText
            ),
            selectedIndex: highlightedConversionRow(
                selectedCandidateIndex.map { $0 - pageStart }
            ),
            near: anchorFrame,
            isAccented: isAccentedInput,
            reservedRightWidth: isFilteringCandidates
                ? panelCoordinator.candidateFilterReservedWidth(
                    for: candidateFilterPanelContent
                )
                : secondaryCandidatePanel.isVisible
                ? secondaryCandidatePanel.panelWidth
                    + secondaryCandidatePanel.spacingFromCandidatePanel
                : 0,
            alignsToReservedTop: isFilteringCandidates || searchesBookmarks,
            neighbors: searchesBookmarks && dictionaryRegistrationSession == nil
                ? panelCoordinator.bookmarkListNeighbors
                : nil,
            onRowClick: { [weak self] row in
                guard let self,
                      pageCandidates.indices.contains(row),
                      self.currentCandidateModels.indices.contains(pageStart + row),
                      self.currentCandidateModels[pageStart + row] == pageCandidates[row]
                else { return }
                self.operateCandidatesByMouse(shownFor: clickSnapshot) { client in
                    self.confirmStandardCandidate(at: pageStart + row, client: client)
                }
            },
            onPageScroll: { [weak self] offset in
                self?.operateCandidatesByMouse(shownFor: clickSnapshot) { client in
                    self?.turnStandardCandidatePage(by: offset, client: client)
                }
            }
        )
        // The entry being registered shows what the chosen candidate would
        // add, and the candidates go beside it
        if dictionaryRegistrationSession != nil {
            showDictionaryRegistration(client: sender)
        }
        Self.lifecycleLogger.notice(
            "candidate panel positioned anchor=\(String(describing: anchorFrame), privacy: .public) frame=\(String(describing: self.primaryCandidatePanel.frame), privacy: .public)"
        )
        logPanelSnapshot(event: "candidatePanel.afterShow", sender: sender)
        schedulePanelSnapshots(afterCandidateShowFor: sender)
        if secondaryCandidatePanel.isVisible {
            alignSecondaryCandidatePanelToPrimary()
        } else if !fuzzyCandidateSession.isEmpty {
            showInitialFuzzyCandidates()
        }
        // The candidates moved or changed width under an open filter
        showCandidateFilterPanel(client: sender)
        if emojiWindow.isVisible {
            let frames = [primaryCandidatePanel.visibleFrame, secondaryCandidatePanel.visibleFrame]
                .compactMap { $0 }
            emojiWindow.avoid(frames: frames)
        }
        realignBookmarkPanel()
    }

    private func inputLocation(for sender: Any) -> NSRect {
        locationCoordinator.inputLocation(for: sender)
    }

    private func scheduleCandidateLocationRetry(for sender: Any) {
        guard let sessionSnapshot = currentInputSessionSnapshot() else {
            return
        }
        let senderObject = sender as AnyObject
        locationCoordinator.scheduleCandidateRetry(
            isCurrent: { [weak self, weak senderObject] in
                guard let self, senderObject != nil else { return false }
                return self.inputSession.accepts(
                        sessionSnapshot,
                        controllerID: self.controllerID,
                        isActive: self.lifecycleCoordinator.isActive
                    )
                    && !self.inputBuffer.isEmpty
                    && !self.currentCandidates.isEmpty
            },
            retry: { [weak self, weak senderObject] in
                guard let self, let senderObject else { return }
                self.showPrimaryCandidatePanel(client: senderObject)
            }
        )
    }

    private func cancelCandidateLocationRetry() {
        locationCoordinator.cancelCandidateRetry()
    }

    private func commitFirstCandidateOrInput(to sender: Any) -> Bool {
        guard !inputBuffer.isEmpty else {
            guard let selectedNextInput = nextInputCandidateCoordinator
                .selectedCandidate else {
                return false
            }
            commitNextInputCandidate(selectedNextInput, to: sender)
            return true
        }

        // An SKK conversion with nothing to commit in its place goes as
        // typed, capitals kept, and is not learned
        if selectedCandidateValue == nil, let typed = skkTypedText {
            commit(typed, to: sender)
            return true
        }

        let selectedCandidate = selectedCandidateIndex.flatMap {
            currentCandidates.indices.contains($0) ? currentCandidates[$0] : nil
        }
        let calculatorNextInputCandidates = selectedCandidateIndex == nil
            ? cachedJavaScriptCalculationCandidates
            : []
        let historyValue = selectedCandidate.flatMap {
            CalculationInputHistory.value(
                input: inputBuffer,
                selectedCandidate: $0,
                generatedCandidates: cachedJavaScriptCalculationCandidates
            )
        }
        // Without a candidate selected, only the unit converted now is
        // committed as typed and the rest goes on to the next step
        let step = SequentialConversionSplit.returnCommit(
            input: inputBuffer,
            split: sequentialConversionSplit,
            selectedValue: selectedCandidateValue
        )
        // Temporary diagnostics for Return during sequential conversion;
        // lengths only, no typed text
        Self.lifecycleLogger.notice(
            "SEQRETURN inputLength=\(self.inputBuffer.count, privacy: .public) carried=\(self.inputSession.carriesRemainder, privacy: .public) split=\(self.sequentialConversionSplit != nil, privacy: .public) unitLength=\(self.conversionInput.count, privacy: .public) remainderLength=\(self.compositionSuffix.count, privacy: .public) selected=\(self.selectedCandidateIndex.map(String.init) ?? "none", privacy: .public) committedLength=\(step.text.count, privacy: .public) nextLength=\(step.remainder.count, privacy: .public)"
        )
        let unselectedInputLearningEntry = UnselectedInputLearningPolicy.entry(
            originalInput: step.text,
            hasSelectedCandidate: selectedCandidateValue != nil
        )
        let punctuation = step.remainder
        let unselectedReading = candidateSelectionReading
        recordSelectedCandidate()
        commit(
            step.text,
            to: sender,
            remainder: punctuation,
            historyValue: historyValue,
            preferredNextInputCandidates: calculatorNextInputCandidates
        )
        recordUnselectedCommit(
            unselectedInputLearningEntry,
            reading: unselectedReading
        )
        learnUnselectedInput(unselectedInputLearningEntry)
        return true
    }

    /// Text committed as typed ranks like a chosen candidate from its first
    /// commit, whether registered or not; once per commit, as the
    /// registration in `learnUnselectedInput` records no history
    private func recordUnselectedCommit(
        _ entry: UnselectedInputLearningEntry?,
        reading: String
    ) {
        guard let entry,
              Self.diagnosticConfiguration.enables(.learning),
              !isTypingPanelSearch, !isTypingInGoogleMaps else { return }
        candidateSelectionHistoryStore.record(
            entry.candidate,
            readings: CandidateSelectionReading.historyReadings(for: reading)
        )
    }

    private func learnUnselectedInput(
        _ entry: UnselectedInputLearningEntry?
    ) {
        guard Self.diagnosticConfiguration.enables(.learning),
              !isTypingPanelSearch, !isTypingInGoogleMaps,
              let entry else {
            return
        }
        guard !userDictionaryStore.contains(
            reading: entry.reading,
            candidate: entry.candidate
        ) else {
            unselectedInputLearningStore.remove(candidate: entry.candidate)
            return
        }
        guard let registration = unselectedInputLearningStore.registration(
            after: entry
        ) else {
            return
        }
        do {
            try saveUserDictionaryEntry(
                reading: registration.reading,
                candidate: registration.candidate
            )
        } catch {
            NSLog(
                "未選択確定文字列のユーザー辞書登録に失敗: %@",
                error.localizedDescription
            )
        }
    }

    private func recordSelectedCandidate() {
        // Search text of the bookmark and map panels is not learned
        guard !isTypingPanelSearch else { return }
        guard
            let selectedCandidateIndex,
            currentCandidateModels.indices.contains(selectedCandidateIndex)
        else {
            return
        }
        recordCandidateSelectionForCurrentInput(
            currentCandidateModels[selectedCandidateIndex]
        )
    }

    /// `reading` is the input the candidate was converted from when it is
    /// not the composition's, as for a selection reconverted through the
    /// clipboard
    private func recordCandidateSelectionForCurrentInput(
        _ candidate: Candidate,
        reading: String? = nil
    ) {
        guard !candidate.hasSource(.translation),
              !isTypingInGoogleMaps else { return }
        guard let selectionHistoryValue = candidate.selectionHistoryValue else {
            return
        }
        // A form of an English correction is learned for the corrected
        // word, not for the misspelled input
        if let correctedReading = candidate.correctedReading {
            recordCandidateSelection(
                candidate.storageText,
                reading: correctedReading
            )
            return
        }
        if !candidate.allowsSelectionHistory {
            guard Self.diagnosticConfiguration.enables(.learning) else {
                return
            }
            candidateSelectionHistoryStore.record(
                selectionHistoryValue,
                readings: []
            )
            return
        }
        if let expression = CalculationInputHistory.value(
            input: inputBuffer,
            selectedCandidate: candidate.storageText,
            generatedCandidates: cachedJavaScriptCalculationCandidates
        ) {
            recordCandidateSelection(expression, reading: expression)
        } else {
            recordCandidateSelection(
                candidate.storageText,
                reading: reading,
                isLearnable: candidate.isLearnable,
                inflectionBase: candidate.uniqueInflectionBase
            )
        }
    }

    private func recordCandidateSelection(
        _ candidate: String,
        reading: String? = nil,
        isLearnable: Bool = false,
        inflectionBase: InflectionBaseIdentity? = nil
    ) {
        guard Self.diagnosticConfiguration.enables(.learning),
              !isTypingPanelSearch, !isTypingInGoogleMaps else { return }
        let learnedReading = reading ?? candidateSelectionReading
        if isLearnable, !learnedReading.isEmpty,
           UnselectedInputLearningPolicy.requiresRepeatedSelection(candidate) {
            learnUnselectedInput(UnselectedInputLearningEntry(
                reading: learnedReading,
                candidate: candidate
            ))
        } else if isLearnable, !learnedReading.isEmpty {
            do {
                try saveUserDictionaryEntry(
                    reading: learnedReading,
                    candidate: candidate
                )
            } catch {
                NSLog(
                    "選択候補のユーザー辞書登録に失敗: %@",
                    error.localizedDescription
                )
            }
        }
        candidateSelectionHistoryStore.record(
            candidate,
            readings: CandidateSelectionReading.historyReadings(
                for: learnedReading
            ),
            inflectionBase: inflectionBase
        )
    }

    private var candidateSelectionReading: String {
        CandidateSelectionReading.resolve(
            conversionReading: conversionReading,
            originalInput: conversionInput
        )
    }

    private func candidateSelectionRanks(for reading: String) -> [String: Int] {
        guard Self.diagnosticConfiguration.enables(.learning) else {
            return [:]
        }
        return candidateSelectionHistoryStore.ranks(
            for: CandidateSelectionReading.historyReadings(for: reading)
        )
    }

    private func deletionUnit(for event: NSEvent) -> InputBufferDeletionUnit {
        if event.modifierFlags.contains(.command) {
            return .all
        }
        if event.modifierFlags.contains(.option) {
            return .word
        }
        return .character
    }

    private func deleteBackward(
        from sender: Any,
        unit: InputBufferDeletionUnit = .character
    ) -> Bool {
        logPanelSnapshot(event: "delete.before", sender: sender)
        guard !inputBuffer.isEmpty else {
            return false
        }

        resetCandidateFilters()
        clearSessionTranslationCandidates()

        let lengthBefore = inputBuffer.count
        let cursorBefore = inputCursor
        if inputSession.deleteBackward(unit: unit) {
            cancelCandidateLocationRetry()
        }
        // The keys left keep their capitals: the letters before the cursor
        // that went are removed from the keys as typed too
        if var composition = skkComposition {
            let removed = lengthBefore - inputBuffer.count
            if removed > 0, cursorBefore >= removed,
               composition.remove(cursorBefore - removed..<cursorBefore),
               !inputBuffer.isEmpty, composition.romaji == inputBuffer {
                skkComposition = composition
            } else {
                skkComposition = nil
            }
        }
        selectedCandidateIndex = nil
        selectedFuzzyCandidateIndex = nil
        previewWindow.hide()
        updateMarkedText(in: sender)
        refreshCandidates(client: sender)
        logPanelSnapshot(event: "delete.after", sender: sender)
        return true
    }

    private func cancelInput(in sender: Any) -> Bool {
        guard !inputBuffer.isEmpty else {
            guard nextInputCandidateCoordinator.hasCandidates else {
                return false
            }
            dismissNextInputCandidates(clearMarkedTextIn: sender)
            return true
        }

        if reconversionOriginal != nil {
            restoreReconversionOriginal(client: sender)
            return true
        }

        guard selectedCandidateIndex != nil else {
            if mapSearchSession.isActive {
                // Only what is being typed goes; the search stays
                discardMapSearchComposition(in: sender)
            } else if bookmarkSearchSession.isSearching {
                // Only what is being typed goes; the search stays
                discardBookmarkSearchComposition(in: sender)
            } else {
                discardComposition(in: sender)
            }
            return true
        }
        selectedCandidateIndex = nil
        primaryCandidatePanel.clearSelection()
        updateMarkedText(in: sender)
        showPrimaryCandidatePanel(client: sender)
        return true
    }

    private func discardBookmarkSearchComposition(in sender: Any) {
        cancelInputCandidateSearches()
        cancelCandidateTranslation()
        clearInputBuffer()
        clearCandidateState(includingFuzzy: true)
        hideConversionPanels()
        previewWindow.hide()
        showBookmarkSearchText(in: sender)
    }

    private func discardComposition(in sender: Any) {
        clearCompositionForSystemPaste(in: sender)
        cancelCandidateTranslation()
        resetTransientInteractionState()
    }

    private func commitNextInputCandidate(
        _ value: String,
        appending suffix: String = "",
        replacingMarkedText: Bool = true,
        to sender: Any
    ) {
        let selectedCandidateModel = nextInputCandidateCoordinator
            .selectedCandidateModel
        let sourceTokens = nextInputCandidateCoordinator.selectedSourceTokens
        let sourceReadings = nextInputCandidateCoordinator
            .selectedSourceReadings
        if Self.diagnosticConfiguration.enables(.learning),
           let selectedCandidateModel,
           let entry = LearnedCompoundRegistration.entry(
            from: selectedCandidateModel
           ) {
            do {
                try saveUserDictionaryEntry(
                    reading: entry.reading,
                    candidate: entry.candidate
                )
            } catch {
                NSLog(
                    "学習済み連結候補の辞書登録に失敗: %@",
                    error.localizedDescription
                )
            }
        }
        let committedValue = value + suffix
        let committedTokens = sourceTokens.map {
            NextInputLearningToken.texts($0, followedBy: suffix)
        }
        recordNextInputCandidateSelection(value)
        clearNextInputCandidateState()
        commit(
            committedValue,
            to: sender,
            replacingMarkedText: replacingMarkedText,
            historyValue: committedValue,
            historyTokens: committedTokens,
            historyReadings: sourceReadings,
            historyLearningSource: .acceptedCandidate
        )
    }

    private func recordNextInputCandidateSelection(_ candidate: String) {
        guard Self.diagnosticConfiguration.enables(.learning),
              closingBracketTracker.shouldRecordAsNextInput(candidate),
              !isGeneratedParticleCandidate(candidate) else {
            return
        }
        let userEngine = dictionaryRuntime.userEngine
        let basicEngine = dictionaryRuntime.basicEngine
        let indexedEngine = dictionaryRuntime.systemEngine
        Task { @MainActor [weak self] in
            let readings = await CandidateReadingLookup.resolve(
                candidate: candidate,
                userEngine: userEngine,
                basicEngine: basicEngine,
                indexedEngine: indexedEngine
            )
            guard let self else { return }
            candidateSelectionHistoryStore.record(
                candidate,
                readings: readings
            )
        }
    }

    private func removeSelectedNextInputCandidate(client sender: Any) {
        guard let candidate = nextInputCandidateCoordinator.selectedCandidate
        else {
            NSSound.beep()
            return
        }
        guard !closingBracketTracker.shouldBypassCandidateSuppression(
            candidate
        ) else {
            NSSound.beep()
            return
        }
        do {
            try nextInputCandidateCoordinator.suppressSelectedCandidate()
        } catch {
            NSLog(
                "次入力候補の削除保存に失敗: %@",
                error.localizedDescription
            )
            NSSound.beep()
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(candidate, forType: .string)
        setMarkedText("", in: sender)
        previewWindow.hide()
        guard nextInputCandidateCoordinator.hasCandidates else {
            dismissNextInputCandidates(clearMarkedTextIn: nil)
            return
        }
        showNextInputCandidatePanel(client: sender)
        scheduleNextInputDismissal()
    }

    private func commit(
        _ value: String,
        to sender: Any,
        replacingMarkedText: Bool = false,
        remainder: String = "",
        historyValue: String? = nil,
        historyTokens: [String]? = nil,
        historyReadings: [String?]? = nil,
        historyReading: String? = nil,
        historyLearningSource: NextInputLearningSource = .directInput,
        preferredNextInputCandidates: [String] = [],
        recordsInputHistory: Bool = true,
        isGeneratedValue: Bool = false
    ) {
        guard let textClient = sender as? IMKTextInput else {
            return
        }
        // Only the last commit is opened again, whether or not this one can
        recentCommit = nil
        // While searching bookmarks, committed text goes to the search
        // text in the input position, not into the document
        if bookmarkSearchSession.isSearching {
            commitToBookmarkSearch(value, client: sender)
            return
        }
        if mapSearchSession.isActive {
            commitToMapSearch(value, client: sender)
            return
        }
        if let reopenedCommit,
           replacementRange(of: reopenedCommit, in: textClient) == nil {
            abandonReopenedCommit()
            return
        }
        trace("insertText.request", sender: sender, detail: "value=\(value)")

        let inputHistoryValue = historyValue ?? value
        let inputHistoryReading = historyReading
            ?? candidateSession.selectedCandidate?.correctedReading
            ?? (!inputBuffer.isEmpty
                ? candidateSelectionReading
                : nil)
        let isPendingClosingBracket = !closingBracketTracker
            .shouldRecordAsNextInput(inputHistoryValue)
        if isPendingClosingBracket {
            nextInputCandidateCoordinator.forgetLearnedCandidate(
                inputHistoryValue
            )
        }
        let nextInputPolicy = NextInputCommitPolicy.resolve(
            committing: inputHistoryValue,
            closingBracketTracker: closingBracketTracker,
            isGeneratedParticle: isGeneratedParticleCandidate(
                inputHistoryValue
            ),
            isGeneratedValue: isGeneratedValue,
            selectedCandidate: candidateSession.selectedCandidate
        )

        let markedRange = textClient.markedRange()
        let beginsAfterLineBreak = inputBeginsAfterLineBreak(
            textClient,
            markedRange: markedRange
        )
        let replacementRange = CandidateCommitReplacementRange.resolve(
            markedRange: markedRange,
            hasActiveComposition: replacingMarkedText || !inputBuffer.isEmpty
        )
        let reopenable = reopenableConversion(
            committing: value,
            remainder: remainder
        ).flatMap { conversion in
            RecentCommit.Place(client: textClient, markedRange: markedRange)
                .map { (conversion: conversion, place: $0) }
        }
        isInsertingCommittedText = true
        textClient.insertText(
            value,
            replacementRange: replacementRange
        )
        isInsertingCommittedText = false
        trace("insertText.complete", sender: sender, detail: "value=\(value)")
        // Text typed into a protected field is not kept, nor is text left as
        // it was by a reconversion that did not generate it
        let leavesOriginal = value == reconversionOriginal
            && candidateSession.selectedCandidate?
                .isKeptReconversionOriginal == true
        if recordsInputHistory, !leavesOriginal, !SecureInputDetector.isEnabled,
           !isTypingInGoogleMaps {
            Self.inputHistory.record(text: value)
        }
        if beginsAfterLineBreak {
            closingBracketTracker.reset()
        }
        closingBracketTracker.consume(value)
        recentCommittedContext = String(
            (recentCommittedContext + value).suffix(256)
        )
        cancelInputCandidateSearches()
        cancelCandidateTranslation()
        clearInputBuffer()
        recentCommit = reopenable.map {
            RecentCommit(
                text: value,
                at: $0.place,
                conversion: $0.conversion,
                inputRevision: inputRevision
            )
        }
        // Text reconverted, or put back on cancel, replaces text already in
        // the document rather than continuing what was typed, so it neither
        // offers nor learns a next input. A reconverted word is still
        // learned on selection
        let isReconversion = reconversionOriginal != nil
        reconversionOriginal = nil
        finishReconversionReadingChoice()
        dictionaryRegistrationSession = nil
        clearCandidateState(includingFuzzy: true)
        hideConversionPanels()
        emojiWindow.hide()
        symbolTipsWindow.hide()
        clearCalendarSelection()
        clearTimeSelection()
        resetCandidateFilters()
        if isReconversion {
            dismissNextInputCandidates(clearMarkedTextIn: nil)
            nextInputCandidateCoordinator.breakSequence()
        } else if inputHistoryValue.allSatisfy({ $0.isWhitespace }),
           !inputHistoryValue.isEmpty {
            nextInputCandidateCoordinator.appendSeparatorToLastInput(
                inputHistoryValue
            )
        } else if nextInputPolicy.updatesCandidates {
            let structuralCandidates = closingBracketTracker.candidate.map {
                [$0]
            } ?? []
            recordCommittedInput(
                inputHistoryValue,
                learningTokens: historyTokens,
                learningReadings: historyReadings
                    ?? historyTokens.map { tokens in
                        tokens.count == 1 ? [inputHistoryReading] : []
                    }
                    ?? [inputHistoryReading],
                learningSource: historyLearningSource,
                learnsInput: nextInputPolicy.learnsInput,
                preferredCandidates: structuralCandidates
                    + preferredNextInputCandidates,
                breakPreviousSequence: beginsAfterLineBreak
                    || nextInputPolicy.breaksSequence,
                offersCandidates: remainder.isEmpty,
                client: sender
            )
        }
        continueWithRemainder(remainder, client: sender)
    }

    private func inputBeginsAfterLineBreak(
        _ textClient: IMKTextInput,
        markedRange: NSRange
    ) -> Bool {
        let selectedRange = textClient.selectedRange()
        let inputStart = markedRange.location != NSNotFound
            ? markedRange.location
            : selectedRange.location
        if inputStart != NSNotFound, inputStart > 0 {
            let length = min(inputStart, 2)
            let range = NSRange(
                location: inputStart - length,
                length: length
            )
            if let precedingText = textClient.attributedSubstring(
                from: range
            )?.string,
               InputSequenceBoundary.endsWithLineBreak(precedingText) {
                return true
            }
        }
        return InputSequenceBoundary.endsWithLineBreak(
            recentCommittedContext
        )
    }

    /// Ends everything shown for input: the panels that last beyond an
    /// empty composition, such as the bookmark search, and then every
    /// input panel as an emptied composition does
    private func resetTransientInteractionState() {
        recentCommit = nil
        endPendingReopening(.reset)
        finishReconversionReadingChoice()
        finishSelectionBracketChoice()
        finishClipboardReconversion()
        finishInputHistory()
        clearBookmarkSearch()
        clearMapSearch()
        clearSessionTranslationCandidates()
        dismissInputSessionPanels(using: .inputBecameEmpty, traceSource: "all")
    }

    private func cancelFuzzyCandidateSearch() {
        candidateSearchCoordinator.cancel(.fuzzy)
    }

    private func dismissInputSessionPanels(
        using policy: InputPanelDismissalPolicy,
        traceSource: String = "panels",
        file: StaticString = #fileID,
        line: UInt = #line
    ) {
        notePanelDismissal("dismiss policy=\(policy)", file: file, line: line)
        trace("candidateGeneration.cancel", sender: client(), detail: "source=\(traceSource)")
        cancelInputCandidateSearches()
        candidateSearchCoordinator.cancel(.dictionaryDefinition)
        cancelCandidateTranslation()
        if policy.cancelsCalendarWork {
            candidateSearchCoordinator.cancel(.calendarFormat)
        }
        if policy.cancelsTimeWork {
            candidateSearchCoordinator.cancel(.timeFormat)
        }
        candidateSearchCoordinator.cancel(.fuzzy)
        fuzzyCandidateSession.reset()
        selectedFuzzyCandidateIndex = nil
        let hidesSharedEmoji = shouldDismissSharedEmojiPanel
            && policy.panelsToDismiss.contains(.emoji)
        panelCoordinator.dismiss(
            using: policy,
            hidesSharedEmoji: hidesSharedEmoji
        )
        // A panel left open keeps its owner, so clearing the search again
        // still returns to the initial emojis
        if hidesSharedEmoji {
            Self.emojiPanelController = nil
        }
        tracePanelDismissal(
            source: traceSource == "all" ? "all" : "policy",
            preserved: Set(InputPanelKind.allCases)
                .subtracting(policy.panelsToDismiss),
            ignoresSharedEmoji: !hidesSharedEmoji
        )
        resetCandidateFilters()
        if !policy.preservesCalendar {
            clearCalendarSelection()
        }
        if !policy.preservesTime {
            clearTimeSelection()
        }
        clearNextInputCandidateState()
    }

    private func cancelAuxiliaryCandidateSearches() {
        candidateSearchCoordinator.cancel(.fuzzy)
    }

    private func cancelInputCandidateSearches() {
        candidateSearchCoordinator.cancel(.fuzzy)
        candidateSearchCoordinator.cancel(.javaScriptExtensions)
        candidateSearchCoordinator.cancel(.postalAddress)
    }

    private func flushPendingHistoryWrites() {
        // Called when switching applications; the main thread never waits
        // for encoding or the disk here
        candidateSelectionHistoryStore.flushInBackground()
        unselectedInputLearningStore.flushInBackground()
        nextInputCandidateCoordinator.flushInBackground()
    }

    private func moveNextInputCandidate(
        _ direction: CandidateNavigationDirection,
        client sender: Any
    ) -> Bool {
        guard nextInputCandidateCoordinator.hasCandidates else {
            return false
        }
        let offset = switch direction {
        case .left, .up: -1
        case .right, .down: 1
        }
        guard let nextIndex = nextInputCandidateCoordinator
            .linearSelectionIndex(
            offset: offset
        ) else { return true }
        return selectNextInputCandidate(index: nextIndex, client: sender)
    }

    private func selectNextInputCandidate(
        offset: Int,
        client sender: Any
    ) -> Bool {
        guard let nextIndex = nextInputCandidateCoordinator
            .wrappedSelectionIndex(
            offset: offset
        ) else { return true }
        return selectNextInputCandidate(index: nextIndex, client: sender)
    }

    private func selectNextInputCandidate(
        index: Int,
        client sender: Any
    ) -> Bool {
        guard nextInputCandidateCoordinator.candidates.indices.contains(index)
        else {
            return true
        }
        let previousPage = nextInputCandidateCoordinator.pageRange(
            pageSize: Self.maximumCandidateCount
        )
        guard let candidate = nextInputCandidateCoordinator.select(
            index: index
        ) else {
            return true
        }
        let currentPage = nextInputCandidateCoordinator.pageRange(
            pageSize: Self.maximumCandidateCount
        )
        if currentPage == previousPage {
            primaryCandidatePanel.select(index: index - currentPage.lowerBound)
        } else {
            showNextInputCandidatePanel(client: sender)
        }
        setMarkedText(candidate, in: sender)
        showPreview(for: candidate)
        scheduleNextInputDismissal()
        updateCandidateDeletionShortcutCapture()
        return true
    }

    private func recordCommittedInput(
        _ value: String,
        learningTokens: [String]? = nil,
        learningReadings: [String?]? = nil,
        learningSource: NextInputLearningSource = .directInput,
        learnsInput: Bool,
        preferredCandidates: [String] = [],
        breakPreviousSequence: Bool = false,
        offersCandidates: Bool = true,
        client sender: Any
    ) {
        guard Self.diagnosticConfiguration.enables(.nextInput),
              !isTypingInGoogleMaps else {
            nextInputCandidateCoordinator.breakSequence()
            return
        }
        // On an excluded page, or one not told yet, nothing is offered or
        // learned, as with the next input turned off
        let pageAvailability = followActivePage().availability
        guard pageAvailability == .available else {
            // Which page it was is not logged
            Self.lifecycleLogger.notice(
                "next input withheld page=\(String(describing: pageAvailability), privacy: .public)"
            )
            nextInputCandidateCoordinator.breakSequence()
            clearNextInputCandidateState()
            panelCoordinator.dismissNextInputPresentation()
            return
        }
        let pageState = lastNextInputPageState
        candidateSearchCoordinator.cancel(.nextInputExtension)
        let committedTokens = learningTokens ?? [value]
        let committedReadings = learningReadings?.count == committedTokens.count
            ? learningReadings ?? []
            : Array(repeating: nil, count: committedTokens.count)
        let predictionContext = committedTokens.last ?? value
        let learnedCandidates = nextInputCandidateCoordinator
            .learnedCandidateModels(
                after: value,
                committedTokens: zip(
                    committedTokens,
                    committedReadings
                ).map {
                    NextInputLearningToken(text: $0.0, reading: $0.1)
                },
                learningSource: learningSource,
                predictionEnabled: true,
                learningEnabled: learnsInput
                    && Self.diagnosticConfiguration.enables(.learning),
                breakPreviousSequence: breakPreviousSequence,
                limit: NextInputPredictionModel.maximumFollowersPerContext
            )

        guard offersCandidates, !isOperationPanelOpen else { return }
        let dictionaryCandidates = dictionaryRuntime.continuationCandidates(
            after: predictionContext,
            limit: 16
        ).map { Candidate(storageText: $0, source: .nextInput) }
        // Only the structural candidate offers a closing bracket, so one is
        // not suggested where no bracket is open
        let hasCandidates = nextInputCandidateCoordinator.beginCandidates(
            context: predictionContext,
            preferredCandidates: preferredCandidates.map {
                Candidate(storageText: $0, source: .nextInput)
            },
            learnedCandidates: learnedCandidates.filter {
                !ClosingBracketTracker.startsWithClosingBracket($0.commitText)
            },
            dictionaryCandidates: dictionaryCandidates.filter {
                !ClosingBracketTracker.startsWithClosingBracket($0.commitText)
            },
            unsuppressibleCandidates: Set(preferredCandidates.filter {
                closingBracketTracker.shouldBypassCandidateSuppression($0)
            })
        )
        if !hasCandidates {
            panelCoordinator.dismissNextInputPresentation()
            trace(
                "panel.hide",
                sender: sender,
                detail: "kind=nextInput reason=noCandidates"
            )
        } else {
            showNextInputCandidatePanel(client: sender)
            startNextInputOutsideClickMonitoring()
            scheduleNextInputDismissal()
        }
        guard Self.diagnosticConfiguration.enables(.jsExtensions),
              let asyncSnapshot = currentInputSessionSnapshot() else {
            return
        }
        candidateSearchCoordinator.start(
            .nextInputExtension,
            query: predictionContext,
            operation: {
                await Self.javaScriptExtensionClient
                .nextInputCandidates(after: predictionContext)
            },
            validate: { [weak self] in
                guard let self else { return false }
                return self.inputBuffer.isEmpty
                    && !self.isOperationPanelOpen
                    && self.acceptsAsyncResult(
                        asyncSnapshot,
                        source: "nextInputJS",
                        sender: sender
                    )
                    // The page the offer was made for is still in front
                    && self.isStillOnPage(pageState)
            },
            apply: { [weak self] generated in
                guard let self, !generated.isEmpty else { return }
                guard self.nextInputCandidateCoordinator
                    .appendGeneratedCandidates(
                        generated,
                        after: predictionContext
                    ) else {
                    return
                }
                self.showNextInputCandidatePanel(client: sender)
                self.startNextInputOutsideClickMonitoring()
                // A late result is not an operation, so it keeps the
                // countdown of the panel it joins
                self.panelCoordinator.startNextInputDismissalIfIdle(
                    onDismiss: self.dismissNextInputCandidatesOnTimeout
                )
            },
            retainQueryAfterCompletion: false
        )
    }

    /// Pasted text counts as the first text after an opening bracket; the
    /// app inserts it after the key returns, so the offer is shown at the
    /// insertion point it moves to
    private func followPastedText(client sender: Any) {
        guard let pasted = NSPasteboard.general.string(forType: .string),
              !pasted.isEmpty else {
            // An unknown paste may have filled the bracket, so no offer
            closingBracketTracker.reset()
            return
        }
        let lines = pasted.components(separatedBy: .newlines)
        if lines.count > 1 {
            closingBracketTracker.reset()
        }
        closingBracketTracker.consume(lines.last ?? "")
        guard let closing = closingBracketTracker.candidate,
              let snapshot = currentInputSessionSnapshot() else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self,
                  self.acceptsAsyncResult(
                    snapshot,
                    source: "pastedClosingBracket",
                    sender: sender
                  ),
                  self.inputBuffer.isEmpty,
                  self.followActivePage().availability == .available,
                  self.closingBracketTracker.candidate == closing else {
                return
            }
            // Pasted while a panel is open, it is not offered later either
            guard !self.isOperationPanelOpen else {
                self.closingBracketTracker.endOffering()
                return
            }
            self.candidateSearchCoordinator.cancel(.nextInputExtension)
            self.nextInputCandidateCoordinator.beginCandidates(
                context: closing,
                preferredCandidates: [Candidate(
                    storageText: closing,
                    source: .nextInput
                )],
                learnedCandidates: [],
                dictionaryCandidates: [],
                unsuppressibleCandidates: [closing]
            )
            self.showNextInputCandidatePanel(client: sender)
            self.startNextInputOutsideClickMonitoring()
            self.scheduleNextInputDismissal()
        }
    }

    /// The page in front, as the next input sees it. On a page other than
    /// the last one, what was committed before does not lead on, and the
    /// brackets opened there are not closed here
    @discardableResult
    private func followActivePage() -> (
        availability: NextInputPageAvailability,
        changed: Bool
    ) {
        let monitor = BrowserActivePageMonitor.shared
        let state = monitor.state(
            clientBundleIdentifier: lifecycleCoordinator.clientBundleIdentifier
        )
        let changed = lastNextInputPageState.map { $0 != state } ?? false
        if changed {
            nextInputCandidateCoordinator.breakSequence()
            closingBracketTracker.reset()
        }
        lastNextInputPageState = state
        return (
            NextInputPageAvailability(state: state),
            changed
        )
    }

    private func isStillOnPage(_ state: ActivePageTracker.State?) -> Bool {
        let current = followActivePage()
        return current.availability == .available
            && lastNextInputPageState == state
    }

    /// Another page in front, an excluded one, or a wait for the browser
    /// ends what was offered: the shown offer and a chosen one in the
    /// text are taken back, the composition is left as it is
    private func followActivePageChange() {
        guard Self.activeController === self else { return }
        let page = followActivePage()
        guard page.changed || page.availability != .available else { return }
        candidateSearchCoordinator.cancel(.nextInputExtension)
        if nextInputCandidateCoordinator.hasCandidates {
            trace(
                "panel.hide",
                sender: client(),
                detail: "kind=nextInput reason=activePage"
            )
            dismissNextInputCandidates(clearMarkedTextIn: client())
        }
    }

    private func showNextInputCandidatePanel(client sender: Any) {
        let pageRange = nextInputCandidateCoordinator.pageRange(
            pageSize: Self.maximumCandidateCount
        )
        guard !pageRange.isEmpty else {
            panelCoordinator.dismissNextInputPresentation()
            return
        }
        let shown = nextInputCandidateCoordinator.candidates
        let clickSnapshot = currentInputSessionSnapshot()
        primaryCandidatePanel.show(
            candidates: Array(shown[pageRange]),
            selectedIndex: nextInputCandidateCoordinator.selectedIndex.map {
                $0 - pageRange.lowerBound
            },
            near: inputLocation(for: sender),
            isAccented: false,
            onRowClick: { [weak self] row in
                guard let self, let clickSnapshot, self.inputBuffer.isEmpty,
                      !SecureInputDetector.isEnabled else { return }
                // An offer for a page no longer in front takes no click
                self.followActivePageChange()
                guard self.nextInputCandidateCoordinator.candidates == shown,
                      self.inputSession.accepts(
                        clickSnapshot,
                        controllerID: self.controllerID,
                        isActive: self.lifecycleCoordinator.isActive
                      ),
                      let client = self.activeInputClient as? IMKTextInput,
                      let candidate = self.nextInputCandidateCoordinator
                        .select(index: pageRange.lowerBound + row)
                else { return }
                self.commitNextInputCandidate(candidate, to: client)
            }
        )
    }

    private func scheduleNextInputDismissal() {
        panelCoordinator.restartNextInputDismissal(
            onDismiss: dismissNextInputCandidatesOnTimeout
        )
    }

    private var dismissNextInputCandidatesOnTimeout: () -> Void {
        { [weak self] in
            guard let self else { return }
            trace(
                "panel.hide",
                sender: client(),
                detail: "kind=nextInput reason=timeout"
            )
            dismissNextInputCandidates(clearMarkedTextIn: client())
        }
    }

    private func dismissNextInputCandidates(
        clearMarkedTextIn sender: Any?
    ) {
        // The closing bracket is offered once; it does not return when
        // its panel closes for the next input, a timeout, or a click
        closingBracketTracker.endOffering()
        if nextInputCandidateCoordinator.selectedIndex != nil, let sender {
            setMarkedText("", in: sender)
        }
        clearNextInputCandidateState()
        panelCoordinator.dismissNextInputPresentation()
    }

    /// Before a panel in a window of its own opens: the next input ends,
    /// and its panel is off the screen at once, since the deferred hide
    /// does not run during a modal session such as the calendar's
    private func endNextInputBeforeSeparatePanel(client sender: Any) {
        dismissNextInputCandidates(clearMarkedTextIn: sender)
        primaryCandidatePanel.hideImmediately()
    }

    /// A panel operated on its own is open, or its formats are loading or
    /// chosen, so no next input is offered over it. Panels that accompany
    /// the candidates, such as translations, are not among them
    private var isOperationPanelOpen: Bool {
        emojiWindow.isVisible
            || calendarWindow.isVisible
            || calendarSelectionSession.isActive
            || timeWindow.isVisible
            || timeSelectionSession.isActive
            || bookmarkSearchSession.isActive
            || mapSearchSession.isActive
            || inputHistorySelection != nil
            || selectionBracketChoice != nil
            || clipboardReconversion != nil
    }

    private func clearNextInputCandidateState() {
        candidateSearchCoordinator.cancel(.nextInputExtension)
        panelCoordinator.stopNextInputLifecycle()
        nextInputCandidateCoordinator.resetCandidates()
        updateCandidateDeletionShortcutCapture()
    }

    private func startNextInputOutsideClickMonitoring() {
        panelCoordinator.startNextInputOutsideClickMonitoring {
            [weak self] in
            guard let self else { return }
            trace(
                "panel.hide",
                sender: client(),
                detail: "kind=nextInput reason=outsideClick"
            )
            dismissNextInputCandidates(clearMarkedTextIn: client())
        }
    }

    private var shouldDismissSharedEmojiPanel: Bool {
        SharedPanelDismissalPolicy.shouldDismiss(
            ownerID: Self.emojiPanelController?.controllerID,
            requestingControllerID: controllerID
        )
    }

    private func tracePanelDismissal(
        source: String,
        preserved: Set<InputPanelKind>,
        ignoresSharedEmoji: Bool
    ) {
        let remainingPanels = panelCoordinator.visiblePanelKinds
        var expectedRemaining = preserved
        if ignoresSharedEmoji {
            expectedRemaining.insert(.emoji)
        }
        let remaining = remainingPanels.map(\.rawValue).sorted()
        let unexpected = remainingPanels
            .subtracting(expectedRemaining)
            .map(\.rawValue).sorted()
        trace(
            "panelDismiss.complete",
            sender: client(),
            detail: "source=\(source) remaining=\(remaining.joined(separator: ",")) unexpected=\(unexpected.joined(separator: ","))"
        )
    }

    private func updateMarkedText(in sender: Any) {
        // An SKK conversion shows its keys as typed, so the capitals that
        // start it and its okurigana are seen
        let shown = compositionAsTyped
        setMarkedText(
            CandidateSelectionProjection.unconvertedMarkedText(
                input: shown,
                prefix: compositionPrefix
            ),
            in: sender,
            selectionOffset: compositionPrefix.utf16.count + inputCursor
        )
    }

    private var compositionPrefix: String {
        if let confirmedCandidate = dictionaryRegistrationSession?
            .confirmedCandidate {
            return confirmedCandidate
        }
        // The bookmark search text committed so far stays before what is
        // typed next
        if bookmarkSearchSession.isSearching {
            return bookmarkSearchSession.query
        }
        if mapSearchSession.isActive {
            return mapSearchSession.query
        }
        return ""
    }

    private func commitToBookmarkSearch(_ value: String, client sender: Any) {
        cancelInputCandidateSearches()
        cancelCandidateTranslation()
        clearInputBuffer()
        reconversionOriginal = nil
        clearCandidateState(includingFuzzy: true)
        hideConversionPanels()
        previewWindow.hide()
        // One change, searched once
        bookmarkSearchSession.commitComposition(value)
        showBookmarkSearchText(in: sender)
        updateBookmarkSearchPresentation()
    }

    /// The rest of the input after the unit converted now, shown after it
    /// and converted once the unit is committed
    private var compositionSuffix: String {
        sequentialConversionSplit?.remainder ?? ""
    }

    /// Input converted now; the rest waits for the next step
    private var conversionInput: String {
        sequentialConversionSplit?.unit ?? inputBuffer
    }

    private var sequentialSplitCache: (
        revision: UInt, carried: Bool, split: SequentialConversionSplit?
    )?

    private var sequentialConversionSplit: SequentialConversionSplit? {
        guard dictionaryRegistrationSession == nil, skkComposition == nil,
              reconversionOriginal == nil, !emojiWindow.isVisible,
              !isTypingPanelSearch else {
            return nil
        }
        let carried = inputSession.carriesRemainder
        if let cached = sequentialSplitCache,
           cached.revision == inputRevision, cached.carried == carried {
            return cached.split
        }
        let split = SequentialConversionSplit.split(
            inputBuffer,
            isCarried: carried,
            convertsAsWhole: { [unowned self] in convertsAsWhole($0) },
            convertsAsGroup: { [unowned self] in hasSymbolCandidates($0) }
        )
        sequentialSplitCache = (inputRevision, carried, split)
        return split
    }

    /// Typed input an existing conversion takes as a whole, such as a
    /// registered word, a number with its unit, a time, or a calculation
    /// with its history
    private func convertsAsWhole(_ input: String) -> Bool {
        !dictionaryRuntime.userDictionaryEngine.candidates(for: input).isEmpty
            || !dictionaryRuntime.importedEngine.candidates(for: input).isEmpty
            || !dictionaryRuntime.basicEngine.candidates(for: input).isEmpty
            || !dictionaryRuntime.systemEngine.candidates(for: input).isEmpty
            || hasSymbolCandidates(input)
            || TimeShapedInput.matches(input)
            || specialConversionCandidateSource.result(for: .init(
                input: input,
                calculationHistoryCandidates: candidateSelectionHistoryStore
                    .completions(for: input)
            )) != nil
    }

    private func hasSymbolCandidates(_ input: String) -> Bool {
        !JapaneseSymbolConverter.candidates(for: input).isEmpty
            || !Self.sharedSymbolConversionEngine.candidates(for: input).isEmpty
    }

    /// After a unit is committed, the rest of the input becomes the next
    /// input with its own candidates
    private func continueWithRemainder(
        _ remainder: String,
        client sender: Any
    ) {
        guard !remainder.isEmpty else { return }
        dismissNextInputCandidates(clearMarkedTextIn: nil)
        inputSession.carryRemainder(remainder)
        selectedCandidateIndex = nil
        updateMarkedText(in: sender)
        refreshCandidates(client: sender)
    }

    private func setMarkedText(
        _ value: String,
        in sender: Any,
        selectionOffset: Int? = nil
    ) {
        guard let textClient = sender as? IMKTextInput else {
            return
        }
        // A search begun on selected text would replace the selection with
        // marked text; its text is shown in the bookmark panel instead
        if bookmarkSearchSession.isActive,
           bookmarkInsertionContext?.replacesSelection == true {
            return
        }
        if mapSearchSession.isActive,
           mapInsertionContext?.replacesSelection == true {
            return
        }
        noteNavigation(
            "setMarkedText length=\(value.utf16.count) selection=\(selectionOffset ?? value.utf16.count)"
        )
        trace("setMarkedText.request", sender: sender, detail: "value=\(value)")

        let markedRange = textClient.markedRange()
        let replacementRange = markedRange.location != NSNotFound
            && markedRange.length > 0
            ? markedRange
            : NSRange(location: NSNotFound, length: NSNotFound)
        textClient.setMarkedText(
            markedTextValue(value),
            selectionRange: NSRange(
                location: selectionOffset ?? value.utf16.count,
                length: 0
            ),
            replacementRange: replacementRange
        )
        trace("setMarkedText.complete", sender: sender, detail: "value=\(value)")
    }

    /// The text being converted and the trailing punctuation waiting
    /// for the next conversion are marked as separate clauses with the
    /// standard input method styles, so their underlines are drawn apart
    private func markedTextValue(_ value: String) -> Any {
        guard let segments = MarkedTextSegments(
            text: value,
            pendingSuffix: compositionSuffix
        ) else {
            return value
        }
        let text = NSMutableAttributedString(string: value)
        for (style, segment) in [
            (kTSMHiliteSelectedConvertedText, segments.target),
            (kTSMHiliteRawText, segments.pending)
        ] {
            let range = NSRange(
                location: segment.lowerBound,
                length: segment.count
            )
            let attributes = mark(forStyle: Int(style), at: range) ?? [:]
            text.setAttributes(
                Dictionary(uniqueKeysWithValues: attributes.compactMap {
                    key, value in
                    (key as? String).map {
                        (NSAttributedString.Key($0), value)
                    }
                }),
                range: range
            )
        }
        return text
    }

    private var inputRevision: UInt {
        inputSession.inputRevision
    }

    private func currentInputSessionSnapshot() -> InputSessionSnapshot? {
        return inputSession.snapshot(controllerID: controllerID)
    }

    private func acceptsAsyncResult(
        _ snapshot: InputSessionSnapshot,
        source: String,
        sender: Any? = nil
    ) -> Bool {
        let accepted = inputSession.accepts(
            snapshot,
            controllerID: controllerID,
            isActive: lifecycleCoordinator.isActive
        )
        trace(
            accepted ? "asyncResult.accepted" : "asyncResult.rejectedAsStale",
            sender: sender,
            detail: "source=\(source) startS=\(snapshot.sessionGeneration) startR=\(snapshot.inputRevision)"
        )
        return accepted
    }

    private func trace(
        _ event: String,
        sender: Any?,
        detail: String = ""
    ) {
        guard Self.diagnosticConfiguration.traceEnabled,
              !isTypingInGoogleMaps else { return }
        let textClient = sender as? IMKTextInput
        if InputTraceClientRangePolicy.shouldCapture(for: event),
           let textClient {
            lastTracedMarkedRange = textClient.markedRange()
            lastTracedSelectedRange = textClient.selectedRange()
        }
        let markedRange = lastTracedMarkedRange
        let selectedRange = lastTracedSelectedRange
        let session = lifecycleCoordinator.globalGeneration ?? 0
        let application = lifecycleCoordinator.clientBundleIdentifier
            ?? textClient?.bundleIdentifier()
            ?? "unknown"
        let escapedComposition = inputBuffer
            .replacingOccurrences(of: "\n", with: "\\n")
        let message = "[S\(session) R\(inputRevision) C\(controllerID)] \(event) app=\(application) composition=\(escapedComposition) marked=\(NSStringFromRange(markedRange)) selected=\(NSStringFromRange(selectedRange)) \(detail)"
        Self.lifecycleLogger.notice("\(message, privacy: .public)")
    }

    private static func milliseconds(_ duration: Duration) -> Int64 {
        microseconds(duration) / 1_000
    }

    private static func microseconds(_ duration: Duration) -> Int64 {
        duration.components.seconds * 1_000_000
            + duration.components.attoseconds / 1_000_000_000_000
    }

    private func schedulePanelSnapshots(afterCandidateShowFor sender: Any) {
        guard Self.diagnosticConfiguration.traceEnabled else { return }
        DispatchQueue.main.async { [weak self, weak senderObject = sender as AnyObject] in
            guard let self else { return }
            self.logPanelSnapshot(
                event: "candidatePanel.nextRunLoop",
                sender: senderObject
            )
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            [weak self, weak senderObject = sender as AnyObject] in
            guard let self else { return }
            self.logPanelSnapshot(
                event: "candidatePanel.after100ms",
                sender: senderObject
            )
        }
    }

    private func logPanelSnapshot(event: String, sender: Any?) {
        guard Self.diagnosticConfiguration.traceEnabled else { return }
        let textClient = sender as? IMKTextInput
        let markedRange = textClient?.markedRange()
            ?? NSRange(location: NSNotFound, length: 0)
        let selectedRange = textClient?.selectedRange()
            ?? NSRange(location: NSNotFound, length: 0)
        let application = lifecycleCoordinator.clientBundleIdentifier
            ?? textClient?.bundleIdentifier()
            ?? "unknown"
        let anchor = locationCoordinator.compositionAnchorDescription
        let lastLocation = locationCoordinator.lastValidLocationDescription
        let windows = NSApp.windows.compactMap { window -> String? in
            guard window is NSPanel else { return nil }
            return "number=\(window.windowNumber) type=\(String(describing: type(of: window))) visible=\(window.isVisible) onScreen=\(window.isOnActiveSpace) frame=\(NSStringFromRect(window.frame)) level=\(window.level.rawValue)"
        }.joined(separator: " | ")
        Self.lifecycleLogger.notice(
            "[S\(self.lifecycleCoordinator.globalGeneration ?? 0) R\(self.inputRevision) C\(self.controllerID)] panelSnapshot event=\(event, privacy: .public) app=\(application, privacy: .public) compositionLength=\(self.inputBuffer.count, privacy: .public) marked=\(NSStringFromRange(markedRange), privacy: .public) selected=\(NSStringFromRange(selectedRange), privacy: .public) anchor=\(anchor, privacy: .public) lastLocation=\(lastLocation, privacy: .public) windows=\(windows, privacy: .public)"
        )
    }

    private func clearInputBuffer() {
        cancelCandidateLocationRetry()
        skkComposition = nil
        // The conditions belong to the candidates of this composition
        resetCandidateFilters()
        inputSession.clear()
        locationCoordinator.clearCompositionAnchor()
    }

    private func clearCandidateState(includingFuzzy: Bool = false) {
        candidateSession.reset()
        if includingFuzzy {
            clearSessionTranslationCandidates()
            fuzzyCandidateSession.reset()
        }
        updateCandidateDeletionShortcutCapture()
    }

    private func hideConversionPanels(file: StaticString = #fileID, line: UInt = #line) {
        notePanelDismissal("hideConversionPanels", file: file, line: line)
        cancelCandidateLocationRetry()
        panelCoordinator.hideConversionPanels()
    }

    /// With `PanelDiagnosticsEnabled`, where the candidate panel was closed
    /// from while shown and the state of the composition then, never its
    /// text
    private func notePanelDismissal(_ reason: String, file: StaticString, line: UInt) {
        guard primaryCandidatePanel.isVisible,
              UserDefaults.standard.bool(forKey: "PanelDiagnosticsEnabled") else { return }
        Self.lifecycleLogger.notice(
            "PANELDIAG close \(reason, privacy: .public) at=\(String(describing: file), privacy: .public):\(line, privacy: .public) controller=\(self.controllerID, privacy: .public) bufferLength=\(self.inputBuffer.count, privacy: .public) revision=\(self.inputRevision, privacy: .public) selected=\(self.selectedCandidateIndex.map(String.init) ?? "none", privacy: .public) candidates=\(self.currentCandidates.count, privacy: .public)"
        )
    }

    private func insertIntoInputBuffer(_ text: String) {
        clearSessionTranslationCandidates()
        resetCandidateFilters()
        if inputSession.insert(text) {
            cancelCandidateLocationRetry()
        }
    }

    private func replaceInputBuffer(
        _ value: String,
        cursorPosition: Int
    ) {
        resetCandidateFilters()
        if inputSession.setInput(value, cursorPosition: cursorPosition) {
            cancelCandidateLocationRetry()
        }
    }

    private func moveInputCursor(by offset: Int, client sender: Any) -> Bool {
        let cursorBefore = inputCursor
        defer {
            noteNavigation(
                "moveInputCursor offset=\(offset) before=\(cursorBefore) after=\(inputCursor)"
            )
        }
        guard !inputBuffer.isEmpty else {
            dismissPanelsForCursorMovement(client: sender)
            return false
        }
        dismissPanelsForCursorMovement(client: sender)
        guard inputSession.moveCursor(by: offset) else { return true }
        if !compositionPrefix.isEmpty {
            setMarkedText(
                CandidateSelectionProjection.unconvertedMarkedText(
                input: inputBuffer,
                prefix: compositionPrefix
            ),
                in: sender,
                selectionOffset: compositionPrefix.utf16.count + inputCursor
            )
        } else {
            updateMarkedText(in: sender)
        }
        return true
    }

    private func dismissPanelsForCursorMovement(client sender: Any) {
        symbolTipsWindow.hide()
        if nextInputCandidateCoordinator.hasCandidates {
            dismissNextInputCandidates(clearMarkedTextIn: sender)
        }
    }

    private func showInputPreview(
        client sender: Any,
        file: StaticString = #fileID,
        line: UInt = #line
    ) {
        // The one preview is of the page selected in a list then
        guard !bookmarkSearchSession.operatesListsWhileComposing else { return }
        let selectedCandidate = selectedCandidateIndex.flatMap { index in
            currentCandidates.indices.contains(index)
                ? candidateDisplayValue(currentCandidates[index])
                : nil
        }
        let inputFrame = inputLocation(for: sender)
        var baseAnchorFrame = currentCandidates.isEmpty
            ? inputFrame
            : inputFrame.union(
                primaryCandidatePanel.visibleFrame ?? primaryCandidatePanel.frame
            )
        let tipsText = selectedCandidate ?? inputBuffer
        if let tips = SymbolTips.make(for: tipsText) {
            symbolTipsWindow.show(tips, beside: baseAnchorFrame)
            if let tipsFrame = symbolTipsWindow.visibleFrame {
                baseAnchorFrame = baseAnchorFrame.union(tipsFrame)
            }
        } else {
            symbolTipsWindow.hide()
        }
        guard let pageTitle = PreviewPageTitleResolver.pageTitle(
            input: conversionReading,
            selectedCandidate: selectedCandidate
        ) else {
            candidateSearchCoordinator.cancel(.dictionaryDefinition)
            previewWindow.hide()
            return
        }
        showPreview(
            for: pageTitle,
            beside: previewAnchorFrame(base: baseAnchorFrame),
            includeDefinitions: true,
            file: file,
            line: line
        )
    }

    private func showSymbolTipsForCurrentInput(client sender: Any) {
        guard let tips = SymbolTips.make(for: inputBuffer) else {
            symbolTipsWindow.hide()
            return
        }
        let inputFrame = inputLocation(for: sender)
        let anchorFrame = primaryCandidatePanel.visibleFrame.map {
            inputFrame.union($0)
        } ?? inputFrame
        symbolTipsWindow.show(tips, beside: anchorFrame)
    }

    private func showPreview(
        for candidate: String,
        file: StaticString = #fileID,
        line: UInt = #line
    ) {
        guard !bookmarkSearchSession.operatesListsWhileComposing else { return }
        var anchorFrame = primaryCandidatePanel.visibleFrame
            ?? primaryCandidatePanel.frame
        if let inputClient = client() {
            anchorFrame = anchorFrame.union(
                inputLocation(for: inputClient)
            )
        }
        if let tips = SymbolTips.make(for: candidateDisplayValue(candidate)) {
            symbolTipsWindow.show(tips, beside: anchorFrame)
            if let tipsFrame = symbolTipsWindow.visibleFrame {
                anchorFrame = anchorFrame.union(tipsFrame)
            }
        } else {
            symbolTipsWindow.hide()
        }
        showPreview(
            for: candidateDisplayValue(candidate),
            beside: previewAnchorFrame(base: anchorFrame),
            includeDefinitions: true,
            file: file,
            line: line
        )
    }

    /// The panel a preview of a conversion candidate goes beside during the
    /// ⌥B search
    private var conversionPreviewFrame: NSRect? {
        selectedFuzzyCandidateIndex == nil
            ? primaryCandidatePanel.visibleFrame ?? secondaryCandidatePanel.visibleFrame
            : secondaryCandidatePanel.visibleFrame ?? primaryCandidatePanel.visibleFrame
    }

    private func previewAnchorFrame(base anchorFrame: NSRect) -> NSRect {
        // Every panel of the search is avoided on its own
        if bookmarkSearchSession.isActive {
            return conversionPreviewFrame ?? anchorFrame
        }
        var result = anchorFrame
        if let fuzzyFrame = secondaryCandidatePanel.visibleFrame {
            result = result.union(fuzzyFrame)
        }
        if let filterFrame = panelCoordinator.candidateFilterPanel.visibleFrame {
            result = result.union(filterFrame)
        }
        for translationFrame in panelCoordinator
            .visibleTranslationCandidateFrames {
            result = result.union(translationFrame)
        }
        if let emojiFrame = emojiWindow.visibleFrame {
            result = result.union(emojiFrame)
        }
        if let symbolTipsFrame = symbolTipsWindow.visibleFrame {
            result = result.union(symbolTipsFrame)
        }
        return result
    }

    private func showPreview(
        for candidate: String,
        beside anchorFrame: NSRect,
        includeDefinitions: Bool,
        file: StaticString = #fileID,
        line: UInt = #line
    ) {
        // Input that has ended, such as a word committed with Return, is
        // not looked up again; a request now would open both panels with
        // nothing to close them until the next key
        guard InformationPanelInteractionPolicy.allowsPresentation(
            hasComposition: !inputBuffer.isEmpty,
            hasSelectedNextInputCandidate:
                nextInputCandidateCoordinator.selectedIndex != nil
        ) else {
            Self.lifecycleLogger.notice(
                "information panels not shown without input at=\(String(describing: file), privacy: .public):\(line, privacy: .public) controller=\(self.controllerID, privacy: .public) revision=\(self.inputRevision, privacy: .public)"
            )
            candidateSearchCoordinator.cancel(.dictionaryDefinition)
            previewWindow.hide()
            return
        }
        // Nothing is looked up while no page is used
        let url = Self.diagnosticConfiguration.enables(.externalInformationPanel)
            && !isTypingInGoogleMaps
            ? JavaScriptExtensionConfiguration.externalInformationURL(project: "")
                .flatMap { try? SearchURLTemplate($0).url(for: candidate) }
            : nil
        let dictionaryLookupEnabled = Self.diagnosticConfiguration
            .enables(.dictionaryPanel)
        guard url != nil || dictionaryLookupEnabled else {
            candidateSearchCoordinator.cancel(.dictionaryDefinition)
            previewWindow.hide()
            return
        }

        candidateSearchCoordinator.cancel(.dictionaryDefinition)
        let presentsDictionary = Self.diagnosticConfiguration
            .presentsPanel(.dictionaryPanel)
        let presentsExternal = Self.diagnosticConfiguration
            .presentsPanel(.externalInformationPanel)
        if url != nil {
            trace("externalLookup.start", sender: client(), detail: "candidate=\(candidate)")
        }
        // The preview is of the conversion from here on, not of a page of
        // the ⌥B lists
        bookmarkPreviewURL = nil
        let previewRequestID = previewWindow.show(
            url: url,
            panelTitle: url?.host ?? "外部情報",
            definitions: [],
            definitionsPending: includeDefinitions
                && dictionaryLookupEnabled,
            showExternalInformation: url != nil,
            presentsDefinitionPanel: presentsDictionary,
            presentsExternalInformationPanel: presentsExternal,
            beside: anchorFrame,
            avoiding: previewAvoidedFrames
        )
        if url != nil, presentsExternal {
            trace("externalPanel.show", sender: client())
        }
        guard includeDefinitions, dictionaryLookupEnabled else {
            return
        }
        guard let asyncSnapshot = currentInputSessionSnapshot() else {
            return
        }
        trace("dictionaryLookup.start", sender: client(), detail: "candidate=\(candidate)")
        let provider = definitionProvider
        let dictionaryNames = systemDictionaryNames
        candidateSearchCoordinator.start(
            .dictionaryDefinition,
            query: candidate,
            operation: {
                try await Task.sleep(for: .milliseconds(500))
                return await Task.detached(priority: .utility) {
                    provider.definitions(
                        for: candidate,
                        dictionaryNames: dictionaryNames
                    )
                }.value
            },
            validate: { [weak self] in
                guard let self else { return false }
                return self.acceptsAsyncResult(
                    asyncSnapshot,
                    source: "dictionaryLookup",
                    sender: self.client()
                )
            },
            apply: { [weak self] definitions in
                guard let self else { return }
                self.trace(
                    "dictionaryLookup.complete",
                    sender: self.client(),
                    detail: "candidate=\(candidate) count=\(definitions.count)"
                )
                self.previewWindow.showDefinitions(
                    definitions,
                    beside: anchorFrame,
                    requestID: previewRequestID,
                    presentsPanel: presentsDictionary
                )
                if presentsDictionary, !definitions.isEmpty {
                    self.trace(
                        "dictionaryPanel.show",
                        sender: self.client()
                    )
                }
            },
            retainQueryAfterCompletion: false
        )
    }

    private func rebuildConversionEngine() {
        sequentialSplitCache = nil
        dictionaryRuntime.rebuildUserLayers(
            userEntries: userDictionaryStore.entries,
            disabledImportedFilenames: Self.featureSettings
                .disabledImportedDictionaryFilenames
        )
        rebuildFuzzyConversionEngine()
    }

    /// Another process, such as the selection service, may change the
    /// dictionary; it is read again only once the file has changed, and a
    /// file that cannot be read keeps the entries already loaded
    private func reloadUserDictionaryFromDiskIfNeeded() {
        guard let cache = try? InputMethodData.userDictionaryCache() else { return }
        let stamp = cache.dictionaryStamp()
        guard stamp != userDictionaryStamp else { return }
        let storedEntries: [DictionaryEntry]
        if cache.containsDictionary() {
            guard let entries = InputMethodData.loadEntries(from: cache) else { return }
            storedEntries = entries
        } else {
            storedEntries = []
        }
        // Read after loading, which may have rewritten the file
        userDictionaryStamp = cache.dictionaryStamp()
        guard userDictionaryStore.replaceEntriesIfChanged(storedEntries) else {
            return
        }
        rebuildConversionEngine()
    }

    private func rebuildFuzzyConversionEngine() {
        cancelFuzzyCandidateSearch()
        candidateSearchCoordinator.cancel(.fuzzyIndexBuild)
        let userEntries = userDictionaryStore.entries
        let refreshSnapshot = currentInputSessionSnapshot()
        candidateSearchCoordinator.start(
            .fuzzyIndexBuild,
            query: "\(Self.sharedBasicFuzzyKey):\(userEntries.count)",
            operation: {
                await Task.detached(priority: .utility) {
                    Self.fuzzyEngineRepository.prepare(
                        baseEntries: Self.sharedBasicFuzzyEntries,
                        baseKey: Self.sharedBasicFuzzyKey,
                        userEntries: userEntries
                    )
                }.value
            },
            validate: { [weak self] in
                guard let self, let refreshSnapshot else { return false }
                return self.acceptsAsyncResult(
                    refreshSnapshot,
                    source: "fuzzyEngineBuild",
                    sender: self.client()
                ) && !self.inputBuffer.isEmpty && self.client() != nil
            },
            apply: { [weak self] _ in
                guard let self, let inputClient = self.client() else {
                    return
                }
                self.refreshCandidates(client: inputClient)
            },
            retainQueryAfterCompletion: false
        )
    }

    private var conversionReading: String {
        ConversionReadingResolver.resolve(conversionInput)
    }

    /// The "もしかして" search covers the whole input when its symbols are
    /// long-vowel key typos, as `a=to` is, and the reading otherwise
    private var fuzzyQuery: String {
        FuzzyQueryResolver.resolve(
            input: conversionInput,
            conversionReading: conversionReading
        )
    }

    /// Text after the part a fuzzy candidate replaces; none when the whole
    /// input was searched, so `=to` is not left after アート
    private var fuzzySuffix: String {
        FuzzyQueryResolver.suffix(
            input: conversionInput,
            query: fuzzyQuery,
            conversionReading: conversionReading,
            conversionSuffix: conversionSuffix
        )
    }

    private var interactionState: InputInteractionState {
        InputInteractionState.resolve(
            hasInput: !inputBuffer.isEmpty,
            isRegisteringDictionary: dictionaryRegistrationSession != nil,
            hasSelectedCandidate: selectedCandidateIndex != nil,
            hasSelectedFuzzyCandidate: selectedFuzzyCandidateIndex != nil,
            hasSelectedNextInput:
                nextInputCandidateCoordinator.selectedIndex != nil
        )
    }

    private var conversionSuffix: String {
        let input = conversionInput
        if isCalculationExpressionDraft
            || !UnitConversionCandidateGenerator.candidates(
                for: input
            ).isEmpty
            || !NumberGroupingCandidateGenerator.candidates(
                for: input
            ).isEmpty
            || !JapaneseNumericUnitCandidateGenerator.candidates(
                for: input
            ).isEmpty
            || PostalCodeNormalizer.normalize(input) != nil
            || !JapaneseNumberConverter.candidates(for: input).isEmpty
            || !JapaneseSymbolConverter.candidates(for: input).isEmpty {
            return ""
        }
        return ConversionReadingSuffix.resolve(
            conversionReading: conversionReading,
            originalInput: input
        )
    }

    private var isCalculationExpressionDraft: Bool {
        inputBuffer.trimmingCharacters(in: .whitespaces).hasSuffix("=")
    }

    private var cachedJavaScriptCalculationCandidates: [String] {
        guard isCalculationExpressionDraft,
              candidateSearchCoordinator.query(for: .javaScriptExtensions)
                == inputBuffer else {
            return []
        }
        return javaScriptExtensionCandidates.map(\.value)
    }

    private var selectedCandidateValue: String? {
        candidateSession.selectedCandidate
            .map { $0.commitText(appendingConversionSuffix: conversionSuffix) }
    }

    private var currentCandidates: [String] {
        candidateSession.candidateTexts
    }

    private var currentCandidateModels: [Candidate] {
        get { candidateSession.candidates }
        set { candidateSession.candidates = newValue }
    }

    private func isGeneratedParticleCandidate(_ value: String) -> Bool {
        currentCandidateModels.contains {
            ($0.storageText == value || $0.commitText == value)
                && $0.hasSource(.particleComposition)
                && $0.hasAttribute(.generated)
        }
    }

    private var selectedCandidateIndex: Int? {
        get { candidateSession.selectedIndex }
        set {
            candidateSession.selectedIndex = newValue
            trace(
                "candidateSelection.changed",
                sender: client(),
                detail: "standard=\(newValue.map(String.init) ?? "none")"
            )
            updateCandidateDeletionShortcutCapture()
        }
    }

    private var selectedFuzzyCandidateIndex: Int? {
        get { fuzzyCandidateSession.selectedIndex }
        set {
            _ = fuzzyCandidateSession.select(index: newValue)
            trace(
                "candidateSelection.changed",
                sender: client(),
                detail: "fuzzy=\(selectedFuzzyCandidateIndex.map(String.init) ?? "none")"
            )
            updateCandidateDeletionShortcutCapture()
        }
    }

    private var webSearchTemplate: String {
        JavaScriptExtensionConfiguration.webSearchURL()
    }

    private var systemDictionaryNames: [String] {
        Self.featureSettings.systemDictionaryNames {
            let available = Set(definitionProvider.availableDictionaryNames())
            return SystemDictionaryDefinitionProvider.defaultDictionaryNames
                .filter { available.contains($0) }
        }
    }

    private func candidateValueForCommit(_ candidate: String) -> String {
        DictionaryCandidateRepresentation.value(from: candidate)
    }

    private func candidateDisplayValue(_ candidate: String) -> String {
        DictionaryCandidateRepresentation.display(from: candidate)
    }

}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }

    var containsJapaneseText: Bool {
        unicodeScalars.contains {
            switch $0.value {
            case 0x3040...0x30ff, 0x3400...0x4dbf, 0x4e00...0x9fff,
                 0xf900...0xfaff:
                true
            default:
                false
            }
        }
    }
}
