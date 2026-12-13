import Foundation

/// The part of an HTTP or HTTPS address that tells pages apart for the
/// next input: the scheme, the host, the port and the path. The query, the
/// fragment and any user name are left out, so they are never kept
public struct WebPageAddress: Equatable, Hashable, Sendable {
    public let scheme: String
    public let host: String
    public let port: Int
    /// Percent-encoded, starting with "/"
    public let path: String

    /// The longest address taken from the browser or the settings
    public static let maximumLength = 4096

    public init?(string text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.utf8.count <= Self.maximumLength,
              !trimmed.unicodeScalars.contains(where: {
                  CharacterSet.whitespacesAndNewlines.contains($0)
                      || CharacterSet.controlCharacters.contains($0)
              }),
              let components = Self.components(of: trimmed),
              let scheme = components.scheme?.lowercased(),
              let defaultPort = ["http": 80, "https": 443][scheme],
              let rawHost = components.percentEncodedHost,
              Self.isValidHost(rawHost) else {
            return nil
        }
        let port = components.port ?? defaultPort
        guard (1...65535).contains(port) else { return nil }
        let path = components.percentEncodedPath
        guard path.isEmpty || path.hasPrefix("/") else { return nil }
        self.scheme = scheme
        self.host = rawHost.lowercased()
        self.port = port
        self.path = path.isEmpty ? "/" : path
    }

    /// The address as it is shown and stored, without the default port
    public var string: String {
        let defaultPort = scheme == "https" ? 443 : 80
        let portText = port == defaultPort ? "" : ":\(port)"
        return "\(scheme)://\(host)\(portText)\(path)"
    }

    /// Whether this registered address covers the page: the same scheme,
    /// host and port, and a path that begins with this one at a "/".
    /// `/spreadsheets/` covers `/spreadsheets` and everything under it but
    /// not `/spreadsheets2`
    public func covers(_ page: WebPageAddress) -> Bool {
        guard scheme == page.scheme, host == page.host, port == page.port else {
            return false
        }
        if path == "/" { return true }
        if path.hasSuffix("/") {
            return page.path.hasPrefix(path) || page.path == String(path.dropLast())
        }
        return page.path == path || page.path.hasPrefix(path + "/")
    }

    private static func components(of text: String) -> URLComponents? {
        if let components = URLComponents(string: text) { return components }
        // Letters outside ASCII in the path, as typed, are percent-encoded
        if #available(macOS 14.0, *),
           let url = URL(string: text, encodingInvalidCharacters: true) {
            return URLComponents(url: url, resolvingAgainstBaseURL: false)
        }
        return nil
    }

    /// Letters, digits, hyphens and dots, or an IPv6 address in brackets.
    /// A host outside ASCII is not taken, as browsers send it in Punycode
    private static func isValidHost(_ host: String) -> Bool {
        guard !host.isEmpty, host.utf8.count <= 255 else { return false }
        if host.hasPrefix("["), host.hasSuffix("]") {
            let inner = host.dropFirst().dropLast()
            return !inner.isEmpty && inner.allSatisfy {
                $0.isHexDigit || $0 == ":" || $0 == "."
            }
        }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        return labels.allSatisfy { label in
            !label.isEmpty && label.count <= 63 && label.allSatisfy {
                $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_")
            }
        }
    }
}

/// The addresses where no next input is offered or learned
public struct NextInputExclusionList: Equatable, Sendable {
    public let addresses: [WebPageAddress]

    public init(addresses: [WebPageAddress]) {
        var seen = Set<WebPageAddress>()
        self.addresses = addresses.filter { seen.insert($0).inserted }
    }

    /// Stored addresses that no longer read as one are left out
    public init(strings: [String]) {
        self.init(addresses: strings.compactMap(WebPageAddress.init(string:)))
    }

    public var strings: [String] { addresses.map(\.string) }

    public func excludes(_ page: WebPageAddress) -> Bool {
        addresses.contains { $0.covers(page) }
    }
}

/// What the browser extension tells myim about the page in front: whether
/// a window of its profile has the focus, and the address of the tab shown
/// there, which is nil for pages other than HTTP or HTTPS
public struct ActivePageReport: Equatable, Sendable {
    public static let messageType = "activePage"

    public let isFocused: Bool
    public let page: WebPageAddress?

    public init(isFocused: Bool, page: WebPageAddress?) {
        self.isFocused = isFocused
        self.page = isFocused ? page : nil
    }

    /// A report as the extension sends it, or nil when it is not one: the
    /// type, a boolean `focused`, and `url` that is absent, null or a
    /// string. An address that does not read as HTTP or HTTPS is a page
    /// that is not excluded
    public init?(message payload: Data) {
        guard payload.count <= WebPageAddress.maximumLength + 256,
              let object = try? JSONSerialization.jsonObject(with: payload),
              let message = object as? [String: Any],
              message["type"] as? String == Self.messageType,
              let focused = message["focused"] as? NSNumber,
              CFGetTypeID(focused) == CFBooleanGetTypeID() else {
            return nil
        }
        let page: WebPageAddress?
        switch message["url"] {
        case nil, is NSNull:
            page = nil
        case let text as String:
            guard text.utf8.count <= WebPageAddress.maximumLength else { return nil }
            page = WebPageAddress(string: text)
        default:
            return nil
        }
        self.init(isFocused: focused.boolValue, page: page)
    }

