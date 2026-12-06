import Testing
@testable import MyIMECore

@Suite
struct BookmarkSearchSessionTests {
    @Test
    func retainsLoadFailureUntilTheSearchIsClosed() {
        var session = BookmarkSearchSession()
        session.begin()

        session.failLoading("Chromeのブックマークを読み取れません")

        #expect(session.stage == .searching)
        #expect(session.loadError == "Chromeのブックマークを読み取れません")
        #expect(session.filteredBookmarks.isEmpty)
        session.reset()
        #expect(session.loadError == nil)
    }

    private let swift = BrowserBookmark(
        title: "Swift Language",
        url: "https://swift.org",
        folderPath: "Development",
        profile: "Personal"
    )
    private let issue = BrowserBookmark(
        title: "Issue Tracker",
        url: "https://example.com/issues",
        folderPath: "Project Alpha",
        profile: "Work"
    )

    @Test
    func filtersByTitleURLFolderAndProfileWithoutCaseSensitivity() {
        var session = BookmarkSearchSession()
        session.begin()
        session.replaceBookmarks([swift, issue])

        for query in ["swift", "EXAMPLE.COM", "alpha", "work"] {
            session.updateQuery(query)
            session.searchNow()
            #expect(session.filteredBookmarks == [query == "swift" ? swift : issue])
        }
    }

    /// What Return inserts is the selected page; the list has no other
    /// stage to go to
    @Test
    func theSelectedPageIsWhatReturnInserts() {
        var session = BookmarkSearchSession()
        session.begin()
        session.updateQuery("issue")
        session.searchNow()
        session.replaceBookmarks([swift, issue])
        #expect(session.selectedBookmark?.url == "https://example.com/issues")
        session.updateQuery("")
        session.searchNow()
        session.selectBookmark(at: 0)
        session.moveBookmarkSelection(by: 1)
        #expect(session.selectedBookmark == session.filteredBookmarks[1])
        #expect(session.stage == .searching)
    }

    // MARK: Searching with the normal conversion

    private let plan = BrowserBookmark(
        title: "構造計画 - 社内Wiki",
        url: "https://wiki.example.com/plan",
        folderPath: "仕事",
        profile: "Work"
    )

    private func searchingSession() -> BookmarkSearchSession {
        var session = BookmarkSearchSession()
        session.begin()
        session.replaceBookmarks([swift, issue, plan])
        return session
    }

    /// ASCII narrows the list while it is still being typed, as before
    @Test
    func inputBeingTypedNarrowsTheList() {
        var session = searchingSession()

        session.setComposition("swi")

        session.searchNow()

        #expect(session.filteredBookmarks == [swift])
        #expect(session.searchText == "swi")
        #expect(session.query.isEmpty)
    }

    /// Words the conversion commits build the query, as 構造 and 計画
    @Test
    func committedConversionsBuildTheQuery() {
        var session = searchingSession()

        session.setComposition("kouzou")

        session.searchNow()
        session.setComposition("")
        session.searchNow()
        session.appendToQuery("構造")
        session.searchNow()
        session.setComposition("keikaku")
        session.searchNow()
        let whileTyping = session.filteredBookmarks
        session.setComposition("")
        session.searchNow()
        session.appendToQuery("計画")
        session.searchNow()

        #expect(whileTyping.isEmpty)
        #expect(session.query == "構造計画")
        #expect(session.filteredBookmarks == [plan])
        #expect(session.selectedBookmark == plan)
    }

    @Test
    func backspaceDeletesFromTheQuery() {
        var session = searchingSession()
        session.appendToQuery("swi")
        session.searchNow()

        session.deleteBackward()

        session.searchNow()

        #expect(session.query == "sw")
    }

    @Test
    func nothingIsComposedOnceTheSearchEnds() {
        var session = searchingSession()
        session.setComposition("kouzou")
        session.searchNow()

        session.reset()
        session.setComposition("ki")
        session.searchNow()

        #expect(session.composition.isEmpty)
        #expect(!session.isComposing)
    }

    @Test
    func bookmarkletsAreNotListed() {
        var session = BookmarkSearchSession()
        session.begin()
        session.replaceBookmarks([swift, BrowserBookmark(
            title: "Share",
            url: "javascript:void(0)",
            folderPath: "",
            profile: "Personal"
        )])

        #expect(session.filteredBookmarks == [swift])
    }

