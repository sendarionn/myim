import MyIMECore

@MainActor
struct AppleTranslationCandidateSource {
    let sourceIdentifier: String
    let targetIdentifiers: [String]

    static func installedTargets(
        for direction: TranslationDirection,
        report: (String, String) -> Void
    ) async throws -> [String] {
        var targets: [String] = []
#if canImport(Translation)
        if #available(macOS 15.0, *) {
            for target in direction.targetIdentifiers {
                try Task.checkCancellation()
                let status = await AppleTranslationCandidateProvider.availability(
                    from: direction.sourceIdentifier, to: target
                )
                switch status {
                case .installed:
                    report(target, "installed")
                    targets.append(target)
                case .supported: report(target, "supported")
                case .unsupported: report(target, "unsupported")
                @unknown default: report(target, "unknown")
                }
            }
            return targets
        }
#endif
        for target in direction.targetIdentifiers {
            report(target, "frameworkUnavailable")
        }
        return targets
    }

    func groups(for input: String) async throws
        -> [TranslationCandidateGroup] {
        try await TranslationCandidateSource(
            sourceIdentifier: sourceIdentifier,
            targetIdentifiers: targetIdentifiers
        ).groups(for: input) { input, sourceIdentifier, targetIdentifier in
#if canImport(Translation)
            if #available(macOS 15.0, *) {
                return await AppleTranslationCandidateProvider()
                    .translate(
                        input,
                        sourceIdentifier: sourceIdentifier,
                        targetIdentifier: targetIdentifier
                    )
            }
#endif
            return nil
        }
    }
}
