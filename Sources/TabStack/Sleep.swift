import Cocoa
import CryptoKit

/// Workspace sleep: a workspace left alone for a while has its windows closed to free memory
/// (browser tabs, editor extension hosts and language servers), after their reopen recipes are
/// written to disk. Showing the workspace again reopens them from those recipes.
///
/// A window is only closed when TabStack is sure it can bring it back as it was: a known app
/// (VS Code and forks, Chromium browsers, Terminal, Finder), the recipe read just now, nothing
/// unsaved, nothing running. Every other window stays open (hidden, as before) and its tab
/// records why (`AppTab.keptAwake`), which the sidebar shows.
enum WorkspaceSleep {
    static let enabledKey = "sleepIdleWorkspaces"
    static let minutesKey = "sleepAfterMinutes"
    static var enabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
    static var idleSeconds: Double { max(1, UserDefaults.standard.object(forKey: minutesKey) as? Double ?? 30) * 60 }

    /// Idle time is never counted from before TabStack started.
    static let launchedAt = Date().timeIntervalSince1970
    /// Last sleep attempt per workspace; a workspace whose windows all had to stay open is
    /// not looked at again until another idle period has passed.
    static var lastAttempt: [UUID: Double] = [:]

    static let terminalBundle = "com.apple.Terminal"
    static let finderBundle = "com.apple.finder"

    enum Kind { case editor, browser, terminal, finder }

    static func kind(_ bundleID: String) -> Kind? {
        switch AppKind.of(bundleID) {
        case .editor: return .editor
        case .browser: return .browser
        case .other:
            if bundleID == terminalBundle { return .terminal }
            if bundleID == finderBundle { return .finder }
            return nil
        }
    }

    // MARK: Unsaved work

    /// The window's close button shows the "edited" dot (Cocoa documents; Electron apps that
    /// report it, VS Code among them).
    static func isEdited(_ w: AXUIElement) -> Bool {
        guard let button: AXUIElement = AX.attr(w, kAXCloseButtonAttribute) else { return false }
        return (AX.attr(button, "AXEdited") as Bool?) == true
    }

    private static func editorSupportFolder(_ bundleID: String) -> String {
        switch bundleID {
        case "com.microsoft.VSCodeInsiders": return "Code - Insiders"
        case "com.vscodium": return "VSCodium"
        case "com.todesktop.230313mzl4w4u92": return "Cursor"
        default: return "Code"
        }
    }

