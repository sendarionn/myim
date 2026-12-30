@preconcurrency import AppKit
import MyIMECore
import SwiftUI

/// The settings window, made once and kept, so that its place, its size, the
/// item on display and how far each item is scrolled stay while myim runs
final class SettingsWindowPresenter: NSObject, NSWindowDelegate {
    let model: SettingsModel
    private var window: NSWindow?

    init(model: SettingsModel) {
        self.model = model
        super.init()
        model.prepareLanguage = { [weak self] in self?.prepare($0) }
        model.showExtensions = { [weak self] in self?.offerExtensionUpdates() }
        model.confirmExtensionUpdates = { [weak self] in
            guard let window = self?.window else { return }
            self?.model.extensions.confirmUpdates(on: window)
        }
        model.releaseFocus = { [weak self] in self?.focusItems() }
    }

    func show(near inputFrame: NSRect) {
        let isNewPresentation = window?.isVisible != true
        let window = self.window ?? makeWindow(near: inputFrame)
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        if isNewPresentation {
            focusItems()
            refreshDisplayedItem(offersUpdates: true)
        }
    }

    func run(
        _ panel: NSSavePanel,
        completion: @escaping (NSApplication.ModalResponse) -> Void
    ) {
        if let window {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            completion(panel.runModal())
        }
    }

    /// Back from another application, such as System Settings, Finder or
    /// Chrome, where what is shown may have changed. Only what differs is
    /// drawn again, so the click that brought the window forward still
    /// reaches its button
    func windowDidBecomeKey(_ notification: Notification) {
        refreshDisplayedItem(offersUpdates: false)
    }

    /// Ends the editing of a URL, which is saved when it can be used
    func windowWillClose(_ notification: Notification) {
        window?.makeFirstResponder(nil)
    }

    private func refreshDisplayedItem(offersUpdates: Bool) {
        if offersUpdates, model.selection == .extensions {
            offerExtensionUpdates()
        } else {
            model.refresh(model.selection)
        }
    }

    /// The update dialog opens with the list of extensions, unless another
    /// item is shown by the time they were read
    private func offerExtensionUpdates() {
        model.extensions.refresh { [weak self] in
            guard let self, self.model.selection == .extensions,
                  self.window?.isVisible == true else { return nil }
            return self.window
        }
    }

    private func focusItems() {
        guard let window else { return }
        let content = window.contentViewController as? SettingsSplitViewController
        window.makeFirstResponder(content?.focusView)
    }

    private func makeWindow(near inputFrame: NSRect) -> NSWindow {
        let window = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 700, height: 500),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.animationBehavior = .none
        window.title = "myim設定"
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.level = .normal
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.contentViewController = SettingsSplitViewController(model: model)
        window.contentMinSize = SettingsSplitViewController.minimumSize
        window.setContentSize(NSSize(width: 700, height: 500))
        window.delegate = self
        window.layoutIfNeeded()
        placeOnActiveScreen(window, near: inputFrame)
        return window
    }

    private func placeOnActiveScreen(_ window: NSWindow, near inputFrame: NSRect) {
        let pointer = NSEvent.mouseLocation
        let screen = NSScreen.screens.first {
            inputFrame != .zero && $0.frame.intersects(inputFrame)
        } ?? NSScreen.screens.first {
            $0.frame.contains(pointer)
        } ?? NSScreen.main
        guard let visibleFrame = screen?.visibleFrame else { return }
        let origin = NSPoint(
            x: visibleFrame.midX - window.frame.width / 2,
            y: visibleFrame.midY - window.frame.height / 2
        )
        window.setFrameOrigin(origin)
    }

    private func prepare(_ language: SettingsModel.UnpreparedLanguage) {
#if canImport(Translation)
        guard #available(macOS 15.0, *),
              let window, window.attachedSheet == nil else { return }
        let sheet = NSWindow()
        sheet.contentViewController = NSHostingController(rootView:
            TranslationLanguagePreparationView(
                firstLanguage: TranslationDirection.firstLanguageIdentifier(),
                language: language.id,
                close: { [weak window] in
                    if let window, let sheet = window.attachedSheet {
                        window.endSheet(sheet)
                    }
                },
                reversed: language.startsReversed
            )
        )
        window.beginSheet(sheet) { [weak self] _ in
            self?.model.refresh(.translation)
        }
#endif
    }
}
