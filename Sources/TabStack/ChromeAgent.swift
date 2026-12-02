import Cocoa

/// Finds the Chrome windows in which Claude in Chrome (the browser extension Claude Code
/// drives) keeps a Claude Code session's tab group.
///
/// What this rests on, all checked on Chrome 14x with extension 1.0.10x:
/// - The extension only works in tab groups it creates. It puts a new group in Chrome's
///   last used window, which can be any workspace's window, or none.
/// - Claude desktop records, for each Code session that used the browser, the id of that
///   group (`chromeTabGroupId` in the session's JSON), and names the group after the
///   session's title, with a status mark in front once the session is done ("✅…").
/// - Chrome's scripting dictionary has no tab groups, so the group cannot be read through
///   AppleScript. Its tab strip does show each group in the accessibility tree: an
///   AXTabGroup whose title is " group <name> – <n> Tab(s), … – Expanded" (English UI).
///   The group id is not in that tree, so a group is recognized by its name being the
///   title of a session that has a group.
/// - A window's AX title ends in " - Google Chrome – <profile name>" (no profile part when
///   Chrome has a single profile). Only profiles with the extension installed count; a
///   profile name two profiles share is only trusted when both have it.
///
/// Every step reads private or undocumented state, so each fails quietly to "no group".
enum ChromeAgent {
    static let bundleID = "com.google.Chrome"
    static let extensionID = "fcoeoabgfenejglbffodgkkbkcdhcgfn"

    struct Group: Equatable {
        let windowID: CGWindowID
        let sessionID: String
        let sessionTitle: String
    }

    struct Session {
        let id: String
        let title: String
        let lastActivity: Double
    }

    // MARK: Claude Code sessions with a tab group

    private static var sessionCache: (at: Date, sessions: [Session])?

