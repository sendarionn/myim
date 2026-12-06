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

    /// A place found: its name and address as the search text, so Google
    /// can show the place itself. Without an address the name alone; without
    /// a name the coordinates
    public static func string(for place: MapPlace) -> String {
        let name = place.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return string(for: place.coordinate) }
        let text = place.address.map { "\(name),\($0)" } ?? name
        return "https://www.google.com/maps/search/?api=1&query=\(encoded(text))"
    }

    public static func string(for selection: MapSelection) -> String {
        switch selection {
        case let .point(coordinate): string(for: coordinate)
        case let .place(_, place): string(for: place)
        }
    }

    /// Everything but the unreserved characters is escaped, so `&`, `#`,
    /// `+` or `=` in a name stay in the query's value
    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    static func encoded(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }
}

/// A place a search found, shown on the map; nothing of it is kept after
/// the search ends
public struct MapPlace: Equatable, Sendable {
    public let name: String
    /// The address the map service gave, on one line; nil when it gave none
    public let address: String?
    public let coordinate: MapCoordinate

    public init(name: String, address: String? = nil, coordinate: MapCoordinate) {
        self.name = name
        let address = address?
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        self.address = address?.isEmpty == false ? address : nil
        self.coordinate = coordinate
    }
}

/// What Return inserts: a place found, told apart from any other place at
/// the same point by its position in the results, or a point clicked on the
/// map, which is never taken for a place near it
public enum MapSelection: Equatable, Sendable {
    case point(MapCoordinate)
    case place(index: Int, MapPlace)

    public var coordinate: MapCoordinate {
        switch self {
        case let .point(coordinate): coordinate
        case let .place(_, place): place.coordinate
        }
    }
}

/// The map panel's search: its text, typed and converted as the bookmark
/// search's is, the search sent for it, and the point chosen. A search's
/// results are taken only while it is the latest one sent, and editing
/// the text lets go of the point chosen before
public struct MapSearchSession: Equatable, Sendable {
    public enum ReturnAction: Equatable, Sendable {
        case insert(MapSelection)
        case search(String)
        case none
    }

    public private(set) var isActive = false
    public private(set) var query = ""
    /// What is being typed and not yet committed into the query
    public private(set) var composition = ""
    public private(set) var places: [MapPlace] = []
    public private(set) var selection: MapSelection?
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
        selection = nil
        pendingSearch = nil
    }

    /// Return: a chosen point is inserted; otherwise the text is searched
    public var returnAction: ReturnAction {
        guard isActive, composition.isEmpty else { return .none }
        if let selection { return .insert(selection) }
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

    /// Any point clicked on the map, with nothing of a place
    public mutating func selectPoint(_ coordinate: MapCoordinate) {
        guard isActive else { return }
        selection = .point(coordinate)
    }

    /// A place of the latest results, by its position in them
    public mutating func selectPlace(at index: Int) {
        guard isActive, places.indices.contains(index) else { return }
        selection = .place(index: index, places[index])
    }

    /// The next or previous place; from a point or nothing, the first or
    /// the last
    public mutating func movePlaceSelection(by offset: Int) {
        guard !places.isEmpty else { return }
        let next: Int
        if case let .place(index, _) = selection {
            next = ((index + offset) % places.count + places.count) % places.count
        } else {
            next = offset > 0 ? 0 : places.count - 1
        }
        selectPlace(at: next)
    }

    public mutating func reset() {
        self = Self()
    }
}
