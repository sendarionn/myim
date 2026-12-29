import Testing
@testable import MyIMECore

@Suite
struct CandidateFilterCoordinatorTests {
    @Test
    func buildsConversionChoicesAndConfirmsTheSelection() {
        var coordinator = CandidateFilterCoordinator()
        coordinator.focus(.contains)
        coordinator.appendToDraft("ki")
        coordinator.refreshChoices(
            queryVariants: { _ in ["ki", "木", "気", "木"] }
        )

        #expect(coordinator.draft?.choices == ["木", "気"])
        _ = coordinator.moveDraftSelection(by: 1)
        let confirmation = coordinator.confirmInput()

        #expect(confirmation.conversion?.value == "木")
        #expect(confirmation.conversion?.reading == "ki")
        #expect(coordinator.conditions == [.contains("木")])
    }

    @Test
    func escapeDropsTheInputBeforeRemovingACondition() {
        var coordinator = CandidateFilterCoordinator()
        coordinator.focus(.contains)
        coordinator.appendToDraft("木")
        _ = coordinator.confirmInput()
        coordinator.appendToDraft("ki")

        let first = coordinator.cancelInputOrRemoveLastCondition(
            hasUnfilteredCandidates: true
        )
        #expect(first == .refreshDraftChoices)
        #expect(coordinator.conditions == [.contains("木")])
        let second = coordinator.cancelInputOrRemoveLastCondition(
            hasUnfilteredCandidates: true
        )
        #expect(second == .restoreUnfilteredCandidates)
        #expect(coordinator.conditions.isEmpty)
    }

    @Test
    func calculatesTheVisiblePageWithoutExposingPageOffsets() {
        var coordinator = CandidateFilterCoordinator()
        coordinator.focus(.contains)
        coordinator.appendToDraft("x")
        coordinator.refreshChoices(
            queryVariants: { _ in ["x", "1", "2", "3", "4", "5"] }
        )
        for _ in 0..<5 {
            _ = coordinator.moveDraftSelection(by: 1)
        }

        let page = coordinator.visibleDraftPage(maximumCount: 4)

        #expect(page?.choices == ["5"])
        #expect(page?.selectedIndex == 0)
    }

    @Test
    func filtersUsingTheCurrentlyAppliedConditions() {
        var coordinator = CandidateFilterCoordinator()
        coordinator.focus(.characterCount)
        _ = coordinator.typeCharacterCount("2")
        _ = coordinator.confirmInput()

        let filtered = coordinator.filteredCandidates(
            ["木", "森林", "abc"],
            using: CandidateFilter()
        )

        #expect(filtered == ["森林"])
    }
}
