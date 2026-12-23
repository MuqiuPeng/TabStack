import Foundation
import SQLite3

/// One chat message as its macOS notification showed it (possibly cut short).
struct ChatMessage: Identifiable, Equatable {
    let id: String
    let bundleID: String
    let chat: String
    let body: String
    let date: Date

    var mentionsMe: Bool { ["有人@我", "@我", "@所有人", "@all", "mentioned you"].contains { body.localizedCaseInsensitiveContains($0) } }
}

/// Keeps the chat apps' notifications. macOS itself seems to hold only the latest 100 or so per
/// app, so they are copied into a database of our own (this user only, 30 days). Nothing leaves
/// the Mac, and message text is never logged. All calls run on `queue`.
///
/// Only what arrives from the first run on is new: the backlog macOS still had is filed as seen.
final class MessageStore {
    enum ImportResult: Equatable { case ok(added: Int), denied, unreadable }

    static let keep: TimeInterval = 30 * 86400
    static let systemPath = NSHomeDirectory() + "/Library/Group Containers/group.com.apple.usernoted/db2/db"
    /// Notification identifiers are lowercased bundle ids.
    static let apps = ["com.tencent.xinWeChat", "com.tencent.qq", "net.whatsapp.WhatsApp", "com.electron.lark",
                       "com.larksuite.macos.lark", "com.tencent.WeWorkMac"]
    private static let byLowercase = Dictionary(uniqueKeysWithValues: apps.map { ($0.lowercased(), $0) })
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    let queue = DispatchQueue(label: "TabStack.messages", qos: .utility)
    private let source: String
    private var db: OpaquePointer?

    init(path: String, source: String = MessageStore.systemPath) {
        self.source = source
        let folder = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: path) {
            FileManager.default.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        guard sqlite3_open(path, &db) == SQLITE_OK else { sqlite3_close(db); db = nil; return }
        chmod(path, 0o600)
        sqlite3_exec(db, """
            create table if not exists message (id text primary key, app text not null, chat text not null, body text not null, date real not null);
            create index if not exists message_date on message (date);
            """, nil, nil, nil)
        // Fails harmlessly when the column is there already.
        sqlite3_exec(db, "alter table message add column seen integer not null default 0", nil, nil, nil)
    }

    deinit { sqlite3_close(db) }

    /// Copies notifications not seen before and drops the ones past `keep`.
    func importNew(now: Date = Date()) -> ImportResult {
        guard let db else { return .unreadable }
        // Opening the file is what macOS refuses without Full Disk Access.
        let fd = open(source, O_RDONLY)
        guard fd >= 0 else { return errno == EPERM || errno == EACCES ? .denied : .unreadable }
        close(fd)

        var src: OpaquePointer?
        defer { sqlite3_close(src) }
        guard sqlite3_open_v2(source, &src, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return .unreadable }
        sqlite3_busy_timeout(src, 500)
        var read: OpaquePointer?
        guard sqlite3_prepare_v2(src, "select a.identifier, r.data from record r join app a on a.app_id = r.app_id", -1, &read, nil) == SQLITE_OK
        else { return .unreadable }
        defer { sqlite3_finalize(read) }
        var write: OpaquePointer?
        guard sqlite3_prepare_v2(db, "insert or ignore into message (id, app, chat, body, date) values (?, ?, ?, ?, ?)", -1, &write, nil) == SQLITE_OK
        else { return .unreadable }
        defer { sqlite3_finalize(write) }

        let oldest = now.addingTimeInterval(-Self.keep)
        let firstRun = userVersion == 0
        var added = 0
        sqlite3_exec(db, "begin", nil, nil, nil)
        while sqlite3_step(read) == SQLITE_ROW {
            guard let name = sqlite3_column_text(read, 0), let app = Self.byLowercase[String(cString: name).lowercased()],
                  let blob = sqlite3_column_blob(read, 1),
                  let plist = try? PropertyListSerialization.propertyList(
                    from: Data(bytes: blob, count: Int(sqlite3_column_bytes(read, 1))), format: nil) as? [String: Any],
                  let request = plist["req"] as? [String: Any], let body = request["body"] as? String,
                  let uuid = plist["uuid"] as? Data, let time = plist["date"] as? Double else { continue }
            let date = Date(timeIntervalSinceReferenceDate: time)
            guard date >= oldest else { continue }
            sqlite3_reset(write)
            for (i, text) in [uuid.map { String(format: "%02x", $0) }.joined(), app, request["titl"] as? String ?? "（无标题）", body].enumerated() {
                sqlite3_bind_text(write, Int32(i + 1), text, -1, Self.transient)
            }
            sqlite3_bind_double(write, 5, date.timeIntervalSince1970)
            if sqlite3_step(write) == SQLITE_DONE { added += Int(sqlite3_changes(db)) }
        }
        sqlite3_exec(db, "delete from message where date < \(oldest.timeIntervalSince1970)", nil, nil, nil)
        if firstRun { sqlite3_exec(db, "update message set seen = 1; pragma user_version = 1", nil, nil, nil) }
        sqlite3_exec(db, "commit", nil, nil, nil)
        return .ok(added: added)
    }

    private var userVersion: Int32 {
        var st: OpaquePointer?
        defer { sqlite3_finalize(st) }
        guard sqlite3_prepare_v2(db, "pragma user_version", -1, &st, nil) == SQLITE_OK, sqlite3_step(st) == SQLITE_ROW else { return 0 }
        return sqlite3_column_int(st, 0)
    }

    /// Messages not marked as seen, oldest first.
    func unseen() -> [ChatMessage] { select("seen = 0", []) }

    /// Every saved message whose text or chat name contains `text`, oldest first.
    func search(_ text: String) -> [ChatMessage] {
        select("instr(lower(body), lower(?1)) > 0 or instr(lower(chat), lower(?1)) > 0", [text])
    }

    func markSeen(_ ids: [String]) {
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, "update message set seen = 1 where id = ?", -1, &st, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(st) }
        sqlite3_exec(db, "begin", nil, nil, nil)
        for id in ids {
            sqlite3_reset(st)
            sqlite3_bind_text(st, 1, id, -1, Self.transient)
            sqlite3_step(st)
        }
        sqlite3_exec(db, "commit", nil, nil, nil)
    }

    private func select(_ condition: String, _ values: [String]) -> [ChatMessage] {
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, "select id, app, chat, body, date from message where \(condition) order by date", -1, &st, nil) == SQLITE_OK
        else { return [] }
        defer { sqlite3_finalize(st) }
        for (i, v) in values.enumerated() { sqlite3_bind_text(st, Int32(i + 1), v, -1, Self.transient) }
        var out: [ChatMessage] = []
        func text(_ i: Int32) -> String { sqlite3_column_text(st, i).map { String(cString: $0) } ?? "" }
        while sqlite3_step(st) == SQLITE_ROW {
            out.append(ChatMessage(id: text(0), bundleID: text(1), chat: text(2), body: text(3),
                                   date: Date(timeIntervalSince1970: sqlite3_column_double(st, 4))))
        }
        return out
    }
}
