public struct NextInputCommitPolicy: Equatable, Sendable {
    public let learnsInput: Bool
    public let updatesCandidates: Bool
    /// A value generated from the current time is not kept as a word, and
    /// the words around it are not learned as following each other
    public let breaksSequence: Bool

    public init(
        learnsInput: Bool,
        updatesCandidates: Bool,
        breaksSequence: Bool = false
    ) {
        self.learnsInput = learnsInput
        self.updatesCandidates = updatesCandidates
        self.breaksSequence = breaksSequence
    }

    /// Resolve before the committed value is consumed by the tracker so
    /// a structural closing bracket is recognised as the pending closing
    public static func resolve(
        committing value: String,
        closingBracketTracker: ClosingBracketTracker,
        isGeneratedParticle: Bool,
        selectedCandidate: Candidate? = nil
    ) -> Self {
        let wasExplicitlySelected = selectedCandidate.map {
            ($0.storageText == value || $0.commitText == value)
                && $0.hasSource(.particleComposition)
                && $0.hasAttribute(.generated)
        } ?? false
        let acceptsGeneratedParticle = !isGeneratedParticle
            || wasExplicitlySelected
        let isDynamicValue = selectedCandidate.map {
            ($0.storageText == value || $0.commitText == value)
                && !$0.allowsSelectionHistory
        } ?? false
        return Self(
            learnsInput: !isDynamicValue
                && closingBracketTracker.shouldRecordCommittedInput(
                    value,
                    requested: acceptsGeneratedParticle
                ),
            updatesCandidates: acceptsGeneratedParticle,
            breaksSequence: isDynamicValue
        )
    }
}
