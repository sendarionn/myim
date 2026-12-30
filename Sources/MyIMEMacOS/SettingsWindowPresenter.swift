@preconcurrency import AppKit
import SwiftUI

final class SettingsWindowPresenter {
    private var window: NSWindow?

#if canImport(Translation)
    @available(macOS 15.0, *)
    func prepareTranslationLanguages(firstLanguage: String, languages: [String]) {
        guard let window, window.attachedSheet == nil, let language = languages.first else {
            return
        }
        let sheet = NSWindow()
        sheet.contentViewController = NSHostingController(rootView:
            TranslationLanguagePreparationView(
                firstLanguage: firstLanguage,
                languages: languages,
                close: { [weak window] in
                    if let window, let sheet = window.attachedSheet {
                        window.endSheet(sheet)
                    }
                },
                language: language
            )
        )
        window.beginSheet(sheet)
    }
#endif

    func show(
        near inputFrame: NSRect,
        makeWindow: () -> NSWindow
    ) {
        let window: NSWindow
        if let existing = self.window {
            replaceContent(of: existing) {
                makeWindow()
            }
            window = existing
        } else {
            let created = makeWindow()
            created.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            self.window = created
            placeOnActiveScreen(created, near: inputFrame)
            window = created
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func refreshIfPresented(makeWindow: () -> NSWindow) {
        guard let window else { return }
        replaceContent(of: window) {
            makeWindow()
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

    /// Puts newly built settings in the window, which keeps its frame, the
    /// category on display and how far each category is scrolled
    private func replaceContent(
        of window: NSWindow,
        makeWindow: () -> NSWindow
    ) {
        let state = (window.contentView as? SettingsContentView)?.displayState
        let frame = window.frame
        let replacement = makeWindow()
        guard let content = replacement.contentView as? SettingsContentView else {
            return
        }
        replacement.contentView = nil
        window.contentView = content
        window.minSize = replacement.minSize
        window.layoutIfNeeded()
        window.setFrame(frame, display: window.isVisible)
        if let state {
            content.restore(state)
        }
        window.initialFirstResponder = content.initialFocusView
        window.makeFirstResponder(content.initialFocusView)
    }
}
