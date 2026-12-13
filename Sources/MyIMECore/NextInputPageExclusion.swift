import Foundation

/// A page as the browser extension tells it: a number that changes when
/// the page in front changes, and whether the page is one of the
/// extension's addresses without the next input. The address itself stays
/// in the browser
public struct ActivePage: Equatable, Hashable, Sendable {
    public let number: Int
    public let isExcluded: Bool

    public init(number: Int, isExcluded: Bool) {
        self.number = number
        self.isExcluded = isExcluded
    }
}

/// What the browser extension tells myim about the page in front: whether
/// a window of its profile has the focus, and the page shown there
public struct ActivePageReport: Equatable, Sendable {
    public static let messageType = "activePage"
    /// Far above any report the extension makes
    public static let maximumMessageLength = 256
    /// The largest number JavaScript counts exactly
    static let maximumPageNumber: Int64 = 9_007_199_254_740_991

    public let isFocused: Bool
    public let page: ActivePage?

    public init(isFocused: Bool, page: ActivePage?) {
        self.isFocused = isFocused
        self.page = isFocused ? page : nil
    }

    /// A report as the extension sends it, or nil when it is not one: the
    /// type, a boolean `focused`, and while focused a whole `page` number
    /// and a boolean `excluded`. Any other key, such as an address, is
    /// refused
    public init?(message payload: Data) {
        guard payload.count <= Self.maximumMessageLength,
              let object = try? JSONSerialization.jsonObject(with: payload),
              let message = object as? [String: Any],
              Set(message.keys).isSubset(of: ["type", "focused", "page", "excluded"]),
              message["type"] as? String == Self.messageType,
              let focused = Self.boolean(message["focused"]) else {
            return nil
        }
        guard focused else {
            guard message["page"] == nil || message["page"] is NSNull,
                  message["excluded"] == nil || Self.boolean(message["excluded"]) == false else {
                return nil
            }
            self.init(isFocused: false, page: nil)
            return
        }
        guard let number = message["page"] as? NSNumber,
              CFGetTypeID(number) == CFNumberGetTypeID(),
              !CFNumberIsFloatType(number),
              (0...Self.maximumPageNumber).contains(number.int64Value),
              let excluded = Self.boolean(message["excluded"]) else {
            return nil
        }
        self.init(isFocused: true, page: ActivePage(number: Int(number.int64Value), isExcluded: excluded))
    }

    private static func boolean(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    /// The report as the host passes it on to myim
    public var message: Data {
        var object: [String: Any] = [
            "type": Self.messageType,
            "focused": isFocused
        ]
        if let page {
            object["page"] = page.number
            object["excluded"] = page.isExcluded
        }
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
        /// The page shown. The connection keeps pages of different
        /// profiles apart
        case page(ActivePage?, connection: Int)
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

    public init(state: ActivePageTracker.State) {
        switch state {
        case .unknown, .page(nil, _):
            self = .available
        case .pending:
            self = .pending
        case .page(let page?, _):
            self = page.isExcluded ? .excluded : .available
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
