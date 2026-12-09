import Foundation
import Testing
@testable import MyIMECore

/// Standalone emoji stay out of conversion candidates but can be offered
/// as next-input candidates.
struct EmojiSearchCandidateFilterTests {
    @Test func removesEmojiFromEverySourceAndKeepsTheOtherCandidates() {
        let candidates = [
            Candidate(storageText: "🐱", source: .userDictionary),
            Candidate(storageText: "猫", source: .basicDictionary),
            Candidate(storageText: "👨‍👩‍👧‍👦", source: .selectionHistory),
            Candidate(storageText: "😺", source: .emoji),
            Candidate(storageText: "1", source: .numericPrefix),
            Candidate(storageText: "#", source: .symbolDictionary)
        ]

        let filtered = EmojiSearchCandidateFilter.withoutEmoji(candidates)

        #expect(filtered.map(\.storageText) == ["猫", "1", "#"])
        #expect(filtered.map(\.primarySource) == [
            .basicDictionary, .numericPrefix, .symbolDictionary
        ])
    }

    /// Before the display limit, so a full page of other candidates is shown
    @Test func removesEmojiBeforeTheDisplayLimitIsApplied() {
        let candidates = ["🐱", "猫", "ネコ", "ねこ", "猫科"].map {
            Candidate(storageText: $0)
        }

        let displayed = EmojiSearchCandidateFilter.withoutEmoji(candidates).prefix(4)

        #expect(displayed.map(\.storageText) == ["猫", "ネコ", "ねこ", "猫科"])
    }

    @Test(arguments: [
        "🐱", "1️⃣", "#️⃣", "*️⃣", "👍🏽", "🇯🇵", "🏳️‍🌈", "❤️", "☎️", "👨‍👩‍👧‍👦"
    ])
    func recognizesEmojiOfEveryForm(_ emoji: String) {
        #expect(EmojiSearchCandidateFilter.isStandaloneEmoji(emoji))
    }

    /// Characters that are text unless shown as emoji stay as symbols
    @Test(arguments: [
        "1", "#", "*", "©", "®", "™", "☎", "✔", "▶", "↔", "〽", "★", "→", "猫", "ねこ", "A"
    ])
    func keepsDigitsSymbolsAndText(_ text: String) {
        #expect(!EmojiSearchCandidateFilter.isStandaloneEmoji(text))
    }

    /// Text with emoji in it, as a user dictionary entry, is not one emoji
    @Test func keepsTextWithEmojiInIt() {
        let candidates = ["猫🐱", "よろしく🙏", "🐱🐶"].map { Candidate(storageText: $0) }
        #expect(EmojiSearchCandidateFilter.withoutEmoji(candidates) == candidates)
    }

    @Test func fuzzyMatchesLoseTheirEmojiAndEmptyMatchesAreDropped() {
        let tiers = [[
            FuzzyConversionMatch(reading: "ねこ", candidates: ["猫", "🐱"], distance: 1),
            FuzzyConversionMatch(reading: "ねこ", candidates: ["😺"], distance: 1)
        ]]
        let filtered = EmojiSearchCandidateFilter.withoutEmoji(tiers)
        #expect(filtered.map { $0.map(\.candidates) } == [[["猫"]]])
    }

    @Test func nextInputCandidatesKeepEmojiInSourceOrder() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let coordinator = NextInputCandidateCoordinator(
            predictionModel: NextInputPredictionModel(),
            writer: DeferredJSONFileWriter(
                fileURL: directory.appendingPathComponent("next-input.json"),
                delay: 60,
                queueLabel: "myim.emoji-filter-test"
            )
        )
        coordinator.beginCandidates(
            context: "猫",
            preferredCandidates: ["🐱", "が"],
            learnedCandidates: ["😺", "は"],
            dictionaryCandidates: ["🐾", "の"]
        )
        #expect(coordinator.candidates == ["🐱", "が", "😺", "は"])
        #expect(!coordinator.appendGeneratedCandidates(["🐈"], after: "猫"))

        coordinator.beginCandidates(
            context: "猫",
            preferredCandidates: ["が", "🐱"],
            learnedCandidates: ["🐱", "😺"],
            dictionaryCandidates: ["🐾", "の"]
        )
        #expect(coordinator.candidates == ["が", "🐱", "😺", "🐾"])
        #expect(coordinator.select(index: 3) == "🐾")
        try coordinator.suppressSelectedCandidate()
        coordinator.beginCandidates(
            context: "猫",
            preferredCandidates: ["🐾", "が"],
            learnedCandidates: ["😺"],
            dictionaryCandidates: ["🐾"]
        )
        #expect(coordinator.candidates == ["が", "😺"])
        #expect(coordinator.select(index: 1) == "😺")
        #expect(coordinator.appendGeneratedCandidates(
            ["🐾", "😺", "🐈", "を", "🐕"], after: "猫"
        ))
        #expect(coordinator.candidates == ["が", "😺", "🐈", "を"])
        #expect(coordinator.selectedCandidate == "😺")
    }

    @Test func anEmojiCommitCanBeLearnedAndOfferedAsNextInput() {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let coordinator = NextInputCandidateCoordinator(
            predictionModel: NextInputPredictionModel(),
            writer: DeferredJSONFileWriter(
                fileURL: directory.appendingPathComponent("next-input.json"),
                delay: 60,
                queueLabel: "myim.emoji-next-input-learning-test"
            )
        )
        func record(_ value: String) -> [Candidate] {
            coordinator.learnedCandidateModels(
                after: value,
                committedTokens: [NextInputLearningToken(text: value)],
                learningSource: .directInput,
                predictionEnabled: true,
                learningEnabled: true,
                breakPreviousSequence: false,
                limit: 16
            )
        }
        _ = record("猫")
        _ = record("🐱")
        coordinator.breakSequence()
        let predictions = record("猫")
        #expect(predictions.map(\.commitText) == ["🐱"])
        coordinator.beginCandidates(
            context: "猫", preferredCandidates: [], learnedCandidates: predictions,
            dictionaryCandidates: []
        )
        #expect(coordinator.select(index: 0) == "🐱")
    }
}
