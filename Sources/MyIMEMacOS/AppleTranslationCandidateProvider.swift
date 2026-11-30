import AppKit
import SwiftUI
import os

#if canImport(Translation)
import Translation

private final class TranslationHostPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@available(macOS 15.0, *)
@MainActor
final class AppleTranslationCandidateProvider {
    private static let logger = Logger(subsystem: "com.sendarionn.myim", category: "translation")
    private let panel: TranslationHostPanel
    private let host: NSHostingController<AnyView>
    private var pendingCompletion: ((String?) -> Void)?

    static func availability(from source: String, to target: String) async
        -> LanguageAvailability.Status {
        await LanguageAvailability().status(
            from: Locale.Language(identifier: source),
            to: Locale.Language(identifier: target)
        )
    }

    init() {
        host = NSHostingController(rootView: AnyView(EmptyView()))
        panel = TranslationHostPanel(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 360, height: 100),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        panel.animationBehavior = .none
        panel.contentViewController = host
        panel.alphaValue = 0
        panel.ignoresMouseEvents = true
    }

    /// `text` from the language `sourceIdentifier` into `targetIdentifier`;
    /// nil for a pair macOS does not translate
    func translate(
        _ text: String,
        sourceIdentifier: String,
        targetIdentifier: String
    ) async -> String? {
        let sourceLanguage = Locale.Language(identifier: sourceIdentifier)
        let targetLanguage = Locale.Language(identifier: targetIdentifier)
        guard !Task.isCancelled else { return nil }
        if #available(macOS 26.0, *) {
            let session = TranslationSession(
                installedSource: sourceLanguage,
                target: targetLanguage
            )
            do {
                let response = try await session.translate(text)
                return response.targetText
            } catch {
                Self.logFailure(error, from: sourceIdentifier, to: targetIdentifier)
                return nil
            }
        }

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                finishPendingTranslation(with: nil)
                pendingCompletion = { result in
                    continuation.resume(returning: result)
                }
                host.rootView = AnyView(
                    AppleTranslationRequestView(
                        text: text,
                        sourceLanguage: sourceLanguage,
                        targetLanguage: targetLanguage
                    ) { [weak self] result in
                        switch result {
                        case .success(let translated):
                            self?.finishPendingTranslation(with: translated)
                        case .failure(let error):
                            Self.logFailure(error, from: sourceIdentifier, to: targetIdentifier)
                            self?.finishPendingTranslation(with: nil)
                        }
                    }
                )
                panel.alphaValue = 0
                panel.ignoresMouseEvents = true
                panel.orderFrontRegardless()
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.finishPendingTranslation(with: nil)
            }
        }
    }

    private static func logFailure(_ error: Error, from source: String, to target: String) {
        let failure = error as NSError
        logger.error("requestFailed from=\(source, privacy: .public) to=\(target, privacy: .public) domain=\(failure.domain, privacy: .public) code=\(failure.code)")
    }

    private func finishPendingTranslation(with result: String?) {
        panel.orderOut(nil)
        panel.alphaValue = 0
        panel.ignoresMouseEvents = true
        panel.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        let completion = pendingCompletion
        pendingCompletion = nil
        completion?(result)
    }
}

@available(macOS 15.0, *)
private struct AppleTranslationRequestView: View {
    let text: String
    let sourceLanguage: Locale.Language
    let targetLanguage: Locale.Language
    let completion: (Result<String, Error>) -> Void
    @State private var completed = false

    var body: some View {
        EmptyView()
            .translationTask(
                source: sourceLanguage,
                target: targetLanguage
            ) { session in
                guard !completed else { return }
                do {
                    guard await LanguageAvailability().status(
                        from: sourceLanguage, to: targetLanguage
                    ) == .installed, !Task.isCancelled else {
                        completion(.failure(CancellationError()))
                        return
                    }
                    let translated = try await session.translate(text)
                    completed = true
                    completion(.success(translated.targetText))
                } catch {
                    completed = true
                    completion(.failure(error))
                }
            }
    }
}

@available(macOS 15.0, *)
struct TranslationLanguagePreparationView: View {
    let firstLanguage: String
    let languages: [String]
    let close: () -> Void
    @State var language: String
    @State private var reversed = false
    @State private var status: LanguageAvailability.Status?
    @State private var configuration: TranslationSession.Configuration?
    @State private var message: String?

    private var source: String { reversed ? language : firstLanguage }
    private var target: String { reversed ? firstLanguage : language }
    private var pair: String { "\(source)>\(target)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("言語", selection: $language) {
                ForEach(languages, id: \.self) { identifier in
                    Text(name(identifier)).tag(identifier)
                }
            }
            Picker("方向", selection: $reversed) {
                Text("\(name(firstLanguage)) → \(name(language))").tag(false)
                Text("\(name(language)) → \(name(firstLanguage))").tag(true)
            }
            Text(message ?? statusText)
            HStack {
                Button("閉じる", action: close)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("ダウンロード") {
                    message = nil
                    configuration = .init(
                        source: Locale.Language(identifier: source),
                        target: Locale.Language(identifier: target)
                    )
                }
                .disabled(status != .supported || configuration != nil)
            }
        }
        .padding(20)
        .frame(width: 360)
        .disabled(configuration != nil)
        .task(id: pair) {
            status = nil
            message = nil
            await refreshStatus()
        }
        .translationTask(configuration) { session in
            do {
                try await session.prepareTranslation()
                await refreshStatus()
                if status == .supported {
                    message = "言語データを準備中"
                }
            } catch {
                message = "言語データを準備できませんでした"
            }
            configuration = nil
        }
    }

    private var statusText: String {
        switch status {
        case .installed: "利用可能"
        case .supported: "言語データが必要"
        case .unsupported: "非対応の言語ペア"
        default: "確認中"
        }
    }

    private func refreshStatus() async {
        let result = await AppleTranslationCandidateProvider.availability(
            from: source, to: target
        )
        guard !Task.isCancelled else { return }
        status = result
    }

    private func name(_ identifier: String) -> String {
        Locale.current.localizedString(forLanguageCode: identifier) ?? identifier
    }
}
#endif
