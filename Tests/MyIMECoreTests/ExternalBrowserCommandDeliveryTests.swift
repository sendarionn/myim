import Foundation
import Testing
@testable import MyIMECore

@Suite
struct ExternalBrowserCommandDeliveryTests {
    private let page = URL(string: "https://ja.wikipedia.org/wiki/候補")

    @Test
    func notifiesARunningHelperWithoutReopeningIt() {
        #expect(ExternalBrowserCommandDelivery.resolve(
            url: page,
            isHelperRunning: true,
            isLaunching: false
        ) == .notifyRunningHelper)
    }

    @Test
    func launchesTheHelperOnlyWhenItIsNotRunning() {
        #expect(ExternalBrowserCommandDelivery.resolve(
            url: page,
            isHelperRunning: false,
            isLaunching: false
        ) == .launchHelper)
    }

    @Test
    func keepsCommandsWhileTheHelperIsLaunching() {
        #expect(ExternalBrowserCommandDelivery.resolve(
            url: page,
            isHelperRunning: true,
            isLaunching: true
        ) == .waitForLaunch)
        #expect(ExternalBrowserCommandDelivery.resolve(
            url: page,
            isHelperRunning: false,
            isLaunching: true
        ) == .waitForLaunch)
    }

    @Test
    func hidesWithoutLaunchingTheHelper() {
        #expect(ExternalBrowserCommandDelivery.resolve(
            url: nil,
            isHelperRunning: false,
            isLaunching: false
        ) == .notifyRunningHelper)
    }

    @Test
    func discardsNonHTTPSPages() {
        #expect(ExternalBrowserCommandDelivery.resolve(
            url: URL(string: "http://example.com"),
            isHelperRunning: true,
            isLaunching: false
        ) == .discard)
    }

    /// A hide asked for while the helper launches is what it gets once
    /// launched, not the page it was launched for
    @Test
    func aHideWhileLaunchingIsDeliveredInsteadOfThePage() {
        var launch = ExternalBrowserLaunch<String>()
        #expect(launch.request("show", url: page, isHelperRunning: false) == .launchHelper)
        #expect(launch.isLaunching)
        #expect(launch.request("hide", url: nil, isHelperRunning: false) == .waitForLaunch)
        #expect(launch.finishLaunch(succeeded: true) == "hide")
        #expect(!launch.isLaunching)
        #expect(launch.pendingCommand == nil)
    }

    /// The page of new input asked for after the hide is the one delivered
    @Test
    func theLatestCommandWins() {
        var launch = ExternalBrowserLaunch<String>()
        _ = launch.request("old page", url: page, isHelperRunning: false)
        _ = launch.request("hide", url: nil, isHelperRunning: false)
        _ = launch.request("new page", url: page, isHelperRunning: false)
        #expect(launch.finishLaunch(succeeded: true) == "new page")
        // A launch that failed delivers nothing
        _ = launch.request("page", url: page, isHelperRunning: false)
        #expect(launch.finishLaunch(succeeded: false) == nil)
    }
}
