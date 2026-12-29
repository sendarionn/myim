import Testing
@testable import MyIMECore

@Suite
struct CandidateFilterInputSessionTests {
    @Test
    func ownsDraftEditing() {
        var session = CandidateFilterInputSession()

        session.beginDraft()
        session.appendToDraft("ki")

        #expect(session.draft?.input == "ki")
        let deleted = session.deleteBackwardFromDraft()
        #expect(deleted)
        #expect(session.draft?.input == "k")
    }

    @Test
    func wrapsDraftSelectionWithoutLeakingIndexManagement() {
        var session = CandidateFilterInputSession()
        session.beginDraft()
        session.updateDraftChoices(["木", "気"])

        let movedBackward = session.moveDraftSelection(by: -1)
        #expect(movedBackward)
        #expect(session.draft?.selectedIndex == 1)
        let movedForward = session.moveDraftSelection(by: 1)
        #expect(movedForward)
        #expect(session.draft?.selectedIndex == 0)
    }

    @Test
    func appliesAndRemovesConditions() {
        var session = CandidateFilterInputSession()

        let applied = session.setCondition(
            .contains("木"),
            replacing: { _ in false }
        )
        #expect(applied)
        #expect(session.conditions == [.contains("木")])

        let removed = session.setCondition(
            nil,
            replacing: { $0 == .contains("木") }
        )
        #expect(removed)
        #expect(session.conditions.isEmpty)
    }

    @Test
    func resetClearsDraftAndConditionsTogether() {
        var session = CandidateFilterInputSession()
        _ = session.setCondition(.characterCount(2), replacing: { _ in false })
        session.beginDraft()

        session.reset()

        #expect(session.conditions.isEmpty)
        #expect(session.draft == nil)
    }
}
