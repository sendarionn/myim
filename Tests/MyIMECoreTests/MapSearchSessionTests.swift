import Foundation
import Testing
@testable import MyIMECore

@Suite
struct MapSearchSessionTests {
    private let tokyo = MapCoordinate(latitude: 35.681236, longitude: 139.767125)!

    @Test
    func theLinkIsTheFixedFormWithTheCoordinatesAsNumbers() {
        #expect(GoogleMapsURL.string(for: tokyo)
            == "https://www.google.com/maps/search/?api=1&query=35.6812360%2C139.7671250")
        let south = MapCoordinate(latitude: -33.8688, longitude: -151.2093)!
        #expect(GoogleMapsURL.string(for: south)
            == "https://www.google.com/maps/search/?api=1&query=-33.8688000%2C-151.2093000")
        #expect(URL(string: GoogleMapsURL.string(for: tokyo)) != nil)
    }

    /// Whatever the locale's decimal mark, the URL uses a period
    @Test
    func theLinkDoesNotFollowTheLocale() {
        let saved = setlocale(LC_NUMERIC, nil).map { String(cString: $0) }
        setlocale(LC_NUMERIC, "de_DE")
        defer { if let saved { setlocale(LC_NUMERIC, saved) } }
        #expect(GoogleMapsURL.string(for: tokyo).contains("35.6812360%2C139.7671250"))
    }

    @Test
    func coordinatesOutsideTheEarthAreRefused() {
        #expect(MapCoordinate(latitude: 91, longitude: 0) == nil)
        #expect(MapCoordinate(latitude: 0, longitude: -181) == nil)
        #expect(MapCoordinate(latitude: .nan, longitude: 0) == nil)
        #expect(MapCoordinate(latitude: 90, longitude: 180) != nil)
    }

    @Test
    func returnSearchesTheTextThenInsertsThePointChosen() {
        var session = MapSearchSession()
        session.begin()
        #expect(session.returnAction == .none)
        session.setComposition("toukyou")
        // While converting, Return is the conversion's
        #expect(session.returnAction == .none)
        session.setComposition("")
        session.appendToQuery("東京駅")
        #expect(session.returnAction == .search("東京駅"))
        let id = session.beginSearch()
        let accepted1 = session.acceptResults([MapPlace(name: "東京駅", coordinate: tokyo)], for: id!)
        #expect(accepted1)
        session.select(tokyo, name: "東京駅")
        #expect(session.returnAction == .insert(tokyo))
    }

    /// Editing the text lets go of the point and of the search under way
    @Test
    func editingTheTextLetsGoOfThePointAndTheSearch() {
        var session = MapSearchSession()
        session.begin(query: "東京")
        let first = session.beginSearch()!
        session.select(tokyo)
        session.appendToQuery("駅")
        #expect(session.selected == nil)
        let accepted2 = session.acceptResults([MapPlace(name: "x", coordinate: tokyo)], for: first)
        #expect(!accepted2)
        let second = session.beginSearch()!
        session.deleteBackward()
        let accepted3 = session.acceptResults([], for: second)
        #expect(!accepted3)
        session.setComposition("e")
        #expect(session.pendingSearch == nil)
    }

    /// A newer search makes the older one's results stale, and nothing is
    /// taken after the search ends
    @Test
    func onlyTheLatestSearchsResultsAreTaken() {
        var session = MapSearchSession()
        session.begin(query: "駅")
        let old = session.beginSearch()!
        let new = session.beginSearch()!
        let accepted4 = session.acceptResults([MapPlace(name: "old", coordinate: tokyo)], for: old)
        #expect(!accepted4)
        let accepted5 = session.acceptResults([MapPlace(name: "new", coordinate: tokyo)], for: new)
        #expect(accepted5)
        #expect(session.places.map(\.name) == ["new"])
        let late = session.beginSearch()!
        session.reset()
        let accepted6 = session.acceptResults([], for: late)
        #expect(!accepted6)
        #expect(!session.isActive)
    }

    /// A point clicked on the map is chosen with no search at all
    @Test
    func anyPointCanBeChosenWithoutResults() {
        var session = MapSearchSession()
        session.begin()
        session.select(tokyo)
        #expect(session.returnAction == .insert(tokyo))
        let id = session.beginSearch()
        #expect(id == nil)
    }
}
