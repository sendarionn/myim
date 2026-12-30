import AppKit
import SwiftUI

private final class ShortcutRecorderButton: NSButton {
    let feature: MyIMFeatureShortcut
    private var isRecording = false

    init(feature: MyIMFeatureShortcut) {
        self.feature = feature
        super.init(frame: .zero)
        title = feature.shortcut.displayName
        bezelStyle = .rounded
        lineBreakMode = .byTruncatingMiddle
        setButtonType(.momentaryPushIn)
        setAccessibilityLabel(feature.title)
        setAccessibilityValue(title)
    }

    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }

    override var title: String {
        didSet { setAccessibilityValue(title) }
    }

    override func mouseDown(with event: NSEvent) {
        beginRecording()
    }

    override func accessibilityPerformPress() -> Bool {
        beginRecording()
        return true
    }

    override func keyDown(with event: NSEvent) {
        // Focused with the keyboard alone, Space begins the recording and
        // Tab goes on to the next control
        guard isRecording else {
            if event.keyCode == 49 {
                beginRecording()
            } else {
                nextResponder?.keyDown(with: event)
            }
            return
        }
        if event.keyCode == 53,
           event.modifierFlags.intersection([.command, .option, .control]).isEmpty {
            finishRecording()
            return
        }
        guard let shortcut = MyIMShortcut(event: event) else {
            NSSound.beep()
            return
        }
        // Keeps recording so another combination can be pressed
        guard feature.accepts(shortcut) else {
            NSSound.beep()
            title = "このキーは使えません"
            return
        }
        if let conflict = feature.conflictingFeature(for: shortcut) {
            NSSound.beep()
            title = "\(conflict.title)と重複"
            return
        }
        feature.save(shortcut)
        finishRecording()
    }

    override func resignFirstResponder() -> Bool {
        let result = super.resignFirstResponder()
        if result { finishRecording(makeFirstResponder: false) }
        return result
    }

    func refresh() {
        guard !isRecording else { return }
        title = feature.shortcut.displayName
    }

    private func beginRecording() {
        window?.makeFirstResponder(self)
        isRecording = true
        title = "キーを入力"
    }

    private func finishRecording(makeFirstResponder: Bool = true) {
        isRecording = false
        title = feature.shortcut.displayName
        if makeFirstResponder { window?.makeFirstResponder(nil) }
    }
}

private struct ShortcutRecorder: NSViewRepresentable {
    let feature: MyIMFeatureShortcut
    /// Changes when the shortcuts may have changed elsewhere
    let revision: Int

    func makeNSView(context: Context) -> ShortcutRecorderButton {
        let button = ShortcutRecorderButton(feature: feature)
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return button
    }

    func updateNSView(_ button: ShortcutRecorderButton, context: Context) {
        button.refresh()
    }
}

struct ShortcutSettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section {
                ForEach(MyIMFeatureShortcut.allCases, id: \.self) { feature in
                    LabeledContent(feature.title) {
                        ShortcutRecorder(
                            feature: feature,
                            revision: model.shortcutRevision
                        )
                        .frame(width: 180)
                    }
                }
            }
            Section {
                SettingsActionRow(title: "全てのショートカット", action: "標準に戻す") {
                    MyIMFeatureShortcut.allCases.forEach { $0.reset() }
                    model.refresh(.shortcuts)
                }
            }
        }
        .formStyle(.grouped)
    }
}
