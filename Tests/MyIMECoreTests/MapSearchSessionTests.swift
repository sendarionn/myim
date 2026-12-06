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

    /// Return converts, then searches, then inserts the link of the text
    @Test
    func returnSearchesTheTextThenInsertsItsLink() {
        var session = MapSearchSession()
        session.begin()
        #expect(session.returnAction == .none)
        session.setComposition("toukyou")
        // While converting, Return is the conversion's
        #expect(session.returnAction == .none)
        session.setComposition("")
        session.appendToQuery("東京タワー")
        #expect(session.returnAction == .search("東京タワー"))
        let id = session.beginSearch()!
        // Not while the search is under way
        #expect(session.returnAction == .none)
        let accepted = session.acceptResults(places("東京タワー", "ローソンS東京タワー店"), for: id)
        #expect(accepted)
        #expect(session.returnAction == .insert("東京タワー"))
    }

    /// Choosing another place found leaves the search text and the link
    @Test
    func choosingAPlaceDoesNotChangeTheLink() {
        var session = MapSearchSession()
        session.begin(query: "東京タワー")
        let id = session.beginSearch()!
        session.acceptResults(places("東京タワー", "ローソンS東京タワー店"), for: id)
        #expect(session.selectedPlace == 0)
        session.selectPlace(at: 1)
        #expect(session.selectedPlace == 1)
        session.movePlaceSelection(by: 1)
        #expect(session.selectedPlace == 0)
        session.movePlaceSelection(by: -1)
        #expect(session.selectedPlace == 1)
        #expect(session.query == "東京タワー")
        #expect(session.returnAction == .insert("東京タワー"))
    }

    /// With nothing found or the search failed, the text's link is still
    /// inserted on the next Return
    @Test
    func noResultsOrAFailedSearchStillGiveTheLink() {
        var session = MapSearchSession()
        session.begin(query: "存在しない場所")
        let first = session.beginSearch()!
        session.acceptResults([], for: first)
        #expect(session.outcome == .notFound)
        #expect(session.returnAction == .insert("存在しない場所"))
        session.reset()
        session.begin(query: "渋谷")
        let second = session.beginSearch()!
        session.failSearch(second)
        #expect(session.outcome == .failed)
        #expect(session.returnAction == .insert("渋谷"))
    }

    /// Spaces only are not a search text, and are trimmed from the link
    @Test
    func emptyTextIsNeitherSearchedNorInserted() {
        var session = MapSearchSession()
        session.begin(query: "  ")
        #expect(session.returnAction == .none)
        #expect(session.beginSearch() == nil)
        session.appendToQuery("渋谷 ")
        #expect(session.returnAction == .search("渋谷"))
    }

    /// Editing the text after a search makes it to be searched again, and
    /// the search under way is let go of
    @Test
    func editingTheTextLetsGoOfTheSearch() {
        var session = MapSearchSession()
        session.begin(query: "東京")
        let first = session.beginSearch()!
        session.appendToQuery("駅")
        let stale = session.acceptResults(places("x"), for: first)
        #expect(!stale)
        #expect(session.returnAction == .search("東京駅"))
        let second = session.beginSearch()!
        session.acceptResults(places("東京駅"), for: second)
        #expect(session.returnAction == .insert("東京駅"))
        session.deleteBackward()
        #expect(session.places.isEmpty && session.selectedPlace == nil && session.outcome == nil)
        #expect(session.returnAction == .search("東京"))
        session.setComposition("e")
        #expect(session.returnAction == .none)
    }

    /// A newer search makes the older one's results stale, and nothing is
    /// taken after the search ends
    @Test
    func onlyTheLatestSearchsResultsAreTaken() {
        var session = MapSearchSession()
        session.begin(query: "駅")
        let old = session.beginSearch()!
        // Return again while searching starts nothing more
        #expect(session.beginSearch() == nil)
        session.appendToQuery("前")
        let new = session.beginSearch()!
        let oldTaken = session.acceptResults(places("old"), for: old)
        #expect(!oldTaken)
        let newTaken = session.acceptResults(places("new"), for: new)
        #expect(newTaken)
        #expect(session.places.map(\.name) == ["new"])
        session.reset()
        session.begin(query: "駅")
        let late = session.beginSearch()!
        session.reset()
        let lateTaken = session.acceptResults([], for: late)
        #expect(!lateTaken)
        #expect(!session.isActive)
        #expect(session.returnAction == .none)
    }
}
