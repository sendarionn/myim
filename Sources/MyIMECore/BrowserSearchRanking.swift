import Foundation

/// Orders the pages found: how well the search text matches, then whether
/// the page is bookmarked, then how recently and often it was visited.
/// Bookmarks and history are ranked each on their own by the same rules.
/// Visits count for less as they age, so many old visits do not keep a
/// page above the ones visited lately
public enum BrowserSearchRanking {
    /// A page with its searched texts folded once, not on every key
    public struct Indexed: Equatable, Sendable {
        public let page: BrowserBookmark
        let order: Int
        let title: Field
        let url: Field
        let host: Field
        let folder: Field
        let profile: Field
    }

    /// A folded text, and its bytes in the canonical composed form. Text
    /// that matches as characters also matches as these bytes, so a page
    /// whose bytes do not match is passed over without comparing the
    /// characters; the characters still decide every match, as before
    struct Field: Equatable, Sendable {
        let text: String
        let bytes: [UInt8]

        init(_ value: String) {
            self.init(folded: normalized(value))
        }

        /// A text folded already, such as a search text
        init(folded text: String) {
            self.text = text
            // ASCII, as most addresses are, is in the composed form already
            let utf8 = Array(text.utf8)
            bytes = utf8.allSatisfy { $0 < 0x80 }
                ? utf8
                : Array(text.precomposedStringWithCanonicalMapping.utf8)
        }

        func equals(_ query: Field) -> Bool {
            bytes == query.bytes && text == query.text
        }

        func hasPrefix(_ query: Field) -> Bool {
            bytes.starts(with: query.bytes) && text.hasPrefix(query.text)
        }

        func contains(_ query: Field) -> Bool {
            Self.containsBytes(bytes, query.bytes) && text.contains(query.text)
        }

        private static func containsBytes(_ bytes: [UInt8], _ query: [UInt8]) -> Bool {
            guard !query.isEmpty else { return true }
            guard bytes.count >= query.count else { return false }
            return bytes.withUnsafeBytes { haystack in
                query.withUnsafeBytes { needle in
                    memmem(
                        haystack.baseAddress, haystack.count,
                        needle.baseAddress, needle.count
                    ) != nil
                }
            }
        }
    }

    public static func index(_ pages: [BrowserBookmark]) -> [Indexed] {
        // Folders and profiles repeat across pages, so each is folded once
        var shared: [String: Field] = [:]
        func sharedField(_ value: String) -> Field {
            if let field = shared[value] { return field }
            let field = Field(value)
            shared[value] = field
            return field
        }
        return pages.enumerated().map { order, page in
            Indexed(
                page: page,
                order: order,
                title: Field(page.title),
                url: Field(page.url),
                host: sharedField(page.host),
                folder: sharedField(page.folderPath),
                profile: sharedField(page.profile)
            )
        }
    }

    /// The bookmarked pages with what the history knows of their visits,
    /// which counts for their order. A page bookmarked in several browsers,
    /// profiles or folders is listed once, as the first of them
    public static func bookmarkPages(
        _ bookmarks: [BrowserBookmark],
        visitedIn history: [BrowserBookmark]
    ) -> [BrowserBookmark] {
        var visits: [String: BrowserBookmark] = [:]
        for page in history where visits[page.url] == nil {
            visits[page.url] = page
        }
        var bookmarkedURLs = Set<String>()
        return bookmarks.filter { bookmarkedURLs.insert($0.url).inserted }.map { bookmark in
            guard let visit = visits[bookmark.url] else { return bookmark }
            return bookmark.withVisits(
                lastVisitDate: visit.lastVisitDate,
                visitCount: visit.visitCount
            )
        }
    }

    /// The visited pages, bookmarked or not, each listed once
    public static func historyPages(_ history: [BrowserBookmark]) -> [BrowserBookmark] {
        var visitedURLs = Set<String>()
        return history.filter { visitedURLs.insert($0.url).inserted }
    }

    /// How well a folded search text matches, higher first; nil when it
    /// does not match at all
    public static func matchScore(_ page: Indexed, query: String) -> Int? {
        matchScore(page, query: Field(folded: query))
    }

    static func matchScore(_ page: Indexed, query: Field) -> Int? {
        guard !query.text.isEmpty else { return 0 }
        if page.title.equals(query) || page.host.equals(query) || page.url.equals(query) {
            return 6
        }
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

    static let bestMatchScore = 6

    /// Visits weighted by how recent the last one was
    public static func recency(_ page: BrowserBookmark, now: Date) -> Double {
        guard let lastVisit = page.lastVisitDate else { return 0 }
        let ageDays = max(now.timeIntervalSince(lastVisit), 0) / 86_400
        return (1 + log(1 + Double(max(page.visitCount, 0)))) / (1 + ageDays / 14)
    }

    /// Every page's recency, in the order of the index
    public static func recencies(_ pages: [Indexed], now: Date) -> [Double] {
        pages.map { recency($0.page, now: now) }
    }

    /// The distinct folded search texts; the order does not change what
    /// is found, so the same texts in any order are the same search
    public static func normalizedQueries(_ searches: [String]) -> [String] {
        Array(Set(searches.map(normalized))).sorted()
    }

    /// The pages matching any of the search texts, best first; ties keep
    /// the order they were given in
    public static func rank(
        _ pages: [Indexed],
        searches: [String],
        now: Date
    ) -> [BrowserBookmark] {
        rank(
            pages,
            normalizedQueries: normalizedQueries(searches),
            recencies: recencies(pages, now: now)
        ) ?? []
    }

    /// The same ranking with the texts folded and the recencies counted
    /// beforehand; nil once `isCancelled` tells the search is no longer
    /// wanted
    public static func rank(
        _ pages: [Indexed],
        normalizedQueries: [String],
        recencies: [Double],
        isCancelled: () -> Bool = { false }
    ) -> [BrowserBookmark]? {
        let queries = normalizedQueries.map { Field(folded: $0) }
        // Positions and scores only, so sorting moves no page
        var found: [(position: Int, score: Int)] = []
        for (position, page) in pages.enumerated() {
            if position & 511 == 0, isCancelled() { return nil }
            var best: Int?
            for query in queries {
                guard let score = matchScore(page, query: query) else { continue }
                if score > (best ?? -1) { best = score }
                if score == bestMatchScore { break }
            }
            if let best { found.append((position, best)) }
        }
        if isCancelled() { return nil }
        let bookmarked = pages.map(\.page.isBookmarked)
        let orders = pages.map(\.order)
        let pageRecencies = orders.map { recencies[$0] }
        found.sort { left, right in
            if left.score != right.score { return left.score > right.score }
            let leftBookmarked = bookmarked[left.position]
            if leftBookmarked != bookmarked[right.position] { return leftBookmarked }
            let leftRecency = pageRecencies[left.position]
            let rightRecency = pageRecencies[right.position]
            if leftRecency != rightRecency { return leftRecency > rightRecency }
            return orders[left.position] < orders[right.position]
        }
        return found.map { pages[$0.position].page }
    }

    static func normalized(_ value: String) -> String {
        value.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: .current
        )
    }
}
