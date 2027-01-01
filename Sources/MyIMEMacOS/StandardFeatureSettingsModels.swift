import Foundation
import MyIMECore

/// The formats of dates, times and eras, and the separators of ranges. What
/// is typed is saved as soon as the scripts can use it; until then the last
/// usable one stays in effect
final class DateTimeFormatSettingsModel: ObservableObject {
    typealias Kind = StandardFeatureSettings.FormatKind

    struct Row: Identifiable, Equatable {
        let id = UUID()
        var draft: String
        /// Nil for one added and not usable yet
        var saved: String?
        var example: String?
        var error: String?
    }

    @Published private(set) var rows: [Kind: [Row]] = [:]
    /// Those the scripts gave no answer for
    @Published private(set) var unavailableKinds: Set<Kind> = []

    private let client: JavaScriptExtensionClient
    private let settings = StandardFeatureSettings()
    /// As the scripts define them
    private var defaultFormats: [Kind: [String]] = [:]
    private var checks: [UUID: Task<Void, Never>] = [:]
    private var refreshTask: Task<Void, Never>?

    init(client: JavaScriptExtensionClient) {
        self.client = client
    }

    /// Reads the kinds one after another, as the scripts answer in turn
    func refresh() {
        refreshTask?.cancel()
        refreshTask = Task { @MainActor [weak self] in
            for kind in Kind.allCases {
                guard !Task.isCancelled, let self else { return }
                await self.load(kind)
            }
        }
    }

    @MainActor
    private func load(_ kind: Kind) async {
        if kind.isFormer {
            defaultFormats[kind] = []
            guard !savedFormats(kind).isEmpty else {
                if rows[kind]?.isEmpty == false { rows[kind] = [] }
                unavailableKinds.remove(kind)
                return
            }
        }
        if defaultFormats[kind] == nil {
            guard let defaults = await client.formatPreviews(of: kind),
                  !defaults.isEmpty else {
                unavailableKinds.insert(kind)
                return
            }
            defaultFormats[kind] = defaults.map(\.format)
        }
        let formats = savedFormats(kind)
        guard let previews = await client.formatPreviews(
            of: kind,
            formats: formats
        ) else {
            if rows[kind] == nil { unavailableKinds.insert(kind) }
            return
        }
        // Changed while the examples were made; the change shows its own
        guard formats == savedFormats(kind) else { return }
        unavailableKinds.remove(kind)
        let examples = Dictionary(
            previews.map { ($0.format, $0.example) },
            uniquingKeysWith: { first, _ in first }
        )
        var updated = rows[kind] ?? []
        if updated.compactMap(\.saved) != formats {
            updated = formats.map { Row(draft: $0, saved: $0) }
        }
        for index in updated.indices
        where updated[index].draft == updated[index].saved {
            updated[index].example = examples[updated[index].draft]
            updated[index].error = updated[index].example == nil
                ? "無効な書式"
                : nil
        }
        if rows[kind] != updated { rows[kind] = updated }
    }

    func isCustomized(_ kind: Kind) -> Bool {
        settings.formats(kind) != nil
    }

    func canAdd(_ kind: Kind) -> Bool {
        guard let rows = rows[kind] else { return false }
        return rows.count < StandardFeatureSettings.maximumFormatCount
    }

    /// One format always stays, as there would be nothing to choose from
    func canDelete(_ row: Row, of kind: Kind) -> Bool {
        kind.isFormer || row.saved == nil
            || (rows[kind] ?? []).filter { $0.saved != nil }.count > 1
    }

    /// The row to type the new format in
    func add(to kind: Kind) -> UUID? {
        guard canAdd(kind) else { return nil }
        if let empty = rows[kind]?.first(where: {
            $0.saved == nil && $0.draft.isEmpty
        }) {
            return empty.id
        }
        let row = Row(draft: "")
        rows[kind]?.append(row)
        return row.id
    }

    func delete(_ row: Row, of kind: Kind) {
        checks.removeValue(forKey: row.id)?.cancel()
        rows[kind]?.removeAll { $0.id == row.id }
        if row.saved != nil { save(kind) }
    }

    func reset(_ kind: Kind) {
        for row in rows[kind] ?? [] {
            checks.removeValue(forKey: row.id)?.cancel()
        }
        settings.setFormats(nil, for: kind)
        rows[kind] = []
        refresh()
    }

