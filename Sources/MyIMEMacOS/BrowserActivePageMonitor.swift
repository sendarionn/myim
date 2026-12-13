@preconcurrency import AppKit
import Darwin
import MyIMECore
import os

/// Hears from the bookmark host which page each browser shows in front,
/// through a socket only this user can open. Only myim's own host, started
/// by a browser, is listened to. The pages are kept only in memory and are
/// never logged
final class BrowserActivePageMonitor: @unchecked Sendable {
    static let shared = BrowserActivePageMonitor()
    /// Posted on the main thread when the page in front may have changed
    static let didChange = Notification.Name("myim.activePageDidChange")

    private static let logger = Logger(
        subsystem: "io.github.sendarionn.inputmethod.myime",
        category: "active-page"
    )
    /// Longest report the host sends
    private static let maximumFrameLength = WebPageAddress.maximumLength + 256

    // Touched only on the main thread
    private var tracker = ActivePageTracker()
    private var nextConnection = 1
    private var exclusionCache: NextInputExclusionList?
    private var pendingCheck: DispatchWorkItem?
    private var isStarted = false

    private init() {}

    func start() {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !isStarted else { return }
        isStarted = true
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self,
                  let application = notification.userInfo?[
                    NSWorkspace.applicationUserInfoKey
                  ] as? NSRunningApplication else { return }
            self.tracker.activate(
                process: application.processIdentifier,
                now: Self.now
            )
            self.changed()
        }
        guard let expectedHost = Self.hostExecutablePath() else {
            Self.logger.notice("active page host is missing")
            return
        }
        let thread = Thread { [weak self] in
            self?.listen(expectedHost: expectedHost)
        }
        thread.name = "myim.activePage"
        thread.start()
    }

    /// Whether the next input is offered where the user is typing; the
    /// application of the input session is compared with the one in front
    func availability(clientBundleIdentifier: String?) -> NextInputPageAvailability {
        dispatchPrecondition(condition: .onQueue(.main))
        return NextInputPageAvailability(
            state: state(clientBundleIdentifier: clientBundleIdentifier),
            exclusions: exclusions
        )
    }

    /// Which page is in front; a different page breaks the sequence of
    /// what was committed
    func state(clientBundleIdentifier: String?) -> ActivePageTracker.State {
        dispatchPrecondition(condition: .onQueue(.main))
        guard let application = NSWorkspace.shared.frontmostApplication,
              clientBundleIdentifier == nil
                || clientBundleIdentifier == application.bundleIdentifier else {
            return .unknown
        }
        return tracker.state(
            frontmostProcess: application.processIdentifier,
            now: Self.now
        )
    }

    var exclusions: NextInputExclusionList {
        if let exclusionCache { return exclusionCache }
        let exclusions = InputFeatureSettings().nextInputExclusions
        exclusionCache = exclusions
        return exclusions
    }

    func exclusionsDidChange() {
        dispatchPrecondition(condition: .onQueue(.main))
        exclusionCache = nil
        changed()
    }

    private func changed() {
        NotificationCenter.default.post(name: Self.didChange, object: self)
        // A wait for the browser ends without word, and the input is told
        pendingCheck?.cancel()
        let check = DispatchWorkItem { [weak self] in
            guard let self else { return }
            NotificationCenter.default.post(name: Self.didChange, object: self)
        }
        pendingCheck = check
        DispatchQueue.main.asyncAfter(
            deadline: .now() + ActivePageTracker.pendingLimit + 0.05,
            execute: check
        )
    }

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    // MARK: The socket

    private func listen(expectedHost: String) {
        guard let url = ActivePageChannel.socketURL,
              let path = ActivePageChannel.socketPath(url) else {
            Self.logger.error("active page socket path is unavailable")
            return
        }
        let directory = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: directory.path
            )
        } catch {
            Self.logger.error("active page socket folder failed")
            return
        }
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listener >= 0 else { return }
        unlink(url.path)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { target in
            path.withUnsafeBytes { source in
                target.copyBytes(from: source.prefix(target.count))
            }
        }
        // Created for this user only
        let previousMask = umask(0o077)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        umask(previousMask)
        guard bound == 0, chmod(url.path, 0o600) == 0, Darwin.listen(listener, 8) == 0 else {
            Self.logger.error("active page socket failed errno=\(errno, privacy: .public)")
            close(listener)
            return
        }
        while true {
            let connection = accept(listener, nil, nil)
            guard connection >= 0 else {
                if errno == EINTR { continue }
                Thread.sleep(forTimeInterval: 1)
                continue
            }
            var noSignal: Int32 = 1
            setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
            guard let host = Self.peerProcess(of: connection),
                  Self.executablePath(of: host) == expectedHost,
                  let browser = Self.browserProcess(above: host) else {
                Self.logger.notice("active page connection refused")
                close(connection)
                continue
            }
            let browserName = DispatchQueue.main.sync {
                NSRunningApplication(processIdentifier: browser)?.bundleIdentifier ?? "unknown"
            }
            Self.logger.notice("active page connection browser=\(browserName, privacy: .public)")
            let thread = Thread { [weak self] in
                self?.read(connection, browserProcess: browser)
            }
            thread.name = "myim.activePage.connection"
            thread.start()
        }
    }

    private func read(_ descriptor: Int32, browserProcess: pid_t) {
        let identifier = DispatchQueue.main.sync { () -> Int in
            let identifier = nextConnection
            nextConnection += 1
            tracker.connect(identifier, browserProcess: browserProcess, now: Self.now)
            return identifier
        }
        defer {
            Self.logger.notice("active page connection closed")
            close(descriptor)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.tracker.disconnect(identifier)
                self.changed()
            }
        }
        while let header = Self.readExactly(descriptor, count: 4),
              let length = NativeMessagingFrame.length(ofHeader: header),
              length <= Self.maximumFrameLength,
              let payload = Self.readExactly(descriptor, count: length) {
            guard let report = ActivePageReport(message: payload) else {
                Self.logger.notice("active page report refused")
                return
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.tracker.receive(report, from: identifier, now: Self.now)
                self.changed()
            }
        }
    }

    private static func readExactly(_ descriptor: Int32, count: Int) -> Data? {
        var data = Data(count: count)
        var offset = 0
        while offset < count {
            let received = data.withUnsafeMutableBytes {
                recv(descriptor, $0.baseAddress!.advanced(by: offset), count - offset, 0)
            }
            if received < 0, errno == EINTR { continue }
            guard received > 0 else { return nil }
            offset += received
        }
        return data
    }

    // MARK: Who is connecting

    private static func hostExecutablePath() -> String? {
        let url = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/myim-bookmark-host")
        return FileManager.default.isExecutableFile(atPath: url.path)
            ? url.resolvingSymlinksInPath().path
            : nil
    }

    private static func peerProcess(of descriptor: Int32) -> pid_t? {
        var process: pid_t = 0
        var length = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(descriptor, SOL_LOCAL, LOCAL_PEERPID, &process, &length) == 0,
              process > 0 else { return nil }
        return process
    }

    private static func executablePath(of process: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(process, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return URL(fileURLWithPath: String(cString: buffer)).resolvingSymlinksInPath().path
    }

    private static func parentProcess(of process: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var length = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, process]
        guard sysctl(&name, 4, &info, &length, nil, 0) == 0, length > 0 else { return nil }
        let parent = info.kp_eproc.e_ppid
        return parent > 1 ? parent : nil
    }

    /// The application that started the host: its parent, or the nearest
    /// process above it that is an application the user brings to the front
    private static func browserProcess(above host: pid_t) -> pid_t? {
        var process = host
        for _ in 0..<4 {
            guard let parent = parentProcess(of: process) else { return nil }
            let isApplication = DispatchQueue.main.sync {
                NSRunningApplication(processIdentifier: parent)?
                    .activationPolicy == .regular
            }
            if isApplication { return parent }
            process = parent
        }
        return nil
    }
}