    /// VS Code's id for a folder window: md5 of the path and the folder's creation time (ms).
    private static func folderHash(_ folder: String) -> String? {
        guard let created = (try? FileManager.default.attributesOfItem(atPath: folder))?[.creationDate] as? Date
        else { return nil }
        let ms = Int64((created.timeIntervalSince1970 * 1000).rounded(.down))
        let digest = Insecure.MD5.hash(data: Data((folder + String(ms)).utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Whether the editor holds unsaved changes for files in `folder`. VS Code keeps a backup
    /// of every dirty editor under Backups/<window>/; each backup's first line names the file.
    /// Untitled editors have no path and count for the window whose id matches the folder's.
    static func editorHasUnsaved(folder: String, bundleID: String) -> Bool {
        let root = NSHomeDirectory() + "/Library/Application Support/\(editorSupportFolder(bundleID))/Backups"
        let fm = FileManager.default
        guard let windows = try? fm.contentsOfDirectory(atPath: root) else { return false }
        let hash = folderHash(folder)
        let prefix = folder.hasSuffix("/") ? folder : folder + "/"
        for window in windows {
            let dir = root + "/" + window
            guard let files = fm.enumerator(atPath: dir) else { continue }
            for case let rel as String in files {
                let path = dir + "/" + rel
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue,
                      let handle = FileHandle(forReadingAtPath: path) else { continue }
                let head = handle.readData(ofLength: 4096)
                try? handle.close()
                let line = String(decoding: head.prefix { $0 != 0x0A }, as: UTF8.self)
                let uri = String(line.prefix { $0 != " " })
                if let url = URL(string: uri), url.isFileURL {
                    if url.path == folder || url.path.hasPrefix(prefix) { return true }
                } else if window == hash {
                    return true
                }
            }
        }
        return false
    }

    // MARK: Automation

    /// Whether TabStack may send Apple events to the app: true / false, nil while unknown.
    /// The system call can wait for minutes (as long as a permission prompt for that app is
    /// on screen, even when it is not the one asking), so it never runs on the main thread:
    /// the answer is looked up in the background, and asked for there when the user has not
    /// decided yet; it counts from the next attempt.
    static func automationAllowed(_ bundleID: String) -> Bool? {
        permissionLock.lock()
        defer { permissionLock.unlock() }
        if let known = permissions[bundleID] { return known }
        guard !checking.contains(bundleID) else { return nil }
        checking.insert(bundleID)
        DispatchQueue.global().async {
            var target = AEAddressDesc()
            let id = Array(bundleID.utf8)
            var status = OSStatus(procNotFound)
            if AECreateDesc(typeApplicationBundleID, id, id.count, &target) == noErr {
                status = AEDeterminePermissionToAutomateTarget(&target, typeWildCard, typeWildCard, true)
                AEDisposeDesc(&target)
            }
            permissionLock.lock()
            checking.remove(bundleID)
            switch status {
            case noErr: permissions[bundleID] = true
            case OSStatus(errAEEventNotPermitted): permissions[bundleID] = false
            default: break // not running, or no answer yet: look again next time
            }
            permissionLock.unlock()
            debugLog("sleep: automation permission for \(bundleID): \(status)")
        }
        return nil
    }

    /// Forgets a cached answer (a script was refused: the user changed the setting).
    static func forgetPermission(_ bundleID: String) {
        permissionLock.lock()
        permissions[bundleID] = nil
        permissionLock.unlock()
    }

    private static let permissionLock = NSLock()
    private static var permissions: [String: Bool] = [:]
    private static var checking: Set<String> = []

    @discardableResult
    private static func script(_ source: String, app: String) -> String? {
        var error: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error {
            debugLog("sleep: script failed: \(error)")
            if (error[NSAppleScript.errorNumber] as? Int) == -1743 { forgetPermission(app) }
        }
        return result?.stringValue
    }

    // MARK: Reading windows

    struct BrowserWindow {
        let title: String
        let urls: [String]
        let active: Int
        let incognito: Bool
    }

    /// Every window of a running Chromium browser, with tab URLs, active tab and mode.
    static func browserWindows(bundleID: String) -> [BrowserWindow]? {
        guard let name = AppKind.browserNames[bundleID] else { return nil }
        let source = """
        set out to ""
        set AppleScript's text item delimiters to (ASCII character 31)
        tell application "\(name)"
            repeat with w in windows
                set out to out & (title of active tab of w) & (ASCII character 30) & ((URL of tabs of w) as text) & (ASCII character 30) & (active tab index of w) & (ASCII character 30) & (mode of w) & linefeed
            end repeat
        end tell
        return out
        """
        guard let result = script(source, app: bundleID) else { return nil }
        return result.split(separator: "\n").compactMap { line in
            let parts = line.components(separatedBy: "\u{1E}")
            guard parts.count == 4 else { return nil }
            return BrowserWindow(title: parts[0],
                                 urls: parts[1].components(separatedBy: "\u{1F}").filter { !$0.isEmpty },
                                 active: Int(parts[2]) ?? 1,
                                 incognito: parts[3] == "incognito")
        }
    }

    private static let profileRoots: [String: String] = [
        "com.google.Chrome": "Google/Chrome",
        "com.microsoft.edgemac": "Microsoft Edge",
        "com.brave.Browser": "BraveSoftware/Brave-Browser",
    ]

    /// Profile directory → profile name, from the browser's Local State.
    static func browserProfiles(_ bundleID: String) -> [String: String] {
        guard let root = profileRoots[bundleID],
              let data = FileManager.default.contents(atPath: NSHomeDirectory() + "/Library/Application Support/\(root)/Local State"),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cache = (json["profile"] as? [String: Any])?["info_cache"] as? [String: [String: Any]]
        else { return [:] }
        return cache.mapValues { ($0["name"] as? String) ?? "" }
    }

    /// Terminal window by id (Terminal's AppleScript ids are WindowServer ids): whether any
    /// of its tabs runs something besides the shell, and how many tabs it has.
    static func terminalState(_ id: CGWindowID) -> (busy: Bool, tabs: Int)? {
        let source = """
        tell application "Terminal"
            set w to window id \(id)
            set b to false
            repeat with t in tabs of w
                if busy of t then set b to true
            end repeat
            return (b as text) & "," & ((count of tabs of w) as text)
        end tell
        """
        guard let parts = script(source, app: terminalBundle)?.split(separator: ","), parts.count == 2 else { return nil }
        return (parts[0] == "true", Int(parts[1]) ?? 1)
    }

    /// Folder a Finder window shows (Finder's AppleScript ids are WindowServer ids).
    static func finderTarget(_ id: CGWindowID) -> String? {
        script("tell application \"Finder\" to get URL of target of Finder window id \(id)", app: finderBundle)
    }
}

extension WorkspaceManager {
    /// Whether the workspace is put to sleep when idle: by default yes, pinned ones no.
    func sleepsWhenIdle(_ ws: Workspace) -> Bool { ws.sleeps ?? (ws.pinned != true) }

    func setSleepsWhenIdle(_ id: UUID, _ on: Bool) {
        update(id) { $0.sleeps = on }
    }

    func isAsleep(_ ws: Workspace) -> Bool { ws.tabs.contains { $0.slept != nil } }

    /// Since when the workspace has been off screen.
    func idleSince(_ ws: Workspace) -> Double {
        max(ws.leftAt ?? 0, ws.usage?.last ?? 0, WorkspaceSleep.launchedAt)
    }

    /// Whether the workspace is off screen and still has windows open to release.
    func canSleep(_ ws: Workspace) -> Bool {
        ws.id != currentWorkspaceID && ws.id != shownWorkspaceID && otherDisplay(showing: ws.id) == nil
            && ws.tabs.contains { isBound($0) && $0.slept == nil }
    }

    /// Called from the timer: puts the workspace idle longest to sleep, one per call.
    func sleepIdleWorkspaces() {
        guard WorkspaceSleep.enabled, AX.isTrusted, settleTarget == nil, restoring.isEmpty else { return }
        let now = Date().timeIntervalSince1970
        let limit = WorkspaceSleep.idleSeconds
        let due = workspaces.filter { ws in
            sleepsWhenIdle(ws) && canSleep(ws) && now - idleSince(ws) >= limit
                && now - (WorkspaceSleep.lastAttempt[ws.id] ?? 0) >= limit
        }
        guard let ws = due.min(by: { idleSince($0) < idleSince($1) }) else { return }
        sleep(ws.id)
    }

    private enum SleepCheck {
        case release(AXUIElement, Reopen)
        case keep(String)
    }

    /// Closes the workspace's windows that can be brought back, after saving how to reopen
    /// them. Returns the names of the windows closed and of those kept, with the reason.
    @discardableResult
    func sleep(_ workspaceID: UUID) -> (released: [String], kept: [(name: String, reason: String)]) {
        guard AX.isTrusted, let ws = workspaces.first(where: { $0.id == workspaceID }), canSleep(ws) else { return ([], []) }
        let now = Date().timeIntervalSince1970
        WorkspaceSleep.lastAttempt[ws.id] = now

        var browsers: [String: [WorkspaceSleep.BrowserWindow]] = [:]
        var plan: [(tab: AppTab, window: AXUIElement, id: CGWindowID, reopen: Reopen)] = []
        var kept: [(name: String, reason: String)] = []
        for tab in ws.tabs where isBound(tab) && tab.slept == nil {
            switch sleepCheck(tab, in: ws, browsers: &browsers) {
            case .release(let w, let reopen):
                if let id = tab.windowID { plan.append((tab, w, id, reopen)) }
            case .keep(let reason):
                kept.append((tab.displayName, reason))
                if tab.keptAwake != reason { updateTab(tab.id) { $0.keptAwake = reason } }
            }
        }
        guard !plan.isEmpty else {
            debugLog("sleep \(ws.name): nothing to release; kept \(kept.map { "\($0.name) (\($0.reason))" })")
            return ([], kept)
        }

        // The recipes reach the disk before any window closes, so a crash or restart in
        // between still leaves everything restorable.
        for p in plan {
            updateTab(p.tab.id) {
                $0.reopen = p.reopen
                $0.slept = now
                $0.keptAwake = nil
            }
        }
        save()
        UserDefaults.standard.synchronize()

        for p in plan { AX.close(p.window) }
        debugLog("sleep \(ws.name): closed \(plan.map(\.tab.displayName)); kept \(kept.map { "\($0.name) (\($0.reason))" })")

        // A window its app refused to close (a confirmation it asked for) stays this tab's.
        after(3) { [weak self] in
            guard let self else { return }
            let live = AX.existingWindowIDs()
            for p in plan {
                guard let t = self.allTabs.first(where: { $0.id == p.tab.id }), t.windowID == p.id else { continue }
                if live.contains(p.id) {
                    self.updateTab(t.id) {
                        $0.slept = nil
                        $0.keptAwake = "关闭时被 \(t.name) 拦下（可能在等你确认）"
                    }
                    debugLog("sleep \(ws.name): \(t.displayName) did not close")
                } else if t.slept != nil {
                    self.updateTab(t.id) { $0.windowID = nil }
                }
            }
        }
        return (plan.map(\.tab.displayName), kept)
    }

    private func sleepCheck(_ tab: AppTab, in ws: Workspace,
                            browsers: inout [String: [WorkspaceSleep.BrowserWindow]]) -> SleepCheck {
        guard let id = tab.windowID, let app = runningApp(tab.bundleID) else { return .keep("窗口没有打开") }
        if Self.singleWindowApps.contains(tab.bundleID) || tab.shared == true
            || common.contains(where: { $0.windowID == id })
            || workspaces.contains(where: { $0.id != ws.id && $0.tabs.contains { $0.windowID == id } }) {
            return .keep("其他工作区也在用这个窗口")
        }
        guard let kind = WorkspaceSleep.kind(tab.bundleID) else {
            return .keep("不知道怎么重新打开 \(tab.name) 的窗口")
        }
        guard let w = AX.window(id, pid: app.processIdentifier) else { return .keep("取不到这个窗口") }
        if AX.isFullScreen(w) { return .keep("全屏窗口") }
        // Terminal marks a window edited while something runs in it.
        if WorkspaceSleep.isEdited(w) { return .keep(kind == .terminal ? "终端里有程序正在运行" : "有未保存的修改") }
        let title = AX.title(w)

        switch kind {
        case .editor:
            guard let folder = Restore.editorFolder(window: w, title: title, bundleID: tab.bundleID) else {
                return .keep("取不到项目文件夹")
            }
            if title.hasPrefix("●") || WorkspaceSleep.editorHasUnsaved(folder: folder, bundleID: tab.bundleID) {
                return .keep("有未保存的修改")
            }
            return .release(w, Reopen(folder: folder))

        case .browser:
            if let why = automationBlocker(tab, " \(tab.name)") { return .keep(why) }
            if browsers[tab.bundleID] == nil { browsers[tab.bundleID] = WorkspaceSleep.browserWindows(bundleID: tab.bundleID) ?? [] }
            let list = browsers[tab.bundleID] ?? []
            let cache = list.map { (title: $0.title, urls: $0.urls) }
            guard let entry = browserEntry(forWindowTitle: title, in: cache), !entry.urls.isEmpty,
                  let info = list.first(where: { $0.title == entry.title && $0.urls == entry.urls }) else {
                return .keep("读不到这个窗口的标签页")
            }
            if list.filter({ $0.title == entry.title }).count > 1 { return .keep("有标题相同的浏览器窗口，分不清标签页") }
            if info.incognito { return .keep("无痕窗口") }
            var reopen = Reopen(urls: info.urls, activeTab: info.active)
            let profiles = WorkspaceSleep.browserProfiles(tab.bundleID)
            if profiles.count > 1 {
                // The window title ends in " – <profile name>" when the browser has several.
                guard let r = title.range(of: " \u{2013} ", options: .backwards) else {
                    return .keep("分不清这个窗口属于哪个浏览器账号")
                }
                let name = String(title[r.upperBound...])
                let dirs = profiles.filter { $0.value == name }.map(\.key)
                guard dirs.count == 1 else { return .keep("分不清这个窗口属于哪个浏览器账号（“\(name)”）") }
                reopen.profile = dirs[0]
            }
            return .release(w, reopen)

        case .terminal:
            if let why = automationBlocker(tab, "终端") { return .keep(why) }
            guard let state = WorkspaceSleep.terminalState(id) else { return .keep("读不到终端窗口的状态") }
            if state.busy { return .keep("终端里有程序正在运行") }
            if state.tabs > 1 { return .keep("终端窗口有多个标签页") }
            guard let doc = Restore.document(of: w) else { return .keep("取不到终端的当前目录") }
            return .release(w, Reopen(document: doc))

        case .finder:
            if let why = automationBlocker(tab, " Finder") { return .keep(why) }
            guard let target = WorkspaceSleep.finderTarget(id), let url = URL(string: target), url.isFileURL else {
                return .keep("这个 Finder 窗口显示的不是文件夹")
            }
            return .release(w, Reopen(document: target))
        }
    }

    private func automationBlocker(_ tab: AppTab, _ name: String) -> String? {
        switch WorkspaceSleep.automationAllowed(tab.bundleID) {
        case true?: return nil
        case false?: return "需要允许 TabStack 控制\(name)（系统设置 → 隐私与安全性 → 自动化）"
        case nil: return "还在等你允许 TabStack 控制\(name)"
        }
    }

    /// Lets the workspace's slept tabs reopen their windows; returns their ids. The restore
    /// itself is the usual one (the selected tab when shown, `restoreMissingWindows` for the rest).
    func wake(_ workspaceID: UUID) -> Set<UUID> {
        _ = WorkspaceSleep.launchedAt
        guard let ws = workspaces.first(where: { $0.id == workspaceID }) else { return [] }
        let ids = ws.tabs.filter { $0.slept != nil }.map(\.id)
        guard !ids.isEmpty else { return [] }
        for id in ids { updateTab(id) { $0.slept = nil } }
        debugLog("wake \(ws.name): \(ids.count) windows to reopen")
        return Set(ids)
    }
}
