import Foundation
import Testing
@testable import MyIMECore

@Suite
struct ConversionDictionaryRuntimeTests {
    @Test
    func layersUserEntriesBeforeEnabledImportedDictionaries() {
        let runtime = makeRuntime(
            userEntries: [DictionaryEntry(reading: "kouho", candidates: ["候補"])],
            disabled: ["b.tsv"]
        )

        #expect(runtime.userEngine.candidates(for: "kouho") == ["候補", "公募"])
        #expect(runtime.enabledImportedFilenames(excluding: ["b.tsv"]) == ["a.tsv"])
    }

    @Test
    func rebuildsUserLayersWhenEntriesOrEnabledDictionariesChange() {
        var runtime = makeRuntime(disabled: ["b.tsv"])

        runtime.rebuildUserLayers(
            userEntries: [DictionaryEntry(reading: "kouho", candidates: ["校舎"])],
            disabledImportedFilenames: ["a.tsv"]
        )

        #expect(runtime.userEngine.candidates(for: "kouho") == ["校舎", "後方"])
        #expect(runtime.continuationCandidates(after: "校舎", limit: 4).isEmpty)
    }

    @Test
    func replacingImportedDictionariesKeepsUserEntries() {
        var runtime = makeRuntime(
            userEntries: [DictionaryEntry(reading: "kouho", candidates: ["候補"])],
            disabled: []
        )

        runtime.replaceImported(
            ImportedDictionaryRuntime(dictionaries: [
                imported("c.tsv", reading: "kouho", candidate: "工法")
            ]),
            userEntries: [DictionaryEntry(reading: "kouho", candidates: ["候補"])],
            disabledImportedFilenames: []
        )

        #expect(runtime.imported.filenames == ["c.tsv"])
        #expect(runtime.userEngine.candidates(for: "kouho") == ["候補", "工法"])
    }

    @Test
    func replacingBasicEntriesRebuildsBasicEngineAndContinuations() {
        var runtime = makeRuntime(disabled: [])
        #expect(runtime.basicEngine.candidates(for: "ki").isEmpty)

        runtime.replaceBasicEntries([
            DictionaryEntry(reading: "ki", candidates: ["木"]),
            DictionaryEntry(reading: "yoroshikuonegai", candidates: ["よろしくお願い"])
        ])

        #expect(runtime.basicEntries.count == 2)
        #expect(runtime.basicEngine.candidates(for: "ki") == ["木"])
        #expect(runtime.continuationCandidates(after: "よろしく", limit: 4)
            == ["お願い"])
    }

    @Test
    func resolvesReadingsAcrossDictionariesWithoutDuplicates() {
        let runtime = makeRuntime(
            userEntries: [DictionaryEntry(reading: "kouho", candidates: ["候補"])],
            disabled: [],
            basicEntries: [
                DictionaryEntry(reading: "kouho", candidates: ["候補"]),
                DictionaryEntry(reading: "kôho", candidates: ["候補"])
            ]
        )

        #expect(runtime.readings(for: "候補") == ["kouho", "kôho"])
    }

    /// SKK-JISYO.L keys 機能 by `function` as well as きのう; the English
    /// key is not offered as an input, while one the user registered is
    @Test
    func reverseLookupSkipsTheEnglishKeysOfImportedDictionaries() {
        var runtime = makeRuntime(
            userEntries: [DictionaryEntry(reading: "kke", candidates: ["機能"])],
            disabled: [],
            basicEntries: [DictionaryEntry(reading: "kinou", candidates: ["機能"])]
        )
        runtime.replaceImported(
            ImportedDictionaryRuntime(dictionaries: [
                imported("SKK-JISYO.L.tsv", reading: "function", candidate: "機能"),
                imported("SKK-JISYO.jinmei.tsv", reading: "きのう", candidate: "機能")
            ]),
            userEntries: [DictionaryEntry(reading: "kke", candidates: ["機能"])],
            disabledImportedFilenames: []
        )

        #expect(runtime.readings(for: "機能") == ["kke", "きのう", "kinou"])
        #expect(runtime.userEngine.candidates(for: "function") == ["機能"])
    }

    @Test
    func keepsTheUsersOwnDictionarySeparateFromImportedDictionaries() {
        let runtime = makeRuntime(
            userEntries: [DictionaryEntry(reading: "kouho", candidates: ["候補"])],
            disabled: []
        )

        #expect(runtime.userDictionaryEngine.candidates(for: "kouho") == ["候補"])
        #expect(runtime.userEngine.candidates(for: "kouho")
            == ["候補", "公募", "後方"])
        #expect(runtime.importedEngine.candidates(for: "kouho")
            == ["公募", "後方"])
    }

    private func makeRuntime(
        userEntries: [DictionaryEntry] = [],
        disabled: Set<String>,
        basicEntries: [DictionaryEntry] = []
    ) -> ConversionDictionaryRuntime {
        ConversionDictionaryRuntime(
            userEntries: userEntries,
            imported: ImportedDictionaryRuntime(dictionaries: [
                imported("a.tsv", reading: "kouho", candidate: "公募"),
                imported("b.tsv", reading: "kouho", candidate: "後方")
            ]),
            disabledImportedFilenames: disabled,
            basicEntries: basicEntries,
            basicEngine: ConversionEngine(entries: basicEntries),
            verbInflectionGenerator: VerbInflectionCandidateGenerator(
                entries: basicEntries
            ),
            systemEngine: IndexedDictionaryEngine()
        )
    }

    private func imported(
        _ filename: String,
        reading: String,
        candidate: String
    ) -> ImportedDictionary {
        ImportedDictionary(
            fileURL: URL(fileURLWithPath: "/tmp/\(filename)"),
            entries: [DictionaryEntry(reading: reading, candidates: [candidate])]
        )
    }
}
