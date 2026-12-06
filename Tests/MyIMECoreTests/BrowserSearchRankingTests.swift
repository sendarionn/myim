import Foundation
import Testing
@testable import MyIMECore

/// The ranking passes over pages by their bytes first; what it finds and
/// the order are the same as comparing the folded texts alone
@Suite
struct BrowserSearchRankingTests {
    /// The ranking as it was, comparing only the folded texts
    private func reference(_ pages: [BrowserBookmark], _ searches: [String], now: Date) -> [BrowserBookmark] {
        let fold = BrowserSearchRanking.normalized
        let queries = Set(searches.map(fold))
        func score(_ page: BrowserBookmark, _ query: String) -> Int? {
            guard !query.isEmpty else { return 0 }
            let title = fold(page.title), host = fold(page.host), url = fold(page.url)
            if title == query || host == query || url == query { return 6 }
            if title.hasPrefix(query) { return 5 }
            if host.hasPrefix(query) { return 4 }
            if title.contains(query) { return 3 }
            if host.contains(query) { return 2 }
            if url.contains(query) || fold(page.folderPath).contains(query)
                || fold(page.profile).contains(query) { return 1 }
            return nil
        }
        return pages.enumerated().compactMap { order, page -> (Int, BrowserBookmark, Int, Double)? in
            guard let best = queries.compactMap({ score(page, $0) }).max() else { return nil }
            return (order, page, best, BrowserSearchRanking.recency(page, now: now))
        }
        .sorted {
            if $0.2 != $1.2 { return $0.2 > $1.2 }
            if $0.1.isBookmarked != $1.1.isBookmarked { return $0.1.isBookmarked }
            if $0.3 != $1.3 { return $0.3 > $1.3 }
            return $0.0 < $1.0
        }
        .map(\.1)
    }

    @Test
    func findsAndOrdersAsComparingTheTextsAlone() {
        let now = Date(timeIntervalSince1970: 10_000_000)
        let titles = [
            "Café", "Cafe\u{301} au lait", "cafe", "ガイド", "カ\u{3099}イド", "ｶﾞｲﾄﾞ", "ＡＢＣ news",
            "abc", "e\u{301}", "é", "Straße", "STRASSE", "한국어", "한국", "👨‍👩‍👧 family", "👨 man",
            "構造計画", "構造", "計画書", "Swift", "swift.org", ""
        ]
        let pages = titles.enumerated().map { offset, title in
            BrowserBookmark(
                title: title,
                url: "https://\(offset % 3 == 0 ? "www." : "")site\(offset % 5).example/\(offset)",
                folderPath: offset % 2 == 0 ? "Folder é" : "",
                profile: "Default",
                isBookmarked: offset % 4 == 0,
                lastVisitDate: now.addingTimeInterval(-Double(offset) * 40_000),
                visitCount: offset % 7
            )
        }
        let index = BrowserSearchRanking.index(pages)
        let searches: [[String]] = [
            [""], ["c"], ["cafe"], ["café"], ["cafe\u{301}"], ["e"], ["\u{301}"], ["ガ"], ["カ"],
            ["ｶﾞ"], ["abc"], ["ＡＢＣ"], ["strasse"], ["ß"], ["한"], ["👨"], ["👨‍👩‍👧"],
            ["構造", "こうぞう"], ["k", "計"], ["site1"], ["site1.example"], ["https://site1.example/1"],
            ["swift"], ["folder"], ["default"], ["/"]
        ]
        for search in searches {
            #expect(
                BrowserSearchRanking.rank(index, searches: search, now: now)
                    == reference(pages, search, now: now),
                "\(search)"
            )
        }
    }
}
