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
    ///
    /// - Parameter isGeneratedValue: The value is a date or time format
    ///   made in the calendar or time panel, learned only as its format
    public static func resolve(
        committing value: String,
        closingBracketTracker: ClosingBracketTracker,
        isGeneratedParticle: Bool,
        isGeneratedValue: Bool = false,
        selectedCandidate: Candidate? = nil
    ) -> Self {
        let wasExplicitlySelected = selectedCandidate.map {
            ($0.storageText == value || $0.commitText == value)
                && $0.hasSource(.particleComposition)
                && $0.hasAttribute(.generated)
        } ?? false
        let acceptsGeneratedParticle = !isGeneratedParticle
            || wasExplicitlySelected
        // The generated value may be committed with a space, a conversion
        // suffix, or the rest of the composition after it
        let isDynamicValue = isGeneratedValue || selectedCandidate.map {
            !$0.allowsSelectionHistory
                && !$0.storageText.isEmpty
                && (value.hasPrefix($0.commitText)
                    || value.hasPrefix($0.storageText))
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
