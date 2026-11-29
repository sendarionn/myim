import MyIMECore

@MainActor
struct AppleTranslationCandidateSource {
    let sourceIdentifier: String
    let targetIdentifiers: [String]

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
