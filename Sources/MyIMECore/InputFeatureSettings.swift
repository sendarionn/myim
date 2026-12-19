import Foundation

public struct InputFeatureSettings {
    private enum Key {
        static let nextInputPrediction = "NextInputPredictionEnabled"
        static let englishCompletion = "EnglishCompletionEnabled"
        static let japaneseEnglishCandidates = "JapaneseEnglishCandidatesEnabled"
        static let appleTranslation = "AppleTranslationEnabled"
        static let translationLanguages = "TranslationTargetLanguages"
        static let legacyTranslationLanguage = "DefaultTranslationLanguage"
        static let webSearch = "WebSearchEnabled"
        static let externalInformationPanel = "ExternalInformationPanelEnabled"
        static let systemDictionaryPreview = "SystemDictionaryPreviewEnabled"
        static let systemDictionaryNames = "SystemDictionaryNames"
        static let fuzzyCandidates = "FuzzySuggestionsEnabled"
        static let dateTimeCandidates = "DateTimeCandidatesEnabled"
        /// Emoji among the conversion candidates, which the emoji panel
        /// took over
        static let retiredEmojiCandidates = "EmojiCandidatesEnabled"
        static let liveConversion = "LiveConversionEnabled"
        static let skkMode = "SKKModeEnabled"
        static let passwordInputSourceRecovery =
            "PasswordInputSourceRecoveryEnabled"
        static let disabledImportedDictionaries = "DisabledImportedDictionaries"
        static let selectionBracketClipboard = "SelectionBracketClipboardEnabled"
        static let selectionReconversionClipboard =
            "SelectionReconversionClipboardEnabled"
        /// Pages without the next input, which the browser extension took
        /// over
        static let retiredNextInputExclusionURLs = "NextInputExclusionURLs"
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Settings of features that were removed
    public func removeRetiredSettings() {
        defaults.removeObject(forKey: Key.retiredEmojiCandidates)
        defaults.removeObject(forKey: Key.retiredNextInputExclusionURLs)
    }

    public var isNextInputPredictionEnabled: Bool {
        get { flag(Key.nextInputPrediction, default: true) }
        nonmutating set { setFlag(Key.nextInputPrediction, newValue) }
    }

    public var isEnglishCompletionEnabled: Bool {
        get { flag(Key.englishCompletion, default: true) }
        nonmutating set { setFlag(Key.englishCompletion, newValue) }
    }

    public var isAppleTranslationEnabled: Bool {
        get { flag(Key.appleTranslation, default: true) }
        nonmutating set { setFlag(Key.appleTranslation, newValue) }
    }

    public var isWebSearchEnabled: Bool {
        get { flag(Key.webSearch, default: false) }
        nonmutating set { setFlag(Key.webSearch, newValue) }
    }

    public var isExternalInformationPanelEnabled: Bool {
        get { flag(Key.externalInformationPanel, default: true) }
        nonmutating set { setFlag(Key.externalInformationPanel, newValue) }
    }

    public var isSystemDictionaryPreviewEnabled: Bool {
        get { flag(Key.systemDictionaryPreview, default: true) }
        nonmutating set { setFlag(Key.systemDictionaryPreview, newValue) }
    }

    public var isFuzzyCandidatesEnabled: Bool {
        get { flag(Key.fuzzyCandidates, default: false) }
        nonmutating set { setFlag(Key.fuzzyCandidates, newValue) }
    }

    /// The composition converted as it is typed, offered as a candidate;
    /// on unless turned off
    public var isLiveConversionEnabled: Bool {
        get { flag(Key.liveConversion, default: true) }
        nonmutating set { setFlag(Key.liveConversion, newValue) }
    }

    /// A capital typed with Shift starts an SKK conversion and the next
    /// marks where its okurigana start; off unless turned on
    public var isSKKModeEnabled: Bool {
        get { flag(Key.skkMode, default: false) }
        nonmutating set { setFlag(Key.skkMode, newValue) }
    }

