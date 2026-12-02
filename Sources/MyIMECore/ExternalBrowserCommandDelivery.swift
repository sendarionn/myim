import Foundation

public enum ExternalBrowserCommandDelivery: Equatable, Sendable {
    case notifyRunningHelper
    case launchHelper
    case waitForLaunch
    case discard

    /// Re-opening the running helper through LaunchServices can make it the
    /// front process even when activation is disabled, which deactivates the
    /// input client and commits its composition, so a running helper is only
    /// notified
    public static func resolve(
        url: URL?,
        isHelperRunning: Bool,
        isLaunching: Bool
    ) -> Self {
        // A hide while the helper launches waits too, and replaces the page
        // it was launched for, so the page does not come back once launched
        guard let url else { return isLaunching ? .waitForLaunch : .notifyRunningHelper }
        guard url.scheme == "https" else { return .discard }
        if isLaunching { return .waitForLaunch }
        return isHelperRunning ? .notifyRunningHelper : .launchHelper
    }
}

/// The command the external browser is launched for, kept until it has
/// launched: only the latest one is delivered then, a hide included, so a
/// page asked for before the input was deleted never comes back after it
public struct ExternalBrowserLaunch<Command: Equatable>: Equatable {
    public private(set) var isLaunching = false
    public private(set) var pendingCommand: Command?

    public init() {}

    /// How `command` reaches the helper; one to wait for the launch with
    /// becomes the command delivered when it has launched
    public mutating func request(
        _ command: Command,
        url: URL?,
        isHelperRunning: Bool
    ) -> ExternalBrowserCommandDelivery {
        let delivery = ExternalBrowserCommandDelivery.resolve(
            url: url,
            isHelperRunning: isHelperRunning,
            isLaunching: isLaunching
        )
        switch delivery {
        case .waitForLaunch:
            pendingCommand = command
        case .launchHelper:
            pendingCommand = command
            isLaunching = true
        case .notifyRunningHelper, .discard:
            break
        }
        return delivery
    }

    /// The command to deliver now the helper has launched, the latest asked
    /// for; nothing when it failed to launch
    public mutating func finishLaunch(succeeded: Bool) -> Command? {
        isLaunching = false
        defer { pendingCommand = nil }
        return succeeded ? pendingCommand : nil
    }
}
