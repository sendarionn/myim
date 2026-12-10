import Foundation

/// Removes date and time values that were generated from the current time
/// and learned as next-input words before such values were excluded
///
/// A value is removed only when it was committed with a date or time
/// reading, has one of the generated formats for that reading, and is not
/// registered in the user dictionary for that reading. A value also
/// committed with another reading, or with no reading kept, is left alone
public enum DynamicDateTimeNextInputMigration {
    public static let version = 1

    public struct Report: Codable, Equatable, Sendable {
        public let version: Int
        public let removedValueCount: Int
        public let removedStatisticCount: Int
        public let retainedProtectedCount: Int
        public let retainedOtherReadingCount: Int

        public init(
            removedValueCount: Int,
            removedStatisticCount: Int,
            retainedProtectedCount: Int,
            retainedOtherReadingCount: Int
        ) {
            version = DynamicDateTimeNextInputMigration.version
            self.removedValueCount = removedValueCount
            self.removedStatisticCount = removedStatisticCount
            self.retainedProtectedCount = retainedProtectedCount
            self.retainedOtherReadingCount = retainedOtherReadingCount
        }
    }

    public static func migrate(
        _ model: inout NextInputPredictionModel,
        protecting protectedEntries: Set<DynamicDateTimeHistoryMigration.ProtectedEntry> = []
    ) -> Report {
        let dynamicReadings = DynamicDateTimeHistoryMigration.dateReadings
            .union(DynamicDateTimeHistoryMigration.timeReadings)
            .union(DynamicDateTimeHistoryMigration.dateTimeReadings)
        var removable = Set<String>()
        var protectedCount = 0
        var otherReadingCount = 0
        for (text, readings) in model.tokenReadings {
            let generatedReadings = readings.filter { reading in
                let reading = reading.lowercased()
                return dynamicReadings.contains(reading)
                    && DynamicDateTimeHistoryMigration.preferenceID(
                        text,
                        reading: reading
                    ) != nil
            }
            guard !generatedReadings.isEmpty else { continue }
            if generatedReadings.contains(where: {
                protectedEntries.contains(.init(reading: $0, candidate: text))
            }) {
                protectedCount += 1
                continue
            }
            // The same text typed or chosen under another reading is a
            // word of its own, and the statistics cannot tell them apart
            guard generatedReadings.count == readings.count else {
                otherReadingCount += 1
                continue
            }
            removable.insert(text)
        }
        let removedStatistics = model.removeTokens(removable)
        return Report(
            removedValueCount: removable.count,
            removedStatisticCount: removedStatistics,
            retainedProtectedCount: protectedCount,
            retainedOtherReadingCount: otherReadingCount
        )
    }
}

public enum DynamicDateTimeNextInputMigrationRunner {
    /// Runs once per marker; the model file is backed up before it is
    /// first changed, and an existing backup is never replaced
    public static func migrateIfNeeded(
        modelURL: URL,
        backupURL: URL,
        markerURL: URL,
        protecting protectedEntries: Set<DynamicDateTimeHistoryMigration.ProtectedEntry> = [],
        fileManager: FileManager = .default
    ) throws -> DynamicDateTimeNextInputMigration.Report? {
        guard !fileManager.fileExists(atPath: markerURL.path),
              fileManager.fileExists(atPath: modelURL.path) else {
            return nil
        }
        let data = try Data(contentsOf: modelURL)
        var model = try JSONDecoder().decode(
            NextInputPredictionModel.self,
            from: data
        )
        let report = DynamicDateTimeNextInputMigration.migrate(
            &model,
            protecting: protectedEntries
        )
        if report.removedStatisticCount > 0 {
            if !fileManager.fileExists(atPath: backupURL.path) {
                try data.write(to: backupURL, options: .atomic)
                try fileManager.setAttributes(
                    [.posixPermissions: 0o600],
                    ofItemAtPath: backupURL.path
                )
                guard try Data(contentsOf: backupURL) == data else {
                    throw CocoaError(.fileWriteUnknown)
                }
            }
            try JSONEncoder().encode(model).write(
                to: modelURL,
                options: .atomic
            )
        }
        try JSONEncoder().encode(report).write(
            to: markerURL,
            options: .atomic
        )
        try fileManager.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: markerURL.path
        )
        return report
    }
}
