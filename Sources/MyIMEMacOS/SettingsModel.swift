import AppKit
import MyIMECore
import UniformTypeIdentifiers

enum SettingsItem: Int, CaseIterable, Identifiable {
    case translation
    case shortcuts
    case applications
    case systemDictionaries
    case skkDictionaries
    case candidateFilter
    case dateTime
    case externalInformation
    case webSearch
    case extensions
    case chromeSync
    case inputHistory
    case nextInputHistory
    case consents

    var id: Self { self }

    var title: String {
        switch self {
        case .translation: "翻訳先言語"
        case .shortcuts: "ショートカットキー"
        case .applications: "アプリ別設定"
        case .systemDictionaries: "macOS辞書"
        case .skkDictionaries: "SKK辞書"
        case .candidateFilter: "候補フィルター"
        case .dateTime: "日時"
        case .externalInformation: "外部情報パネル"
        case .webSearch: "Web検索"
        case .extensions: "拡張機能"
        case .chromeSync: "Chrome同期"
        case .inputHistory: "入力履歴"
        case .nextInputHistory: "次入力履歴"
        case .consents: "権限・同意"
        }
    }

    var symbolName: String {
        switch self {
        case .translation: "globe"
        case .shortcuts: "keyboard"
        case .applications: "macwindow"
        case .systemDictionaries: "character.book.closed"
        case .skkDictionaries: "books.vertical"
        case .candidateFilter: "line.3.horizontal.decrease.circle"
        case .dateTime: "calendar.badge.clock"
        case .externalInformation: "info.square"
        case .webSearch: "magnifyingglass"
        case .extensions: "puzzlepiece.extension"
        case .chromeSync: "arrow.triangle.2.circlepath"
        case .inputHistory: "clock.arrow.circlepath"
        case .nextInputHistory: "text.append"
        case .consents: "hand.raised"
        }
    }
}

extension ApplicationFeature {
    var title: String {
        switch self {
        case .nextInput: "次入力候補"
        case .fuzzyCandidate: "曖昧候補"
        case .translation: "翻訳候補"
        case .externalInformation: "外部情報パネル"
        case .systemDictionary: "macOS辞書パネル"
        }
    }
}

/// What the settings show. It lives as long as myim and is read again when
/// an item is shown, so the views are updated and never rebuilt, and the
/// item on display and the scroll positions stay
final class SettingsModel: ObservableObject {
    /// The settings kept, and the operations on them, by the input method
    struct Actions {
        let translationLanguageIdentifiers: () -> Set<String>
        let useTranslationLanguage: (String, Bool) -> Void
        let applicationExclusions: () -> ApplicationExclusionList
        let setApplicationExclusions: (ApplicationExclusionList) -> Void
        /// Asks for the applications and registers them
        let addApplications: () -> Void
        /// Given the names macOS has
        let systemDictionaryNames: ([String]) -> [String]
        let systemDictionaryOrder: () -> [String]
        let setSystemDictionaries: (SystemDictionaryChecklist) -> Void
        let importedDictionaries: () -> [ImportedDictionaryChecklistItem]
        let useImportedDictionary: (String, Bool) -> Void
        let importSKKDictionaries: () -> Void
        let idsDirectory: () -> URL?
        let downloadIDS: () -> Void
        let openIDSDirectory: () -> Void
        let setUpChromeSync: () -> Void
        let inputHistoryCount: () -> Int
        let clearInputHistory: () -> Void
        let clearNextInputHistory: () -> Void
        let showStatus: () -> Void
    }

    struct UnpreparedLanguage: Identifiable, Equatable {
        let id: String
        /// Only the pair into the first language lacks its data
        let startsReversed: Bool
    }

    /// The profiles Chrome has synced, told by myim's own synced files
    struct SyncState: Equatable {
        let profileCount: Int
        let lastSync: Date
    }

    let actions: Actions
    let dateTimeFormats: DateTimeFormatSettingsModel
    let externalInformation = SearchDestinationSettingsModel(
        destination: .externalInformation
    )
    let webSearch = SearchDestinationSettingsModel(destination: .webSearch)
    let extensions: JavaScriptExtensionSettingsController
    let consents: ConsentManagementController

