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
        session.selectPlace(at: 0)
        #expect(session.returnAction
            == .insert(.place(index: 0, MapPlace(name: "東京駅", coordinate: tokyo))))
    }

    /// Editing the text lets go of the point and of the search under way
    @Test
    func editingTheTextLetsGoOfThePointAndTheSearch() {
        var session = MapSearchSession()
        session.begin(query: "東京")
        let first = session.beginSearch()!
        session.selectPoint(tokyo)
        session.appendToQuery("駅")
        #expect(session.selection == nil)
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
        session.selectPoint(tokyo)
        #expect(session.returnAction == .insert(.point(tokyo)))
        let id = session.beginSearch()
        #expect(id == nil)
    }

    private let tower = MapPlace(
        name: "東京タワー",
        address: "〒105-0011, 東京都港区, 芝公園4丁目2-8",
        coordinate: MapCoordinate(latitude: 35.6585581, longitude: 139.7455037)!
    )

    /// A place found is searched by its name and address, the whole value
    /// encoded with the comma between them as %2C
    @Test
    func aPlaceIsLinkedByItsNameAndAddress() {
        #expect(GoogleMapsURL.string(for: tower)
            == "https://www.google.com/maps/search/?api=1&query="
            + "%E6%9D%B1%E4%BA%AC%E3%82%BF%E3%83%AF%E3%83%BC%2C"
            + "%E3%80%92105-0011%2C%20%E6%9D%B1%E4%BA%AC%E9%83%BD%E6%B8%AF%E5%8C%BA"
            + "%2C%20%E8%8A%9D%E5%85%AC%E5%9C%924%E4%B8%81%E7%9B%AE2-8")
        let decoded = URLComponents(string: GoogleMapsURL.string(for: tower))?
            .queryItems?.first { $0.name == "query" }?.value
        #expect(decoded == "東京タワー,〒105-0011, 東京都港区, 芝公園4丁目2-8")
    }

    /// `&`, `#`, `+`, `=` and spaces stay inside the query's value
    @Test
    func marksInNamesAndAddressesStayInTheQuery() {
        let place = MapPlace(name: "A&B #1 + C=D", address: "1-2 Main St?x/y",
                             coordinate: tokyo)
        let url = GoogleMapsURL.string(for: place)
        let components = URLComponents(string: url)
        #expect(components?.host == "www.google.com")
        #expect(components?.path == "/maps/search/")
        #expect(components?.queryItems?.map(\.name) == ["api", "query"])
        #expect(components?.queryItems?.last?.value == "A&B #1 + C=D,1-2 Main St?x/y")
        #expect(!url.contains(" "))
    }

    /// No address: the name alone; no name: the coordinates as before
    @Test
    func missingNameOrAddressFallsBack() {
        let nameOnly = MapPlace(name: "東京タワー", address: " \n ", coordinate: tokyo)
        #expect(nameOnly.address == nil)
        #expect(GoogleMapsURL.string(for: nameOnly)
            == "https://www.google.com/maps/search/?api=1&query=%E6%9D%B1%E4%BA%AC%E3%82%BF%E3%83%AF%E3%83%BC")
        let noName = MapPlace(name: " ", address: "東京都港区", coordinate: tokyo)
        #expect(GoogleMapsURL.string(for: noName) == GoogleMapsURL.string(for: tokyo))
        let lines = MapPlace(name: "x", address: "東京都\n港区", coordinate: tokyo)
        #expect(lines.address == "東京都 港区")
    }

    /// A point clicked keeps the coordinates link even after a place, and
    /// nothing of the place is left in it
    @Test
    func aPointAfterAPlaceIsOnlyThePoint() {
        var session = MapSearchSession()
        session.begin(query: "東京タワー")
        let id = session.beginSearch()!
        session.acceptResults([tower], for: id)
        session.selectPlace(at: 0)
        session.selectPoint(tokyo)
        #expect(session.returnAction == .insert(.point(tokyo)))
        guard case let .insert(selection) = session.returnAction else { return }
        #expect(GoogleMapsURL.string(for: selection) == GoogleMapsURL.string(for: tokyo))
    }

    /// Places at the same point are told apart; the keys and the pins give
    /// the same place and so the same link
    @Test
    func placesAtOnePointStayApart() {
        let branch = MapPlace(name: "ローソンS東京タワー店",
                              address: "〒105-0011, 東京都港区, 芝公園4丁目2-8 東京タワー",
                              coordinate: tower.coordinate)
        var session = MapSearchSession()
        session.begin(query: "東京タワー")
        let id = session.beginSearch()!
        session.acceptResults([tower, branch], for: id)
        session.movePlaceSelection(by: 1)
        #expect(session.selection == .place(index: 0, tower))
        session.movePlaceSelection(by: 1)
        #expect(session.selection == .place(index: 1, branch))
        let byKey = session.returnAction
        session.selectPlace(at: 1)
        #expect(session.returnAction == byKey)
        session.movePlaceSelection(by: 1)
        #expect(session.selection == .place(index: 0, tower))
        session.movePlaceSelection(by: -1)
        #expect(session.selection == .place(index: 1, branch))
        session.selectPlace(at: 5)
        #expect(session.selection == .place(index: 1, branch))
    }

    /// Editing the text, cancelling or ending lets go of the place
    @Test
    func thePlaceGoesWithTheSearch() {
        var session = MapSearchSession()
        session.begin(query: "東京タワー")
        let id = session.beginSearch()!
        session.acceptResults([tower], for: id)
        session.selectPlace(at: 0)
        session.deleteBackward()
        #expect(session.selection == nil)
        session.appendToQuery("ー")
        let again = session.beginSearch()!
        #expect(session.places.isEmpty)
        session.acceptResults([tower], for: again)
        session.selectPlace(at: 0)
        session.reset()
        #expect(session.selection == nil && session.places.isEmpty)
    }
}
