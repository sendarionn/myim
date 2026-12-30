@preconcurrency import AppKit
import MyIMECore
import os

private final class PassiveInformationPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class InteractiveInformationTextView: NSTextView {
    var onInteraction: (() -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        onInteraction?()
        return true
    }

    override func mouseDown(with event: NSEvent) {
        onInteraction?()
        super.mouseDown(with: event)
    }
}

private final class InteractiveInformationScrollView: NSScrollView {
    var onInteraction: (() -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        onInteraction?()
        return true
    }

    override func scrollWheel(with event: NSEvent) {
        onInteraction?()
        super.scrollWheel(with: event)
    }
}

final class ExternalInformationWindowController: NSObject {
    private static let logger = Logger(
        subsystem: "io.github.sendarionn.inputmethod.myime",
        category: "panel-layout"
    )
    private struct PendingPresentation {
        let requestID: UUID
        let url: URL?
        let panelTitle: String
        let definitions: [SystemDictionaryDefinition]
        let definitionsPending: Bool
        let showExternalInformation: Bool
        let presentsDefinitionPanel: Bool
        let presentsExternalInformationPanel: Bool
        var candidateFrame: NSRect
        var avoidedFrames: [NSRect]
    }

    private static let spacing: CGFloat = 8
    private static let informationPanelSize = NSSize(width: 420, height: 420)
    private static let navigationDebounce: TimeInterval = 0.2
    private static let displayDelay: TimeInterval = 0.5

    private let definitionPanel: NSPanel
    private let definitionTextView: InteractiveInformationTextView
    private let externalBrowser = ExternalBrowserBridge()
    private var informationPanelFrame = NSRect(origin: .zero, size: informationPanelSize)
    private var displayedURL: URL?
    private var displayedPanelTitle = "外部情報"
    private var informationPanelIsVisible = false
    /// Where the panels go now; it may change while they wait to be shown
    private var presentationFrame = NSRect.zero
    /// Panels none of these may cover. Without a free place for one of
    /// them it is closed until there is one again. Empty outside the ⌥B
    /// search, where the panels only keep off `presentationFrame`
    private var avoidedPanelFrames: [NSRect] = []
    private var definitionAwaitsRoom = false
    private var measuredDefinitions: (maximumWidth: CGFloat, size: NSSize)?
    /// The size of the definitions the panel is laid out for now
    private var definitionLaidOutSize: NSSize?
    private var informationAwaitsRoom = false
    private var requestID = UUID()
    private var displayTask: Task<Void, Never>?
    private var navigationTask: Task<Void, Never>?
    private var pendingPresentation: PendingPresentation?
    private var returnApplicationProcessIdentifier: Int32?
    private(set) var isInteractionActive = false
    var onInteractionBegan: (() -> Void)?
    var onInteractionEnded: (() -> Void)?
    var onDiagnosticEvent: ((String) -> Void)?

    var isVisible: Bool {
        definitionPanel.isVisible || informationPanelIsVisible
    }