    @Published var selection = SettingsItem.translation {
        didSet {
            guard selection != oldValue else { return }
            commitSearchDestinations()
            if selection == .extensions {
                showExtensions()
            } else {
                refresh(selection)
            }
        }
    }
    @Published private(set) var translationLanguages: Set<String> = []
    @Published private(set) var unpreparedLanguages: [UnpreparedLanguage] = []
    @Published private(set) var shortcutRevision = 0
    @Published private(set) var applicationExclusions = ApplicationExclusionList()
    @Published private var applicationIcons: [String: NSImage] = [:]
    @Published private var availableSystemDictionaries: [String] = []
    @Published private(set) var systemDictionaryDescriptions: [String: String] = [:]
    /// Also those macOS does not have now
    @Published private var systemDictionaryChecklist = SystemDictionaryChecklist(
        available: [],
        used: [],
        savedOrder: []
    )
    @Published private(set) var importedDictionaries: [ImportedDictionaryChecklistItem] = []
    @Published private(set) var idsDownloadDate: Date?
    @Published var isDownloadingIDS = false
    @Published private(set) var bookmarkSync: SyncState?
    @Published private(set) var historySync: SyncState?
    @Published private(set) var inputHistoryCount = 0

    /// Shows the preparation of a language's translation data
    var prepareLanguage: (UnpreparedLanguage) -> Void = { _ in }
    /// Reads the extensions and asks about updates in conflict
    var showExtensions: () -> Void = {}
    var confirmExtensionUpdates: () -> Void = {}
    /// Moves the focus to the list of items, off a button that goes away
    /// with its row, so the next key press does not remove another
    var releaseFocus: () -> Void = {}

    private var languageCheck: Task<Void, Never>?

    init(
        actions: Actions,
        dateTimeFormats: DateTimeFormatSettingsModel,
        extensions: JavaScriptExtensionSettingsController,
        consents: ConsentManagementController
    ) {
        self.actions = actions
        self.dateTimeFormats = dateTimeFormats
        self.extensions = extensions
        self.consents = consents
    }

    /// Saves the URLs typed that can be used. The views do so when a field
    /// loses the focus, but may not be updated once hidden or closed
    func commitSearchDestinations() {
        externalInformation.commit()
        webSearch.commit()
    }

    func refresh(_ item: SettingsItem) {
        switch item {
        case .translation:
            translationLanguages = actions.translationLanguageIdentifiers()
            checkLanguages()
        case .shortcuts:
            shortcutRevision += 1
        case .applications:
            applicationExclusions = actions.applicationExclusions()
            applicationIcons = applicationExclusions.applications.reduce(
                into: [:]
            ) { icons, application in
                icons[application.id] = Self.icon(of: application.id)
            }
        case .systemDictionaries:
            if availableSystemDictionaries.isEmpty {
                let provider = SystemDictionaryDefinitionProvider()
                availableSystemDictionaries = provider.availableDictionaryNames()
                systemDictionaryDescriptions = provider.contentDescriptions()
            }
            systemDictionaryChecklist = SystemDictionaryChecklist(
                available: availableSystemDictionaries,
                used: actions.systemDictionaryNames(availableSystemDictionaries),
                savedOrder: actions.systemDictionaryOrder()
            )
        case .skkDictionaries:
            importedDictionaries = actions.importedDictionaries()
        case .candidateFilter:
            idsDownloadDate = actions.idsDirectory().flatMap {
                Self.modificationDate(
                    of: $0.appendingPathComponent("cjkvi-ids.txt")
                )
            }
        case .dateTime:
            dateTimeFormats.refresh()
            extensions.refreshInherited()
        case .externalInformation:
            externalInformation.refresh()
            extensions.refreshInherited()
        case .webSearch:
            webSearch.refresh()
            extensions.refreshInherited()
        case .extensions:
            extensions.refresh()
        case .chromeSync:
            bookmarkSync = Self.syncState(in: SyncedBookmarkStore.defaultDirectory)
            historySync = Self.syncState(in: SyncedBrowserHistoryStore.defaultDirectory)
        case .inputHistory:
            inputHistoryCount = actions.inputHistoryCount()
        case .nextInputHistory:
            break
        case .consents:
            consents.refresh()
        }
    }

    // MARK: Translation

