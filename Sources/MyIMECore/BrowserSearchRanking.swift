import Foundation

/// What the ⌥B search lists: bookmarks and browsing history together, or
/// either alone. ⌥B pressed while searching moves to the next one
public enum BrowserSearchScope: CaseIterable, Equatable, Sendable {
    case all
    case bookmarks
    case history

    public var label: String {
        switch self {
        case .all: "すべて"
        case .bookmarks: "ブックマーク"
        case .history: "閲覧履歴"
        }
    }

    public var next: Self {
        switch self {
        case .all: .bookmarks
        case .bookmarks: .history
        case .history: .all
        }
    }
}

/// Orders the pages found: how well the search text matches, then whether
/// the page is bookmarked, then how recently and often it was visited.
/// Visits count for less as they age, so many old visits do not keep a
/// page above the ones visited lately
public enum BrowserSearchRanking {
    /// A page with its searched texts folded once, not on every key
    public struct Indexed: Equatable, Sendable {
        public let page: BrowserBookmark
        let order: Int
        let title: String
        let url: String
        let host: String
        let folder: String
        let profile: String
    }

    public static func index(_ pages: [BrowserBookmark]) -> [Indexed] {
        pages.enumerated().map { order, page in
            Indexed(
                page: page,
                order: order,
                title: normalized(page.title),
                url: normalized(page.url),
                host: normalized(page.host),
                folder: normalized(page.folderPath),
                profile: normalized(page.profile)
            )
        }
    }

    /// Bookmarks with their pages' visits, then the history's other pages
    public static func merge(
        bookmarks: [BrowserBookmark],
        history: [BrowserBookmark],
        includesHistoryOnlyPages: Bool
    ) -> [BrowserBookmark] {
        var visits: [String: BrowserBookmark] = [:]
        for page in history where visits[page.url] == nil {
            visits[page.url] = page
        }
        let bookmarkedURLs = Set(bookmarks.map(\.url))
        let withVisits = bookmarks.map { bookmark in
            guard let visit = visits[bookmark.url] else { return bookmark }
            return bookmark.withVisits(
                lastVisitDate: visit.lastVisitDate,
                visitCount: visit.visitCount
            )
        }
        guard includesHistoryOnlyPages else { return withVisits }
        return withVisits + history.filter { !bookmarkedURLs.contains($0.url) }
    }

    /// How well a folded search text matches, higher first; nil when it
    /// does not match at all
    public static func matchScore(_ page: Indexed, query: String) -> Int? {
        guard !query.isEmpty else { return 0 }
        if page.title == query || page.host == query || page.url == query { return 6 }
        if page.title.hasPrefix(query) { return 5 }
        if page.host.hasPrefix(query) { return 4 }
        if page.title.contains(query) { return 3 }
        if page.host.contains(query) { return 2 }
        if page.url.contains(query) || page.folder.contains(query)
            || page.profile.contains(query) {
            return 1
        }
        return nil
    }

    /// Visits weighted by how recent the last one was
    public static func recency(_ page: BrowserBookmark, now: Date) -> Double {
        guard let lastVisit = page.lastVisitDate else { return 0 }
        let ageDays = max(now.timeIntervalSince(lastVisit), 0) / 86_400
        return (1 + log(1 + Double(max(page.visitCount, 0)))) / (1 + ageDays / 14)
    }

    /// The pages matching any of the search texts, best first; ties keep
    /// the order they were given in
    public static func rank(
        _ pages: [Indexed],
        searches: [String],
        now: Date
    ) -> [BrowserBookmark] {
        let queries = Array(Set(searches.map(normalized)))
        return pages.compactMap { page -> (Indexed, Int, Double)? in
            let score = queries.compactMap { matchScore(page, query: $0) }.max()
            guard let score else { return nil }
            return (page, score, recency(page.page, now: now))
        }
        .sorted { left, right in
            if left.1 != right.1 { return left.1 > right.1 }
            if left.0.page.isBookmarked != right.0.page.isBookmarked {
                return left.0.page.isBookmarked
            }
            if left.2 != right.2 { return left.2 > right.2 }
            return left.0.order < right.0.order
        }
        .map(\.0.page)
    }

    /// One row of the list: the title, the host, and the last visit
    public static func rowText(
        _ page: BrowserBookmark,
        now: Date,
        calendar: Calendar = .current
    ) -> String {
        var parts = [page.title.isEmpty ? page.url : page.title]
        if !page.title.isEmpty, !page.host.isEmpty {
            parts.append(page.host)
        }
        var text = parts.joined(separator: " — ")
        if let lastVisit = page.lastVisitDate {
            text += " · " + visitText(lastVisit, now: now, calendar: calendar)
        }
        return text
    }

    /// The time for a visit today, the day for one this year, and the full
    /// date for an older one
    static func visitText(_ date: Date, now: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let year = parts.year ?? 0
        let month = parts.month ?? 0
        let day = parts.day ?? 0
        if calendar.isDate(date, inSameDayAs: now) {
            return String(format: "%d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        }
        if year == calendar.component(.year, from: now) {
            return "\(month)/\(day)"
        }
        return "\(year)/\(month)/\(day)"
    }

    static func normalized(_ value: String) -> String {
        value.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: .current
        )
    }
}