    /// `riyousha` finds 利用者 before the conversion is committed
    @Test
    func conversionsOfTheTypedTextAreSearchedToo() {
        let guide = BrowserBookmark(
            title: "利用者ガイド",
            url: "https://example.com/guide",
            folderPath: "",
            profile: "Work"
        )
        var session = BookmarkSearchSession()
        session.begin()
        session.replaceBookmarks([swift, guide])

        session.setComposition("riyousha", conversions: ["利用者", "りようしゃ"])

        session.searchNow()
        let found = session.filteredBookmarks
        session.setComposition("")
        session.searchNow()

        #expect(found == [guide])
        #expect(session.compositionConversions.isEmpty)
    }

    // MARK: Searching apart from typing

    /// Typing changes what is searched; the search runs once for it, and
    /// not again while nothing changed
    @Test
    func eachSearchTextIsSearchedOnce() {
        var session = searchingSession()
        session.setComposition("swi")
        #expect(session.pendingSearch != nil)
        session.searchNow()

        #expect(session.pendingSearch == nil)
        // The same text with conversions in another order is the same search
        session.setComposition("swi", conversions: [])
        #expect(session.pendingSearch == nil)
        #expect(session.isListCurrent)
    }

    /// Committing a conversion is one change, searched once
    @Test
    func committingAConversionIsSearchedOnce() {
        var session = searchingSession()
        session.setComposition("kouzou", conversions: ["構造"])
        session.searchNow()

        session.commitComposition("構造")
        let search = session.pendingSearch

        #expect(search?.request.queries == ["構造"])
        session.searchNow()
        #expect(session.pendingSearch == nil)
        #expect(session.filteredBookmarks == [plan])
        #expect(session.query == "構造")
        #expect(!session.isComposing)
    }

    /// Pages found for an earlier search text are not listed, so Return
    /// never inserts one of them
    @Test
    func pagesOfAnEarlierSearchTextAreDropped() {
        var session = searchingSession()
        session.setComposition("s")
        let earlier = session.pendingSearch!
        session.setComposition("issue")
        let later = session.pendingSearch!

        // The later search finishes first, then the earlier one
        let laterListed = session.applySearchResults(later.run()!, for: later.request)
        let earlierListed = session.applySearchResults(earlier.run()!, for: earlier.request)

        #expect(laterListed)
        #expect(!earlierListed)

        #expect(session.filteredBookmarks == [issue])
        #expect(session.selectedBookmark == issue)
    }

    /// The list keeps what it showed until the new pages come, and tells it
    /// is not for what is typed now
    @Test
    func theListShownWaitsForTheNewPages() {
        var session = searchingSession()
        session.setComposition("swi")
        session.searchNow()
        session.setComposition("issue")

        #expect(session.filteredBookmarks == [swift])
        #expect(!session.isListCurrent)
        session.searchNow()
        #expect(session.filteredBookmarks == [issue])
    }

    @Test
    func pagesOfAnEndedSearchAreDropped() {
        var session = searchingSession()
        session.setComposition("swi")
        let search = session.pendingSearch!
        session.reset()
        session.begin()
        session.replaceIndex(search.index)

        let listed = session.applySearchResults(search.run()!, for: search.request)

        #expect(!listed)
    }

    /// A search no longer wanted stops without pages
    @Test
    func aCancelledSearchGivesNoPages() {
        var session = searchingSession()
        session.setComposition("swi")
        #expect(session.pendingSearch?.run(isCancelled: { true }) == nil)
    }

    /// Newer synced data replaces the data searched; data read before it
    /// and arriving late does not
    @Test
    func olderDataArrivingLateIsIgnored() {
        let older = BrowserSearchIndex(bookmarks: [swift], history: nil)
        let newer = BrowserSearchIndex(bookmarks: [issue], history: nil)
        var session = BookmarkSearchSession()
        session.begin()
        session.replaceIndex(newer)
        session.replaceIndex(older)
        session.searchNow()

        #expect(session.filteredBookmarks == [issue])
    }

    /// No message is shown before the first pages are found
    @Test
    func nothingIsToldBeforeTheFirstPagesAreFound() {
        var session = BookmarkSearchSession()
        session.begin()
        session.replaceIndex(BrowserSearchIndex(bookmarks: [], history: nil))

        #expect(session.isAwaitingFirstResults)
        #expect(session.emptyMessage == nil)
        session.searchNow()
        #expect(!session.isAwaitingFirstResults)
        #expect(session.emptyMessage == BookmarkSearchSession.syncedButEmptyMessage)
    }
}

