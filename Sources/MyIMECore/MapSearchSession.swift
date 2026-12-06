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

/// The Google Maps link of a point: the fixed search URL form with the
/// coordinates as numbers, never text from a search result
public enum GoogleMapsURL {
    /// `https://www.google.com/maps/search/?api=1&query=35.681236%2C139.767125`,
    /// seven decimals whatever the locale (about 1 cm)
    public static func string(for coordinate: MapCoordinate) -> String {
        let latitude = String(format: "%.7f", locale: Locale(identifier: "en_US_POSIX"), coordinate.latitude)
        let longitude = String(format: "%.7f", locale: Locale(identifier: "en_US_POSIX"), coordinate.longitude)
        return "https://www.google.com/maps/search/?api=1&query=\(latitude)%2C\(longitude)"
    }
}

/// A place a search found, shown on the map; nothing of it is kept after
/// the search ends
public struct MapPlace: Equatable, Sendable {
    public let name: String
    public let coordinate: MapCoordinate

    public init(name: String, coordinate: MapCoordinate) {
        self.name = name
        self.coordinate = coordinate
    }
}

/// The map panel's search: its text, typed and converted as the bookmark
/// search's is, the search sent for it, and the point chosen. A search's
/// results are taken only while it is the latest one sent, and editing
/// the text lets go of the point chosen before
public struct MapSearchSession: Equatable, Sendable {
    public enum ReturnAction: Equatable, Sendable {
        case insert(MapCoordinate)
        case search(String)
        case none
    }

    public private(set) var isActive = false
    public private(set) var query = ""
    /// What is being typed and not yet committed into the query
    public private(set) var composition = ""
    public private(set) var places: [MapPlace] = []
    public private(set) var selected: MapCoordinate?
    public private(set) var selectedName: String?
    /// The search waiting for its results; nil when none is sent
    public private(set) var pendingSearch: Int?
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

    /// The text changed: the point chosen and the search under way go
    private mutating func letGoOfSearch() {
        selected = nil
        selectedName = nil
        pendingSearch = nil
    }

    /// Return: a chosen point is inserted; otherwise the text is searched
    public var returnAction: ReturnAction {
        guard isActive, composition.isEmpty else { return .none }
        if let selected { return .insert(selected) }
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? .none : .search(text)
    }

    /// Starts a search, which makes any earlier one's results stale
    public mutating func beginSearch() -> Int? {
        guard case .search = returnAction else { return nil }
        searchCount += 1
        pendingSearch = searchCount
        places = []
        return searchCount
    }

    /// Results of search `id`, taken only while it is the latest one
    @discardableResult
    public mutating func acceptResults(_ places: [MapPlace], for id: Int) -> Bool {
        guard isActive, pendingSearch == id else { return false }
        pendingSearch = nil
        self.places = places
        return true
    }

    public mutating func failSearch(_ id: Int) {
        guard pendingSearch == id else { return }
        pendingSearch = nil
        places = []
    }

    /// A place found or any point clicked on the map
    public mutating func select(_ coordinate: MapCoordinate, name: String? = nil) {
        guard isActive else { return }
        selected = coordinate
        selectedName = name
    }

    public mutating func reset() {
        self = Self()
    }
}
