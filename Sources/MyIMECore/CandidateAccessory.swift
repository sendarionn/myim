/// The mark at the right end of a candidate row, decided from what the
/// candidate is rather than from its text
public enum CandidateAccessory: Equatable, Sendable {
    case none
    /// The candidate inserts other text than it shows, marked ●
    case alternateCommit

    public static func resolve(hasDistinctCommitText: Bool) -> Self {
        hasDistinctCommitText ? .alternateCommit : .none
    }
}

/// The icon at the left of a row in the ⌥B search: a bookmark, or a page
/// found only in the browsing history. Conversion candidates have none
public enum CandidateRowIcon: Equatable, Sendable {
    case bookmark
    case history

    /// A page in both is shown as a bookmark
    public init(_ page: BrowserBookmark) {
        self = page.isBookmarked ? .bookmark : .history
    }

    public var symbolName: String {
        switch self {
        case .bookmark: "bookmark"
        case .history: "clock.arrow.circlepath"
        }
    }

    public var accessibilityDescription: String {
        switch self {
        case .bookmark: "ブックマーク"
        case .history: "閲覧履歴"
        }
    }
}
