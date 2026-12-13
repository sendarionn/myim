import Foundation
import Testing
@testable import MyIMECore

@Suite
struct NextInputPageExclusionTests {
    private func address(_ text: String) -> WebPageAddress {
        WebPageAddress(string: text)!
    }

    private func list(_ texts: String...) -> NextInputExclusionList {
        NextInputExclusionList(strings: texts)
    }

    // MARK: Registered addresses

    @Test
    func theQueryAndFragmentAreLeftOut() {
        #expect(address("https://docs.google.com/spreadsheets/d/abc123/edit?gid=0#gid=0").string
            == "https://docs.google.com/spreadsheets/d/abc123/edit")
        #expect(address("HTTPS://Docs.Google.COM/spreadsheets/").string
            == "https://docs.google.com/spreadsheets/")
        #expect(address("https://example.com").string == "https://example.com/")
        #expect(address("https://user:secret@example.com/a").string == "https://example.com/a")
    }

    @Test
    func theDefaultPortIsTheSameAsNone() {
        #expect(address("https://example.com:443/a") == address("https://example.com/a"))
        #expect(address("http://example.com:8080/a").string == "http://example.com:8080/a")
        #expect(address("http://example.com:8080/a") != address("http://example.com/a"))
    }

    @Test
    func onlyHTTPAndHTTPSAddressesAreTaken() {
        for text in [
            "", "docs.google.com/spreadsheets/", "ftp://example.com/",
            "chrome://settings", "about:blank", "file:///Users/a",
            "javascript:alert(1)", "https://", "https:///path",
            "https://exa mple.com/", "https://example.com:0/", "https://example.com:70000/",
            "https://日本.jp/", "https://a..b/", "https://example.com/a\nb"
        ] {
            #expect(WebPageAddress(string: text) == nil, "\(text)")
        }
        #expect(WebPageAddress(string: "  https://example.com/a  ") != nil)
        #expect(WebPageAddress(string: "http://[::1]:8080/") != nil)
        #expect(WebPageAddress(string: "https://" + String(repeating: "a", count: 5000)) == nil)
    }

    // MARK: Which pages are covered

    @Test
    func allSpreadsheetsOrOneOfThem() {
        let all = list("https://docs.google.com/spreadsheets/")
        #expect(all.excludes(address("https://docs.google.com/spreadsheets/d/abc123/edit#gid=0")))
        #expect(all.excludes(address("https://docs.google.com/spreadsheets/u/0/")))
        #expect(all.excludes(address("https://docs.google.com/spreadsheets")))
        #expect(!all.excludes(address("https://docs.google.com/document/d/abc123/edit")))

        let one = list("https://docs.google.com/spreadsheets/d/abc123/")
        #expect(one.excludes(address("https://docs.google.com/spreadsheets/d/abc123/edit?gid=1")))
        #expect(!one.excludes(address("https://docs.google.com/spreadsheets/d/abc1234/edit")))
        #expect(!one.excludes(address("https://docs.google.com/spreadsheets/d/xyz/edit")))
    }

    @Test
    func aPathEndsOnlyAtASlash() {
        let exclusions = list("https://example.com/app")
        #expect(exclusions.excludes(address("https://example.com/app")))
        #expect(exclusions.excludes(address("https://example.com/app/sheet")))
        #expect(!exclusions.excludes(address("https://example.com/application")))
        #expect(!exclusions.excludes(address("https://example.com/ap")))
        // The path keeps its case
        #expect(!exclusions.excludes(address("https://example.com/App")))
    }

    @Test
    func otherHostsSchemesAndPortsAreNotCovered() {
        let exclusions = list("https://docs.google.com/spreadsheets/")
        #expect(!exclusions.excludes(address("https://docs.google.com.evil.example/spreadsheets/")))
        #expect(!exclusions.excludes(address("https://evil.example/docs.google.com/spreadsheets/")))
        #expect(!exclusions.excludes(address("https://sub.docs.google.com/spreadsheets/")))
        #expect(!exclusions.excludes(address("http://docs.google.com/spreadsheets/")))
        #expect(!exclusions.excludes(address("https://docs.google.com:8443/spreadsheets/")))
        #expect(!exclusions.excludes(address("https://evil.example/?u=https://docs.google.com/spreadsheets/")))
    }

    @Test
    func aWholeSiteIsCoveredByItsRoot() {
        let exclusions = list("https://example.com/")
        #expect(exclusions.excludes(address("https://example.com/")))
        #expect(exclusions.excludes(address("https://example.com/a/b")))
        #expect(!exclusions.excludes(address("https://www.example.com/")))
    }

    @Test
    func anEmptyListCoversNothing() {
        #expect(!NextInputExclusionList(strings: []).excludes(address("https://example.com/")))
        // An entry that no longer reads as an address is left out
        #expect(NextInputExclusionList(strings: ["not a url", "https://a.example/"]).strings
            == ["https://a.example/"])
        #expect(NextInputExclusionList(strings: ["https://a.example/x?q", "https://a.example/x"]).strings
            == ["https://a.example/x"])
    }

    @Test
    func theListIsKept() {
        let defaults = UserDefaults(suiteName: "NextInputPageExclusionTests-\(UUID())")!
        let settings = InputFeatureSettings(defaults: defaults)
        #expect(settings.nextInputExclusions.addresses.isEmpty)
        settings.nextInputExclusions = list("https://docs.google.com/spreadsheets/?a=1")
        #expect(InputFeatureSettings(defaults: defaults).nextInputExclusions.strings
            == ["https://docs.google.com/spreadsheets/"])
        settings.nextInputExclusions = list()
        #expect(defaults.object(forKey: "NextInputExclusionURLs") == nil)
    }

    // MARK: Reports from the extension

    private func report(_ json: String) -> ActivePageReport? {
        ActivePageReport(message: Data(json.utf8))
    }

    @Test
    func aReportIsChecked() {
        #expect(report(#"{"type":"activePage","focused":true,"url":"https://a.example/x?q=1"}"#)
            == ActivePageReport(isFocused: true, page: address("https://a.example/x")))
        #expect(report(#"{"type":"activePage","focused":true,"url":null}"#)
            == ActivePageReport(isFocused: true, page: nil))
        #expect(report(#"{"type":"activePage","focused":true,"url":"chrome://newtab/"}"#)
            == ActivePageReport(isFocused: true, page: nil))
        #expect(report(#"{"type":"activePage","focused":false,"url":"https://a.example/"}"#)
            == ActivePageReport(isFocused: false, page: nil))
        for json in [
            #"{"type":"replaceBookmarks","focused":true}"#,
            #"{"type":"activePage","focused":1,"url":null}"#,
            #"{"type":"activePage","focused":"true","url":null}"#,
            #"{"type":"activePage","url":null}"#,
            #"{"type":"activePage","focused":true,"url":5}"#,
            #"["activePage"]"#,
            "not json",
            #"{"type":"activePage","focused":true,"url":""# + String(repeating: "a", count: 5000) + #""}"#
        ] {
            #expect(report(json) == nil, "\(json.prefix(60))")
        }
    }

    @Test
    func theHostPassesOnOnlyTheComparedParts() throws {
        let passed = ActivePageReport(isFocused: true, page: address("https://a.example/x?secret=1#f"))
        let text = String(decoding: passed.message, as: UTF8.self)
        #expect(!text.contains("secret"))
        #expect(ActivePageReport(message: passed.message) == passed)
    }

    // MARK: The page in front

    private let chrome: Int32 = 100
    private let otherBrowser: Int32 = 200
    private let sheet = WebPageAddress(string: "https://docs.google.com/spreadsheets/d/a/edit")!
    private let doc = WebPageAddress(string: "https://docs.google.com/document/d/a/edit")!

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
        let exclusions = list("https://docs.google.com/spreadsheets/")
        #expect(NextInputPageAvailability(state: .page(sheet, connection: 1), exclusions: exclusions) == .excluded)
        #expect(NextInputPageAvailability(state: .page(doc, connection: 1), exclusions: exclusions) == .available)
        #expect(NextInputPageAvailability(state: .page(nil, connection: 1), exclusions: exclusions) == .available)
        #expect(NextInputPageAvailability(state: .unknown, exclusions: exclusions) == .available)
        #expect(NextInputPageAvailability(state: .pending, exclusions: exclusions) == .pending)
        #expect(NextInputPageAvailability(state: .page(sheet, connection: 1), exclusions: list()) == .available)
    }
}
