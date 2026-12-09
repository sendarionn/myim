import Testing
@testable import MyIMECore

@Suite
struct InformationPanelInteractionPolicyTests {
    @Test
    func visiblePanelTreatsAuxiliaryFocusAsInteraction() {
        #expect(InformationPanelInteractionPolicy.shouldBeginInteraction(
            isPresentingInformation: true,
            frontmostClientRole: .auxiliaryApplication
        ))
    }

    @Test
    func ordinaryApplicationFocusIsNotPanelInteraction() {
        #expect(!InformationPanelInteractionPolicy.shouldBeginInteraction(
            isPresentingInformation: true,
            frontmostClientRole: .sourceApplication
        ))
    }

    @Test
    func hiddenPanelDoesNotPreserveComposition() {
        #expect(!InformationPanelInteractionPolicy.shouldBeginInteraction(
            isPresentingInformation: false,
            frontmostClientRole: .auxiliaryApplication
        ))
    }
}

@Suite
struct InformationPanelLifecycleTests {
    @Test
    func endedInputDoesNotOpenPanelsAgain() {
        // A late request after Return committed the text
        #expect(!InformationPanelInteractionPolicy.allowsPresentation(
            hasComposition: false,
            hasSelectedNextInputCandidate: false
        ))
    }

    @Test
    func typedTextAndChosenNextInputStillShowPanels() {
        #expect(InformationPanelInteractionPolicy.allowsPresentation(
            hasComposition: true,
            hasSelectedNextInputCandidate: false
        ))
        #expect(InformationPanelInteractionPolicy.allowsPresentation(
            hasComposition: false,
            hasSelectedNextInputCandidate: true
        ))
    }

    @Test
    func returningToInputWithNothingTypedClosesPanels() {
        #expect(InformationPanelInteractionPolicy.activationAction(
            isPresentingInformation: true,
            isInteractionActive: true,
            hasComposition: false,
            hasNextInputCandidates: false,
            hasPanelSearch: false
        ) == .dismiss)
        #expect(InformationPanelInteractionPolicy.activationAction(
            isPresentingInformation: true,
            isInteractionActive: false,
            hasComposition: false,
            hasNextInputCandidates: false,
            hasPanelSearch: false
        ) == .dismiss)
    }

    @Test
    func returningToInputBeingTypedKeepsPanelsAndEndsInteraction() {
        #expect(InformationPanelInteractionPolicy.activationAction(
            isPresentingInformation: true,
            isInteractionActive: true,
            hasComposition: true,
            hasNextInputCandidates: false,
            hasPanelSearch: false
        ) == .finishInteraction)
        #expect(InformationPanelInteractionPolicy.activationAction(
            isPresentingInformation: true,
            isInteractionActive: false,
            hasComposition: true,
            hasNextInputCandidates: false,
            hasPanelSearch: false
        ) == .keep)
    }

    @Test
    func nextInputAndPanelSearchesKeepTheirPreview() {
        #expect(InformationPanelInteractionPolicy.activationAction(
            isPresentingInformation: true,
            isInteractionActive: false,
            hasComposition: false,
            hasNextInputCandidates: true,
            hasPanelSearch: false
        ) == .keep)
        #expect(InformationPanelInteractionPolicy.activationAction(
            isPresentingInformation: true,
            isInteractionActive: false,
            hasComposition: false,
            hasNextInputCandidates: false,
            hasPanelSearch: true
        ) == .keep)
    }

    @Test
    func nothingShownNothingToDo() {
        #expect(InformationPanelInteractionPolicy.activationAction(
            isPresentingInformation: false,
            isInteractionActive: false,
            hasComposition: false,
            hasNextInputCandidates: false,
            hasPanelSearch: false
        ) == .keep)
    }
}