    /// Code sessions that have a Chrome tab group, newest first. Archived ones count too:
    /// archiving a session leaves its group open.
    static func sessions() -> [Session] {
        if let c = sessionCache, Date().timeIntervalSince(c.at) < 5 { return c.sessions }
        let root = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Claude/claude-code-sessions")
        var out: [Session] = []
        if let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) {
            for case let url as URL in e {
                let name = url.lastPathComponent
                guard name.hasPrefix("local_"), name.hasSuffix(".json"),
                      let data = try? Data(contentsOf: url),
                      let d = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      d["chromeTabGroupId"] is NSNumber,
                      let id = d["sessionId"] as? String,
                      let title = d["title"] as? String, !title.isEmpty
                else { continue }
                out.append(Session(id: id, title: title, lastActivity: (d["lastActivityAt"] as? Double) ?? 0))
            }
        }
        out.sort { $0.lastActivity > $1.lastActivity }
        sessionCache = (Date(), out)
        return out
    }

    // MARK: Profiles

    private static var profileCache: (at: Date, names: Set<String>, single: Bool, any: Bool)?

    /// Display names of the profiles that have the extension; whether Chrome has a single
    /// profile; whether any profile has the extension.
    private static func extensionProfiles() -> (names: Set<String>, single: Bool, any: Bool) {
        if let c = profileCache, Date().timeIntervalSince(c.at) < 60 { return (c.names, c.single, c.any) }
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Google/Chrome")
        var byName: [String: [Bool]] = [:]
        if let data = try? Data(contentsOf: dir.appendingPathComponent("Local State")),
           let d = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let info = (d["profile"] as? [String: Any])?["info_cache"] as? [String: Any] {
            for (folder, value) in info {
                guard let name = (value as? [String: Any])?["name"] as? String else { continue }
                let has = FileManager.default.fileExists(atPath:
                    dir.appendingPathComponent(folder).appendingPathComponent("Extensions/\(extensionID)").path)
                byName[name, default: []].append(has)
            }
        }
        let names = Set(byName.filter { !$0.value.contains(false) }.keys)
        let single = byName.values.reduce(0) { $0 + $1.count } <= 1
        let any = byName.values.contains { $0.contains(true) }
        profileCache = (Date(), names, single, any)
        return (names, single, any)
    }

    /// The profile part of a Chrome window's AX title: "" when the title names Chrome but
    /// no profile (single-profile Chrome), nil when it doesn't name Chrome at all.
    static func profileName(fromWindowTitle title: String) -> String? {
        guard let r = title.range(of: " - Google Chrome", options: .backwards) else { return nil }
        let rest = title[r.upperBound...]
        guard let dash = rest.range(of: " – ") else { return "" }
        return String(rest[dash.upperBound...])
    }

    /// Whether the window belongs to a profile with the extension installed.
    static func profileHasExtension(windowTitle: String) -> Bool {
        let p = extensionProfiles()
        guard p.any else { return false }
        switch profileName(fromWindowTitle: windowTitle) {
        case .some(""): return p.single
        case .some(let name): return p.names.contains(name)
        case .none: return false
        }
    }

    // MARK: Tab strip

    /// Names of the tab groups in the window's tab strip.
    static func groupNames(in window: AXUIElement) -> [String] {
        var out: [String] = []
        func walk(_ e: AXUIElement, depth: Int) {
            guard depth < 16 else { return }
            let role: String = AX.attr(e, kAXRoleAttribute) ?? ""
            // Page content and the toolbars (the bookmarks bar lists saved groups that are
            // not open here) never hold the tab strip.
            if role == "AXWebArea" || role == kAXToolbarRole as String { return }
            if role == kAXTabGroupRole as String, let t: String = AX.attr(e, kAXTitleAttribute) {
                let trimmed = t.drop { $0.isWhitespace }
                if trimmed.hasPrefix("group ") {
                    out.append(String(trimmed.dropFirst("group ".count)))
                    return
                }
            }
            for c in (AX.attr(e, kAXChildrenAttribute) as [AXUIElement]?) ?? [] { walk(c, depth: depth + 1) }
        }
        walk(window, depth: 0)
        return out
    }

    /// Leading status marks and spaces ("✅", "⏳ ") dropped, so a group name compares with
    /// the session title it was made from.
    private static func bare(_ s: String) -> Substring {
        s.drop { !($0.isLetter || $0.isNumber) }
    }

    /// The session a group header (" group " already removed) was named after.
    static func session(forGroupHeader header: String, among sessions: [Session]) -> Session? {
        let h = bare(header)
        return sessions.first { s in
            let t = bare(s.title)
            return !t.isEmpty && h.hasPrefix(t + " – ")
        }
    }

    /// Whether the window's active tab is in a Claude Code session's group: Chrome then
    /// titles the window "<tab title> – Part of group <name> - Google Chrome – <profile>".
    static func activeTabIsAgents(window: AXUIElement) -> Bool {
        let title = AX.title(window)
        guard let r = title.range(of: " – Part of group ", options: .backwards),
              profileHasExtension(windowTitle: title) else { return false }
        var name = String(title[r.upperBound...])
        if let end = name.range(of: " - Google Chrome", options: .backwards) { name = String(name[..<end.lowerBound]) }
        return session(forGroupHeader: name + " – ", among: sessions()) != nil
    }

    // MARK: Scan

    /// Result of a scan: groups found, and the windows that could be read (a window not
    /// read says nothing about whether its group is still there).
    struct Scan {
        var groups: [CGWindowID: Group] = [:]
        var read: Set<CGWindowID> = []
    }

    /// Reads every Chrome window's tab strip. Main thread (AX); about 0.2 s for a dozen
    /// windows, so callers keep it to every few seconds.
    static func scan() -> Scan {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else {
            return Scan()
        }
        let sessions = sessions()
        guard !sessions.isEmpty else { return Scan() }
        var result = Scan()
        for w in AX.windowsIncludingHidden(pid: app.processIdentifier) {
            guard let id = AX.windowID(w) else { continue }
            let title = AX.title(w)
            guard !title.isEmpty else { continue }
            result.read.insert(id)
            guard profileHasExtension(windowTitle: title) else { continue }
            for name in groupNames(in: w) {
                if let s = session(forGroupHeader: name, among: sessions) {
                    result.groups[id] = Group(windowID: id, sessionID: s.id, sessionTitle: s.title)
                    break
                }
            }
        }
        return result
    }
}