    func useTranslationLanguage(_ identifier: String, _ isUsed: Bool) {
        actions.useTranslationLanguage(identifier, isUsed)
        refresh(.translation)
    }

    /// The selected languages whose pair with the first language macOS can
    /// translate but has no data for, in either direction
    private func checkLanguages() {
#if canImport(Translation)
        guard #available(macOS 15.0, *) else { return }
        languageCheck?.cancel()
        let first = TranslationDirection.firstLanguageIdentifier()
        let languages = TranslationTargetLanguage
            .languages(forIdentifiers: translationLanguages)
            .map(\.identifier)
            .filter { $0 != first }
        // One left out is no longer offered, without waiting for the check
        unpreparedLanguages.removeAll { !languages.contains($0.id) }
        languageCheck = Task { @MainActor [weak self] in
            var unprepared: [UnpreparedLanguage] = []
            for language in languages {
                let isForwardUnprepared = await AppleTranslationCandidateProvider
                    .availability(from: first, to: language) == .supported
                let isBackwardUnprepared = await AppleTranslationCandidateProvider
                    .availability(from: language, to: first) == .supported
                if isForwardUnprepared || isBackwardUnprepared {
                    unprepared.append(UnpreparedLanguage(
                        id: language,
                        startsReversed: !isForwardUnprepared
                    ))
                }
            }
            guard !Task.isCancelled else { return }
            self?.unpreparedLanguages = unprepared
        }
#endif
    }

    // MARK: Applications

    /// The general icon of applications for one macOS does not find
    func applicationIcon(_ bundleIdentifier: String) -> NSImage {
        applicationIcons[bundleIdentifier]
            ?? NSWorkspace.shared.icon(for: .applicationBundle)
    }

    func disables(_ feature: ApplicationFeature, in bundleIdentifier: String) -> Bool {
        applicationExclusions.disabledFeatures(in: bundleIdentifier)
            .contains(feature)
    }

    func disable(
        _ feature: ApplicationFeature,
        in bundleIdentifier: String,
        _ isDisabled: Bool
    ) {
        applicationExclusions.setDisabled(isDisabled, feature, in: bundleIdentifier)
        actions.setApplicationExclusions(applicationExclusions)
    }

    func removeApplication(_ bundleIdentifier: String) {
        applicationExclusions.remove(bundleIdentifier)
        actions.setApplicationExclusions(applicationExclusions)
    }

    private static func icon(of bundleIdentifier: String) -> NSImage? {
        NSWorkspace.shared
            .urlForApplication(withBundleIdentifier: bundleIdentifier)
            .map { NSWorkspace.shared.icon(forFile: $0.path) }
    }

    // MARK: macOS dictionaries

    /// Those macOS has, used or not, in the order of the list
    var systemDictionaries: [String] {
        systemDictionaryChecklist.order.filter(availableSystemDictionaries.contains)
    }

    func usesSystemDictionary(_ name: String) -> Bool {
        systemDictionaryChecklist.isUsed(name)
    }

    func useSystemDictionary(_ name: String, _ isUsed: Bool) {
        systemDictionaryChecklist.setUsed(name, isUsed)
        actions.setSystemDictionaries(systemDictionaryChecklist)
    }

    func reorderSystemDictionaries(_ names: [String]) {
        guard names != systemDictionaries else { return }
        systemDictionaryChecklist.reorder(names)
        actions.setSystemDictionaries(systemDictionaryChecklist)
    }

    // MARK: Others

    func usesImportedDictionary(_ filename: String) -> Bool {
        importedDictionaries.contains { $0.filename == filename && $0.isEnabled }
    }

    func useImportedDictionary(_ filename: String, _ isUsed: Bool) {
        actions.useImportedDictionary(filename, isUsed)
        refresh(.skkDictionaries)
    }

    func clearInputHistory() {
        actions.clearInputHistory()
        refresh(.inputHistory)
    }

    private static func syncState(in directory: URL?) -> SyncState? {
        guard let directory else { return nil }
        let dates = (SyncedBrowser.profileFiles(in: directory, of: .chrome) ?? [])
            .compactMap(modificationDate(of:))
        return dates.max().map {
            SyncState(profileCount: dates.count, lastSync: $0)
        }
    }

    private static func modificationDate(of file: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: file.path))?[
            .modificationDate
        ] as? Date
    }
}
