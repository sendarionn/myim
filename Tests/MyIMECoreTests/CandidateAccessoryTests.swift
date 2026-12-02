import Testing
@testable import MyIMECore

@Suite
struct CandidateAccessoryTests {
    @Test
    func aDistinctCommitTextIsMarked() {
        #expect(CandidateAccessory.resolve(hasDistinctCommitText: true) == .alternateCommit)
        #expect(CandidateAccessory.resolve(hasDistinctCommitText: false) == .none)
    }

    /// Bookmarks, also when visited, have the bookmark icon; pages only in
    /// the history have the history icon
    @Test
    func pagesHaveTheIconOfWhatTheyAre() {
        let bookmark = BrowserBookmark(title: "a", url: "https://a.example",
                                       folderPath: "", profile: "Chrome")
        let visited = BrowserBookmark(title: "b", url: "https://b.example",
                                      folderPath: "", profile: "Chrome",
                                      isBookmarked: false, visitCount: 3)
        #expect(CandidateRowIcon(bookmark) == .bookmark)
        #expect(CandidateRowIcon(bookmark.withVisits(lastVisitDate: nil, visitCount: 2)) == .bookmark)
        #expect(CandidateRowIcon(visited) == .history)
        #expect(CandidateRowIcon.bookmark.symbolName == "bookmark")
        #expect(CandidateRowIcon.history.symbolName == "clock.arrow.circlepath")
    }
}