    override init() {
        definitionTextView = InteractiveInformationTextView(frame: .zero)
        definitionPanel = Self.makePanel(
            title: "",
            size: DefinitionPanelLayout.maximumSize
        )
        super.init()
        definitionTextView.onInteraction = { [weak self] in
            self?.beginInteraction()
        }
        externalBrowser.onInteractionBegan = { [weak self] in
            self?.beginInteraction()
        }
        externalBrowser.onInteractionEnded = { [weak self] in
            self?.finishInteractionAfterExternalEscape()
        }
        definitionTextView.isEditable = false
        definitionTextView.isSelectable = true
        definitionTextView.drawsBackground = false
        definitionTextView.font = .systemFont(ofSize: 13)
        definitionTextView.textContainerInset = NSSize(width: 12, height: 12)
        let scrollView = InteractiveInformationScrollView()
        scrollView.onInteraction = { [weak self] in
            self?.beginInteraction()
        }
        // Created with no size, the text view would keep a zero width and
        // lay out no text; it follows the scroll view's width and grows
        // with the definitions
        definitionTextView.minSize = .zero
        definitionTextView.maxSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        definitionTextView.isVerticallyResizable = true
        definitionTextView.isHorizontallyResizable = false
        definitionTextView.autoresizingMask = [.width]
        definitionTextView.textContainer?.widthTracksTextView = true
        scrollView.documentView = definitionTextView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        definitionPanel.contentView = scrollView
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenParametersDidChange(_:)),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
    }

    func show(
        url: URL?,
        panelTitle: String,
        definitions: [SystemDictionaryDefinition],
        definitionsPending: Bool,
        showExternalInformation: Bool,
        presentsDefinitionPanel: Bool = true,
        presentsExternalInformationPanel: Bool = true,
        beside candidateFrame: NSRect,
        avoiding avoidedFrames: [NSRect] = []
    ) -> UUID {
        let currentRequestID = UUID()
        requestID = currentRequestID
        if isInteractionActive {
            pendingPresentation = PendingPresentation(
                requestID: currentRequestID,
                url: url,
                panelTitle: panelTitle,
                definitions: definitions,
                definitionsPending: definitionsPending,
                showExternalInformation: showExternalInformation,
                presentsDefinitionPanel: presentsDefinitionPanel,
                presentsExternalInformationPanel:
                    presentsExternalInformationPanel,
                candidateFrame: candidateFrame,
                avoidedFrames: avoidedFrames
            )
            return currentRequestID
        }
        if let application = NSWorkspace.shared.frontmostApplication,
           application.processIdentifier != ProcessInfo.processInfo.processIdentifier,
           InputClientRole.resolve(
                bundleIdentifier: application.bundleIdentifier
           ) == .sourceApplication {
            returnApplicationProcessIdentifier = application.processIdentifier
        }
        present(
            requestID: currentRequestID,
            url: url,
            panelTitle: panelTitle,
            definitions: definitions,
            definitionsPending: definitionsPending,
            showExternalInformation: showExternalInformation,
            presentsDefinitionPanel: presentsDefinitionPanel,
            presentsExternalInformationPanel:
                presentsExternalInformationPanel,
            beside: candidateFrame,
            avoiding: avoidedFrames
        )
        return currentRequestID
    }

    private func present(
        requestID currentRequestID: UUID,
        url: URL?,
        panelTitle: String,
        definitions: [SystemDictionaryDefinition],
        definitionsPending: Bool,
        showExternalInformation: Bool,
        presentsDefinitionPanel: Bool,
        presentsExternalInformationPanel: Bool,
        beside candidateFrame: NSRect,
        avoiding avoidedFrames: [NSRect]
    ) {
        displayTask?.cancel()
        navigationTask?.cancel()
        requestID = currentRequestID
        presentationFrame = candidateFrame
        avoidedPanelFrames = avoidedFrames
        // The page of before is not shown again in place of the new one
        if displayedURL != url { informationAwaitsRoom = false }
        // Without a page of its own, nor does it open the page of before
        if !showExternalInformation { displayedURL = nil }
        if !definitions.isEmpty {
            setDefinitions(definitions)
        }
        if showExternalInformation, let url, displayedURL != url {
            let delay = min(Self.navigationDebounce, Self.displayDelay)
            navigationTask = Task { @MainActor [weak self] in
                if delay > 0 {
                    try? await Task.sleep(for: .milliseconds(Int(delay * 1_000)))
                }
                guard !Task.isCancelled, let self,
                      requestID == currentRequestID else { return }
                let hasRoom = positionInformationPanel(near: presentationFrame)
                if informationPanelIsVisible, !hasRoom {
                    informationPanelIsVisible = false
                }
                externalBrowser.send(browserCommand(
                    url: url,
                    title: panelTitle,
                    isVisible: informationPanelIsVisible
                ))
                onDiagnosticEvent?("externalLookup.complete")
                displayedURL = url
                displayedPanelTitle = panelTitle
            }
        }
        displayTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let self,
                  requestID == currentRequestID else { return }
            if presentsDefinitionPanel, !definitions.isEmpty {
                presentDefinitionPanel(near: presentationFrame)
            } else if definitionsPending {
                if definitionPanel.isVisible || definitionAwaitsRoom {
                    presentDefinitionPanel(near: presentationFrame)
                }
            } else {
                definitionPanel.orderOut(nil)
                definitionAwaitsRoom = false
            }
            guard showExternalInformation,
                  presentsExternalInformationPanel,
                  let url else {
                externalBrowser.hide()
                informationPanelIsVisible = false
                informationAwaitsRoom = false
                return
            }
            let hasRoom = positionInformationPanel(near: presentationFrame)
            externalBrowser.send(browserCommand(url: url, title: panelTitle, isVisible: hasRoom))
            displayedPanelTitle = panelTitle
            informationPanelIsVisible = hasRoom
            informationAwaitsRoom = !hasRoom
            if hasRoom { onDiagnosticEvent?("externalPanel.show") }
        }
    }

    private func presentDefinitionPanel(near candidateFrame: NSRect) {
        definitionAwaitsRoom = !positionDefinitionPanel(near: candidateFrame)
        if definitionAwaitsRoom {
            definitionPanel.orderOut(nil)
        } else if !definitionPanel.isVisible {
            definitionPanel.orderFrontRegardless()
            onDiagnosticEvent?("dictionaryPanel.show")
        }
    }

    private func browserCommand(url: URL, title: String, isVisible: Bool) -> ExternalBrowserCommand {
        let frame = informationPanelFrame
        return ExternalBrowserCommand(
            url: url,
            title: title,
            frameX: frame.origin.x,
            frameY: frame.origin.y,
            frameWidth: frame.width,
            frameHeight: frame.height,
            isVisible: isVisible,
            openShortcutDisplayName: nil,
            returnApplicationProcessIdentifier:
                returnApplicationProcessIdentifier
        )
    }

    /// Moves what is shown now, or waits to be, out of the way of panels
    /// that changed, without loading it again; the browser keeps a page
    /// whose URL is unchanged. It closes while no place is free
    func moveInformationPanel(
        beside candidateFrame: NSRect,
        avoiding avoidedFrames: [NSRect]
    ) {
        presentationFrame = candidateFrame
        avoidedPanelFrames = avoidedFrames
        pendingPresentation?.candidateFrame = candidateFrame
        pendingPresentation?.avoidedFrames = avoidedFrames
        // Not taken away from under the user operating it
        guard !isInteractionActive else { return }
        if definitionPanel.isVisible || definitionAwaitsRoom {
            presentDefinitionPanel(near: candidateFrame)
        }
        guard informationPanelIsVisible || informationAwaitsRoom,
              let displayedURL else { return }
        let previousFrame = informationPanelFrame
        let wasVisible = informationPanelIsVisible
        let hasRoom = positionInformationPanel(near: candidateFrame)
        informationPanelIsVisible = hasRoom
        informationAwaitsRoom = !hasRoom
        guard hasRoom != wasVisible
                || (hasRoom && informationPanelFrame != previousFrame) else { return }
        externalBrowser.send(browserCommand(
            url: displayedURL,
            title: displayedPanelTitle,
            isVisible: hasRoom
        ))
    }

    func hide() {
        if definitionPanel.isVisible {
            onDiagnosticEvent?("dictionaryPanel.hide")
        }
        if informationPanelIsVisible {
            onDiagnosticEvent?("externalPanel.hide")
        }
        displayTask?.cancel()
        displayTask = nil
        navigationTask?.cancel()
        navigationTask = nil
        requestID = UUID()
        pendingPresentation = nil
        isInteractionActive = false
        definitionPanel.orderOut(nil)
        externalBrowser.hide()
        informationPanelIsVisible = false
        definitionAwaitsRoom = false
        informationAwaitsRoom = false
        avoidedPanelFrames = []
    }

    func showDefinitions(
        _ definitions: [SystemDictionaryDefinition],
        beside candidateFrame: NSRect,
        requestID currentRequestID: UUID,
        presentsPanel: Bool = true
    ) {
        guard requestID == currentRequestID else { return }
        guard presentsPanel else { return }
        guard !definitions.isEmpty else {
            definitionPanel.orderOut(nil)
            definitionAwaitsRoom = false
            return
        }
        setDefinitions(definitions)
        // The panels may have moved while the definitions were looked up
        let candidateFrame = avoidedPanelFrames.isEmpty
            ? candidateFrame : presentationFrame
        presentDefinitionPanel(near: candidateFrame)
        if informationPanelIsVisible, let displayedURL {
            let hasRoom = positionInformationPanel(near: candidateFrame)
            informationPanelIsVisible = hasRoom
            informationAwaitsRoom = !hasRoom
            externalBrowser.send(browserCommand(
                url: displayedURL,
                title: displayedPanelTitle,
                isVisible: hasRoom
            ))
        }
    }

    private func beginInteraction() {
        guard !isInteractionActive else { return }
        isInteractionActive = true
        onDiagnosticEvent?("externalPanel.interaction.begin")
        displayTask?.cancel()
        navigationTask?.cancel()
        onInteractionBegan?()
    }

    private func endInteraction() {
        guard isInteractionActive else { return }
        isInteractionActive = false
        onDiagnosticEvent?("externalPanel.interaction.end")
        onInteractionEnded?()
        guard let pendingPresentation else { return }
        self.pendingPresentation = nil
        present(
            requestID: pendingPresentation.requestID,
            url: pendingPresentation.url,
            panelTitle: pendingPresentation.panelTitle,
            definitions: pendingPresentation.definitions,
            definitionsPending: pendingPresentation.definitionsPending,
            showExternalInformation: pendingPresentation.showExternalInformation,
            presentsDefinitionPanel:
                pendingPresentation.presentsDefinitionPanel,
            presentsExternalInformationPanel:
                pendingPresentation.presentsExternalInformationPanel,
            beside: pendingPresentation.candidateFrame,
            avoiding: pendingPresentation.avoidedFrames
        )
    }

    func finishInteraction() {
        externalBrowser.clearInteractionMarker()
        endInteraction()
    }

    private func finishInteractionAfterExternalEscape() {
        externalBrowser.clearInteractionMarker()
        pendingPresentation = nil
        isInteractionActive = false
        informationPanelIsVisible = false
        definitionAwaitsRoom = false
        informationAwaitsRoom = false
        definitionPanel.orderOut(nil)
        onInteractionEnded?()
    }

    func shouldPreserveForExternalInteraction(
        frontmostBundleIdentifier: String? = nil
    ) -> Bool {
        if externalBrowser.hasRecentInteraction() {
            beginInteraction()
        }
        if InformationPanelInteractionPolicy.shouldBeginInteraction(
            isPresentingInformation: isPresentingInformation,
            frontmostClientRole: InputClientRole.resolve(
                bundleIdentifier: frontmostBundleIdentifier
            )
        ) {
            beginInteraction()
        }
        return isInteractionActive
    }

    private var isPresentingInformation: Bool {
        definitionPanel.isVisible || informationPanelIsVisible
    }

    @discardableResult
    func openDisplayedPageInDefaultBrowser() -> Bool {
        guard let url = displayedURL,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return false }
        return NSWorkspace.shared.open(url)
    }

    private static func makePanel(title: String, size: NSSize) -> NSPanel {
        let panel = PassiveInformationPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.animationBehavior = .none
        panel.title = title
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        return panel
    }

    private func setDefinitions(_ definitions: [SystemDictionaryDefinition]) {
        definitionTextView.textStorage?.setAttributedString(
            attributedDefinitions(definitions)
        )
        measuredDefinitions = nil
        definitionLaidOutSize = nil
        definitionTextView.scrollToBeginningOfDocument(nil)
    }

    /// Measured once for the definitions and the width
    private func definitionContentSize(maximumWidth: CGFloat) -> NSSize {
        if let measuredDefinitions, measuredDefinitions.maximumWidth == maximumWidth {
            return measuredDefinitions.size
        }
        let size = DefinitionPanelLayout.contentSize(
            of: definitionTextView.attributedString(),
            inset: definitionTextView.textContainerInset,
            lineFragmentPadding: definitionTextView.textContainer?.lineFragmentPadding ?? 0,
            maximumWidth: maximumWidth
        )
        measuredDefinitions = (maximumWidth, size)
        return size
    }

    /// The screen may have become smaller or gone
    @objc
    private func screenParametersDidChange(_ notification: Notification) {
        guard definitionPanel.isVisible, !isInteractionActive else { return }
        presentDefinitionPanel(near: presentationFrame)
    }

    /// Sizes the panel to the definitions. Returns false, leaving the panel
    /// where it was, when every place would cover the input or one of the
    /// panels to avoid
    private func positionDefinitionPanel(near candidateFrame: NSRect) -> Bool {
        let visibleFrame = visibleFrame(near: candidateFrame)
        let contentSize = definitionContentSize(maximumWidth: min(
            DefinitionPanelLayout.maximumSize.width,
            visibleFrame.width
        ))
        guard let frame = DefinitionPanelLayout.frame(
            for: contentSize,
            near: candidateFrame,
            avoiding: avoidedPanelFrames,
            in: visibleFrame
        ) else { return false }
        // Nothing changes on screen while the panel stays as it is
        guard definitionPanel.frame != frame
                || definitionLaidOutSize != contentSize else { return true }
        let panelSize = frame.size
        // Resized and moved at once, without a frame in between drawn
        if definitionPanel.isVisible {
            definitionPanel.disableScreenUpdatesUntilFlush()
        }
        definitionPanel.setContentSize(panelSize)
        if let scrollView = definitionPanel.contentView as? NSScrollView {
            // Settled before the width is read, which a scroller may take
            // a part of
            scrollView.hasVerticalScroller = contentSize.height > panelSize.height
            definitionTextView.setFrameSize(NSSize(
                width: scrollView.contentSize.width,
                height: contentSize.height
            ))
        }
        definitionPanel.setFrameOrigin(frame.origin)
        definitionLaidOutSize = contentSize
        Self.logger.notice(
            "definition candidate=\(String(describing: candidateFrame), privacy: .public) panel=\(String(describing: self.definitionPanel.frame), privacy: .public) intersects=\(self.definitionPanel.frame.intersects(candidateFrame), privacy: .public)"
        )
        return true
    }

    /// As `positionDefinitionPanel(near:)`
    private func positionInformationPanel(near candidateFrame: NSRect) -> Bool {
        let visibleFrame = visibleFrame(near: candidateFrame)
        let panelSize = NSSize(
            width: min(Self.informationPanelSize.width, visibleFrame.width),
            height: min(Self.informationPanelSize.height, visibleFrame.height)
        )
        let definitionFrame = definitionPanel.isVisible
            ? definitionPanel.frame
            : nil
        let referenceFrame = definitionFrame ?? candidateFrame
        if !avoidedPanelFrames.isEmpty {
            guard let origin = BookmarkPanelLayout.freeOrigin(
                for: panelSize,
                near: referenceFrame,
                avoiding: avoidedPanelFrames
                    + [candidateFrame, definitionFrame].compactMap { $0 },
                in: visibleFrame
            ) else { return false }
            informationPanelFrame = NSRect(origin: origin, size: panelSize)
            return true
        }
        let origins = [
            NSPoint(x: referenceFrame.maxX + Self.spacing, y: referenceFrame.maxY - panelSize.height),
            NSPoint(x: referenceFrame.minX - panelSize.width - Self.spacing, y: referenceFrame.maxY - panelSize.height),
            NSPoint(x: referenceFrame.minX, y: referenceFrame.minY - panelSize.height - Self.spacing),
            NSPoint(x: referenceFrame.minX, y: referenceFrame.maxY + Self.spacing),
            NSPoint(x: candidateFrame.maxX + Self.spacing, y: candidateFrame.maxY - panelSize.height),
            NSPoint(x: candidateFrame.minX - panelSize.width - Self.spacing, y: candidateFrame.maxY - panelSize.height)
        ]
        let avoidedFrames = [candidateFrame, definitionFrame].compactMap { $0 }
        let preferredOrigin = origins.first { origin in
            let frame = NSRect(origin: origin, size: panelSize)
            return visibleFrame.contains(frame)
                && avoidedFrames.allSatisfy { !frame.intersects($0) }
        } ?? origins.max { lhs, rhs in
            visibleArea(of: NSRect(origin: lhs, size: panelSize), excluding: avoidedFrames, inside: visibleFrame)
                < visibleArea(of: NSRect(origin: rhs, size: panelSize), excluding: avoidedFrames, inside: visibleFrame)
        } ?? origins[0]
        informationPanelFrame = NSRect(
            origin: NSPoint(
                x: clamped(preferredOrigin.x, minimum: visibleFrame.minX, maximum: visibleFrame.maxX - panelSize.width),
                y: clamped(preferredOrigin.y, minimum: visibleFrame.minY, maximum: visibleFrame.maxY - panelSize.height)
            ),
            size: panelSize
        )
        Self.logger.notice(
            "external candidate=\(String(describing: candidateFrame), privacy: .public) definition=\(String(describing: definitionFrame), privacy: .public) panel=\(String(describing: self.informationPanelFrame), privacy: .public) candidateIntersects=\(self.informationPanelFrame.intersects(candidateFrame), privacy: .public) definitionIntersects=\(definitionFrame.map { self.informationPanelFrame.intersects($0) } ?? false, privacy: .public)"
        )
        return true
    }

    private func visibleArea(
        of frame: NSRect,
        excluding avoidedFrames: [NSRect],
        inside visibleFrame: NSRect
    ) -> CGFloat {
        let visible = frame.intersection(visibleFrame)
        guard !visible.isNull else { return 0 }
        let overlap = avoidedFrames.reduce(CGFloat.zero) { result, avoided in
            let intersection = visible.intersection(avoided)
            return result + (intersection.isNull ? 0 : intersection.width * intersection.height)
        }
        return visible.width * visible.height - overlap
    }

    private func visibleFrame(near candidateFrame: NSRect) -> NSRect {
        let screen = NSScreen.inputScreen(containing: candidateFrame)
        return screen?.visibleFrame ?? candidateFrame
    }

    private func clamped(_ value: CGFloat, minimum: CGFloat, maximum: CGFloat) -> CGFloat {
        min(max(value, minimum), max(minimum, maximum))
    }

    private func attributedDefinitions(
        _ definitions: [SystemDictionaryDefinition]
    ) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let sourceStyle = NSMutableParagraphStyle()
        sourceStyle.paragraphSpacing = 4
        let separatorStyle = NSMutableParagraphStyle()
        separatorStyle.paragraphSpacing = 10
        for (index, definition) in definitions.enumerated() {
            if index > 0 {
                result.append(NSAttributedString(
                    string: "\n",
                    attributes: [
                        .font: NSFont.systemFont(ofSize: 13),
                        .paragraphStyle: separatorStyle
                    ]
                ))
            }
            result.append(NSAttributedString(
                string: definition.dictionaryName + "\n",
                attributes: [
                    .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
                    .foregroundColor: NSColor.secondaryLabelColor,
                    .paragraphStyle: sourceStyle
                ]
            ))
            appendDefinitionText(definition.text, to: result)
        }
        return result
    }

    private func appendDefinitionText(
        _ text: String,
        to result: NSMutableAttributedString
    ) {
        let lines = definitionLines(from: text)
        for (index, line) in lines.enumerated() {
            let style = NSMutableParagraphStyle()
            style.lineSpacing = 3
            style.paragraphSpacing = isNumberedDefinitionLine(line) ? 7 : 4
            if isNumberedDefinitionLine(line) {
                style.firstLineHeadIndent = 0
                style.headIndent = 20
            }
            result.append(NSAttributedString(
                string: line,
                attributes: [
                    .font: NSFont.systemFont(ofSize: 13.5),
                    .foregroundColor: NSColor.textColor,
                    .paragraphStyle: style
                ]
            ))
            if index < lines.count - 1 {
                result.append(NSAttributedString(string: "\n"))
            }
        }
    }

    private func definitionLines(from text: String) -> [String] {
        var normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let itemMarker = #"(?:[①-⑳❶-❿㊀-㊉]|[（(][0-9０-９一二三四五六七八九十a-zA-Z]+[)）]|[0-9０-９]+[.．](?=[^0-9０-９])|[一二三四五六七八九十]+[、．]|[ア-ン][、．]|[●○■□◆◇▶▸※])"#
        normalized = normalized.replacingOccurrences(
            of: #"[ \t]+(?=\#(itemMarker))"#,
            with: "\n",
            options: .regularExpression
        )
        normalized = normalized.replacingOccurrences(
            of: #"(?<!\n)(?=\#(itemMarker))"#,
            with: "\n",
            options: .regularExpression
        )
        return normalized
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func isCircledNumber(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first,
              character.unicodeScalars.count == 1 else { return false }
        return (0x2460...0x2473).contains(scalar.value)
            || (0x2776...0x277F).contains(scalar.value)
    }

    private func isNumberedDefinitionLine(_ line: String) -> Bool {
        guard let first = line.first else { return false }
        if isCircledNumber(first) { return true }
        return line.range(
            of: #"^(?:[㊀-㊉]|[（(][0-9０-９一二三四五六七八九十a-zA-Z]+[)）]|[0-9０-９]+[.．]|[一二三四五六七八九十]+[、．]|[ア-ン][、．]|[●○■□◆◇▶▸※])\s*"#,
            options: .regularExpression
        ) != nil
    }
}