    /// English words for the Japanese reading among the candidates; off
    /// unless turned on
    public var isJapaneseEnglishCandidatesEnabled: Bool {
        get { flag(Key.japaneseEnglishCandidates, default: false) }
        nonmutating set { setFlag(Key.japaneseEnglishCandidates, newValue) }
    }

    public var isDateTimeCandidatesEnabled: Bool {
        get { flag(Key.dateTimeCandidates, default: false) }
        nonmutating set { setFlag(Key.dateTimeCandidates, newValue) }
    }

    public var isPasswordInputSourceRecoveryEnabled: Bool {
        get { flag(Key.passwordInputSourceRecovery, default: true) }
        nonmutating set {
            setFlag(Key.passwordInputSourceRecovery, newValue)
        }
    }

    /// Whether brackets are put around selections the application does not
    /// give the input method by copying and pasting them; nil until asked
    /// the first time it would be used
    public var selectionBracketClipboardConsent: Bool? {
        get {
            guard defaults.object(forKey: Key.selectionBracketClipboard) != nil else {
                return nil
            }
            return defaults.bool(forKey: Key.selectionBracketClipboard)
        }
        nonmutating set {
            if let newValue {
                setFlag(Key.selectionBracketClipboard, newValue)
            } else {
                defaults.removeObject(forKey: Key.selectionBracketClipboard)
            }
        }
    }

    /// Whether selections the application does not give the input method
    /// are reconverted by copying them and pasting the chosen candidate; nil
    /// until asked the first time it would be used. Asked apart from the
    /// brackets, whose consent covered them alone
    public var selectionReconversionClipboardConsent: Bool? {
        get {
            guard defaults.object(forKey: Key.selectionReconversionClipboard) != nil else {
                return nil
            }
            return defaults.bool(forKey: Key.selectionReconversionClipboard)
        }
        nonmutating set {
            if let newValue {
                setFlag(Key.selectionReconversionClipboard, newValue)
            } else {
                defaults.removeObject(forKey: Key.selectionReconversionClipboard)
            }
        }
    }

    public var translationLanguageIdentifiers: Set<String> {
        get {
            if let stored = defaults.stringArray(
                forKey: Key.translationLanguages
            ) {
                return Set(stored)
            }
            if let legacy = defaults.string(
                forKey: Key.legacyTranslationLanguage
            ) {
                return [legacy]
            }
            return ["en"]
        }
        nonmutating set {
            defaults.set(
                Array(newValue).sorted(),
                forKey: Key.translationLanguages
            )
            defaults.synchronize()
        }
    }

    public var translationTargetLanguages: [TranslationTargetLanguage] {
        TranslationTargetLanguage.languages(
            forIdentifiers: translationLanguageIdentifiers
        )
    }

    public func systemDictionaryNames(
        defaultNames: () -> [String]
    ) -> [String] {
        guard defaults.object(forKey: Key.systemDictionaryNames) != nil else {
            return defaultNames()
        }
        return defaults.stringArray(forKey: Key.systemDictionaryNames) ?? []
    }

    public func setSystemDictionaryNames(_ names: [String]) {
        defaults.set(names, forKey: Key.systemDictionaryNames)
    }

    public var disabledImportedDictionaryFilenames: Set<String> {
        Set(defaults.stringArray(
            forKey: Key.disabledImportedDictionaries
        ) ?? [])
    }

    public func setImportedDictionary(_ filename: String, enabled: Bool) {
        var disabled = disabledImportedDictionaryFilenames
        if enabled {
            disabled.remove(filename)
        } else {
            disabled.insert(filename)
        }
        defaults.set(
            disabled.sorted(),
            forKey: Key.disabledImportedDictionaries
        )
    }

    private func flag(_ key: String, default defaultValue: Bool) -> Bool {
        guard defaults.object(forKey: key) != nil else { return defaultValue }
        return defaults.bool(forKey: key)
    }

    private func setFlag(_ key: String, _ value: Bool) {
        defaults.set(value, forKey: key)
        defaults.synchronize()
    }
}
