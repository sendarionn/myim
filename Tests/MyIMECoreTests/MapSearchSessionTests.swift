import Foundation
import Testing
@testable import MyIMECore

@Suite
struct MapSearchSessionTests {
    private let tokyo = MapCoordinate(latitude: 35.681236, longitude: 139.767125)!
    private let towerPoint = MapCoordinate(latitude: 35.6585581, longitude: 139.7455037)!

    private func places(_ names: String...) -> [MapPlace] {
        names.map { MapPlace(name: $0, coordinate: towerPoint) }
    }

    @Test
    func theLinkIsTheSearchTextAsTheQuery() {
        #expect(GoogleMapsURL.string(forQuery: "東京タワー")
            == "https://www.google.com/maps/search/?api=1&query=%E6%9D%B1%E4%BA%AC%E3%82%BF%E3%83%AF%E3%83%BC")
    }

    /// Spaces and `&`, `#`, `+`, `=`, `?`, `/`, `,` stay in the query's value
    @Test
    func marksInTheSearchTextStayInTheQuery() {
        let text = "A&B #1 + C=D, 1-2 Main St?x/y 渋谷"
        let url = GoogleMapsURL.string(forQuery: text)
        let components = URLComponents(string: url)
        #expect(components?.scheme == "https")
        #expect(components?.host == "www.google.com")
        #expect(components?.path == "/maps/search/")
        #expect(components?.queryItems?.map(\.name) == ["api", "query"])
        #expect(components?.queryItems?.last?.value == text)
        #expect(!url.contains(" "))
    }

    @Test
    func coordinatesOutsideTheEarthAreRefused() {
        #expect(MapCoordinate(latitude: 91, longitude: 0) == nil)
        #expect(MapCoordinate(latitude: 0, longitude: -181) == nil)
        #expect(MapCoordinate(latitude: .nan, longitude: 0) == nil)
        #expect(MapCoordinate(latitude: 90, longitude: 180) != nil)
    }

    /// The term is the committed text and the kana being typed; it is
    /// searched once, and again only when it changes
    @Test
    func theTermFollowsTheTypingAndIsSearchedOnce() {
        var session = MapSearchSession()
        session.begin()
        #expect(!session.needsSearch)
        session.setComposition("なかのえき")
        #expect(session.searchTerm == "なかのえき")
        let first = session.beginSearch()!
        #expect(first.term == "なかのえき")
        #expect(session.beginSearch() == nil)
        session.acceptResults(places("中野駅"), for: first.id)
        // The same term again sends nothing
        let unchanged = session.setComposition("なかのえき")
        #expect(!unchanged)
        #expect(!session.needsSearch)
        // Committed as 中野駅, the term changes and is searched again
        session.setComposition("")
        session.appendToQuery("中野駅")
        #expect(session.places.isEmpty && session.outcome == nil)
        #expect(session.needsSearch)
        #expect(session.beginSearch()?.term == "中野駅")
    }

    /// Return inserts the committed text's link without waiting for the
    /// map search, but not while converting
    @Test
    func returnInsertsTheCommittedTextWhateverTheSearch() {
        var session = MapSearchSession()
        session.begin()
        #expect(session.returnAction == .none)
        session.setComposition("とうきょう")
        #expect(session.returnAction == .none)
        session.setComposition("")
        session.appendToQuery("東京タワー")
        #expect(session.returnAction == .insert("東京タワー"))
        let search = session.beginSearch()!
        #expect(session.returnAction == .insert("東京タワー"))
        session.failSearch(search.id)
        #expect(session.outcome == .failed)
        #expect(session.returnAction == .insert("東京タワー"))
        // A failure is not searched again until the term changes
        #expect(!session.needsSearch)
    }

    /// Choosing another place found leaves the search text and the link
    @Test
    func choosingAPlaceDoesNotChangeTheLink() {
        var session = MapSearchSession()
        session.begin(query: "コンビニ")
        let search = session.beginSearch()!
        // None is named as the term, so all stay
        session.acceptResults(places("ローソン", "ファミリーマート"), for: search.id)
        #expect(session.places.count == 2)
        #expect(session.selectedPlace == 0)
        session.selectPlace(at: 1)
        session.movePlaceSelection(by: 1)
        #expect(session.selectedPlace == 0)
        session.movePlaceSelection(by: -1)
        #expect(session.selectedPlace == 1)
        #expect(session.query == "コンビニ")
        #expect(session.returnAction == .insert("コンビニ"))
    }

    /// One place named as the term: that one only
    @Test
    func anExactNameLeavesOnlyThatPlace() {
        var session = MapSearchSession()
        session.begin(query: "中野駅")
        let search = session.beginSearch()!
        session.acceptResults(places("中野駅北口", "中野駅", "中野駅南口"), for: search.id)
        #expect(session.places.map(\.name) == ["中野駅"])
        #expect(session.selectedPlace == 0)
        #expect(session.outcome == .found)
    }

    /// Several places of that name all stay, in the order given
    @Test
    func severalExactNamesAllStayInOrder() {
        let other = MapCoordinate(latitude: 34.7, longitude: 135.5)!
        let results = [
            MapPlace(name: "ローソン 中野店", coordinate: towerPoint),
            MapPlace(name: "セブン-イレブン", coordinate: towerPoint),
            MapPlace(name: "ローソン 中野店", coordinate: other)
        ]
        var session = MapSearchSession()
        session.begin(query: "ローソン 中野店")
        let search = session.beginSearch()!
        session.acceptResults(results, for: search.id)
        #expect(session.places == [results[0], results[2]])
        session.movePlaceSelection(by: 1)
        #expect(session.selectedPlace == 1)
    }

    /// Spaces around, full or half width and case are not differences;
    /// the names and the term themselves stay as they were
    @Test
    func widthCaseAndSpacesAreIgnoredOnlyInComparing() {
        var session = MapSearchSession()
        session.begin(query: "ＳＨＩＢＵＹＡ １０９ ")
        let search = session.beginSearch()!
        session.acceptResults(places("shibuya 109", "SHIBUYA109 MEN'S", " Shibuya 109"), for: search.id)
        #expect(session.places.map(\.name) == ["shibuya 109", " Shibuya 109"])
        #expect(session.query == "ＳＨＩＢＵＹＡ １０９ ")
        let kana = MapSearchSession.exactMatches(in: places("ﾅｶﾉ", "なかの"), for: "ナカノ")
        #expect(kana.map(\.name) == ["ﾅｶﾉ"])
    }

    /// Nothing else is taken as the same name: no part, no kana for kanji
    @Test
    func noExactNameKeepsEveryPlace() {
        let all = places("中野駅北口", "中野駅南口")
        #expect(MapSearchSession.exactMatches(in: all, for: "中野駅") == all)
        #expect(MapSearchSession.exactMatches(in: places("中野駅"), for: "なかのえき").map(\.name) == ["中野駅"])
        #expect(MapSearchSession.exactMatches(in: [], for: "中野駅").isEmpty)
    }

    @Test
    func nothingFoundIsNotAFailure() {
        var session = MapSearchSession()
        session.begin(query: "存在しない場所")
        let search = session.beginSearch()!
        session.acceptResults([], for: search.id)
        #expect(session.outcome == .notFound)
        #expect(session.returnAction == .insert("存在しない場所"))
    }

    /// Spaces alone are no term: nothing is searched and the places go
    @Test
    func spacesAloneAreNotSearched() {
        var session = MapSearchSession()
        session.begin(query: "渋谷")
        let search = session.beginSearch()!
        session.acceptResults(places("渋谷駅"), for: search.id)
        session.deleteBackward()
        session.deleteBackward()
        session.appendToQuery("  ")
        #expect(session.places.isEmpty)
        #expect(!session.needsSearch)
        #expect(session.returnAction == .none)
    }

    /// An answer for a term the typing has moved on from, or for a search
    /// of an earlier session, is not taken
    @Test
    func staleAnswersAreDropped() {
        var session = MapSearchSession()
        session.begin(query: "東京")
        let old = session.beginSearch()!
        session.appendToQuery("駅")
        let oldTaken = session.acceptResults(places("old"), for: old.id)
        #expect(!oldTaken)
        let new = session.beginSearch()!
        let newTaken = session.acceptResults(places("new"), for: new.id)
        #expect(newTaken)
        #expect(session.places.map(\.name) == ["new"])
        // Closed and opened again: the earlier session's search stays stale
        let late = session.beginSearch() ?? { session.deleteBackward(); return session.beginSearch()! }()
        session.reset()
        session.begin(query: "東京")
        let current = session.beginSearch()!
        #expect(current.id > late.id)
        session.failSearch(late.id)
        let lateTaken = session.acceptResults(places("late"), for: late.id)
        #expect(!lateTaken)
        #expect(session.pendingSearch == current.id)
        session.reset()
        let afterClose = session.acceptResults([], for: current.id)
        #expect(!afterClose)
        #expect(!session.isActive)
        #expect(session.returnAction == .none)
    }
}
