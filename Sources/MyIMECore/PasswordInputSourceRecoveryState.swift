import Foundation

public enum PasswordInputFocusKind: Equatable, Sendable {
    case secureText
    case ordinaryText
    case other
    case unavailable
}

public enum PasswordInputFocusClassifier {
    public static func classify(
        role: String?,
        subrole: String?
    ) -> PasswordInputFocusKind {
        if subrole == "AXSecureTextField" {
            return .secureText
        }
        if let role,
           ["AXTextField", "AXTextArea", "AXComboBox"].contains(role) {
            return .ordinaryText
        }
        return role == nil && subrole == nil ? .unavailable : .other
    }
}

public struct PasswordInputSourceRecoveryRequest: Equatable, Sendable {
    public let applicationIdentifier: String
    public let temporaryInputSourceIdentifier: String

    public init(
        applicationIdentifier: String,
        temporaryInputSourceIdentifier: String
    ) {
        self.applicationIdentifier = applicationIdentifier
        self.temporaryInputSourceIdentifier = temporaryInputSourceIdentifier
    }
}

/// Correlates a secure-field focus change with the system's temporary switch
/// from myim to an ASCII keyboard layout, and keeps a confirmed switch until
/// an ordinary text field is focused, in whichever application that is
public struct PasswordInputSourceRecoveryState: Equatable, Sendable {
    public enum Phase: String, Equatable, Sendable {
        case idle
        /// Switched from myim, not yet known to be for a secure field
        case unconfirmed
        /// Switched for a secure field; waits for an ordinary text field
        case confirmed
        /// An ordinary text field was found and is being checked once more
        case recovering
    }

    private struct Observation: Equatable, Sendable {
        let applicationIdentifier: String
        let timestamp: TimeInterval
    }

    private struct PendingSwitch: Equatable, Sendable {
        var applicationIdentifier: String
        let inputSourceIdentifier: String
        let timestamp: TimeInterval
        /// Secure input was on around the switch. Not proof by itself, since
        /// other applications can keep it on, but it tells a focus reported
        /// late from a switch made by hand
        var hadSecureInput: Bool
        /// A focus other than a secure field has been read since
        var hasReadableFocus = false
    }

    private struct ConfirmedSwitch: Equatable, Sendable {
        let inputSourceIdentifier: String
        /// When the secure field was first found to be no longer focused
        var leftSecureFieldAt: TimeInterval?
        var isRecovering = false
    }

    public static let defaultCorrelationInterval: TimeInterval = 1
    /// For a switch made under secure input while the focus cannot be read
    /// at all, as when an application only starts to answer Accessibility
    public static let unreadableFocusInterval: TimeInterval = 4
    /// After leaving the secure field, so that a switch left over from long
    /// ago does not select myim
    public static let recoveryLifetime: TimeInterval = 300

    public let myIMInputSourceIdentifier: String
    public let correlationInterval: TimeInterval
    public private(set) var currentInputSourceIdentifier: String?
    public private(set) var currentApplicationIdentifier: String?

    private var recentSecureFocus: Observation?
    private var pendingSwitch: PendingSwitch?
    private var confirmedSwitch: ConfirmedSwitch?

    public init(
        myIMInputSourceIdentifier: String,
        currentInputSourceIdentifier: String?,
        currentApplicationIdentifier: String?,
        correlationInterval: TimeInterval = Self.defaultCorrelationInterval
    ) {
        self.myIMInputSourceIdentifier = myIMInputSourceIdentifier
        self.currentInputSourceIdentifier = currentInputSourceIdentifier
        self.currentApplicationIdentifier = currentApplicationIdentifier
        self.correlationInterval = correlationInterval
    }

    public var phase: Phase {
        if let confirmedSwitch {
            return confirmedSwitch.isRecovering ? .recovering : .confirmed
        }
        return pendingSwitch == nil ? .idle : .unconfirmed
    }

    /// A temporary switch is waiting for its focus to be read, so the focused
    /// element only has to be watched while this holds
    public var isAwaitingFocus: Bool {
        phase == .unconfirmed || phase == .confirmed
    }

    /// When the switch waited for is given up unless something is observed
    public var expiration: TimeInterval? {
        if let confirmedSwitch {
            return confirmedSwitch.leftSecureFieldAt.map {
                $0 + Self.recoveryLifetime
            }
        }
        return pendingSwitch.map { $0.timestamp + interval(for: $0) }
    }

    /// A confirmed switch is carried over to the next application. An
    /// unconfirmed one is only when it was made under secure input just
    /// before, since the notifications of the input source and of the
    /// application come in either order
    public mutating func applicationChanged(
        to identifier: String?,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        guard currentApplicationIdentifier != identifier else { return }
        currentApplicationIdentifier = identifier
        recentSecureFocus = nil
        leaveSecureField(now: now)
        resumeAwaitingFocus()
        if let pending = pendingSwitch {
            if let identifier, pending.hadSecureInput,
               now - pending.timestamp <= correlationInterval {
                pendingSwitch?.applicationIdentifier = identifier
            } else {
                pendingSwitch = nil
            }
        }
    }

