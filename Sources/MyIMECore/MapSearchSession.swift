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
/// search's is, and the map search that follows it as it is typed. The
/// search term is the committed text and the kana being typed; once it has
/// changed, the earlier search, its results and how it went no longer hold.
/// Return inserts the link of the committed text, whatever the search
public struct MapSearchSession: Equatable, Sendable {
    public enum ReturnAction: Equatable, Sendable {
        /// The link of this search text
        case insert(String)
        case none
    }

    public enum SearchOutcome: Equatable, Sendable {
        case found
        case notFound
        case failed
    }

    public private(set) var isActive = false
    public private(set) var query = ""
    /// The kana being typed and not yet committed into the query
    public private(set) var composition = ""
    public private(set) var places: [MapPlace] = []
    /// The place shown as chosen, to check it on the map; it never changes
    /// the search text or the link
    public private(set) var selectedPlace: Int?
    /// The search waiting for its results; nil when none is sent
    public private(set) var pendingSearch: Int?
    /// How the search of the current term ended; nil until it has
    public private(set) var outcome: SearchOutcome?
    /// The term the search sent or ended was for, nil when none
    public private(set) var searchedTerm: String?
    private var searchCount = 0

    public init() {}

    public var searchText: String { query + composition }

    /// What is searched: the text and the kana being typed, without the
    /// spaces around it
    public var searchTerm: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The searches' numbers go on across sessions, so a late answer to
    /// one sent before is never taken for one sent now
    public mutating func begin(query: String = "") {
        reset()
        isActive = true
        self.query = query
    }

    /// Each returns whether the term changed, which lets go of the search
    @discardableResult
    public mutating func setComposition(_ text: String) -> Bool {
        guard isActive, composition != text else { return false }
        composition = text
        return letGoOfChangedSearch()
    }

    @discardableResult
    public mutating func appendToQuery(_ text: String) -> Bool {
        guard isActive, !text.isEmpty else { return false }
        query += text
        return letGoOfChangedSearch()
    }

    @discardableResult
    public mutating func deleteBackward() -> Bool {
        guard isActive, !query.isEmpty else { return false }
        query.removeLast()
        return letGoOfChangedSearch()
    }

    /// A term other than the one searched: the search under way, its
    /// results and how it went go
    private mutating func letGoOfChangedSearch() -> Bool {
        guard searchedTerm != searchTerm else { return false }
        searchedTerm = nil
        pendingSearch = nil
        outcome = nil
        places = []
        selectedPlace = nil
        return true
    }

    /// A term not searched yet; spaces alone are none
    public var needsSearch: Bool {
        isActive && !searchTerm.isEmpty && searchTerm != searchedTerm
    }

    /// Return: nothing while converting; the link of the committed text,
    /// without waiting for the map search
    public var returnAction: ReturnAction {
        guard isActive, composition.isEmpty else { return .none }
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? .none : .insert(text)
    }

    /// Starts the search of the current term once; any earlier one's
    /// results become stale
    public mutating func beginSearch() -> (id: Int, term: String)? {
        guard needsSearch else { return nil }
        searchCount += 1
        pendingSearch = searchCount
        searchedTerm = searchTerm
        places = []
        selectedPlace = nil
        outcome = nil
        return (searchCount, searchTerm)
    }

    /// Results of search `id`, taken only while it is the latest one; the
    /// places named exactly as the term searched, when there are any
    @discardableResult
    public mutating func acceptResults(_ places: [MapPlace], for id: Int) -> Bool {
        guard isActive, pendingSearch == id else { return false }
        pendingSearch = nil
        let places = Self.exactMatches(in: places, for: searchedTerm ?? "")
        self.places = places
        selectedPlace = places.isEmpty ? nil : 0
        outcome = places.isEmpty ? .notFound : .found
        return true
    }

    /// The places whose name is the term, compared without the spaces
    /// around them, full or half width, or case; all of them in the order
    /// given when there are several, and every place when none is. Nothing
    /// else is taken as the same, so 中野駅北口 is not 中野駅
    static func exactMatches(in places: [MapPlace], for term: String) -> [MapPlace] {
        let key = comparisonKey(term)
        guard !key.isEmpty else { return places }
        let matches = places.filter { comparisonKey($0.name) == key }
        return matches.isEmpty ? places : matches
    }

    private static func comparisonKey(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.widthInsensitive, .caseInsensitive], locale: nil)
    }

    /// A failure is not tried again on its own; the term is searched again
    /// only once it changes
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
        let count = searchCount
        self = Self()
        searchCount = count
    }
}