    func edit(_ id: UUID, of kind: Kind, to draft: String) {
        guard let index = index(of: id, in: kind),
              rows[kind]?[index].draft != draft else { return }
        checks.removeValue(forKey: id)?.cancel()
        rows[kind]?[index].draft = draft
        rows[kind]?[index].example = nil
        // The spaces around a separator are part of it
        let format = kind == .separator
            ? draft
            : draft.trimmingCharacters(in: .whitespacesAndNewlines)
        rows[kind]?[index].error = localError(format, of: id, in: kind)
        guard rows[kind]?[index].error == nil else { return }
        checks[id] = Task { @MainActor [weak self] in
            guard let client = self?.client else { return }
            let previews = await client.formatPreviews(of: kind, formats: [format])
            guard !Task.isCancelled, let self,
                  let index = self.index(of: id, in: kind),
                  self.rows[kind]?[index].draft == draft else { return }
            let example = previews?.first { $0.format == format }?.example
            let error = previews == nil
                ? "確認失敗"
                : example == nil
                    ? "無効な書式"
                    : self.localError(format, of: id, in: kind)
            self.rows[kind]?[index].example = error == nil ? example : nil
            self.rows[kind]?[index].error = error
            guard error == nil else { return }
            self.rows[kind]?[index].saved = format
            self.save(kind)
        }
    }

    private func localError(
        _ format: String,
        of id: UUID,
        in kind: Kind
    ) -> String? {
        if format.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "未入力"
        }
        if format.count > StandardFeatureSettings.maximumFormatLength {
            return "\(StandardFeatureSettings.maximumFormatLength)文字以内"
        }
        let isRepeated = (rows[kind] ?? []).contains {
            $0.id != id && $0.saved == format
        }
        return isRepeated ? "重複" : nil
    }

    private func index(of id: UUID, in kind: Kind) -> Int? {
        rows[kind]?.firstIndex { $0.id == id }
    }

    private func savedFormats(_ kind: Kind) -> [String] {
        settings.formats(kind) ?? defaultFormats[kind] ?? []
    }

    private func save(_ kind: Kind) {
        let formats = (rows[kind] ?? []).compactMap(\.saved)
        settings.setFormats(
            formats == defaultFormats[kind] ? nil : formats,
            for: kind
        )
    }
}

/// The page searched by a standard feature
final class SearchDestinationSettingsModel: ObservableObject {
    typealias Destination = StandardFeatureSettings.SearchDestination

    enum Choice: Hashable {
        case standard
        case custom
        case unused
    }

    let destination: Destination
    @Published private(set) var choice = Choice.standard
    @Published var draft = ""
    @Published private(set) var error: String?

    private let settings = StandardFeatureSettings()
    /// The URL in effect as last read, to tell a change made elsewhere
    private var loadedURL: String?

    init(destination: Destination) {
        self.destination = destination
    }

    /// Only the panel looks something up without being asked to
    var choices: [Choice] {
        destination == .externalInformation
            ? [.standard, .custom, .unused]
            : [.standard, .custom]
    }

    func refresh() {
        let url = JavaScriptExtensionConfiguration.url(of: destination)
        if loadedURL != url {
            loadedURL = url
            draft = url
            error = nil
        }
        let updated: Choice
        if destination == .externalInformation,
           !JavaScriptExtensionConfiguration.usesExternalInformation {
            updated = .unused
        } else if url != JavaScriptExtensionConfiguration
            .bundledURL(of: destination) {
            updated = .custom
        } else {
            // Chosen to be typed, before another URL is
            updated = choice == .custom ? .custom : .standard
        }
        if choice != updated { choice = updated }
    }

    func choose(_ choice: Choice) {
        guard choice != self.choice else { return }
        // What was typed is kept for when the page is used again
        if choice == .unused { commit() }
        if destination == .externalInformation {
            JavaScriptExtensionConfiguration.usesExternalInformation =
                choice != .unused
        }
        if choice == .standard {
            // Saved while a script in the user's folder, even one left out of
            // use, could define another one or be carried over
            settings.setURL(
                JavaScriptExtensionConfiguration.hasUserScript(of: destination)
                    ? JavaScriptExtensionConfiguration.bundledURL(of: destination)
                    : nil,
                for: destination
            )
            loadedURL = nil
        }
        self.choice = choice
        refresh()
    }

    /// Saves the URL typed when a page can be made from it, which is only
    /// checked as text; otherwise the one in effect stays
    func commit() {
        guard choice == .custom else { return }
        let url = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        error = Self.error(in: url)
        guard error == nil, url != loadedURL else { return }
        settings.setURL(url, for: destination)
        refresh()
    }

    private static func error(in url: String) -> String? {
        guard url.contains("%s") else { return "%sなし" }
        return SearchURLTemplate.isUsable(
            url.replacingOccurrences(of: "{project}", with: "")
        ) ? nil : "無効なURL"
    }
}