    /// The report as the host passes it on to myim, with only the parts
    /// of the address that are compared
    public var message: Data {
        var object: [String: Any] = [
            "type": Self.messageType,
            "focused": isFocused
        ]
        object["url"] = page?.string ?? NSNull()
        return (try? JSONSerialization.data(
            withJSONObject: object,
            options: [.sortedKeys]
        )) ?? Data()
    }
}

/// Which page of which browser is in front, from the reports of each
/// connected extension. Kept only in memory
public struct ActivePageTracker: Sendable {
    /// The page in front as the next input sees it
    public enum State: Equatable, Sendable {
        /// No browser extension tells about the application in front
        case unknown
        /// The browser in front has an extension connected that has not
        /// told yet which page is shown
        case pending
        /// The page shown, nil when it is not an HTTP or HTTPS page. The
        /// connection keeps pages of different profiles apart
        case page(WebPageAddress?, connection: Int)
    }

    /// How long a browser that has just come to the front, or whose window
    /// has just lost the focus to another window, waits for its extension
    public static let pendingLimit: TimeInterval = 0.6

    private struct Connection: Sendable {
        let browserProcess: Int32
        var report: ActivePageReport?
        var order: UInt64
        var changedAt: TimeInterval
    }

    private var connections: [Int: Connection] = [:]
    private var order: UInt64 = 0
    private var activation: (process: Int32, at: TimeInterval)?

    public init() {}

    public mutating func connect(_ connection: Int, browserProcess: Int32, now: TimeInterval) {
        order += 1
        connections[connection] = Connection(
            browserProcess: browserProcess,
            report: nil,
            order: order,
            changedAt: now
        )
    }

    public mutating func receive(
        _ report: ActivePageReport,
        from connection: Int,
        now: TimeInterval
    ) {
        guard connections[connection] != nil else { return }
        order += 1
        connections[connection]?.report = report
        connections[connection]?.order = order
        connections[connection]?.changedAt = now
    }

    /// A browser that quit or a closed connection says nothing more
    public mutating func disconnect(_ connection: Int) {
        connections[connection] = nil
    }

    /// Another application in front makes what each browser said before
    /// old; the browser tells again when its window has the focus. What the
    /// browser coming to the front told just now, as its window took the
    /// focus before this notice arrived, is kept
    public mutating func activate(process: Int32, now: TimeInterval) {
        activation = (process, now)
        for key in connections.keys {
            guard let connection = connections[key] else { continue }
            if connection.browserProcess != process
                || now - connection.changedAt >= Self.recentReportLimit {
                connections[key]?.report = nil
            }
        }
    }

    /// How recent a report of the browser coming to the front is kept
    static let recentReportLimit: TimeInterval = 1.0

    public func state(frontmostProcess: Int32, now: TimeInterval) -> State {
        let browserConnections = connections.filter {
            $0.value.browserProcess == frontmostProcess
        }
        guard !browserConnections.isEmpty else { return .unknown }
        // Of the profiles with a focused window, the one that told last
        if let (key, connection) = browserConnections
            .filter({ $0.value.report?.isFocused == true })
            .max(by: { $0.value.order < $1.value.order }) {
            return .page(connection.report?.page, connection: key)
        }
        var since = browserConnections.values.map(\.changedAt).max() ?? 0
        if let activation, activation.process == frontmostProcess {
            since = max(since, activation.at)
        }
        return now - since < Self.pendingLimit ? .pending : .unknown
    }
}

/// Whether the next input is offered on the page in front
public enum NextInputPageAvailability: Equatable, Sendable {
    case available
    case excluded
    /// Waiting for the browser to tell the page; nothing is offered or
    /// learned meanwhile
    case pending

    public init(state: ActivePageTracker.State, exclusions: NextInputExclusionList) {
        switch state {
        case .unknown, .page(nil, _):
            self = .available
        case .pending:
            self = .pending
        case .page(let page?, _):
            self = exclusions.excludes(page) ? .excluded : .available
        }
    }
}

/// Where the bookmark host passes the extension's reports on to myim: a
/// socket that only this user can open, in myim's data folder
public enum ActivePageChannel {
    public static var socketURL: URL? {
        FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first?
            .appendingPathComponent("myim", isDirectory: true)
            .appendingPathComponent("run", isDirectory: true)
            .appendingPathComponent("active-page.sock", isDirectory: false)
    }

    /// The path in the form a socket address takes, or nil when too long
    public static func socketPath(_ url: URL) -> [CChar]? {
        let path = url.path.utf8CString
        return path.count <= 104 ? Array(path) : nil
    }
}
