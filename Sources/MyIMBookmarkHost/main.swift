import Foundation
import MyIMECore

// Chrome or Firefox starts this host for each sync from the myim extension and passes
// one native messaging frame on standard input. The bookmarks stay on this
// Mac and are never written to the log. The extension also keeps one
// connection open to tell which page is in front, which is passed on to
// myim and never written anywhere

private func readExactly(_ count: Int) -> Data? {
    var data = Data()
    while data.count < count {
        let chunk = FileHandle.standardInput.readData(
            ofLength: count - data.count
        )
        guard !chunk.isEmpty else { return nil }
        data.append(chunk)
    }
    return data
}

private func reply(_ reply: BookmarkSyncReply) {
    guard let payload = try? JSONEncoder().encode(reply) else { return }
    FileHandle.standardOutput.write(NativeMessagingFrame.encode(payload))
}

/// The count is how many pages the profile keeps after the message
private func applyHistory(_ payload: Data) -> BookmarkSyncReply {
    let override = ProcessInfo.processInfo.environment["MYIM_HISTORY_DIRECTORY"]
    guard let directory = override.map({ URL(fileURLWithPath: $0) })
        ?? SyncedBrowserHistoryStore.defaultDirectory else {
        return BookmarkSyncReply(ok: false, error: "no-data-directory")
    }
    do {
        let message = try JSONDecoder().decode(HistorySyncMessage.self, from: payload)
        let count = try SyncedBrowserHistoryStore(directory: directory).apply(message)
        return BookmarkSyncReply(ok: true, count: count)
    } catch SyncedBrowserHistoryStore.StoreError.invalidProfileID {
        return BookmarkSyncReply(ok: false, error: "invalid-profile-id")
    } catch SyncedBrowserHistoryStore.StoreError.missingChunk {
        return BookmarkSyncReply(ok: false, error: "missing-chunk")
    } catch is DecodingError {
        return BookmarkSyncReply(ok: false, error: "invalid-message")
    } catch SyncedBrowserHistoryStore.StoreError.invalidMessage {
        return BookmarkSyncReply(ok: false, error: "invalid-message")
    } catch {
        return BookmarkSyncReply(ok: false, error: "write-failed")
    }
}

// Kept for as long as the extension keeps its connection open
let activePageForwarder = ActivePageForwarder()

while let header = readExactly(4) {
    guard let length = NativeMessagingFrame.length(ofHeader: header),
          let payload = readExactly(length) else {
        reply(BookmarkSyncReply(ok: false, error: "invalid-frame"))
        exit(1)
    }
    // History goes to its own store, apart from the bookmarks
    struct MessageType: Decodable { let type: String }
    let type = (try? JSONDecoder().decode(MessageType.self, from: payload))?.type
    // The page in front goes to the running myim and is not answered
    if type == ActivePageReport.messageType {
        if let report = ActivePageReport(message: payload) {
            activePageForwarder.forward(report)
        }
        continue
    }
    if let type, HistorySyncMessage.types.contains(type) {
        reply(applyHistory(payload))
        continue
    }
    // Tests point the host at a directory of their own
    let override = ProcessInfo.processInfo.environment["MYIM_BOOKMARK_DIRECTORY"]
    guard let directory = override.map({ URL(fileURLWithPath: $0) })
        ?? SyncedBookmarkStore.defaultDirectory else {
        reply(BookmarkSyncReply(ok: false, error: "no-data-directory"))
        continue
    }
    do {
        let message = try JSONDecoder().decode(
            BookmarkSyncMessage.self,
            from: payload
        )
        try SyncedBookmarkStore(directory: directory).replace(with: message)
        reply(BookmarkSyncReply(ok: true, count: message.bookmarks.count))
    } catch SyncedBookmarkStore.StoreError.invalidProfileID {
        reply(BookmarkSyncReply(ok: false, error: "invalid-profile-id"))
    } catch SyncedBookmarkStore.StoreError.invalidMessage {
        reply(BookmarkSyncReply(ok: false, error: "invalid-message"))
    } catch is DecodingError {
        reply(BookmarkSyncReply(ok: false, error: "invalid-message"))
    } catch {
        reply(BookmarkSyncReply(ok: false, error: "write-failed"))
    }
}
