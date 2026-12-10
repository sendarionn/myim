import Foundation
import Testing
@testable import MyIMECore

@Suite
struct DynamicDateTimeNextInputMigrationTests {
    @Test
    func removesGeneratedDatesLearnedAsNextInputs() {
        var model = Self.contaminatedModel()

        let report = DynamicDateTimeNextInputMigration.migrate(&model)

        #expect(report.removedValueCount == 2)
        #expect(!model.candidates(after: "〜").contains("20261205"))
        #expect(!model.candidates(after: "（").contains("8/28(金)"))
        #expect(model.candidates(after: "20261205").isEmpty)
        #expect(model.learnedCompoundPredictions(
            matchingPrefix: "kyou",
            excluding: []
        ).isEmpty)
        #expect(model.candidates(after: "東京都").contains("中野区"))
        #expect(model.learnedCompoundPredictions(
            matchingPrefix: "toukyouto",
            excluding: []
        ).first?.text == "東京都中野区")
    }

    @Test
    func keepsRegisteredWordsAndValuesTypedUnderOtherReadings() {
        var model = Self.contaminatedModel()
        for _ in 0..<2 {
            model.record(learningTokens: [
                .init(text: "番号", reading: "bangou"),
            ])
            model.record(learningTokens: [
                .init(text: "20261205", reading: "20261205"),
            ])
            model.breakSequence()
        }

        let report = DynamicDateTimeNextInputMigration.migrate(
            &model,
            protecting: [.init(reading: "kinou", candidate: "8/28(金)")]
        )

        #expect(report.removedValueCount == 0)
        #expect(report.retainedProtectedCount == 1)
        #expect(report.retainedOtherReadingCount == 1)
        #expect(model.candidates(after: "番号").contains("20261205"))
        #expect(model.candidates(after: "（").contains("8/28(金)"))
    }

    @Test
    func removesZodiacOfAYearButKeepsTheFixedZodiacReadings() {
        var model = NextInputPredictionModel()
        for _ in 0..<2 {
            model.record(learningTokens: [.init(text: "今年は", reading: "kotoshiha")])
            model.record(learningTokens: [.init(text: "午", reading: "eto")])
            model.breakSequence()
            model.record(learningTokens: [.init(text: "来年は", reading: "rainenha")])
            model.record(learningTokens: [.init(text: "🐑", reading: "eto2027")])
            model.breakSequence()
            model.record(learningTokens: [.init(text: "干支", reading: "eto")])
            model.record(learningTokens: [.init(text: "の", reading: "no")])
            model.breakSequence()
            model.record(learningTokens: [.init(text: "子", reading: "ne")])
            model.record(learningTokens: [.init(text: "年", reading: "toshi")])
            model.breakSequence()
        }

        let report = DynamicDateTimeNextInputMigration.migrate(&model)

        #expect(report.removedValueCount == 2)
        #expect(!model.candidates(after: "今年は").contains("午"))
        #expect(!model.candidates(after: "来年は").contains("🐑"))
        #expect(model.candidates(after: "干支").contains("の"))
        #expect(model.candidates(after: "子").contains("年"))
    }

    @Test
    func repeatedMigrationChangesNothing() throws {
        var model = Self.contaminatedModel()
        _ = DynamicDateTimeNextInputMigration.migrate(&model)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let once = try encoder.encode(model)

        let report = DynamicDateTimeNextInputMigration.migrate(&model)

        #expect(report.removedStatisticCount == 0)
        #expect(try encoder.encode(model) == once)
    }

    @Test
    func runnerBacksUpAndRunsOnlyOnce() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: directory) }
        let modelURL = directory.appendingPathComponent("model.json")
        let backupURL = directory.appendingPathComponent("model.backup.json")
        let markerURL = directory.appendingPathComponent("migration.json")
        let original = try JSONEncoder().encode(Self.contaminatedModel())
        try original.write(to: modelURL)

        let first = try #require(try DynamicDateTimeNextInputMigrationRunner
            .migrateIfNeeded(
                modelURL: modelURL,
                backupURL: backupURL,
                markerURL: markerURL
            ))
        let second = try DynamicDateTimeNextInputMigrationRunner
            .migrateIfNeeded(
                modelURL: modelURL,
                backupURL: backupURL,
                markerURL: markerURL
            )
        let migrated = try JSONDecoder().decode(
            NextInputPredictionModel.self,
            from: Data(contentsOf: modelURL)
        )

        #expect(first.removedValueCount == 2)
        #expect(second == nil)
        #expect(try Data(contentsOf: backupURL) == original)
        #expect(!migrated.candidates(after: "〜").contains("20261205"))
        let permissions = try #require(
            FileManager.default.attributesOfItem(atPath: backupURL.path)[
                .posixPermissions
            ] as? NSNumber
        )
        #expect(permissions.intValue == 0o600)
    }

    @Test
    func runnerWithoutChangesWritesNoBackup() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: directory) }
        let modelURL = directory.appendingPathComponent("model.json")
        let backupURL = directory.appendingPathComponent("model.backup.json")
        let markerURL = directory.appendingPathComponent("migration.json")
        let original = try JSONEncoder().encode(NextInputPredictionModel())
        try original.write(to: modelURL)

        let report = try DynamicDateTimeNextInputMigrationRunner
            .migrateIfNeeded(
                modelURL: modelURL,
                backupURL: backupURL,
                markerURL: markerURL
            )

        #expect(report?.removedStatisticCount == 0)
        #expect(!FileManager.default.fileExists(atPath: backupURL.path))
        #expect(try Data(contentsOf: modelURL) == original)
        #expect(FileManager.default.fileExists(atPath: markerURL.path))
    }

    private static func contaminatedModel() -> NextInputPredictionModel {
        var model = NextInputPredictionModel()
        for _ in 0..<2 {
            model.record(learningTokens: [.init(text: "〜", reading: "~")])
            model.record(learningTokens: [
                .init(text: "20261205", reading: "kyou"),
            ])
            model.record(learningTokens: [.init(text: "myim", reading: "myim")])
            model.breakSequence()
            model.record(learningTokens: [.init(text: "（", reading: "(")])
            model.record(learningTokens: [
                .init(text: "8/28(金)", reading: "kinou"),
            ])
            model.breakSequence()
            model.record(learningTokens: [
                .init(text: "東京都", reading: "toukyouto"),
            ])
            model.record(learningTokens: [
                .init(text: "中野区", reading: "nakanoku"),
            ])
            model.breakSequence()
        }
        return model
    }
}
