import Foundation
import MyIMECore

/// Passes the extension's reports of the page in front on to myim through
/// its socket. Nothing is written to a file or the log, and a report that
/// cannot be passed on is dropped: myim then follows its settings
final class ActivePageForwarder {
    private let lock = NSLock()
    private var socket: Int32 = -1
    private var lastReport: ActivePageReport?
    private var watcher: Thread?

    func forward(_ report: ActivePageReport) {
        lock.lock()
        defer { lock.unlock() }
        lastReport = report
        if socket < 0 { socket = Self.connect() }
        if socket >= 0, !send(report.message) {
            // myim started again; the new one hears the report once
            close(socket)
            socket = Self.connect()
            if socket >= 0, !send(report.message) {
                close(socket)
                socket = -1
            }
        }
        startWatching()
    }

    /// Notices myim closing the socket, as when it quits or starts again,
    /// and tells the last report to the myim that comes next, so it does not
    /// wait for the next change of page
    private func startWatching() {
        guard watcher == nil else { return }
        let thread = Thread { [weak self] in
            while let self {
                self.lock.lock()
                let descriptor = self.socket
                self.lock.unlock()
                if descriptor >= 0 {
                    var poller = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
                    guard poll(&poller, 1, 2000) > 0 else { continue }
                    var byte: UInt8 = 0
                    // myim sends nothing, so anything readable is its end
                    let peeked = recv(descriptor, &byte, 1, MSG_PEEK | MSG_DONTWAIT)
                    if peeked > 0 || (peeked < 0 && (errno == EAGAIN || errno == EINTR)) {
                        continue
                    }
                    self.lock.lock()
                    if self.socket == descriptor {
                        close(descriptor)
                        self.socket = -1
                    }
                    self.lock.unlock()
                    continue
                }
                Thread.sleep(forTimeInterval: 2)
                self.lock.lock()
                if self.socket < 0, let report = self.lastReport {
                    self.socket = Self.connect()
                    if self.socket >= 0, !self.send(report.message) {
                        close(self.socket)
                        self.socket = -1
                    }
                }
                self.lock.unlock()
            }
        }
        watcher = thread
        thread.start()
    }

    private func send(_ payload: Data) -> Bool {
        let frame = NativeMessagingFrame.encode(payload)
        return frame.withUnsafeBytes { buffer -> Bool in
            var offset = 0
            while offset < buffer.count {
                let written = write(
                    socket,
                    buffer.baseAddress!.advanced(by: offset),
                    buffer.count - offset
                )
                if written <= 0 { return false }
                offset += written
            }
            return true
        }
    }

    private static func connect() -> Int32 {
        // Tests point the host at a socket of their own
        let override = ProcessInfo.processInfo.environment["MYIM_ACTIVE_PAGE_SOCKET"]
        guard let url = override.map({ URL(fileURLWithPath: $0) })
                ?? ActivePageChannel.socketURL,
              let path = ActivePageChannel.socketPath(url) else { return -1 }
        let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return -1 }
        var noSignal: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { target in
            path.withUnsafeBytes { source in
                target.copyBytes(from: source.prefix(target.count))
            }
        }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            close(descriptor)
            return -1
        }
        return descriptor
    }
}