    public mutating func inputSourceChanged(
        to identifier: String?,
        isTemporaryASCIIKeyboard: Bool,
        applicationIdentifier: String?,
        secureInputEnabled: Bool = false,
        now: TimeInterval
    ) {
        expire(now: now)
        let previousIdentifier = currentInputSourceIdentifier
        currentInputSourceIdentifier = identifier

        guard let identifier, identifier != myIMInputSourceIdentifier else {
            clearTransientState()
            return
        }
        if let waiting = confirmedSwitch?.inputSourceIdentifier
            ?? pendingSwitch?.inputSourceIdentifier {
            if identifier != waiting {
                clearTransientState()
            }
            return
        }
        guard previousIdentifier == myIMInputSourceIdentifier,
              isTemporaryASCIIKeyboard,
              let applicationIdentifier,
              applicationIdentifier == currentApplicationIdentifier else {
            clearTransientState()
            return
        }

        if let recentSecureFocus,
           recentSecureFocus.applicationIdentifier == applicationIdentifier,
           abs(now - recentSecureFocus.timestamp) <= correlationInterval {
            confirmedSwitch = ConfirmedSwitch(inputSourceIdentifier: identifier)
        } else {
            pendingSwitch = PendingSwitch(
                applicationIdentifier: applicationIdentifier,
                inputSourceIdentifier: identifier,
                timestamp: now,
                hadSecureInput: secureInputEnabled
            )
        }
    }

    /// `now` is when the focus was read, not when the result arrived. After
    /// a request the switch is `recovering` until the input source changes
    /// or `resumeAwaitingFocus` is called
    public mutating func focusChanged(
        to kind: PasswordInputFocusKind,
        applicationIdentifier: String?,
        secureInputEnabled: Bool = false,
        now: TimeInterval
    ) -> PasswordInputSourceRecoveryRequest? {
        expire(now: now)
        // The focus of an application left since says nothing
        guard let applicationIdentifier,
              applicationIdentifier == currentApplicationIdentifier else {
            return nil
        }

        switch kind {
        case .secureText:
            recentSecureFocus = Observation(
                applicationIdentifier: applicationIdentifier,
                timestamp: now
            )
            if confirmedSwitch != nil {
                confirmedSwitch?.leftSecureFieldAt = nil
                resumeAwaitingFocus()
            } else if let pending = pendingSwitch,
                      pending.applicationIdentifier == applicationIdentifier,
                      abs(now - pending.timestamp) <= interval(for: pending) {
                confirmedSwitch = ConfirmedSwitch(
                    inputSourceIdentifier: pending.inputSourceIdentifier
                )
                pendingSwitch = nil
            }
            return nil

        case .ordinaryText:
            leaveSecureField(now: now)
            recordReadableFocus(secureInputEnabled: secureInputEnabled)
            guard let confirmed = confirmedSwitch,
                  !confirmed.isRecovering,
                  !secureInputEnabled,
                  currentInputSourceIdentifier
                    == confirmed.inputSourceIdentifier else {
                return nil
            }
            confirmedSwitch?.isRecovering = true
            return PasswordInputSourceRecoveryRequest(
                applicationIdentifier: applicationIdentifier,
                temporaryInputSourceIdentifier: confirmed.inputSourceIdentifier
            )

        case .other:
            leaveSecureField(now: now)
            recordReadableFocus(secureInputEnabled: secureInputEnabled)
            return nil

        case .unavailable:
            leaveSecureField(now: now)
            return nil
        }
    }

    /// The check just before recovering did not hold for now
    public mutating func resumeAwaitingFocus() {
        confirmedSwitch?.isRecovering = false
    }

    public mutating func expire(now: TimeInterval) {
        if let recentSecureFocus,
           now - recentSecureFocus.timestamp > correlationInterval {
            self.recentSecureFocus = nil
        }
        if let expiration, now > expiration {
            pendingSwitch = nil
            confirmedSwitch = nil
        }
    }

    public mutating func reset() {
        clearTransientState()
    }

    private func interval(for pending: PendingSwitch) -> TimeInterval {
        pending.hadSecureInput && !pending.hasReadableFocus
            ? max(correlationInterval, Self.unreadableFocusInterval)
            : correlationInterval
    }

    private mutating func leaveSecureField(now: TimeInterval) {
        guard confirmedSwitch != nil,
              confirmedSwitch?.leftSecureFieldAt == nil else { return }
        confirmedSwitch?.leftSecureFieldAt = now
    }

    /// Under secure input a focus outside the secure field may only be one
    /// read before the application reported the move to it. Otherwise the
    /// switch waiting to be confirmed was made by hand
    private mutating func recordReadableFocus(secureInputEnabled: Bool) {
        recentSecureFocus = nil
        guard let pending = pendingSwitch else { return }
        guard pending.hadSecureInput || secureInputEnabled else {
            pendingSwitch = nil
            return
        }
        pendingSwitch?.hadSecureInput = true
        pendingSwitch?.hasReadableFocus = true
    }

    private mutating func clearTransientState() {
        recentSecureFocus = nil
        pendingSwitch = nil
        confirmedSwitch = nil
    }
}
