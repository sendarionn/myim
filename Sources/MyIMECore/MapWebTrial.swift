import Foundation

/// The trial of the ordinary Google Maps page in a small panel (Issue #110).
/// The panel is a process of its own, and an application as any other to the
/// input method, so its search box is typed in with the usual conversion
public enum MapWebTrial {
    public static let bundleIdentifier =
        "io.github.sendarionn.myim.map-web-trial"
    public static let startURL = URL(string: "https://www.google.com/maps")!

    private static let mapsOnlyHosts: Set<String> = [
        "maps.google.com", "maps.google.co.jp"
    ]
    private static let sharedHosts: Set<String> = [
        "www.google.com", "google.com", "www.google.co.jp", "google.co.jp"
    ]

    /// An HTTPS page of Google Maps, which the panel may show and whose URL
    /// may be copied. Only the host and the first part of the path are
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

    // MARK: Launch argument

    private static let originPrefix = "--origin="

    /// Where the panel opens, the only thing told to its process
    public static func launchArgument(origin: CGPoint) -> String {
        "\(originPrefix)\(Double(origin.x)),\(Double(origin.y))"
    }

    public static func origin(fromArguments arguments: [String]) -> CGPoint? {
        guard let argument = arguments.first(where: { $0.hasPrefix(originPrefix) })
        else { return nil }
        let values = argument.dropFirst(originPrefix.count)
            .split(separator: ",")
            .compactMap { Double($0) }
        guard values.count == 2, values.allSatisfy(\.isFinite) else { return nil }
        return CGPoint(x: values[0], y: values[1])
    }
}
