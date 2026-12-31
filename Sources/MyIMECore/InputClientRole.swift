public enum InputClientRole: Equatable, Sendable {
    case sourceApplication
    case auxiliaryApplication

    public static let inputMethodBundleIdentifier =
        "io.github.sendarionn.inputmethod.myime"

    /// myim's own windows are panels beside the input, except the settings,
    /// whose fields are typed in as those of any application
    public static func resolve(
        bundleIdentifier: String?,
        isEditingSettings: Bool = false
    ) -> Self {
        guard let bundleIdentifier else { return .sourceApplication }
        if isEditingSettings,
           bundleIdentifier == inputMethodBundleIdentifier {
            return .sourceApplication
        }
        return auxiliaryBundleIdentifiers.contains(bundleIdentifier)
            ? .auxiliaryApplication
            : .sourceApplication
    }

    public var participatesInInputSessionLifecycle: Bool {
        self == .sourceApplication
    }

    private static let auxiliaryBundleIdentifiers: Set<String> = [
        inputMethodBundleIdentifier,
        "io.github.sendarionn.myim.external-browser"
    ]
}
