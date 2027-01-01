import Foundation

/// The map of ⌥M: the ordinary Google Maps page in a small panel. The panel
/// is a process of its own, and an application as any other to the input
/// method, so its search box is typed in with the usual conversion.
///
/// myim starts the process itself and talks with it only over the pipes made
/// for it, which no other process can open. One line goes each way
public enum GoogleMapsPanel {
    public static let bundleIdentifier =
        "io.github.sendarionn.myim.google-maps"
    public static let startURL = URL(string: "https://www.google.com/maps")!
    /// The whole panel, which myim places and the panel's process shows
    public static let size = CGSize(width: 400, height: 400)

    private static let mapsOnlyHosts: Set<String> = [
        "maps.google.com", "maps.google.co.jp"
    ]
    private static let sharedHosts: Set<String> = [
        "www.google.com", "google.com", "www.google.co.jp", "google.co.jp"
    ]

    /// An HTTPS page of Google Maps, which the panel may show and whose URL
    /// may be inserted if `isInsertable`. Only the host and the first part of the path are
    /// looked at; what the rest means is not public
    public static func isMapsPage(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil,
              url.port == nil || url.port == 443,
              let host = url.host?.lowercased() else { return false }
        if mapsOnlyHosts.contains(host) { return true }
        return sharedHosts.contains(host)
            && (url.path == "/maps" || url.path.hasPrefix("/maps/"))
    }

    /// A page of Google Maps whose URL carries nothing of a sign-in
    public static func isInsertable(_ url: URL) -> Bool {
        guard isMapsPage(url), !url.path.hasPrefix("/accounts"),
              let components = URLComponents(
                url: url,
                resolvingAgainstBaseURL: false
              ) else { return false }
        var parameters = components.queryItems ?? []
        if let fragment = components.percentEncodedFragment {
            guard let parsed = URLComponents(string: "?" + fragment) else {
                return false
            }
            parameters += parsed.queryItems ?? []
        }
        return !parameters.contains {
            signInParameters.contains($0.name.lowercased())
        }
    }

    private static let signInParameters: Set<String> = [
        "access_token", "auth", "code", "continue", "id_token", "osidt",
        "sidt", "token"
    ]

    // MARK: Sign-in

    /// The hosts that take over or drop the cookies of a sign-in just made
    /// on accounts.google.com, and the only paths used for it
    private static let signInRelayPaths: [String: Set<String>] = [
        "accounts.youtube.com": ["/accounts/SetSID", "/accounts/Logout2"],
        "accounts.google.co.jp": ["/accounts/SetSID", "/accounts/Logout2"],
        "www.google.com": ["/accounts/Logout2"],
        "www.google.co.jp": ["/accounts/Logout2"]
    ]

    /// A page of Google's own sign-in or sign-out, which the panel may show
    /// once the user has asked for it. Its URL is never inserted. The pages
    /// of OAuth are left out, as Google forbids them in an embedded browser
    public static func isSignInPage(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil,
              url.port == nil || url.port == 443,
              let host = url.host?.lowercased() else { return false }
        if let paths = signInRelayPaths[host] { return paths.contains(url.path) }
        guard host == "accounts.google.com" else { return false }
        let path = url.path.lowercased()
        let flow = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name.lowercased() == "flowname" }?.value
        return !path.hasPrefix("/o/") && !path.hasPrefix("/gsi/")
            && !path.contains("oauth")
            && flow?.lowercased().contains("oauth") != true
    }

    /// The page on which Google tells that it does not let this browser
    /// sign in
    public static func isSignInRejection(_ url: URL) -> Bool {
        isSignInPage(url) && url.path.hasSuffix("/signin/rejected")
    }

    // MARK: Messages

    /// The longest line either side takes
    public static let maximumMessageLength = 64 * 1024

    /// What the panel is told once, when it opens. Nothing typed or selected
    /// in the input target is among it
    public struct Opening: Codable, Equatable, Sendable {
        /// Told back with the result, which counts only for this opening
        public let session: UUID
        public let originX: Double
        public let originY: Double
        /// The application in front, returned to when the panel closes
        public let returnProcess: Int32
        public let shortcut: Shortcut

        public init(
            session: UUID,
            origin: CGPoint,
            returnProcess: Int32,
            shortcut: Shortcut
        ) {
            self.session = session
            originX = Double(origin.x)
            originY = Double(origin.y)
            self.returnProcess = returnProcess
            self.shortcut = shortcut
        }
    }

    /// The map shortcut, which also closes the panel where the page takes no
    /// text and so the input method gets no key
    public struct Shortcut: Codable, Equatable, Sendable {
        /// Empty for a key known only by its character
        public let keyCodes: [UInt16]
        public let character: String
        public let modifiers: UInt

        public init(keyCodes: [UInt16], character: String, modifiers: UInt) {
            self.keyCodes = keyCodes
            self.character = character
            self.modifiers = modifiers
        }
    }

    /// What the user chose in the panel. Closing it sends nothing
    public struct Result: Codable, Equatable, Sendable {
        public enum Action: String, Codable, Sendable {
            case insertURL
        }

        public let session: UUID
        public let action: Action
        public let url: String?

        public init(session: UUID, action: Action, url: String? = nil) {
            self.session = session
            self.action = action
            self.url = url
        }

        /// The URL to insert, unchanged; nil unless it is one of Google Maps
        public var mapsURL: String? {
            guard action == .insertURL, let url,
                  let parsed = URL(string: url),
                  parsed.absoluteString == url,
                  GoogleMapsPanel.isInsertable(parsed) else { return nil }
            return url
        }
    }

    public static func line(_ message: some Encodable) -> Data? {
        guard var data = try? JSONEncoder().encode(message),
              data.count < maximumMessageLength else { return nil }
        data.append(0x0A)
        return data
    }

    /// Collects what arrives until the first line is complete
    public struct LineReader: Sendable {
        private var buffer = Data()
        public private(set) var isOverflowing = false

        public init() {}

        public mutating func append(_ data: Data) -> Data? {
            guard !isOverflowing else { return nil }
            buffer.append(data)
            if let end = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[..<end])
                buffer = Data(buffer[buffer.index(after: end)...])
                return line
            }
            if buffer.count > maximumMessageLength {
                buffer = Data()
                isOverflowing = true
            }
            return nil
        }
    }
}
