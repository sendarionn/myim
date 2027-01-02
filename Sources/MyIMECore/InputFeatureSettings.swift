import Foundation

/// What the user agreed to and what the features use. The features
/// themselves have no switches but those of each application; values earlier
/// versions saved for them are not read
public struct InputFeatureSettings {
    private enum Key {
        static let translationLanguages = "TranslationTargetLanguages"
        static let legacyTranslationLanguage = "DefaultTranslationLanguage"
        static let systemDictionaryNames = "SystemDictionaryNames"
        static let systemDictionaryOrder = "SystemDictionaryOrder"
        /// Emoji among the conversion candidates, which the emoji panel
        /// took over
        static let retiredEmojiCandidates = "EmojiCandidatesEnabled"
        static let passwordInputSourceRecovery =
            "PasswordInputSourceRecoveryEnabled"
        static let disabledImportedDictionaries = "DisabledImportedDictionaries"
        static let applicationExclusions = "ApplicationExclusions"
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

    /// Whether myim is selected again after a password was typed; nil until
    /// the user has answered. The checkbox of earlier versions was on
    /// without asking, so only a value it saved counts as an answer
    public var passwordInputSourceRecoveryConsent: Bool? {
        get { consent(Key.passwordInputSourceRecovery) }
        nonmutating set { setConsent(Key.passwordInputSourceRecovery, newValue) }
    }

    /// Whether brackets are put around selections the application does not
    /// give the input method by copying and pasting them; nil until asked
    /// the first time it would be used
    public var selectionBracketClipboardConsent: Bool? {
        get { consent(Key.selectionBracketClipboard) }
        nonmutating set { setConsent(Key.selectionBracketClipboard, newValue) }
    }

    /// Whether selections the application does not give the input method
    /// are reconverted by copying them and pasting the chosen candidate; nil
    /// until asked the first time it would be used. Asked apart from the
    /// brackets, whose consent covered them alone
    public var selectionReconversionClipboardConsent: Bool? {
        get { consent(Key.selectionReconversionClipboard) }
        nonmutating set {
            setConsent(Key.selectionReconversionClipboard, newValue)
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
            return ["en", "zh-Hans"]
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

    /// The order of the list in the settings, used or not; empty until it
    /// is first changed
    public var systemDictionaryOrder: [String] {
        get { defaults.stringArray(forKey: Key.systemDictionaryOrder) ?? [] }
        nonmutating set {
            defaults.set(newValue, forKey: Key.systemDictionaryOrder)
        }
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

    /// The features turned off in the applications registered; none until
    /// the user registers one
    public var applicationExclusions: ApplicationExclusionList {
        get {
            ApplicationExclusionList(
                propertyList: defaults.array(
                    forKey: Key.applicationExclusions
                ) ?? []
            )
        }
        nonmutating set {
            defaults.set(
                newValue.propertyList,
                forKey: Key.applicationExclusions
            )
        }
    }

    private func consent(_ key: String) -> Bool? {
        guard defaults.object(forKey: key) != nil else { return nil }
        return defaults.bool(forKey: key)
    }

    private func setConsent(_ key: String, _ value: Bool?) {
        if let value {
            defaults.set(value, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
        defaults.synchronize()
    }
}
