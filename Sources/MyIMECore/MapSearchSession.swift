import Foundation

/// A point on the map, checked to be a real latitude and longitude
public struct MapCoordinate: Equatable, Sendable {
    public let latitude: Double
    public let longitude: Double

    public init?(latitude: Double, longitude: Double) {
        guard latitude.isFinite, longitude.isFinite,
              (-90...90).contains(latitude), (-180...180).contains(longitude)
        else { return nil }
        self.latitude = latitude
        self.longitude = longitude
    }
}

/// The Google Maps link of the search text typed: the fixed search URL
/// with the text as its query. Nothing the map search found goes into it
public enum GoogleMapsURL {
    public static func string(forQuery query: String) -> String {
        "https://www.google.com/maps/search/?api=1&query=\(encoded(query))"
    }

    /// Everything but the unreserved characters is escaped, so `&`, `#`,
    /// `+` or `=` in the text stay in the query's value
    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    static func encoded(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }
}

/// A place a search found, shown on the map to check the search text;
/// nothing of it is kept after the search ends
public struct MapPlace: Equatable, Sendable {
    public let name: String
    public let coordinate: MapCoordinate

    public init(name: String, coordinate: MapCoordinate) {
        self.name = name
        self.coordinate = coordinate
    }
}

/// The map panel's search: its text, typed and converted as the bookmark
/// search's is, and the search sent for it. Return searches the text and,
/// once that search has ended however it went, inserts the link of the text.
/// A search's results are taken only while it is the latest one sent, and
/// editing the text makes it to be searched again
public struct MapSearchSession: Equatable, Sendable {
    public enum ReturnAction: Equatable, Sendable {
        /// The link of this search text
        case insert(String)
        case search(String)
        case none
    }

    public enum SearchOutcome: Equatable, Sendable {
        case found
        case notFound
        case failed
    }

    public private(set) var isActive = false
    public private(set) var query = ""
    /// What is being typed and not yet committed into the query
    public private(set) var composition = ""
    public private(set) var places: [MapPlace] = []
    /// The place shown as chosen, to check it on the map; it never changes
    /// the search text or the link
    public private(set) var selectedPlace: Int?
    /// The search waiting for its results; nil when none is sent
    public private(set) var pendingSearch: Int?
    /// How the search of the text as it is now ended; nil until it has
    public private(set) var outcome: SearchOutcome?
    private var searchCount = 0

    public init() {}

    public var searchText: String { query + composition }

    public mutating func begin(query: String = "") {
        self = Self()
        isActive = true
        self.query = query
    }

    public mutating func setComposition(_ text: String) {
        guard isActive, composition != text else { return }
        composition = text
        if !text.isEmpty { letGoOfSearch() }
    }

    public mutating func appendToQuery(_ text: String) {
        guard isActive, !text.isEmpty else { return }
        query += text
        letGoOfSearch()
    }

    public mutating func deleteBackward() {
        guard isActive, !query.isEmpty else { return }
        query.removeLast()
        letGoOfSearch()
    }

    /// The text changed: the search under way and how the last one went
    /// no longer hold for it
    private mutating func letGoOfSearch() {
        pendingSearch = nil
        outcome = nil
        places = []
        selectedPlace = nil
    }

    /// Return: nothing while converting or while the search is under way;
    /// the text is searched, then its link is inserted
    public var returnAction: ReturnAction {
        guard isActive, composition.isEmpty, pendingSearch == nil else { return .none }
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .none }
        return outcome == nil ? .search(text) : .insert(text)
    }

    /// Starts a search, which makes any earlier one's results stale
    public mutating func beginSearch() -> Int? {
        guard case .search = returnAction else { return nil }
        searchCount += 1
        pendingSearch = searchCount
        places = []
        selectedPlace = nil
        return searchCount
    }

    /// Results of search `id`, taken only while it is the latest one
    @discardableResult
    public mutating func acceptResults(_ places: [MapPlace], for id: Int) -> Bool {
        guard isActive, pendingSearch == id else { return false }
        pendingSearch = nil
        self.places = places
        selectedPlace = places.isEmpty ? nil : 0
        outcome = places.isEmpty ? .notFound : .found
        return true
    }

    public mutating func failSearch(_ id: Int) {
        guard isActive, pendingSearch == id else { return }
        pendingSearch = nil
        places = []
        selectedPlace = nil
        outcome = .failed
    }

    /// A place of the latest results, by its position in them
    public mutating func selectPlace(at index: Int) {
        guard isActive, places.indices.contains(index) else { return }
        selectedPlace = index
    }

    /// The next or previous place; from none, the first or the last
    public mutating func movePlaceSelection(by offset: Int) {
        guard !places.isEmpty else { return }
        let next = selectedPlace.map {
            (($0 + offset) % places.count + places.count) % places.count
        } ?? (offset > 0 ? 0 : places.count - 1)
        selectPlace(at: next)
    }

    public mutating func reset() {
        self = Self()
    }
}
