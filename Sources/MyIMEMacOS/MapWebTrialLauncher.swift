@preconcurrency import AppKit
import MyIMECore

/// Opens the panel of the Google Maps trial. Only its place is passed; no
/// selected or typed text is, and nothing is written to a file
enum MapWebTrialLauncher {
    static func open(near anchorFrame: NSRect) {
        let frame = InputPanelPositioning.placement(
            anchorFrame: anchorFrame,
            panelSize: MapPanelController.size
        ).frame
        let configuration = NSWorkspace.OpenConfiguration()
        // The input target stays in front until the panel is clicked. While
        // the panel is open, it is only brought forward again
        configuration.activates = false
        configuration.createsNewApplicationInstance = false
        configuration.addsToRecentItems = false
        configuration.arguments = [
            MapWebTrial.launchArgument(origin: frame.origin)
        ]
        NSWorkspace.shared.openApplication(
            at: Bundle.main.bundleURL
                .appendingPathComponent("Contents/Helpers")
                .appendingPathComponent("myim-map-web-trial.app"),
            configuration: configuration
        ) { _, error in
            guard let error else { return }
            NSLog("地図Web検証パネルの起動に失敗: %@", error.localizedDescription)
            DispatchQueue.main.async { NSSound.beep() }
        }
    }
}
