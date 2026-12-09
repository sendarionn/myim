public enum InformationPanelInteractionPolicy {
    public static func shouldBeginInteraction(
        isPresentingInformation: Bool,
        frontmostClientRole: InputClientRole
    ) -> Bool {
        isPresentingInformation
            && frontmostClientRole == .auxiliaryApplication
    }

    /// The dictionary and external information panels describe what is
    /// being typed or the next input chosen; with neither, input has ended
    /// and nothing may open them again
    public static func allowsPresentation(
        hasComposition: Bool,
        hasSelectedNextInputCandidate: Bool
    ) -> Bool {
        hasComposition || hasSelectedNextInputCandidate
    }

    public enum ActivationAction: Equatable, Sendable {
        case keep
        /// Back in the input with text still being typed: the panels stay
        /// for it, but the work in them is over
        case finishInteraction
        case dismiss
    }

    /// Coming back to the input ends work in the panels; panels that no
    /// longer describe any input close without waiting for a key
    public static func activationAction(
        isPresentingInformation: Bool,
        isInteractionActive: Bool,
        hasComposition: Bool,
        hasNextInputCandidates: Bool,
        hasPanelSearch: Bool
    ) -> ActivationAction {
        guard isPresentingInformation || isInteractionActive else {
            return .keep
        }
        if hasComposition || hasNextInputCandidates || hasPanelSearch {
            return isInteractionActive ? .finishInteraction : .keep
        }
        return .dismiss
    }
}
