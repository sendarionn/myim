import Foundation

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
        history: [BrowserBookmark]
    ) -> [BrowserBookmark] {
        var visits: [String: BrowserBookmark] = [:]
        for page in history where visits[page.url] == nil {
            visits[page.url] = page
        }
        // A page bookmarked in several browsers, profiles or folders is
        // listed once, as the first of them
        var bookmarkedURLs = Set<String>()
        let bookmarks = bookmarks.filter { bookmarkedURLs.insert($0.url).inserted }
        let withVisits = bookmarks.map { bookmark in
            guard let visit = visits[bookmark.url] else { return bookmark }
            return bookmark.withVisits(
                lastVisitDate: visit.lastVisitDate,
                visitCount: visit.visitCount
            )
        }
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

    static func normalized(_ value: String) -> String {
        value.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: .current
        )
    }
}
