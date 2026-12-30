import Foundation
import Testing
@testable import MyIMECore

@Suite
struct InputFeatureSettingsTests {
    /// Switches of earlier versions, whose features are always available
    private static let formerSwitches = [
        "NextInputPredictionEnabled",
        "EnglishCompletionEnabled",
        "JapaneseEnglishCandidatesEnabled",
        "AppleTranslationEnabled",
        "WebSearchEnabled",
        "ExternalInformationPanelEnabled",
        "SystemDictionaryPreviewEnabled",
        "FuzzySuggestionsEnabled",
        "DateTimeCandidatesEnabled",
        "SKKModeEnabled"
    ]

    @Test
    func nothingIsAgreedToUntilTheUserAnswers() {
        let settings = makeSettings()

        #expect(settings.passwordInputSourceRecoveryConsent == nil)
        #expect(settings.selectionBracketClipboardConsent == nil)
        #expect(settings.selectionReconversionClipboardConsent == nil)
    }

    /// Turned off in an earlier version, they take nothing away from what
    /// the features use and give no answer to the consents
    @Test
    func formerSwitchesTurnedOffChangeNothing() {
        let defaults = makeDefaults()
        for key in Self.formerSwitches { defaults.set(false, forKey: key) }
        let settings = InputFeatureSettings(defaults: defaults)

        #expect(settings.translationTargetLanguages.map(\.identifier) == ["en"])
        #expect(settings.systemDictionaryNames { ["大辞林"] } == ["大辞林"])
        #expect(settings.disabledImportedDictionaryFilenames.isEmpty)
        #expect(settings.passwordInputSourceRecoveryConsent == nil)
        #expect(settings.selectionBracketClipboardConsent == nil)
        #expect(settings.selectionReconversionClipboardConsent == nil)
    }

    @Test
    func formerSettingsAreLeftAsTheyWereSaved() {
        let defaults = makeDefaults()
        let keys = Self.formerSwitches
            + ["WikipediaSuggestionsEnabled", "GoogleJapaneseInputEnabled"]
        for (index, key) in keys.enumerated() {
            defaults.set(index.isMultiple(of: 2), forKey: key)
        }
        let settings = InputFeatureSettings(defaults: defaults)

        settings.removeRetiredSettings()
        settings.passwordInputSourceRecoveryConsent = true
        settings.translationLanguageIdentifiers = ["ko"]

        for (index, key) in keys.enumerated() {
            #expect(defaults.object(forKey: key) as? Bool
                == index.isMultiple(of: 2), "\(key)")
        }
    }

    /// Only a value the checkbox of earlier versions saved is an answer
    @Test(arguments: [true, false])
    func theSavedRecoverySwitchIsTheAnswer(saved: Bool) {
        let defaults = makeDefaults()
        defaults.set(saved, forKey: "PasswordInputSourceRecoveryEnabled")

        #expect(InputFeatureSettings(defaults: defaults)
            .passwordInputSourceRecoveryConsent == saved)
    }

    @Test
    func recoveryConsentCanBeTakenBackAndGivenAgain() {
        let defaults = makeDefaults()
        let settings = InputFeatureSettings(defaults: defaults)
        let key = "PasswordInputSourceRecoveryEnabled"

        for answer in [true, false, true] {
            settings.passwordInputSourceRecoveryConsent = answer
            #expect(settings.passwordInputSourceRecoveryConsent == answer)
            #expect(defaults.object(forKey: key) as? Bool == answer)
        }
        // It answers for itself alone
        #expect(settings.selectionBracketClipboardConsent == nil)
        #expect(settings.selectionReconversionClipboardConsent == nil)

        settings.passwordInputSourceRecoveryConsent = nil
        #expect(settings.passwordInputSourceRecoveryConsent == nil)
        #expect(defaults.object(forKey: key) == nil)
    }

    @Test
    func readsTheLegacyTranslationLanguageBeforeFallingBackToEnglish() {
        let defaults = makeDefaults()
        let settings = InputFeatureSettings(defaults: defaults)
        #expect(settings.translationLanguageIdentifiers == ["en"])

        defaults.set("ko", forKey: "DefaultTranslationLanguage")
        #expect(settings.translationLanguageIdentifiers == ["ko"])

        settings.translationLanguageIdentifiers = ["zh-Hans", "en"]
        #expect(defaults.stringArray(forKey: "TranslationTargetLanguages")
            == ["en", "zh-Hans"])
    }

    @Test
    func usesDefaultSystemDictionaryNamesOnlyBeforeSelection() {
        let settings = makeSettings()
        #expect(settings.systemDictionaryNames { ["大辞林"] } == ["大辞林"])

        settings.setSystemDictionaryNames([])

        #expect(settings.systemDictionaryNames { ["大辞林"] }.isEmpty)
    }

    @Test
    func togglesImportedDictionariesByFilename() {
        let settings = makeSettings()

        settings.setImportedDictionary("SKK-JISYO.L", enabled: false)
        settings.setImportedDictionary("SKK-JISYO.S", enabled: false)
        settings.setImportedDictionary("SKK-JISYO.L", enabled: true)

        #expect(settings.disabledImportedDictionaryFilenames == ["SKK-JISYO.S"])
    }

    private func makeSettings() -> InputFeatureSettings {
        InputFeatureSettings(defaults: makeDefaults())
    }

    private func makeDefaults() -> UserDefaults {
        let suiteName = "InputFeatureSettingsTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }
}
