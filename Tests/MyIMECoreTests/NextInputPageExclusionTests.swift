import Foundation
import Testing
@testable import MyIMECore

@Suite
struct NextInputPageExclusionTests {
    // MARK: Reports from the extension

    private func report(_ json: String) -> ActivePageReport? {
        ActivePageReport(message: Data(json.utf8))
    }

    @Test
    func aReportIsChecked() {
        #expect(report(#"{"type":"activePage","focused":true,"page":3,"excluded":true}"#)
            == ActivePageReport(isFocused: true, page: ActivePage(number: 3, isExcluded: true)))
        #expect(report(#"{"type":"activePage","focused":true,"page":0,"excluded":false}"#)
            == ActivePageReport(isFocused: true, page: ActivePage(number: 0, isExcluded: false)))
        #expect(report(#"{"type":"activePage","focused":false}"#)
            == ActivePageReport(isFocused: false, page: nil))
        #expect(report(#"{"type":"activePage","focused":false,"page":null,"excluded":false}"#)
            == ActivePageReport(isFocused: false, page: nil))
        for json in [
            #"{"type":"replaceBookmarks","focused":true}"#,
            #"{"type":"activePage","focused":1,"page":1,"excluded":false}"#,
            #"{"type":"activePage","focused":"true","page":1,"excluded":false}"#,
            #"{"type":"activePage","page":1,"excluded":false}"#,
            #"{"type":"activePage","focused":true,"excluded":false}"#,
            #"{"type":"activePage","focused":true,"page":1}"#,
            #"{"type":"activePage","focused":true,"page":1,"excluded":1}"#,
            #"{"type":"activePage","focused":true,"page":"1","excluded":false}"#,
            #"{"type":"activePage","focused":true,"page":1.5,"excluded":false}"#,
            #"{"type":"activePage","focused":true,"page":-1,"excluded":false}"#,
            #"{"type":"activePage","focused":true,"page":true,"excluded":false}"#,
            #"{"type":"activePage","focused":true,"page":9007199254740992,"excluded":false}"#,
            #"{"type":"activePage","focused":false,"page":1}"#,
            #"{"type":"activePage","focused":false,"excluded":true}"#,
            // An address is not taken, even beside a valid report
            #"{"type":"activePage","focused":true,"page":1,"excluded":false,"url":"https://a.example/"}"#,
            #"["activePage"]"#,
            "not json",
            #"{"type":"activePage","focused":false,"x":""# + String(repeating: "a", count: 300) + #""}"#
        ] {
            #expect(report(json) == nil, "\(json.prefix(70))")
        }
    }

    @Test
    func theHostPassesOnTheSameReport() throws {
        for passed in [
            ActivePageReport(isFocused: true, page: ActivePage(number: 7, isExcluded: true)),
            ActivePageReport(isFocused: false, page: nil)
        ] {
            #expect(ActivePageReport(message: passed.message) == passed)
        }
        #expect(String(decoding: ActivePageReport(isFocused: false, page: nil).message, as: UTF8.self)
            == #"{"focused":false,"type":"activePage"}"#)
    }

    /// The list once kept in myim's settings is removed, as the extension
    /// keeps it now
    @Test
    func theListOnceInTheSettingsIsRemoved() {
        let defaults = UserDefaults(suiteName: "NextInputPageExclusionTests-\(UUID())")!
        defaults.set(["https://docs.google.com/spreadsheets/"], forKey: "NextInputExclusionURLs")
        defaults.set(true, forKey: "NextInputPredictionEnabled")
        InputFeatureSettings(defaults: defaults).removeRetiredSettings()
        #expect(defaults.object(forKey: "NextInputExclusionURLs") == nil)
        #expect(defaults.object(forKey: "NextInputPredictionEnabled") != nil)
    }

    // MARK: The page in front

    private let chrome: Int32 = 100
    private let otherBrowser: Int32 = 200
    private let sheet = ActivePage(number: 1, isExcluded: true)
    private let doc = ActivePage(number: 2, isExcluded: false)

    @Test
    func theFocusedTabOfTheBrowserInFrontIsUsed() {
        var tracker = ActivePageTracker()
        tracker.connect(1, browserProcess: chrome, now: 0)
        tracker.receive(.init(isFocused: true, page: sheet), from: 1, now: 0.1)
        #expect(tracker.state(frontmostProcess: chrome, now: 5) == .page(sheet, connection: 1))
        // Another application in front knows nothing of it
        #expect(tracker.state(frontmostProcess: 300, now: 5) == .unknown)
        tracker.receive(.init(isFocused: true, page: doc), from: 1, now: 6)
        #expect(tracker.state(frontmostProcess: chrome, now: 6) == .page(doc, connection: 1))
    }

    @Test
    func anotherProfileDoesNotReplaceTheFocusedOne() {
        var tracker = ActivePageTracker()
        tracker.connect(1, browserProcess: chrome, now: 0)
        tracker.connect(2, browserProcess: chrome, now: 0)
        tracker.receive(.init(isFocused: true, page: sheet), from: 1, now: 1)
        // A profile without the focus tells of its own tab
        tracker.receive(.init(isFocused: false, page: doc), from: 2, now: 2)
        #expect(tracker.state(frontmostProcess: chrome, now: 2) == .page(sheet, connection: 1))
        // The focus moves to the other profile's window
        tracker.receive(.init(isFocused: false, page: nil), from: 1, now: 3)
        tracker.receive(.init(isFocused: true, page: doc), from: 2, now: 3.05)
        #expect(tracker.state(frontmostProcess: chrome, now: 3.1) == .page(doc, connection: 2))
        // Told in the other order, the one that told last has it
        tracker.receive(.init(isFocused: true, page: sheet), from: 1, now: 4)
        tracker.receive(.init(isFocused: false, page: nil), from: 2, now: 4.05)
        #expect(tracker.state(frontmostProcess: chrome, now: 4.1) == .page(sheet, connection: 1))
    }

    @Test
    func aBrowserThatHasNotToldIsWaitedForBriefly() {
        var tracker = ActivePageTracker()
        tracker.connect(1, browserProcess: chrome, now: 0)
        tracker.receive(.init(isFocused: true, page: sheet), from: 1, now: 0)
        tracker.activate(process: 300, now: 10)
        #expect(tracker.state(frontmostProcess: 300, now: 10) == .unknown)
        // Back to the browser: its earlier page is old
        tracker.activate(process: chrome, now: 20)
        #expect(tracker.state(frontmostProcess: chrome, now: 20.1) == .pending)
        // With no word, the next input follows the settings again
        #expect(tracker.state(frontmostProcess: chrome, now: 20.7) == .unknown)
        tracker.receive(.init(isFocused: true, page: sheet), from: 1, now: 21)
        #expect(tracker.state(frontmostProcess: chrome, now: 21) == .page(sheet, connection: 1))
    }

    @Test
    func aReportJustBeforeTheActivationNoticeIsKept() {
        var tracker = ActivePageTracker()
        tracker.connect(1, browserProcess: chrome, now: 0)
        tracker.receive(.init(isFocused: true, page: sheet), from: 1, now: 30)
        tracker.activate(process: chrome, now: 30.2)
        #expect(tracker.state(frontmostProcess: chrome, now: 30.3) == .page(sheet, connection: 1))
    }

    @Test
    func aWindowLosingTheFocusIsWaitedForBriefly() {
        var tracker = ActivePageTracker()
        tracker.connect(1, browserProcess: chrome, now: 0)
        tracker.receive(.init(isFocused: true, page: sheet), from: 1, now: 1)
        tracker.receive(.init(isFocused: false, page: nil), from: 1, now: 2)
        #expect(tracker.state(frontmostProcess: chrome, now: 2.1) == .pending)
        #expect(tracker.state(frontmostProcess: chrome, now: 3) == .unknown)
    }

    @Test
    func aClosedConnectionSaysNothing() {
        var tracker = ActivePageTracker()
        tracker.connect(1, browserProcess: chrome, now: 0)
        tracker.receive(.init(isFocused: true, page: sheet), from: 1, now: 1)
        tracker.disconnect(1)
        #expect(tracker.state(frontmostProcess: chrome, now: 1) == .unknown)
        // A report on a closed connection is not taken
        tracker.receive(.init(isFocused: true, page: sheet), from: 1, now: 2)
        #expect(tracker.state(frontmostProcess: chrome, now: 2) == .unknown)
    }

    @Test
    func browsersAreKeptApart() {
        var tracker = ActivePageTracker()
        tracker.connect(1, browserProcess: chrome, now: 0)
        tracker.connect(2, browserProcess: otherBrowser, now: 0)
        tracker.receive(.init(isFocused: true, page: sheet), from: 1, now: 1)
        tracker.receive(.init(isFocused: true, page: doc), from: 2, now: 2)
        #expect(tracker.state(frontmostProcess: chrome, now: 2) == .page(sheet, connection: 1))
        #expect(tracker.state(frontmostProcess: otherBrowser, now: 2) == .page(doc, connection: 2))
    }

    // MARK: Whether the next input is offered

    @Test
    func theNextInputFollowsThePage() {
        #expect(NextInputPageAvailability(state: .page(sheet, connection: 1)) == .excluded)
        #expect(NextInputPageAvailability(state: .page(doc, connection: 1)) == .available)
        #expect(NextInputPageAvailability(state: .page(nil, connection: 1)) == .available)
        #expect(NextInputPageAvailability(state: .unknown) == .available)
        #expect(NextInputPageAvailability(state: .pending) == .pending)
    }
}
