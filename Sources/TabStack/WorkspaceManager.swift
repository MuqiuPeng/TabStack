import Cocoa
import SwiftUI
import UniformTypeIdentifiers

/// One tab = one specific window of an app (a Chrome app can back several tabs).
///
/// `windowID` is the WindowServer id, valid only while that window exists. When the window
/// is closed or the app restarts, the tab becomes *unbound* and re-binds the next time it
/// is used: to a window with the same title if there is one, otherwise to a window of the
/// app that no other tab is using.
struct AppTab: Identifiable, Codable, Equatable {
    var id: UUID
    var bundleID: String
    /// App name.
    var name: String
    /// Name the user gave the tab, shown instead of the window title.
    var customName: String?
    /// Last seen window title, used for display and for re-binding.
    var title: String?
    var windowID: CGWindowID?
    /// How to reopen this window after a restart (folder, URLs or file).
    var reopen: Reopen?
    /// Shown side by side with this tab (same workspace) on a wide display: this one on
    /// the left, that one on the right. The sidebar shows the pair as one tab.
    var pairedWith: UUID?
    /// The window is also a tab in other workspaces (a chat app you want everywhere). Such
    /// tabs may re-bind to the same window after a restart instead of competing for it.
    var shared: Bool?
    /// When TabStack closed this window to free memory (its workspace sat idle); the window
    /// is reopened from `reopen` when the workspace is shown again. Seconds since 1970.
    var slept: Double?
    /// Why the window stays open (only hidden) when its idle workspace is put to sleep.
    var keptAwake: String?

    init(bundleID: String, name: String, title: String? = nil, windowID: CGWindowID? = nil) {
        self.id = UUID()
        self.bundleID = bundleID
        self.name = name
        self.title = title
        self.windowID = windowID
    }

    enum CodingKeys: String, CodingKey { case id, bundleID, name, customName, title, windowID, reopen, pairedWith, shared, slept, keptAwake }

    /// Also reads tabs saved by the app-level version (no id / window fields).
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        bundleID = try c.decode(String.self, forKey: .bundleID)
        name = try c.decode(String.self, forKey: .name)
        customName = try c.decodeIfPresent(String.self, forKey: .customName)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        windowID = try c.decodeIfPresent(CGWindowID.self, forKey: .windowID)
        reopen = try c.decodeIfPresent(Reopen.self, forKey: .reopen)
        pairedWith = try c.decodeIfPresent(UUID.self, forKey: .pairedWith)
        shared = try c.decodeIfPresent(Bool.self, forKey: .shared)
        slept = try c.decodeIfPresent(Double.self, forKey: .slept)
        keptAwake = try c.decodeIfPresent(String.self, forKey: .keptAwake)
    }

    /// Identity is the tab, not its changing title.
    static func == (a: AppTab, b: AppTab) -> Bool { a.id == b.id }

    var displayName: String {
        if let customName, !customName.isEmpty { return customName }
        if let title, !title.isEmpty { return title }
        return name
    }
}

/// A saved set of windows. Switching workspaces hides the previous set and brings back
/// the tab that was last selected in the new one.
struct Workspace: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var tabs: [AppTab] = []
    var lastTabID: UUID?
    /// Index into WorkspaceColor.palette. Stored, so reordering keeps each color.
    var color: Int?
    /// Always among the workspaces the sidebar shows.
    var pinned: Bool?
    /// When it was used (seconds since 1970), newest last; feeds the frecency ranking.
    var usage: [Double]?
    /// Claude Code session (local_…) Claude showed when this workspace was last left, shown
    /// again on return; nil until then (a session is picked by project folder).
    var claudeSession: String?
    /// When its windows were last taken off screen (seconds since 1970); idle time counts from here.
    var leftAt: Double?
    /// Whether it is put to sleep when idle; nil = the default (yes, unless pinned).
    var sleeps: Bool?
}

/// Which workspaces the sidebar shows: only a few are kept at hand, the rest stay saved and
/// are reached through search (⌃⌥F). The choice is "frecency", as browsers rank their
/// address-bar suggestions: every use counts, and its weight halves every few days.
enum Frecency {
    static let halfLife: Double = 3 * 24 * 3600
    static let keep = 60
    /// While you stay in a workspace, another use is counted this often.
    static let dwellInterval: Double = 10 * 60

    static var limit: Int {
        let n = UserDefaults.standard.integer(forKey: "activeWorkspaceLimit")
        return n > 0 ? n : 5
    }

    static func score(_ ws: Workspace, now: Double = Date().timeIntervalSince1970) -> Double {
        (ws.usage ?? []).reduce(0) { $0 + pow(0.5, max(0, now - $1) / halfLife) }
    }

    /// How well `query` names a workspace: 0 = no match. Prefix beats word start beats
    /// substring beats letters in order; a tab title match counts a little.
    static func match(_ query: String, _ ws: Workspace) -> Double {
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return 1 }
        let name = ws.name.lowercased()
        if name == q { return 10 }
        if name.hasPrefix(q) { return 8 }
        if name.components(separatedBy: CharacterSet.alphanumerics.inverted).contains(where: { $0.hasPrefix(q) }) { return 6 }
        if name.contains(q) { return 5 }
        if let gaps = subsequenceGaps(q, in: name) { return max(1, 4 - Double(gaps) * 0.3) }
        if ws.tabs.contains(where: { $0.displayName.lowercased().contains(q) || $0.name.lowercased().contains(q) }) { return 1.5 }
        return 0
    }

    /// Letters of `q` appear in order in `s`; returns how many letters were skipped between them.
    private static func subsequenceGaps(_ q: String, in s: String) -> Int? {
        var gaps = 0, started = false
        var it = s.makeIterator()
        for c in q {
            var found = false
            while let x = it.next() {
                if x == c { found = true; break }
                if started { gaps += 1 }
            }
            if !found { return nil }
            started = true
        }
        return gaps
    }
}

enum Layout {
    static let sidebarWidth: CGFloat = 64
    static let columnSpacing: CGFloat = 4
    static let columnPadding: CGFloat = 4

    /// Width while the sidebar shows every workspace as a column, capped to the screen
    /// (beyond that the columns scroll).
    static func expandedWidth(columns: Int, maxWidth: CGFloat) -> CGFloat {
        let n = CGFloat(max(columns, 1))
        let full = n * sidebarWidth + (n - 1) * columnSpacing + 2 * columnPadding
        return min(full, maxWidth)
    }
}

/// A running app and its windows, for the "add" menu.
struct AddableApp {
    let app: NSRunningApplication
    let windows: [(id: CGWindowID, title: String)]
}

final class WorkspaceManager: ObservableObject {
    @Published private(set) var workspaces: [Workspace] = []
    @Published private(set) var currentWorkspaceID = UUID()
    /// Selected tab of the current workspace.
    @Published private(set) var currentID: UUID?
    /// +1 when the last workspace switch went to a later workspace, -1 to an earlier one;
    /// drives the direction of the sidebar's page transition.
    @Published private(set) var workspaceDirection = 1
    @Published private(set) var runningIDs: Set<String> = []
    @Published private(set) var liveWindowIDs: Set<CGWindowID> = []
    /// Owner (bundle id) of each live window, so a tab is only bound to a window of its app.
    private var windowOwners: [CGWindowID: String] = [:]
    @Published private(set) var badges: [String: String] = [:]
    @Published private(set) var trusted = AX.isTrusted

    /// Set by the app delegate, which owns the panels.
    var onToggleSidebar: (() -> Void)?
    /// Opens the settings window, optionally on a workspace. Set by the app delegate.
    var onOpenSettings: ((UUID?) -> Void)?
    /// Opens the workspace search (⌃⌥F). Set by the app delegate.
    var onSearch: (() -> Void)?
    /// Widens the sidebar into the workspace columns (or closes them). Set by the app delegate.
    var onExpandSidebar: (() -> Void)?
    /// Folds the expanded workspace list; returns whether it was expanded.
    var onCollapseSidebar: (() -> Bool)?
    /// How long folding the list takes (AppDelegate's resize animation).
    static let collapseDuration = 0.24
    /// Whether the user wants the sidebar (⌥⌘0). It may still be hidden temporarily
    /// while a full-screen app is in front; layout follows this flag, not visibility.
    var sidebarShown = true
    /// The sidebar is temporarily showing the full workspace list (keyboard switching).
    @Published var expanded = false
    /// Mouse is over the sidebar; keeps the expanded list open. Asked of the app delegate
    /// each time (pointer position against the panel frame) rather than tracked with
    /// SwiftUI's onHover, whose exit event is lost when the panel widens under a resting
    /// pointer — the list then never folded and keyboard switches stopped applying.
    var hoveringSidebar: Bool { pointerOnSidebar?() ?? false }
    /// Set by the app delegate, which owns the panels.
    var pointerOnSidebar: (() -> Bool)?
    /// Auto-hide sidebar (slides out from the left screen edge); off by default.
    static let autoHideKey = "sidebarAutoHide"
    /// The auto-hide setting changed. Set by the app delegate.
    var onAutoHideChanged: (() -> Void)?

    private var iconCache: [String: NSImage] = [:]
    private var timer: Timer?
    /// Bumped on every placement request so stale retry loops stop.
    private var placeToken = 0
    private let watcher = WindowWatcher()
    /// The switch in progress. Until it expires, focus changes are side effects of the
    /// switch itself (apps being hidden hand focus around) and must not move the selection.
    private var pending: (tabID: UUID, until: Date)?

    private enum Keys {
        static let workspaces = "workspaces"
        static let common = "commonWindows"
        static let current = "currentWorkspace"
        static let displays = "displays"
        static let focusedDisplay = "focusedDisplay"
        static let legacyTabs = "tabs"
        static let bootTime = "bootTime"
    }

    init() {
        load()
        // Workspaces on screen never sleep; undo a sleep interrupted by a quit or crash.
        _ = wake(currentWorkspaceID)
        refreshRunning()
        refreshLiveWindows()
        observeWorkspace()
        watcher.onFocusChange = { [weak self] pid in self?.handleFocus(pid: pid, activation: false) }
        watcher.onWindowClosed = { [weak self] in
            self?.noteFocusHandoff()
            // Let the app settle (and AX forget the window) before looking.
            self?.after(0.15) { self?.coverClosedWindow() }
        }
        watcher.onWindowMinimized = { [weak self] in self?.noteFocusHandoff() }
        smartLabels.onChange = { [weak self] in self?.objectWillChange.send() }
        syncWatcher()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.tick() }
        tick()
    }

    var currentWorkspace: Workspace {
        workspaces.first { $0.id == currentWorkspaceID } ?? workspaces[0]
    }

    // MARK: Shown workspaces

    /// The workspaces the sidebar, hotkeys and menus show (in the user's order). Chosen
    /// only at switches, so the list never shuffles while you are just working.
    @Published private(set) var activeIDs: Set<UUID> = []

    var activeWorkspaces: [Workspace] { workspaces.filter { activeIDs.contains($0.id) } }
    var storedWorkspaces: [Workspace] { workspaces.filter { !activeIDs.contains($0.id) } }

    /// Current + pinned first, then the highest frecency, up to the limit.
    func recomputeActive() {
        let now = Date().timeIntervalSince1970
        var chosen: [UUID] = [currentWorkspaceID]
        for ws in workspaces where otherDisplay(showing: ws.id) != nil && !chosen.contains(ws.id) { chosen.append(ws.id) }
        for ws in workspaces where ws.pinned == true && !chosen.contains(ws.id) { chosen.append(ws.id) }
        let ranked = workspaces.enumerated()
            .filter { !chosen.contains($0.element.id) }
            .sorted { a, b in
                let sa = Frecency.score(a.element, now: now), sb = Frecency.score(b.element, now: now)
                return sa != sb ? sa > sb : a.offset < b.offset
            }
        for (_, ws) in ranked where chosen.count < Frecency.limit { chosen.append(ws.id) }
        let set = Set(chosen)
        if set != activeIDs { activeIDs = set }
    }

    private func recordUse(_ id: UUID) {
        let now = Date().timeIntervalSince1970
        guard let i = workspaces.firstIndex(where: { $0.id == id }) else { return }
        var usage = workspaces[i].usage ?? []
        usage.append(now)
        if usage.count > Frecency.keep { usage.removeFirst(usage.count - Frecency.keep) }
        workspaces[i].usage = usage
        save()
    }

    func setPinned(_ id: UUID, _ pinned: Bool) {
        update(id) { $0.pinned = pinned ? true : nil }
        recomputeActive()
    }

    /// Search results: with no query, every workspace by frecency (the recommendation);
    /// otherwise by how well the name matches, weighted by frecency.
    func searchWorkspaces(_ query: String) -> [Workspace] {
        let now = Date().timeIntervalSince1970
        return workspaces.enumerated()
            .map { (ws: $0.element, offset: $0.offset, match: Frecency.match(query, $0.element),
                    frecency: Frecency.score($0.element, now: now)) }
            .filter { $0.match > 0 }
            .sorted { a, b in
                let sa = a.match * (1 + log1p(a.frecency)), sb = b.match * (1 + log1p(b.frecency))
                return sa != sb ? sa > sb : a.offset < b.offset
            }
            .map(\.ws)
    }

    // MARK: Common windows

    /// Windows used all the time (chat apps, one browser window), kept outside the
    /// workspaces. Showing one lays it over the current workspace, which stays current;
    /// putting it away uncovers what was there.
    @Published private(set) var common: [AppTab] = []
    /// The common window laid over the current workspace, if any.
    @Published private(set) var commonID: UUID?
    private var commonShownAt = Date.distantPast
    /// The common window shown last, for ⌃⌥Z.
    private var lastCommonID: UUID?
    /// The window in use before the common one, when no tab here stands for it (the
    /// workspace itself remembers its last tab).
    private var beforeCommon: (pid: pid_t, window: CGWindowID)?

    var commonTab: AppTab? { commonID.flatMap { id in common.first { $0.id == id } } }

    /// Chat apps: one main window each.
    private static let chatApps: Set<String> = [
        "com.tencent.xinWeChat", "com.tencent.qq", "com.tencent.WeWorkMac", "net.whatsapp.WhatsApp",
        "com.electron.lark", "com.larksuite.macos.lark", "com.alibaba.DingTalkMac", "com.apple.MobileSMS",
        "com.tinyspeck.slackmacgap", "ru.keepcoder.Telegram", "org.telegram.desktop", "com.hnc.Discord",
        "com.microsoft.teams2", "jp.naver.line.mac", "com.facebook.archon", "org.whispersystems.signal-desktop",
    ]

    private func isChat(_ tab: AppTab) -> Bool { Self.chatApps.contains(tab.bundleID) }

    /// The common window a display's sidebar highlights.
    func selectedCommonID(on display: DisplayKey) -> UUID? {
        display == focusedDisplay && !focusOutside ? commonID : nil
    }

    /// Whether this tab is still what should be on screen (a switch may be overtaken).
    private func isShowing(_ tab: AppTab) -> Bool {
        commonID.map { $0 == tab.id } ?? (currentID == primary(of: tab).id)
    }

    func showCommon(_ tab: AppTab) {
        // The workspace underneath catches up first.
        if settleTarget != nil { settle() }
        if focusOutside { beforeCommon = outsideWindow() } else if commonID == nil { beforeCommon = nil }
        commonID = tab.id
        lastCommonID = tab.id
        commonShownAt = Date()
        focusOutside = false
        // With `onlyThisWorkspace` off only the shown app stays un-hidden.
        bringUp(tab, alsoHide: allTabs.map(\.bundleID))
    }

    /// The window in front, when it belongs to neither the workspace nor the common windows.
    private func outsideWindow() -> (pid: pid_t, window: CGWindowID)? {
        guard let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier != Bundle.main.bundleIdentifier,
              let w = AX.focusedWindow(pid: app.processIdentifier), let id = AX.windowID(w),
              !(tabs + common).contains(where: { $0.windowID == id }) else { return nil }
        return (app.processIdentifier, id)
    }

    /// ⌃⌥Z: from a common window back to the window in use before it; from anywhere else,
    /// the common window shown last. Returns false when there is none to show.
    func toggleLastCommon() -> Bool {
        if let c = commonTab, !focusOutside {
            if let before = beforeCommon, let app = NSRunningApplication(processIdentifier: before.pid),
               let w = AX.window(before.window, pid: before.pid) {
                beforeCommon = nil
                commonID = nil
                focusOutside = true
                app.unhide()
                AX.raise(w)
                AX.activate(app)
                // Its app may also hold the window gone back to, or one of the workspace's.
                if app.bundleIdentifier != c.bundleID, !tabs.contains(where: { $0.bundleID == c.bundleID }),
                   let common = runningApp(c.bundleID) { putAway(common) }
            } else {
                hideCommon()
            }
            return true
        }
        guard let tab = common.first(where: { $0.id == lastCommonID }) else { return false }
        showCommon(tab)
        return true
    }

    /// Puts the common window away and returns to the workspace's tab.
    func hideCommon() {
        guard let c = commonTab else { return }
        if let tab = tabs.first(where: { $0.id == currentWorkspace.lastTabID }) ?? currentTab ?? tabs.first {
            select(tab)
        } else {
            commonID = nil
            if let app = runningApp(c.bundleID) { putAway(app) }
        }
    }

    func toggleCommon(_ tab: AppTab) {
        if commonID == tab.id, !focusOutside { hideCommon() } else { showCommon(tab) }
    }

    /// ⌃⌥S unfolded the common windows' stack (the pointer does so by itself). Only the
    /// sidebar changes: no window moves until one of them is clicked.
    @Published var commonOpen = false
    /// The one ⌃⌥↑ / ⌃⌥↓ picked in the unfolded stack; shown once the keys are let go.
    @Published private(set) var commonPickID: UUID?

    /// Moves the pick, starting from the common window that is showing, if any.
    @discardableResult
    func pickCommon(_ offset: Int) -> AppTab? {
        guard !common.isEmpty else { return nil }
        let from = commonPickID ?? selectedCommonID(on: focusedDisplay)
        let i = common.firstIndex { $0.id == from }
        let tab = common[i.map { wrap($0 + offset, common.count) } ?? (offset > 0 ? 0 : common.count - 1)]
        commonPickID = tab.id
        return tab
    }

    /// Ends picking and returns the picked window.
    func takeCommonPick() -> AppTab? {
        defer { commonPickID = nil }
        return common.first { $0.id == commonPickID }
    }

    /// ⌃⌥B: shows / puts away the first common window that is not a chat (the browser).
    func toggleCommonBrowser() {
        let others = common.filter { !isChat($0) }
        guard let tab = others.first(where: { AppKind.of($0.bundleID) == .browser }) ?? others.first else {
            HUD.shared.show(title: "还没有常用浏览器窗口", subtitle: "在侧边栏右键浏览器标签，选“设为常用窗口”")
            return
        }
        toggleCommon(tab)
    }

    /// Unread messages of all common windows: the sum of the Dock badges, "•" when none is a number.
    var commonBadge: String? {
        // One Dock badge per app, however many of its windows are here.
        var seen = Set<String>()
        let all = common.filter { seen.insert($0.bundleID).inserted }.compactMap(badge)
        guard !all.isEmpty else { return nil }
        let sum = all.compactMap { Int($0.filter(\.isNumber)) }.reduce(0, +)
        return sum == 0 ? "•" : sum > 99 ? "99+" : "\(sum)"
    }

    /// Takes a window out of every workspace and keeps it as a common window. For a chat app
    /// (one main window) and other single-window apps, every tab of the app goes.
    @discardableResult
    func makeCommon(_ source: AppTab) -> AppTab {
        if let known = common.first(where: { $0.id == source.id || ($0.windowID != nil && $0.windowID == source.windowID) }) {
            return known
        }
        var tab = AppTab(bundleID: source.bundleID, name: source.name, title: source.title, windowID: source.windowID)
        tab.customName = source.customName
        tab.reopen = source.reopen
        let whole = isChat(tab) || Self.singleWindowApps.contains(tab.bundleID)
        let wasShowing = commonID == nil && currentTab.map {
            $0.id == source.id || ($0.windowID != nil && $0.windowID == source.windowID)
        } == true
        common.append(tab)
        for w in workspaces.indices {
            let gone = Set(workspaces[w].tabs.filter {
                $0.id == source.id || (tab.windowID != nil && $0.windowID == tab.windowID)
                    || (whole && $0.bundleID == tab.bundleID)
            }.map(\.id))
            guard !gone.isEmpty else { continue }
            workspaces[w].tabs.removeAll { gone.contains($0.id) }
            for t in workspaces[w].tabs.indices where workspaces[w].tabs[t].pairedWith.map(gone.contains) == true {
                workspaces[w].tabs[t].pairedWith = nil
            }
            if workspaces[w].lastTabID.map(gone.contains) == true { workspaces[w].lastTabID = nil }
            if currentID.map(gone.contains) == true { currentID = nil }
            for d in otherDisplays.keys where otherDisplays[d]?.tab.map(gone.contains) == true { otherDisplays[d]?.tab = nil }
        }
        if currentID == nil { currentID = shownTabs(currentWorkspace).first?.id }
        save()
        syncWatcher()
        if wasShowing { showCommon(tab) }
        return tab
    }

    /// Makes the window in front a common window.
    func makeFrontWindowCommon() {
        guard AX.isTrusted else { AX.requestTrust(); return }
        guard let app = NSWorkspace.shared.frontmostApplication, let bundleID = app.bundleIdentifier,
              bundleID != Bundle.main.bundleIdentifier,
              let w = AX.focusedWindow(pid: app.processIdentifier), let id = AX.windowID(w) else { NSSound.beep(); return }
        let source = allTabs.first { $0.windowID == id }
            ?? AppTab(bundleID: bundleID, name: app.localizedName ?? bundleID, title: AX.title(w), windowID: id)
        showCommon(makeCommon(source))
    }

    /// Stops keeping a window as common; with a workspace it becomes a tab there.
    func removeCommon(_ tab: AppTab, to workspaceID: UUID? = nil) {
        let wasShown = commonID == tab.id
        if wasShown { hideCommon() }
        common.removeAll { $0.id == tab.id }
        if wasShown { commonID = nil }
        if let workspaceID {
            update(workspaceID) { ws in
                guard tab.windowID == nil || !ws.tabs.contains(where: { $0.windowID == tab.windowID }) else { return }
                ws.tabs.append(tab)
            }
            if wasShown, workspaceID == currentWorkspaceID { select(tab) }
        } else if !wasShown || !tabs.contains(where: { $0.bundleID == tab.bundleID }) {
            // No tab stands for it any more: don't leave it hidden.
            runningApp(tab.bundleID)?.unhide()
        }
        save()
        syncWatcher()
    }

    func moveCommon(_ tab: AppTab, by offset: Int) {
        guard let i = common.firstIndex(where: { $0.id == tab.id }), common.indices.contains(i + offset) else { return }
        common.swapAt(i, i + offset)
        save()
    }

    // MARK: Closing a window (⌃⌥D)

    /// Closes the focused window and removes every tab bound to it; then, like closing a
    /// browser tab, shows the neighboring tab. A window that other workspaces also hold
    /// (WeChat, Claude) is not closed: its tab just leaves this workspace.
    func closeFocusedWindow() {
        guard AX.isTrusted else { AX.requestTrust(); return }
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier != Bundle.main.bundleIdentifier,
              let w = AX.focusedWindow(pid: app.processIdentifier) else { NSSound.beep(); return }
        let title = AX.title(w)
        var next: AppTab?
        if let id = AX.windowID(w) {
            // A common window is kept: ⌃⌥D only puts it away.
            if commonTab?.windowID == id { hideCommon(); return }
            if let i = tabs.firstIndex(where: { $0.windowID == id }), tabs[i].id == currentID, tabs.count > 1 {
                next = i + 1 < tabs.count ? tabs[i + 1] : tabs[i - 1]
            }
            if let tab = tabs.first(where: { $0.windowID == id }),
               workspaces.contains(where: { ws in ws.id != currentWorkspaceID && ws.tabs.contains { $0.windowID == id } }) {
                removeSharedTab(tab, next: next)
                return
            }
            for ws in workspaces {
                for tab in ws.tabs where tab.windowID == id { removeTab(tab.id, from: ws.id) }
            }
        }
        guard AX.close(w) else { NSSound.beep(); return }
        HUD.shared.show(title: "已关闭", subtitle: title.isEmpty ? app.localizedName : title,
                        icon: app.bundleIdentifier.map { icon(for: $0) })
        if let next { after(0.3) { [weak self] in self?.select(next) } }
    }

    /// ⌃⌥D on a window other workspaces also hold: drops it from this workspace only and
    /// puts it out of sight (unless another tab here still uses its app).
    private func removeSharedTab(_ tab: AppTab, next: AppTab?) {
        let name = currentWorkspace.name
        remove(tab)
        let stillHere = tabs.contains { $0.bundleID == tab.bundleID }
        HUD.shared.show(title: "已从“\(name)”移除", subtitle: "\(tab.displayName)（其他工作区仍保留）",
                        icon: icon(for: tab.bundleID))
        if let next, let live = tabs.first(where: { $0.id == next.id }) {
            select(live, alsoHide: stillHere ? [] : [tab.bundleID])
        } else if !stillHere, let app = runningApp(tab.bundleID) {
            putAway(app)
        }
    }

    /// The shown window was closed (red button, ⌘W): whatever sat behind it, often windows
    /// of other workspaces (same app, so they can't be hidden), shows through. Cover it
    /// with the neighboring tab, as ⌃⌥D does. The closed tab stays and can be restored.
    private func coverClosedWindow() {
        refreshLiveWindows()
        if let c = commonTab {
            // Chat apps keep a closed window around, ordered out.
            if !isBound(c) || c.windowID.map(AX.isOrderedOut) == true { hideCommon() }
            return
        }
        guard let id = currentID, let cur = tabs.first(where: { $0.id == id }) else { return }
        if isBound(cur) || partner(of: cur).map(isBound) == true { return } // still showing
        let list = shownTabs(currentWorkspace)
        guard let i = list.firstIndex(where: { $0.id == id }) else { return }
        let order = Array(list[(i + 1)...]) + Array(list[..<i].reversed())
        // Only tabs whose window is open: covering must not launch or restore anything.
        guard let next = order.first(where: { runningIDs.contains($0.bundleID) && isBound($0) }) else { return }
        select(next)
    }

    /// Drag-to-reorder in the sidebar: puts `tabID` where `targetID` is.
    func moveTab(_ tabID: UUID, onto targetID: UUID) {
        updateCurrent { ws in
            guard let from = ws.tabs.firstIndex(where: { $0.id == tabID }),
                  let to = ws.tabs.firstIndex(where: { $0.id == targetID }), from != to else { return }
            ws.tabs.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
        }
    }

    var tabs: [AppTab] { currentWorkspace.tabs }

    var currentTab: AppTab? { tabs.first { $0.id == currentID } }

    private func updateCurrent(_ change: (inout Workspace) -> Void) {
        guard let i = workspaces.firstIndex(where: { $0.id == currentWorkspaceID }) else { return }
        change(&workspaces[i])
        save()
    }

    /// Applies `change` to the tab with this id, in whichever workspace holds it.
    func updateTab(_ id: UUID, _ change: (inout AppTab) -> Void) {
        if let c = common.firstIndex(where: { $0.id == id }) {
            change(&common[c])
            save()
            return
        }
        for w in workspaces.indices {
            if let t = workspaces[w].tabs.firstIndex(where: { $0.id == id }) {
                change(&workspaces[w].tabs[t])
                save()
                return
            }
        }
    }

    // MARK: Switching tabs

    /// Switches to `tab`. `alsoHide` lists extra apps (bundle ids) to hide in the same
    /// motion: the apps of the workspace being left.
    func select(_ tab: AppTab, alsoHide: [String] = []) {
        if settleTarget != nil {
            settleTarget = .some(tab.id)
            settle()
            return
        }
        currentID = primary(of: tab).id
        commonID = nil
        focusOutside = false
        updateCurrent { $0.lastTabID = tab.id } // which half of a pair had focus
        bringUp(tab, alsoHide: alsoHide)
    }

    /// The windows' part of showing a tab of the workspace or a common window.
    private func bringUp(_ tab: AppTab, alsoHide: [String]) {
        guard AX.isTrusted else { AX.requestTrust(); return }

        pending = (tab.id, Date().addingTimeInterval(1.2))

        // The sidebar highlight already moved; the windows change behind the curtain.
        // Nothing to cover when that exact window is already in front.
        let alreadyFront: Bool = {
            guard alsoHide.isEmpty, let app = runningApp(tab.bundleID), app.isActive,
                  let w = AX.focusedWindow(pid: app.processIdentifier) else { return false }
            return AX.windowID(w) == tab.windowID
        }()
        if !alreadyFront, let frame = contentFrameCocoa {
            SwitchCurtain.shared.cover(frame, icon: icon(for: tab.bundleID)) { [weak self] in
                self?.performSwitch(to: tab, alsoHide: alsoHide)
            }
        } else {
            performSwitch(to: tab, alsoHide: alsoHide)
        }
    }

    private func performSwitch(to tab: AppTab, alsoHide: [String]) {
        guard isShowing(tab) else { return } // superseded by a newer switch
        // At full speed before they have to draw, not only once they are shown.
        for id in onlyThisWorkspace ? Set(tabs.map(\.bundleID)).union([tab.bundleID]) : [tab.bundleID] { throttle.release(id) }
        if onlyThisWorkspace {
            showWholeWorkspace { [weak self] in self?.finishSwitch(to: tab, alsoHide: alsoHide) }
        } else {
            finishSwitch(to: tab, alsoHide: alsoHide)
        }
    }

    private func finishSwitch(to tab: AppTab, alsoHide: [String]) {
        guard isShowing(tab) else { return }

        // Activate the target *before* hiding the others: hiding the frontmost app makes
        // macOS hand focus to some other app first.
        if let app = runningApp(tab.bundleID) {
            app.unhide()
            AX.activate(app)
            syncClaudeSession(showing: tab)
            place(tab)
        } else {
            launch(tab)
        }

        if onlyThisWorkspace {
            // Every app of another workspace is put away, not only those of the one left:
            // a window opened from elsewhere (a Notion page, say) must not linger here.
            let others = Set(allTabs.map(\.bundleID) + alsoHide).subtracting(shownApps)
            let panels = AX.pidsShowingPanels()
            for id in others { if let app = runningApp(id) { putAway(app, panels: panels) } }
            return
        }

        // Other apps are hidden. Other tabs of the *same* app can't be hidden one by one;
        // they share the content frame, so the raised window simply covers them.
        var shown: Set<String> = [tab.bundleID]
        if isWide(focusedDisplay), let p = partner(of: tab) { shown.insert(p.bundleID) }
        let others = Set((tabs + common).map(\.bundleID) + alsoHide).subtracting(shown)
            .subtracting(appsOnOtherDisplays)
        for id in others { runningApp(id)?.hide() }
    }

    // MARK: Mission Control

    /// Mission Control shows every window of every app that is not hidden, minimized
    /// windows excepted. With this on (the default), it shows the current workspace and
    /// nothing else: all of the workspace's apps stay un-hidden (the selected window
    /// covers the others in the content area), the windows those apps have in other
    /// workspaces are minimized, and the apps of other workspaces are hidden. Off: only
    /// the selected tab's app is shown, as before.
    static let onlyThisWorkspaceKey = "onlyThisWorkspace"
    var onlyThisWorkspace: Bool { UserDefaults.standard.object(forKey: Self.onlyThisWorkspaceKey) as? Bool ?? true }

    /// Windows TabStack minimized because they belong to another workspace. Only these are
    /// brought back; a window the user minimized stays minimized. Kept across launches.
    private var parked: Set<CGWindowID> = Set(
        (UserDefaults.standard.array(forKey: "parkedWindows") as? [Int] ?? []).map { CGWindowID($0) })

    private func saveParked() {
        UserDefaults.standard.set(parked.map { Int($0) }, forKey: "parkedWindows")
    }

    /// Apps with windows on screen: this workspace's and those shown on other displays.
    private var shownApps: Set<String> {
        Set(tabs.map(\.bundleID)).union(appsOnOtherDisplays).union(commonTab.map { [$0.bundleID] } ?? [])
    }

    /// Window ids that belong on screen: tabs of this workspace and of the other displays'.
    private var shownWindowIDs: Set<CGWindowID> {
        let ids = Set(otherDisplays.values.map(\.workspace)).union([currentWorkspaceID])
        // A common window of an app that is on screen anyway (the browser) belongs to every
        // workspace: it stays behind the others instead of being minimized at each switch.
        let apps = shownApps
        return Set(workspaces.filter { ids.contains($0.id) }.flatMap { $0.tabs.compactMap(\.windowID) })
            .union(common.filter { apps.contains($0.bundleID) }.compactMap(\.windowID))
    }

    /// Un-hides this workspace's apps, minimizing first their windows that belong only to
    /// other workspaces and bringing back the ones parked earlier that belong here. An app
    /// with windows to change is hidden while that happens, so neither the minimize nor
    /// the restore animation plays over the window in front; `done` runs afterwards.
    private func showWholeWorkspace(_ done: @escaping () -> Void) {
        let keep = shownWindowIDs
        let foreign = Set(allTabs.compactMap(\.windowID)).subtracting(keep)
        var changes: [(app: NSRunningApplication, minimize: [(AXUIElement, CGWindowID)], restore: [(AXUIElement, CGWindowID)])] = []
        for id in Set((tabs + [commonTab].compactMap { $0 }).map(\.bundleID)) {
            guard let app = runningApp(id) else { continue }
            var minimize: [(AXUIElement, CGWindowID)] = []
            var restore: [(AXUIElement, CGWindowID)] = []
            for w in AX.windowsIncludingHidden(pid: app.processIdentifier) {
                guard let wid = AX.windowID(w) else { continue }
                let minimized = (AX.attr(w, kAXMinimizedAttribute) as Bool?) == true
                // A full-screen window keeps to its own Space, out of this desktop's way, and
                // can't be minimized without leaving full screen.
                if foreign.contains(wid), !minimized, !AX.isFullScreen(w) {
                    minimize.append((w, wid))
                } else if keep.contains(wid), parked.contains(wid) {
                    if minimized { restore.append((w, wid)) } else { parked.remove(wid) }
                }
            }
            if minimize.isEmpty, restore.isEmpty {
                if app.isHidden { app.unhide() }
            } else {
                changes.append((app, minimize, restore))
                if !app.isHidden { app.hide() }
            }
        }
        guard !changes.isEmpty else { saveParked(); done(); return }
        noteFocusHandoff()

        // Hiding takes effect a moment later; change the windows only once it has.
        func apply(attempt: Int) {
            if attempt < 15, changes.contains(where: { !$0.app.isHidden && !$0.app.isTerminated }) {
                after(0.02) { apply(attempt: attempt + 1) }
                return
            }
            for c in changes {
                for (w, wid) in c.minimize where AX.set(w, kAXMinimizedAttribute, kCFBooleanTrue) { parked.insert(wid) }
                for (w, wid) in c.restore {
                    _ = AX.set(w, kAXMinimizedAttribute, kCFBooleanFalse)
                    parked.remove(wid)
                }
            }
            saveParked()
            after(0.03) {
                for c in changes { c.app.unhide() }
                done()
            }
        }
        apply(attempt: 0)
    }

    /// A window restored in the background for another workspace, while its app is on
    /// screen here: minimize it so it stays out of Mission Control.
    private func park(_ w: AXUIElement) {
        guard let wid = AX.windowID(w), !shownWindowIDs.contains(wid) else { return }
        if AX.set(w, kAXMinimizedAttribute, kCFBooleanTrue) {
            parked.insert(wid)
            saveParked()
        }
    }

    /// Puts away an app of another workspace by hiding it. An app that shows a panel of its
    /// own (an edge panel, a palette) is kept shown instead, with its windows parked, when
    /// those are all tabs of other workspaces: the panel shows itself again whenever its app
    /// likes, which would un-hide the app and bring back every window it has.
    /// `panels`: `AX.pidsShowingPanels()`, when the caller already has it.
    private func putAway(_ app: NSRunningApplication, panels: Set<pid_t>? = nil) {
        guard !app.isHidden else { return }
        if onlyThisWorkspace, AX.isTrusted,
           (panels ?? AX.pidsShowingPanels()).contains(app.processIdentifier) {
            let found = windowsElsewhere(of: app)
            if !found.others {
                parkShown(app, found.park)
                return
            }
        }
        app.hide()
    }

    /// The app's windows on screen that are tabs of other workspaces only; `others` tells
    /// whether it has any further window on screen.
    private func windowsElsewhere(of app: NSRunningApplication) -> (park: [(AXUIElement, CGWindowID)], others: Bool) {
        let foreign = Set(allTabs.compactMap(\.windowID)).subtracting(shownWindowIDs)
        var park: [(AXUIElement, CGWindowID)] = []
        var others = false
        for w in AX.windows(pid: app.processIdentifier) {
            // A full-screen window keeps to its own Space and can't be minimized as it is.
            guard (AX.attr(w, kAXMinimizedAttribute) as Bool?) != true, !AX.isFullScreen(w) else { continue }
            if let wid = AX.windowID(w), foreign.contains(wid) { park.append((w, wid)) } else { others = true }
        }
        return (park, others)
    }

    /// Apps being parked by `parkShown` right now.
    private var parking: Set<pid_t> = []

    /// Parks (minimizes) these windows of an app that stays shown. The app is hidden
    /// meanwhile so the minimize animation doesn't play; the workspace the windows belong to
    /// brings them back (see `showWholeWorkspace`).
    private func parkShown(_ app: NSRunningApplication, _ windows: [(AXUIElement, CGWindowID)]) {
        let pid = app.processIdentifier
        guard !windows.isEmpty, !parking.contains(pid) else { return }
        parking.insert(pid)
        if !app.isHidden { app.hide() }
        func apply(attempt: Int) {
            if attempt < 15, !app.isHidden, !app.isTerminated {
                after(0.02) { apply(attempt: attempt + 1) }
                return
            }
            for (w, wid) in windows where AX.set(w, kAXMinimizedAttribute, kCFBooleanTrue) { parked.insert(wid) }
            saveParked()
            after(0.03) { [weak self] in
                app.unhide()
                self?.parking.remove(pid)
            }
        }
        apply(attempt: 0)
    }

    /// An app of another workspace came back on its own rather than being brought forward:
    /// a panel of its (an edge panel, a palette) showed itself, which un-hides the app and
    /// with it every window it has. Its windows of other workspaces are parked again, and the
    /// app stays shown along with its panel. ⌘Tab, the Dock and clicks un-hide an app by
    /// activating it; those are focus changes (`handleFocus`).
    private func cameBackUnasked(_ app: NSRunningApplication) {
        guard onlyThisWorkspace, AX.isTrusted, !parking.contains(app.processIdentifier),
              let id = app.bundleIdentifier, allTabs.contains(where: { $0.bundleID == id }) else { return }
        // Activation comes along with the un-hide it causes; give it a moment to show.
        after(0.25) { [weak self] in
            guard let self, self.pending == nil, !app.isHidden, !app.isTerminated, !app.isActive,
                  NSWorkspace.shared.frontmostApplication != app, !AX.isFrontmost(app),
                  !self.shownApps.contains(id) else { return }
            self.parkShown(app, self.windowsElsewhere(of: app).park)
        }
    }

    /// The setting was turned off: bring back every parked window and show only the
    /// selected tab's app again.
    func onlyThisWorkspaceChanged() {
        if onlyThisWorkspace {
            if let tab = currentTab { select(tab) }
            return
        }
        for id in Set(allTabs.map(\.bundleID)) {
            guard let app = runningApp(id) else { continue }
            for w in AX.windowsIncludingHidden(pid: app.processIdentifier) {
                if let wid = AX.windowID(w), parked.contains(wid) { _ = AX.set(w, kAXMinimizedAttribute, kCFBooleanFalse) }
            }
        }
        parked = []
        saveParked()
        if let tab = currentTab { select(tab) }
    }

    func selectIndex(_ index: Int) {
        let shown = shownTabs(currentWorkspace)
        guard shown.indices.contains(index) else { return }
        select(shown[index])
    }

    /// Moves to the previous (-1) or next (+1) tab of the current workspace, wrapping around.
    @discardableResult
    func cycleTab(_ offset: Int) -> AppTab? {
        // With a common window up, the same keys go through those.
        if common.count > 1, let i = common.firstIndex(where: { $0.id == commonID }) {
            let tab = common[wrap(i + offset, common.count)]
            showCommon(tab)
            return tab
        }
        let tabs = shownTabs(currentWorkspace)
        guard !tabs.isEmpty else { return nil }
        let i = tabs.firstIndex { $0.id == currentID }
        let next = i.map { wrap($0 + offset, tabs.count) } ?? (offset > 0 ? 0 : tabs.count - 1)
        let tab = tabs[next]
        select(tab)
        return tab
    }

    /// Moves to the previous (-1) or next (+1) workspace, wrapping around.
    @discardableResult
    func cycleWorkspace(_ offset: Int) -> Workspace? {
        let shown = activeWorkspaces
        guard shown.count > 1,
              let i = shown.firstIndex(where: { $0.id == currentWorkspaceID }) else { return nil }
        let ws = shown[wrap(i + offset, shown.count)]
        switchWorkspace(ws.id)
        return ws
    }

    private func wrap(_ i: Int, _ n: Int) -> Int { ((i % n) + n) % n }

    // MARK: Switching workspaces

    /// How long the windows wait after a workspace switch (`switchDelay` seconds, and
    /// while ⌃/⌥ are still held), so flipping through workspaces only moves the sidebar.
    static let switchDelayKey = "switchDelay"
    var switchDelay: Double { UserDefaults.standard.object(forKey: Self.switchDelayKey) as? Double ?? 0.4 }

    /// The workspace whose windows are actually on screen; differs from
    /// `currentWorkspaceID` while a switch waits to be applied.
    private(set) var shownWorkspaceID: UUID?
    /// Apps of the workspaces passed through since the windows last changed.
    private var settleLeaving: Set<String> = []
    private var settleSwapped = false
    private var settleToken = 0
    /// The tab a waiting switch will show; nil when no switch waits.
    private(set) var settleTarget: UUID??

    /// Switches workspace; `tabID` picks the tab to show there instead of the last one used.
    /// The sidebar moves at once; the windows follow once the user stops switching, unless
    /// `immediate` (a choice already made: a search pick, a followed focus, a script).
    func switchWorkspace(_ id: UUID, to tabID: UUID? = nil, immediate: Bool = false) {
        if id == currentWorkspaceID {
            if settleTarget != nil {
                if let tabID { settleTarget = .some(tabID) }
                if immediate { settle() }
            } else if let tab = tabs.first(where: { $0.id == tabID }) {
                select(tab)
            } else if commonID != nil {
                hideCommon()
            }
            return
        }
        guard let next = workspaces.first(where: { $0.id == id }) else { return }
        let from = workspaces.firstIndex { $0.id == currentWorkspaceID } ?? 0
        let to = workspaces.firstIndex { $0.id == id } ?? 0
        workspaceDirection = to >= from ? 1 : -1
        if shownWorkspaceID == nil { shownWorkspaceID = currentWorkspaceID }

        // Shown on another display already: the two displays trade workspaces, windows and all.
        if let d = otherDisplay(showing: id) {
            otherDisplays[d] = DisplayState(workspace: currentWorkspaceID, tab: currentID)
            settleSwapped = true
        }
        settleLeaving.formUnion(tabs.map(\.bundleID))
        if let c = commonTab {
            settleLeaving.insert(c.bundleID)
            commonID = nil
        }
        currentWorkspaceID = id
        recordUse(id)
        recomputeActive()
        save()

        let target = next.tabs.first(where: { $0.id == tabID })
            ?? next.tabs.first(where: { $0.id == next.lastTabID }) ?? next.tabs.first
        currentID = target.map { primary(of: $0).id }
        settleTarget = .some(target?.id)
        settleToken += 1
        if immediate || switchDelay <= 0 {
            settle()
        } else {
            waitToSettle(token: settleToken, at: Date().addingTimeInterval(switchDelay))
        }
    }

    /// Holds focus handling off (the old windows are still in front) and applies the
    /// switch once the delay is over and the switching keys are released.
    private func waitToSettle(token: Int, at due: Date) {
        guard token == settleToken, settleTarget != nil else { return }
        // Still choosing: switching keys held, or the pointer on the expanded list.
        let held = !NSEvent.modifierFlags.intersection([.control, .option]).isEmpty
            || (expanded && hoveringSidebar)
        if Date() >= due, !held {
            // The workspace list folds away first; the windows change after it.
            if onCollapseSidebar?() == true {
                pending = (currentID ?? UUID(), Date().addingTimeInterval(1))
                after(Self.collapseDuration) { [weak self] in
                    guard let self, token == self.settleToken else { return }
                    self.settle()
                }
            } else {
                settle()
            }
            return
        }
        pending = (currentID ?? UUID(), Date().addingTimeInterval(1))
        let wait = held ? 0.08 : max(0.02, due.timeIntervalSinceNow)
        after(wait) { [weak self] in self?.waitToSettle(token: token, at: due) }
    }

    /// Makes the windows match the sidebar: shows the current workspace, puts away the
    /// apps of every workspace passed through since the windows last changed.
    private func settle() {
        guard let wanted = settleTarget else { return }
        settleTarget = nil
        settleToken += 1
        let id = currentWorkspaceID
        if let shown = shownWorkspaceID, shown != id {
            update(shown) { $0.leftAt = Date().timeIntervalSince1970 }
            rememberClaudeSession(leaving: shown)
            after(1) { [weak self] in self?.snapshotBrowsers() }
        }
        shownWorkspaceID = id
        let woke = wake(id)
        let ws = currentWorkspace
        let target = ws.tabs.first(where: { $0.id == wanted })
            ?? ws.tabs.first(where: { $0.id == ws.lastTabID }) ?? ws.tabs.first
        if settleSwapped {
            settleSwapped = false
            for (d, state) in otherDisplays { gather(state.workspace, onto: d, raise: state.tab) }
            gather(id, onto: focusedDisplay, except: target?.id)
        }
        let keep = Set(tabs.map(\.bundleID)).union(appsOnOtherDisplays)
        let leaving = Array(settleLeaving.subtracting(keep))
        settleLeaving = []
        if let target {
            select(target, alsoHide: leaving)
            // Windows put to sleep come back whatever the setting: closing them was ours.
            if !woke.isEmpty || UserDefaults.standard.object(forKey: "restoreOnSwitch") as? Bool ?? true {
                after(0.6) { [weak self] in self?.restoreMissingWindows(in: id, except: target.id, including: woke) }
            }
        } else {
            // Empty workspace: nothing to show, just put the old set away.
            for id in leaving { if let app = runningApp(id) { putAway(app) } }
        }
    }

    func switchWorkspace(index: Int) {
        let shown = activeWorkspaces
        guard shown.indices.contains(index) else { return }
        switchWorkspace(shown[index].id)
    }

    func newWorkspace() {
        guard let name = Dialogs.prompt(title: "新建工作区", message: "给这组窗口起个名字", value: "工作区 \(workspaces.count + 1)")
        else { return }
        switchWorkspace(createWorkspace(named: name), immediate: true)
    }

    func renameCurrentWorkspace() {
        guard let name = Dialogs.prompt(title: "重命名工作区", message: "", value: currentWorkspace.name) else { return }
        updateCurrent { $0.name = name }
    }

    func deleteCurrentWorkspace() {
        guard workspaces.count > 1,
              Dialogs.confirm(title: "删除工作区“\(currentWorkspace.name)”？", message: "只删除这组标签，不会关闭其中的窗口或应用。")
        else { return }
        let removed = currentWorkspaceID
        switchWorkspace(fallbackWorkspace(for: removed), immediate: true)
        workspaces.removeAll { $0.id == removed }
        assignDisplays()
        save()
        recomputeActive()
        syncWatcher()
    }

    func moveCurrentWorkspace(by offset: Int) {
        guard let i = workspaces.firstIndex(where: { $0.id == currentWorkspaceID }) else { return }
        let j = i + offset
        guard workspaces.indices.contains(j) else { return }
        workspaces.swapAt(i, j)
        save()
    }

    // MARK: Windows of a tab

    /// Every tab there is: all workspaces' and the common windows.
    var allTabs: [AppTab] { workspaces.flatMap(\.tabs) + common }

    /// Windows that some tab (in any workspace) is bound to.
    func claimedWindowIDs(except tabID: UUID? = nil) -> Set<CGWindowID> {
        // Single-window apps (Claude, Codex) are shared: every workspace's tab shows the one
        // window. Shared tabs of one app don't take a window away from each other either,
        // nor do tabs that held the same window (they move to the new one together).
        let me = tabID.flatMap { id in allTabs.first { $0.id == id } }
        return Set(allTabs.filter { t in
            t.id != tabID && !Self.singleWindowApps.contains(t.bundleID)
                && !(me?.shared == true && t.shared == true && t.bundleID == me?.bundleID)
                && !(me?.windowID != nil && t.windowID == me?.windowID)
        }.compactMap(\.windowID))
    }

    /// Apps used through one main window, which every workspace may hold as a tab.
    static let singleWindowApps: Set<String> = [
        ClaudeSessions.bundleID,
        "com.openai.codex", // ChatGPT / Codex
        "com.openai.chat",  // older ChatGPT builds
    ]

    func isBound(_ tab: AppTab) -> Bool {
        tab.windowID.map { isLive($0, of: tab.bundleID) } ?? false
    }

    /// The window exists and belongs to that app. An id alone is not enough: ids restart
    /// from small numbers after a reboot, so an old id may now name another app's window.
    private func isLive(_ id: CGWindowID, of bundleID: String) -> Bool {
        guard liveWindowIDs.contains(id) else { return false }
        // Owner unknown (window seen by AX before the next refresh): trust the id.
        // Helper processes count as the app (Steam draws its window from
        // com.valvesoftware.steam.helper).
        return windowOwners[id].map { $0.isEmpty || $0 == bundleID || $0.hasPrefix(bundleID + ".") } ?? true
    }

    /// Whether clicking the tab can show something right away: the app runs and the window
    /// still exists, or the tab is waiting to be bound to one.
    func isAvailable(_ tab: AppTab) -> Bool {
        runningIDs.contains(tab.bundleID) && (tab.windowID == nil || isBound(tab))
    }

    private enum Resolution {
        case window(AXUIElement)
        /// A restore was started (or is in progress) and its window hasn't appeared yet.
        case restoring
        /// The app has no windows at all (yet).
        case noWindows
        /// Every window of the app already belongs to another tab.
        case allClaimed
        /// Nothing matches and the tab knows how to reopen its own window, so it must not
        /// grab an unrelated one (background passes only).
        case unmatched
        /// The tab's window still exists but its AX element can't be reached (yet): the app
        /// is still un-hiding, or keeps no element for it. Never rebind or reopen then.
        case outOfReach
    }

    /// Restores in flight: windows the app had before (anything else is new) and when to
    /// give up. `background` restores hide their app once the window is bound.
    var restoring: [UUID: (before: Set<CGWindowID>, until: Date, wasRunning: Bool, background: Bool)] = [:]

    func isRestorable(_ tab: AppTab) -> Bool { !(tab.reopen?.isEmpty ?? true) }

    /// Finds the tab's window, re-binding an unbound tab when needed. `interactive` (the user
    /// asked for this tab) may start a restore; background passes only recognize windows.
    private func resolve(_ tab: AppTab, pid: pid_t, interactive: Bool) -> Resolution {
        let windows = AX.windows(pid: pid)
        if let id = tab.windowID, let w = windows.first(where: { AX.windowID($0) == id }) {
            return .window(w)
        }
        // AXWindows never lists a window on another Space (native full screen, another
        // desktop), nor, for some apps, the windows of a hidden app. A window that still
        // exists and is shown somewhere is still this tab's: reach it by id, and never
        // re-bind the tab or reopen its window meanwhile (that made a full-screen window's
        // tab open a duplicate from its recipe). Ordered-out windows belong to no Space and
        // go on to the usual re-binding.
        if let id = tab.windowID, isBound(tab), AX.isOnSpace(id) {
            guard let w = AX.window(id, pid: pid) else { return .outOfReach }
            // Closed but kept by its app: its element still answers, but raising it shows
            // nothing (see `place`). Looks the same for a moment while the app un-hides.
            if NSRunningApplication(processIdentifier: pid)?.isHidden == false, AX.isOrderedOut(id),
               (AX.attr(w, kAXMinimizedAttribute) as Bool?) != true { return .outOfReach }
            return .window(w)
        }
        var claimed = claimedWindowIDs(except: tab.id)
        // A window that appeared during another tab's restore is that tab's: terminals
        // all open with the same title, so a title match alone would steal it.
        for (other, r) in restoring where other != tab.id && r.wasRunning
            && allTabs.first(where: { $0.id == other })?.bundleID == tab.bundleID {
            claimed.formUnion(windows.compactMap(AX.windowID).filter { !r.before.contains($0) })
        }
        let free = windows.filter { AX.windowID($0).map { !claimed.contains($0) } ?? false }

        // 1. A window that is recognizably this tab's (title, project folder, file, URLs).
        if let w = match(tab, among: free) { return bindResolved(tab, w) }

        // 2. A window that appeared since our restore started.
        if let r = restoring[tab.id] {
            if AppKind.of(tab.bundleID) != .editor, r.wasRunning,
               let w = free.first(where: { AX.windowID($0).map { !r.before.contains($0) } ?? false }) {
                return bindResolved(tab, w)
            }
            if Date() < r.until { return .restoring }
            restoring[tab.id] = nil
        }

        // 3. Reopen what the tab remembers instead of taking someone else's window.
        if isRestorable(tab) {
            guard interactive else { return .unmatched }
            startRestore(tab, background: false)
            return .restoring
        }

        // 4. Apps without a recipe: any free window will do.
        if windows.isEmpty { return .noWindows }
        guard let pick = free.first else { return .allClaimed }
        return bindResolved(tab, pick)
    }

    private func bindResolved(_ tab: AppTab, _ w: AXUIElement) -> Resolution {
        guard let id = AX.windowID(w) else { return .unmatched }
        bind(tab.id, to: id, title: AX.title(w))
        if let r = restoring.removeValue(forKey: tab.id), r.background { settleRestored(tab, w) }
        return .window(w)
    }

    /// A window restored in the background opens wherever its app puts it (a terminal:
    /// small, top left). Fit it into its workspace's content area like the others; then
    /// keep it out of the way: hide its app, or, when that app is on screen, put the
    /// window that was in front back on top.
    private func settleRestored(_ tab: AppTab, _ w: AXUIElement) {
        let ws = workspace(containing: tab.id)
        let display = ws.flatMap { $0.id == currentWorkspaceID ? focusedDisplay : otherDisplay(showing: $0.id) }
            ?? focusedDisplay
        if let frame = frame(for: tab, on: display).map(AX.toAX), !AX.isFullScreen(w) {
            AX.setFrame(w, frame, center: false)
        }
        let onScreen = onlyThisWorkspace ? shownApps
            : Set([currentTab, currentTab.flatMap(partner), commonTab].compactMap { $0?.bundleID }).union(appsOnOtherDisplays)
        if !onScreen.contains(tab.bundleID) {
            if let app = runningApp(tab.bundleID) { putAway(app) }
            return
        }
        if onlyThisWorkspace, let wid = AX.windowID(w), !shownWindowIDs.contains(wid) {
            park(w)
            return
        }
        // Same app as what is showing: raise the shown windows again, the selected one last.
        var front: [AppTab] = otherDisplays.values.compactMap { s in allTabs.first { $0.id == s.tab } }
        if let cur = currentTab {
            let focused = currentWorkspace.tabs.first { $0.id == currentWorkspace.lastTabID } ?? cur
            front += [cur, partner(of: cur)].compactMap { $0 }.filter { $0.id != focused.id } + [focused]
        }
        if let c = commonTab { front.append(c) }
        for t in front where t.bundleID == tab.bundleID && t.id != tab.id {
            guard let wid = t.windowID, let app = runningApp(t.bundleID),
                  let win = AX.windows(pid: app.processIdentifier).first(where: { AX.windowID($0) == wid }) else { continue }
            AXUIElementPerformAction(win, kAXRaiseAction as CFString)
        }
    }

    /// A title without what changes on its own: a terminal's trailing " — 204×63" size.
    static func stableTitle(_ t: String) -> String {
        t.replacingOccurrences(of: #" — \d+×\d+$"#, with: "", options: .regularExpression)
    }

    /// The free window that is recognizably this tab's, if any. `titleOnly` is the first
    /// pass after a restart, so tabs whose title still matches get their window before
    /// weaker fingerprints are tried.
    private func match(_ tab: AppTab, among free: [AXUIElement], titleOnly: Bool = false) -> AXUIElement? {
        if let t = tab.title.map(Self.stableTitle), !t.isEmpty {
            let hits = free.filter { Self.stableTitle(AX.title($0)) == t }
            // Several windows with one title (terminals in the same folder) say nothing about
            // which is this tab's, unless the exact title (with size) singles one out.
            if hits.count == 1 { return hits[0] }
            if hits.count > 1, let exact = hits.first(where: { AX.title($0) == tab.title }) { return exact }
        }
        if titleOnly { return nil }
        guard let reopen = tab.reopen else { return nil }

        if let folder = reopen.folder {
            let name = (folder as NSString).lastPathComponent
            if let w = free.first(where: { Restore.editorRootName(fromTitle: AX.title($0)) == name }) { return w }
        }
        // A document (a terminal's folder) identifies a window only when it is unambiguous:
        // one free window shows it and no other unbound tab of the app expects it.
        if let doc = reopen.document {
            let hits = free.filter { Restore.document(of: $0) == doc }
            let rivals = allTabs.filter {
                $0.id != tab.id && $0.bundleID == tab.bundleID && $0.reopen?.document == doc
                    && !isBound($0) && $0.windowID != tab.windowID
            }
            if hits.count == 1, rivals.isEmpty { return hits[0] }
        }
        if let urls = reopen.urls, !urls.isEmpty, let cache = browserCache[tab.bundleID]?.windows {
            let wanted = Set(urls)
            var best: (AXUIElement, Int)?
            for w in free {
                guard let entry = browserEntry(forWindowTitle: AX.title(w), in: cache) else { continue }
                let overlap = wanted.intersection(entry.urls).count
                if overlap > 0, overlap > (best?.1 ?? 0) { best = (w, overlap) }
            }
            if let best { return best.0 }
        }
        return nil
    }

    /// Opens the tab's window again from its recipe, or launches its app.
    private func startRestore(_ tab: AppTab, background: Bool) {
        let app = runningApp(tab.bundleID)
        let before = app.map { Set(AX.windows(pid: $0.processIdentifier).compactMap(AX.windowID)) } ?? []
        restoring[tab.id] = (before, Date().addingTimeInterval(12), app != nil, background)
        if let reopen = tab.reopen, Restore.perform(reopen, bundleID: tab.bundleID, activate: !background) {
            return
        }
        if app == nil, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: tab.bundleID) {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = !background
            NSWorkspace.shared.openApplication(at: url, configuration: config)
        }
    }

    /// Brings back every missing window of a workspace (e.g. after a restart), one after
    /// another so new windows can be told apart.
    /// `including` lists tabs to bring back even when they are terminals (windows TabStack
    /// itself closed to free memory).
    func restoreMissingWindows(in workspaceID: UUID, except skip: UUID? = nil, including: Set<UUID> = []) {
        guard AX.isTrusted, let ws = workspaces.first(where: { $0.id == workspaceID }) else { return }
        bindUnboundTabs()
        let missing = ws.tabs.filter { tab in
            tab.id != skip && !isBound(tab) && restoring[tab.id] == nil
                // Terminals are not brought back in the background; clicking the tab opens a
                // fresh one in its folder.
                && (tab.bundleID != Self.terminalBundle || including.contains(tab.id))
                && (isRestorable(tab) || !runningIDs.contains(tab.bundleID))
        }
        for (i, tab) in missing.enumerated() {
            after(Double(i) * 1.2) { [weak self] in
                guard let self, let live = self.allTabs.first(where: { $0.id == tab.id }), !self.isBound(live)
                else { return }
                self.startRestore(live, background: true)
            }
        }
        // Bind the restored windows as they show up.
        for delay in stride(from: 1.5, through: Double(missing.count) * 1.2 + 8, by: 1.5) {
            after(delay) { [weak self] in self?.bindUnboundTabs() }
        }
    }

    /// Binds every tab that has no live window to a window it recognizes. Never opens
    /// windows; runs in the background so tabs settle after restarts without a click.
    func bindUnboundTabs() {
        guard AX.isTrusted else { return }
        refreshLiveWindows()
        // Tabs that remember a title go first, so they get their own window back.
        let unbound = allTabs.filter {
            !isBound($0) && runningIDs.contains($0.bundleID) && $0.slept == nil
                && !(terminalSweep != nil && $0.bundleID == Self.terminalBundle)
        }
            .sorted { ($0.title?.isEmpty == false ? 0 : 1) < ($1.title?.isEmpty == false ? 0 : 1) }
        // Pass 1: titles only, so a weaker fingerprint of one tab can't take another tab's
        // window before that tab is looked at.
        for tab in unbound {
            guard let app = runningApp(tab.bundleID),
                  let live = allTabs.first(where: { $0.id == tab.id }), !isBound(live) else { continue }
            let claimed = claimedWindowIDs(except: tab.id)
            let free = AX.windows(pid: app.processIdentifier).filter { AX.windowID($0).map { !claimed.contains($0) } ?? false }
            if let w = match(live, among: free, titleOnly: true) { _ = bindResolved(live, w) }
        }
        for tab in unbound {
            guard let app = runningApp(tab.bundleID),
                  let live = allTabs.first(where: { $0.id == tab.id }), !isBound(live) else { continue }
            _ = resolve(live, pid: app.processIdentifier, interactive: false)
        }
    }

    private func bind(_ tabID: UUID, to windowID: CGWindowID, title: String) {
        // Tabs in other workspaces that held the same, now gone window (it got a new id
        // after a restart) follow it to the new one.
        let me = allTabs.first { $0.id == tabID }
        let old = me?.windowID
        let followers = old.map { o in
            o == windowID || isLive(o, of: me?.bundleID ?? "") ? [] : allTabs.filter { $0.id != tabID && $0.windowID == o }.map(\.id)
        } ?? []
        for id in [tabID] + followers {
            updateTab(id) {
                $0.windowID = windowID
                $0.title = title
            }
        }
        liveWindowIDs.insert(windowID)
        if let bundleID = me?.bundleID { windowOwners[windowID] = bundleID }
    }

    // MARK: Reopen recipes

    /// Last seen windows of each running browser (title + tab URLs), read via AppleScript.
    private var browserCache: [String: (time: Date, windows: [(title: String, urls: [String])])] = [:]
    private var browserReads: Set<String> = []

    private func refreshBrowserCache(_ bundleID: String, then done: (() -> Void)? = nil) {
        guard !browserReads.contains(bundleID) else { return }
        browserReads.insert(bundleID)
        // NSAppleScript is main-thread only; deferred so it never runs inside a caller's work.
        DispatchQueue.main.async { [weak self] in
            let windows = Restore.browserWindows(bundleID: bundleID)
            guard let self else { return }
            self.browserReads.remove(bundleID)
            self.browserCache[bundleID] = (Date(), windows)
            done?()
        }
    }

    /// The scripted browser window behind an AX window. Chrome's AX title is the active
    /// tab's title plus extras (" - Google Chrome – <profile>", tab group), so it matches
    /// by prefix; the longest title wins.
    func browserEntry(forWindowTitle axTitle: String,
                              in cache: [(title: String, urls: [String])]) -> (title: String, urls: [String])? {
        if let hit = cache.filter({ !$0.title.isEmpty && axTitle.hasPrefix($0.title) })
            .max(by: { $0.title.count < $1.title.count }) { return hit }
        // A page that failed to load has no title; Chrome then titles the window with its
        // address minus the scheme.
        return cache.first { entry in
            entry.title.isEmpty && entry.urls.contains { url in
                let bare = url.replacingOccurrences(of: "^[a-z]+://", with: "", options: .regularExpression)
                return !bare.isEmpty && axTitle.trimmingCharacters(in: .whitespaces).hasPrefix(bare)
            }
        }
    }

    /// Records, for every bound tab, how to reopen its window later.
    private func captureRecipes() {
        guard AX.isTrusted else { return }
        let bound = allTabs.filter(isBound)
        for bundleID in Set(bound.map(\.bundleID)) {
            guard let app = runningApp(bundleID) else { continue }
            var byID: [CGWindowID: AXUIElement] = [:]
            for w in AX.windows(pid: app.processIdentifier) { if let id = AX.windowID(w) { byID[id] = w } }
            let tabs = bound.filter { $0.bundleID == bundleID }

            switch AppKind.of(bundleID) {
            case .editor:
                for tab in tabs {
                    guard let id = tab.windowID, let w = byID[id],
                          let folder = Restore.editorFolder(window: w, title: AX.title(w), bundleID: bundleID),
                          tab.reopen?.folder != folder else { continue }
                    updateTab(tab.id) { $0.reopen = Reopen(folder: folder) }
                }
            case .browser:
                refreshBrowserCache(bundleID) { [weak self] in
                    guard let self, let cache = self.browserCache[bundleID]?.windows else { return }
                    for tab in tabs {
                        guard let id = tab.windowID, let w = byID[id] else { continue }
                        guard let urls = self.browserEntry(forWindowTitle: AX.title(w), in: cache)?.urls, !urls.isEmpty,
                              self.allTabs.first(where: { $0.id == tab.id })?.reopen?.urls != urls else { continue }
                        self.updateTab(tab.id) { $0.reopen = Reopen(urls: urls) }
                    }
                }
            case .other:
                for tab in tabs {
                    guard let id = tab.windowID, let w = byID[id],
                          let doc = Restore.document(of: w), tab.reopen?.document != doc else { continue }
                    updateTab(tab.id) { $0.reopen = Reopen(document: doc) }
                }
            }
        }
    }

    // MARK: Placement

    /// Re-fits the current tab after the screen layout changed or the sidebar was toggled.
    func layoutChanged() {
        for (d, state) in otherDisplays { gather(state.workspace, onto: d, raise: state.tab) }
        if let c = commonTab {
            if let app = runningApp(c.bundleID), !app.isHidden { place(c) }
            return
        }
        guard let shown = currentTab else { return }
        // Of a pair, keep the half that had focus in front.
        let tab = currentWorkspace.tabs.first { $0.id == currentWorkspace.lastTabID && primary(of: $0).id == shown.id } ?? shown
        guard let app = runningApp(tab.bundleID), !app.isHidden else { return }
        place(tab)
    }

    /// The area windows are fitted into: the screen's usable frame (no menu bar / Dock)
    /// minus the sidebar when it is shown.
    private var contentFrameCocoa: NSRect? { contentFrame(on: focusedDisplay) }

    func contentFrame(on display: DisplayKey) -> NSRect? {
        guard let screen = Displays.screen(display) ?? NSScreen.screens.first else { return nil }
        var frame = Displays.usableFrame(screen)
        if sidebarShown {
            frame.origin.x += Layout.sidebarWidth
            frame.size.width -= Layout.sidebarWidth
        }
        return frame
    }


    /// Fits the tab's window into the content area and raises it. A window that is gone is
    /// restored from the tab's recipe; apps that are still launching are retried for a while.
    private func place(_ tab: AppTab) {
        placeToken += 1
        // A pair on a wide display: the other half first, so `tab` ends up focused.
        if isWide(focusedDisplay), let p = partner(of: tab), runningApp(p.bundleID) != nil {
            place(tabID: p.id, token: placeToken, attempt: 0, focus: false)
        }
        place(tabID: tab.id, token: placeToken, attempt: 0)
    }

    /// `focus` is false for the other half of a pair: raised, but not made the app's main window.
    private func place(tabID: UUID, token: Int, attempt: Int, focus: Bool = true) {
        guard token == placeToken else { return }
        guard let tab = allTabs.first(where: { $0.id == tabID }),
              let frame = frame(for: tab, on: focusedDisplay).map(AX.toAX)
        else { SwitchCurtain.shared.reveal(); return }

        guard let app = runningApp(tab.bundleID), !app.isTerminated else {
            // App still starting from a restore: keep waiting for it.
            if restoring[tabID] != nil, attempt >= 0, attempt < 100 {
                after(0.15) { [weak self] in self?.place(tabID: tabID, token: token, attempt: attempt + 1, focus: focus) }
            } else {
                SwitchCurtain.shared.reveal()
            }
            return
        }

        switch resolve(tab, pid: app.processIdentifier, interactive: attempt >= 0) {
        case .window(let w):
            // A full-screen window lives in its own Space: don't fit it, but bring it to the
            // front, which takes the user to its Space.
            if AX.isFullScreen(w) {
                app.unhide()
                if focus, attempt >= 0 {
                    AX.raise(w)
                    AX.activate(app)
                }
                SwitchCurtain.shared.reveal()
                return
            }
            app.unhide()
            if attempt == 0 { watcher.watchClose(w, pid: app.processIdentifier) }
            // Passes: 0 (now), -1 and -2 (follow-ups). Some apps (Chrome) apply a move or
            // resize a moment later and report the old frame until then, so centering a
            // window that refuses the size waits for the last pass.
            AX.setFrame(w, frame, center: attempt == -2)
            // Activating an app brings all its windows forward, on every display; put
            // the other displays' own windows back on top first, then this one.
            raiseOtherDisplays()
            if focus {
                AX.raise(w)
                // Raising the other half of a pair can hand it the focus; take it back.
                if attempt < 0, !app.isActive { AX.activate(app) }
            } else {
                AXUIElementPerformAction(w, kAXRaiseAction as CFString)
            }
            if attempt >= 0 {
                SwitchCurtain.shared.reveal()
                // Follow-ups catch apps that reposition themselves while un-hiding.
                after(0.25) { [weak self] in self?.place(tabID: tabID, token: token, attempt: -1, focus: focus) }
            } else if attempt == -1 {
                after(0.3) { [weak self] in self?.place(tabID: tabID, token: token, attempt: -2, focus: focus) }
            }

        case .restoring:
            guard attempt >= 0, attempt < 100 else { SwitchCurtain.shared.reveal(); return }
            if attempt == 0 {
                SwitchCurtain.shared.reveal()
                HUD.shared.show(title: "正在恢复 \(tab.displayName)", subtitle: tab.reopen?.summary,
                                icon: icon(for: tab.bundleID))
            }
            if AppKind.of(tab.bundleID) == .browser, attempt % 6 == 5 { refreshBrowserCache(tab.bundleID) }
            after(0.15) { [weak self] in self?.place(tabID: tabID, token: token, attempt: attempt + 1, focus: focus) }

        case .allClaimed, .unmatched:
            SwitchCurtain.shared.reveal()
            HUD.shared.show(title: "\(tab.name) 没有空闲的窗口",
                            subtitle: "这个标签的窗口已关闭，请在 \(tab.name) 里新建一个窗口",
                            icon: icon(for: tab.bundleID))

        case .noWindows:
            guard attempt >= 0, attempt < 40 else { SwitchCurtain.shared.reveal(); return }
            if attempt == 10 { reopen(app) }
            after(0.1) { [weak self] in self?.place(tabID: tabID, token: token, attempt: attempt + 1, focus: focus) }

        case .outOfReach:
            // Its app may still be un-hiding: look again for a moment. Failing that, bring the
            // app forward, which macOS answers by showing a Space with its windows.
            guard attempt >= 0 else { return }
            // The app closed the window and kept it: no waiting brings it back. Take the
            // window the app shows now (the tab may hold its login window), or make it open
            // one, as a click in the Dock does.
            if attempt >= 4, attempt < 40, !isRestorable(tab), !app.isHidden,
               tab.windowID.map(AX.isOrderedOut) == true {
                let claimed = claimedWindowIDs(except: tab.id)
                if let w = AX.windows(pid: app.processIdentifier).first(where: { AX.windowID($0).map { !claimed.contains($0) } ?? false }),
                   let id = AX.windowID(w) {
                    bind(tabID, to: id, title: AX.title(w))
                } else if attempt == 4 {
                    reopen(app)
                }
                after(0.1) { [weak self] in self?.place(tabID: tabID, token: token, attempt: attempt + 1, focus: focus) }
                return
            }
            if attempt < 20 {
                after(0.1) { [weak self] in self?.place(tabID: tabID, token: token, attempt: attempt + 1, focus: focus) }
            } else {
                if focus { AX.activate(app) }
                SwitchCurtain.shared.reveal()
            }
        }
    }

    private func reopen(_ app: NSRunningApplication) {
        // Prefer the registered app over the running process's bundle: some apps
        // (e.g. Steam) run from an inner helper bundle that LaunchServices rejects
        // as "damaged" when opened directly.
        let registered = app.bundleIdentifier.flatMap {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)
        }
        guard let url = [registered, app.bundleURL].compactMap({ $0 })
            .first(where: { $0.pathExtension == "app" }) else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: config)
    }

    private func launch(_ tab: AppTab) {
        if isRestorable(tab) {
            startRestore(tab, background: false)
            place(tab)
            return
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: tab.bundleID) else {
            NSSound.beep()
            SwitchCurtain.shared.reveal()
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: config) { app, _ in
            DispatchQueue.main.async { [weak self] in
                guard let self, app != nil, self.isShowing(tab) else { return }
                self.place(tab)
            }
        }
    }

    // MARK: Editing tabs

    /// Running apps with their windows that no tab has yet.
    func addableApps() -> [AddableApp] {
        bindUnboundTabs() // so windows already backing a tab are recognized as taken
        let taken = claimedWindowIDs()
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil
                && $0.bundleIdentifier != Bundle.main.bundleIdentifier }
            .sorted { ($0.localizedName ?? "").localizedStandardCompare($1.localizedName ?? "") == .orderedAscending }
            .compactMap { app in
                let windows: [(id: CGWindowID, title: String)] = AX.isTrusted
                    ? AX.windows(pid: app.processIdentifier).compactMap { w in
                        guard let id = AX.windowID(w), !taken.contains(id) else { return nil }
                        return (id, AX.title(w))
                    }
                    : []
                let hasAnyWindow = AX.isTrusted && !AX.windows(pid: app.processIdentifier).isEmpty
                let hasTab = allTabs.contains { $0.bundleID == app.bundleIdentifier }
                // Leave out apps whose every window is already a tab, and window-less apps
                // that already have a tab waiting for a window.
                if windows.isEmpty && (hasAnyWindow || hasTab) { return nil }
                return AddableApp(app: app, windows: windows)
            }
    }

    /// Adds one window of a running app as a tab.
    func add(window id: CGWindowID, title: String, of app: NSRunningApplication) {
        guard let bundleID = app.bundleIdentifier else { return }
        if let existing = tabs.first(where: { $0.windowID == id }) { select(existing); return }
        let tab = AppTab(bundleID: bundleID, name: app.localizedName ?? bundleID, title: title, windowID: id)
        updateCurrent { $0.tabs.append(tab) }
        liveWindowIDs.insert(id)
        windowOwners[id] = bundleID
        syncWatcher()
        select(tab)
    }

    /// Adds an app without picking a window; it binds to one when first shown.
    func add(app bundleID: String, name: String) {
        if let existing = tabs.first(where: { $0.bundleID == bundleID && $0.windowID == nil }) {
            select(existing)
            return
        }
        let tab = AppTab(bundleID: bundleID, name: name)
        updateCurrent { $0.tabs.append(tab) }
        syncWatcher()
        select(tab)
    }

    func remove(_ tab: AppTab) {
        updateCurrent {
            $0.tabs.removeAll { $0 == tab }
            if $0.lastTabID == tab.id { $0.lastTabID = nil }
        }
        if currentID == tab.id { currentID = nil }
        runningApp(tab.bundleID)?.unhide()
        syncWatcher()
    }

    func move(_ tab: AppTab, by offset: Int) {
        let shown = shownTabs(currentWorkspace)
        guard let i = shown.firstIndex(of: tab), shown.indices.contains(i + offset) else { return }
        moveTab(tab.id, onto: shown[i + offset].id)
    }

    func rename(_ tab: AppTab) {
        guard let name = Dialogs.prompt(title: "重命名标签", message: "留空则显示窗口标题",
                                        value: tab.customName ?? tab.title ?? "", allowEmpty: true)
        else { return }
        updateTab(tab.id) { $0.customName = name.isEmpty ? nil : name }
    }

    /// Points the tab at the app's currently focused window.
    func rebindToFocusedWindow(_ tab: AppTab) {
        guard let app = runningApp(tab.bundleID),
              let w = AX.focusedWindow(pid: app.processIdentifier) ?? AX.windows(pid: app.processIdentifier).first,
              let id = AX.windowID(w)
        else { NSSound.beep(); return }
        bind(tab.id, to: id, title: AX.title(w))
        select(tab)
    }

    func quit(_ tab: AppTab) {
        runningApp(tab.bundleID)?.terminate()
    }

    /// Picks apps from /Applications; adds them to `workspaceID` (default: current).
    func chooseApplication(to workspaceID: UUID? = nil) {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.prompt = "添加"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            guard let id = Bundle(url: url)?.bundleIdentifier else { continue }
            let name = FileManager.default.displayName(atPath: url.path)
                .replacingOccurrences(of: ".app", with: "")
            if let workspaceID { addApp(id, name: name, to: workspaceID) } else { add(app: id, name: name) }
        }
    }

    /// Un-hides every app of every workspace, so quitting TabStack never leaves apps invisible.
    func unhideAll() {
        for id in Set(allTabs.map(\.bundleID)) { runningApp(id)?.unhide() }
    }

    // MARK: Settings window

    func update(_ workspaceID: UUID, _ change: (inout Workspace) -> Void) {
        guard let i = workspaces.firstIndex(where: { $0.id == workspaceID }) else { return }
        change(&workspaces[i])
        save()
    }

    @discardableResult
    func createWorkspace(named name: String) -> UUID {
        var ws = Workspace(name: name)
        let used = Set(workspaces.compactMap(\.color))
        ws.color = (0..<WorkspaceColor.palette.count).first { !used.contains($0) }
            ?? workspaces.count % WorkspaceColor.palette.count
        ws.usage = [Date().timeIntervalSince1970]
        workspaces.append(ws)
        save()
        recomputeActive()
        return ws.id
    }

    func moveWorkspaces(from source: IndexSet, to destination: Int) {
        workspaces.move(fromOffsets: source, toOffset: destination)
        save()
    }

    func renameWorkspace(_ id: UUID, to name: String) {
        update(id) { $0.name = name }
    }

    func setColor(_ id: UUID, _ color: Int) {
        update(id) { $0.color = color }
    }

    /// Deletes without asking (the control socket); leaves it first if it is current.
    func removeWorkspace(_ id: UUID) {
        guard workspaces.count > 1 else { return }
        if id == currentWorkspaceID { switchWorkspace(fallbackWorkspace(for: id), immediate: true) }
        workspaces.removeAll { $0.id == id }
        assignDisplays()
        save()
        recomputeActive()
        syncWatcher()
    }

    /// Deletes after confirmation; leaving the current workspace first if needed.
    func deleteWorkspace(_ id: UUID) {
        guard workspaces.count > 1, let ws = workspaces.first(where: { $0.id == id }),
              Dialogs.confirm(title: "删除工作区“\(ws.name)”？", message: "只删除这组标签，不会关闭其中的窗口或应用。")
        else { return }
        if id == currentWorkspaceID { switchWorkspace(fallbackWorkspace(for: id), immediate: true) }
        workspaces.removeAll { $0.id == id }
        assignDisplays()
        save()
        recomputeActive()
        syncWatcher()
    }

    func moveTabs(in workspaceID: UUID, from source: IndexSet, to destination: Int) {
        update(workspaceID) { $0.tabs.move(fromOffsets: source, toOffset: destination) }
    }

    func renameTab(_ id: UUID, to name: String) {
        updateTab(id) { $0.customName = name.isEmpty ? nil : name }
    }

    func removeTab(_ tabID: UUID, from workspaceID: UUID) {
        if workspaceID == currentWorkspaceID, let tab = tabs.first(where: { $0.id == tabID }) {
            remove(tab)
            return
        }
        update(workspaceID) {
            $0.tabs.removeAll { $0.id == tabID }
            if $0.lastTabID == tabID { $0.lastTabID = nil }
        }
        syncWatcher()
    }

    /// Moves a tab (with its window binding) to another workspace.
    func moveTab(_ tabID: UUID, from source: UUID, to destination: UUID) {
        guard source != destination,
              let tab = workspaces.first(where: { $0.id == source })?.tabs.first(where: { $0.id == tabID })
        else { return }
        update(source) {
            $0.tabs.removeAll { $0.id == tabID }
            if $0.lastTabID == tabID { $0.lastTabID = nil }
        }
        if source == currentWorkspaceID && currentID == tabID { currentID = nil }
        update(destination) { ws in
            if let id = tab.windowID, ws.tabs.contains(where: { $0.windowID == id }) { return }
            ws.tabs.append(tab)
        }
    }

    /// Adds a window to any workspace; only the current one switches to it.
    func addWindow(_ id: CGWindowID, title: String, of app: NSRunningApplication, to workspaceID: UUID) {
        if workspaceID == currentWorkspaceID { add(window: id, title: title, of: app); return }
        guard let bundleID = app.bundleIdentifier else { return }
        update(workspaceID) { ws in
            guard !ws.tabs.contains(where: { $0.windowID == id }) else { return }
            ws.tabs.append(AppTab(bundleID: bundleID, name: app.localizedName ?? bundleID, title: title, windowID: id))
        }
        liveWindowIDs.insert(id)
        windowOwners[id] = bundleID
        syncWatcher()
    }

    /// Opens a fresh window of a Finder/terminal/browser app and adds it to `workspaceID`
    /// once it appears.
    func createWindow(_ target: NewWindowTarget, in workspaceID: UUID) {
        openNewWindow(bundleID: target.bundleID, in: workspaceID, trigger: { NewWindow.open(target) }) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let tab):
                if target.bundleID == "com.apple.finder", let app = self.runningApp(tab.bundleID) {
                    // A new Finder window opens on 前往文件夹 so you can type where to go.
                    self.after(0.6) { NewWindow.showGoToFolder(pid: app.processIdentifier) }
                }
            case .failure(let error):
                HUD.shared.show(title: error.message, icon: self.icon(for: target.bundleID))
            }
        }
    }

    struct OpenError: Error { let message: String }

    /// Runs `trigger` (which should make `bundleID` open a window), waits for the new window
    /// and adds it as a tab of `workspaceID`. `fallback` may pick an existing window when the
    /// app reused one instead (VS Code focuses a folder that is already open).
    func openNewWindow(bundleID: String, in workspaceID: UUID, name: String? = nil, reopen: Reopen? = nil,
                       timeout: TimeInterval = 10, trigger: () -> Bool,
                       fallback: (() -> AXUIElement?)? = nil,
                       completion: @escaping (Result<AppTab, OpenError>) -> Void) {
        let appName = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            .map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? bundleID
        let before: Set<CGWindowID> = runningApp(bundleID).map {
            Set(AX.windows(pid: $0.processIdentifier).compactMap(AX.windowID))
        } ?? []
        guard trigger() else { completion(.failure(OpenError(message: "无法让\(appName)打开新窗口"))); return }
        let deadline = Date().addingTimeInterval(timeout)
        func finish(_ w: AXUIElement, _ app: NSRunningApplication) {
            guard let id = AX.windowID(w) else { return }
            addWindow(id, title: AX.title(w), of: app, to: workspaceID)
            guard let tab = workspaces.first(where: { $0.id == workspaceID })?.tabs.first(where: { $0.windowID == id })
            else { completion(.failure(OpenError(message: "窗口已打开，但没能加入工作区"))); return }
            if name != nil || reopen != nil {
                updateTab(tab.id) { t in
                    if let name { t.customName = name }
                    if let reopen { t.reopen = reopen }
                }
            }
            completion(.success(allTabs.first { $0.id == tab.id } ?? tab))
        }
        func poll() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                guard let self else { return }
                if let app = self.runningApp(bundleID),
                   let w = AX.windows(pid: app.processIdentifier).first(where: {
                       guard let id = AX.windowID($0) else { return false }
                       return !before.contains(id)
                   }) {
                    finish(w, app)
                    return
                }
                // Past half the wait, accept a window the app reused instead of opening one.
                if Date() > deadline.addingTimeInterval(-timeout / 2), let app = self.runningApp(bundleID),
                   let w = fallback?() {
                    finish(w, app)
                    return
                }
                if Date() < deadline { poll() } else {
                    completion(.failure(OpenError(message: "没有等到新的\(appName)窗口")))
                }
            }
        }
        poll()
    }

    /// Windows that are tabs in other workspaces but not in `workspaceID`, one entry each.
    func windowsInOtherWorkspaces(than workspaceID: UUID) -> [(tab: AppTab, workspace: Workspace)] {
        let here = Set(workspaces.first { $0.id == workspaceID }?.tabs.compactMap(\.windowID) ?? [])
        var seen = Set<CGWindowID>()
        var out: [(AppTab, Workspace)] = []
        for ws in workspaces where ws.id != workspaceID {
            for tab in ws.tabs {
                guard let id = tab.windowID, isBound(tab), !here.contains(id), seen.insert(id).inserted else { continue }
                out.append((tab, ws))
            }
        }
        return out
    }

    /// Also shows another workspace's window in `workspaceID`: both keep a tab for it.
    func shareWindow(of tab: AppTab, into workspaceID: UUID) {
        guard let windowID = tab.windowID else { return }
        updateTab(tab.id) { $0.shared = true }
        var copy = AppTab(bundleID: tab.bundleID, name: tab.name, title: tab.title, windowID: windowID)
        copy.reopen = tab.reopen
        copy.shared = true
        update(workspaceID) { ws in
            guard !ws.tabs.contains(where: { $0.windowID == windowID }) else { return }
            ws.tabs.append(copy)
        }
        syncWatcher()
        if workspaceID == currentWorkspaceID, let added = tabs.first(where: { $0.windowID == windowID }) {
            select(added)
        }
    }

    func addApp(_ bundleID: String, name: String, to workspaceID: UUID) {
        if workspaceID == currentWorkspaceID { add(app: bundleID, name: name); return }
        update(workspaceID) { ws in
            guard !ws.tabs.contains(where: { $0.bundleID == bundleID && $0.windowID == nil }) else { return }
            ws.tabs.append(AppTab(bundleID: bundleID, name: name))
        }
        syncWatcher()
    }

    // MARK: Lookups

    func runningApp(_ bundleID: String) -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
    }

    func icon(for bundleID: String) -> NSImage {
        if let cached = iconCache[bundleID] { return cached }
        let image: NSImage
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            image = NSWorkspace.shared.icon(forFile: url.path)
        } else {
            image = NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil) ?? NSImage()
        }
        iconCache[bundleID] = image
        return image
    }

    func badge(for tab: AppTab) -> String? {
        if let b = badges[tab.name] { return b }
        if let name = runningApp(tab.bundleID)?.localizedName { return badges[name] }
        return nil
    }

    /// Text under the icon: the custom name, or the window title when the workspace holds
    /// several windows of the same app (otherwise the icon alone is clear enough).
    func label(for tab: AppTab) -> String? {
        if let c = tab.customName, !c.isEmpty { return c }
        guard tabs.filter({ $0.bundleID == tab.bundleID }).count > 1 else { return nil }
        if let t = tab.title, !t.isEmpty { return smartLabels.label(for: t) }
        return tab.name
    }

    /// Short labels for long window titles (on-device model).
    let smartLabels = SmartLabels()
    /// Slows chosen apps down while they are hidden.
    let throttle = AppThrottle()

    /// Redraws labels, e.g. after the smart-label setting changed.
    func refreshLabels() { objectWillChange.send() }

    // MARK: Observation

    /// Watches the running-app list itself: the launch / quit notifications can arrive
    /// before the list changes (an app relaunching itself to update), which left an app
    /// that runs counted as quit, its tabs grey.
    private var runningObservation: NSKeyValueObservation?

    private func observeWorkspace() {
        runningObservation = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
            DispatchQueue.main.async { self?.refreshRunning() }
        }
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
            self?.refreshRunning()
            self?.syncWatcher()
            if let id = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier,
               AppKind.of(id) == .browser {
                self?.after(5) { self?.snapshotBrowsers() }
            }
        }
        after(2) { [weak self] in self?.snapshotBrowsers() }
        nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            self?.noteFocusHandoff()
            self?.refreshRunning()
            self?.refreshLiveWindows()
            self?.syncWatcher()
        }
        nc.addObserver(forName: NSWorkspace.didHideApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            self?.noteFocusHandoff()
        }
        nc.addObserver(forName: NSWorkspace.didUnhideApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            if let id = app.bundleIdentifier { self?.throttle.release(id) }
            self?.cameBackUnasked(app)
        }
        // ⌘Tab / Dock switches arrive as app activations; clicks between windows of the
        // same app arrive through the WindowWatcher. Both end up in handleFocus.
        nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            if let id = app.bundleIdentifier { self?.throttle.release(id) }
            self?.handleFocus(pid: app.processIdentifier, activation: true)
        }
    }

    /// Keeps the highlight in sync with the focused window and fits that window next to
    /// the sidebar. A focused window that is no tab's yet is taken by an unbound tab of
    /// the same app. A window of another workspace switches to that workspace; any other
    /// window just clears the highlight.
    /// `activation`: the app as a whole came forward (⌘Tab, Dock), as opposed to a click
    /// on one of its windows.
    private func handleFocus(pid: pid_t, activation: Bool) {
        // An app that came forward through a click on its panel (an edge panel, a status
        // item) was not turned to for its windows, though AX names its main window focused:
        // don't fit that window, bring another of its windows, or follow it to its workspace.
        if activation, AX.pointerOnPanel(pid: pid) { return }
        if let p = pending, Date() < p.until {
            // Focus changes during a switch are mostly its own side effects. Keep the last
            // one and look again once the switch is over.
            pendingEvent = (pid, activation)
            after(p.until.timeIntervalSinceNow + 0.05) { [weak self] in self?.afterPending() }
            return
        }
        applyFocus(pid: pid, sideEffects: true, follow: true, activation: activation)
        // Apps report their new focused window a moment after they activate.
        after(0.15) { [weak self] in self?.recheckFocus(follow: true, activation: activation) }
        after(0.5) { [weak self] in self?.recheckFocus(follow: true, activation: activation) }
    }

    /// The last focus event seen while a switch was in progress.
    private var pendingEvent: (pid: pid_t, activation: Bool)?

    /// A switch is over. If the last focus change during it went to another app that is
    /// still in front, the user moved on meanwhile: handle it as a fresh event.
    private func afterPending() {
        guard pending.map({ Date() >= $0.until }) ?? true else { return }
        let target = pending.flatMap { p in allTabs.first { $0.id == p.tabID } }
        let event = pendingEvent
        pendingEvent = nil
        pending = nil
        if let event, let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier == event.pid,
           front.bundleIdentifier != target?.bundleID {
            handleFocus(pid: event.pid, activation: event.activation)
        } else {
            recheckFocus()
        }
    }

    /// Re-reads the frontmost window and fixes the highlight (no Claude / link handling).
    /// Only checks right after a focus event may follow the window to its workspace.
    private func recheckFocus(follow: Bool = false, activation: Bool = false) {
        if let p = pending, Date() < p.until { return }
        guard let app = NSWorkspace.shared.frontmostApplication else { return }
        applyFocus(pid: app.processIdentifier, sideEffects: false, follow: follow, activation: activation)
    }

    /// When focus last moved because a window closed or minimized, or an app hid or quit:
    /// the window that gets focus then was not chosen, so it must not switch workspaces.
    private var focusHandoffAt = Date.distantPast
    private var followToken = 0

    /// Marks the sidebar as not showing the focused window (TabStack's own panels aside).
    @Published private(set) var focusOutside = false

    private func applyFocus(pid: pid_t, sideEffects: Bool, follow: Bool, activation: Bool) {
        pending = nil
        guard AX.isTrusted, pid != ProcessInfo.processInfo.processIdentifier,
              let app = NSRunningApplication(processIdentifier: pid), !app.isHidden,
              let bundleID = app.bundleIdentifier else { return }
        // One of the app's panels has focus. `focusedWindow` would name its main window,
        // which the user did not turn to: leave things as they are. (⌘Tab and the Dock are
        // activations, and still bring this workspace's window of the app.)
        if !activation, AX.focusedIsPanel(pid: pid) { return }
        guard let w = AX.focusedWindow(pid: pid), let wid = AX.windowID(w) else {
            // An app in front without a window (Finder on the desktop): nothing here has focus.
            if !focusOutside, !tabs.contains(where: { $0.bundleID == bundleID }) { focusOutside = true }
            return
        }
        // The user went to a full-screen window's Space (a swipe, Mission Control, ⌃→, ⌘Tab
        // to its app): that window is in front on its own. Fitting, raising or showing any
        // other window now (this workspace's window of the app, a caught link, another
        // workspace's windows) would make macOS switch back to the desktop. Only the
        // highlight follows.
        if AX.isFullScreen(w) {
            if let d = display(ofWindow: wid, w) { focusDisplay(d) }
            highlightOnly(wid)
            return
        }
        if sideEffects {
            // Clicking straight into Claude counts as showing it here.
            if bundleID == ClaudeSessions.bundleID, claudeVisited != currentWorkspaceID {
                if let t = tabs.first(where: { $0.bundleID == ClaudeSessions.bundleID }) {
                    syncClaudeSession(showing: t)
                } else {
                    claudeVisited = currentWorkspaceID
                }
            }
            if AppKind.of(bundleID) == .browser, !(tabs + common).contains(where: { $0.windowID == wid }) { catchLink(bundleID) }
        }
        // Working in a window on another display moves the focus (hotkeys, menus) there.
        if let d = display(ofWindow: wid, w) { focusDisplay(d) }

        // A common window came forward (⌘Tab, the Dock): it shows over this workspace.
        if let c = common.first(where: { $0.windowID == wid }),
           commonID == c.id || !tabs.contains(where: { $0.windowID == wid }) {
            if focusOutside { focusOutside = false }
            if commonID != c.id { showCommon(c) }
            return
        }
        if let tab = tabs.first(where: { $0.windowID == wid }) {
            if focusOutside { focusOutside = false }
            // Back from a common window: put that away too.
            if commonID != nil {
                // A slow app (one that ran throttled) may not be in front yet: only a real
                // focus change counts as leaving it that soon, not a routine look.
                if !sideEffects, Date().timeIntervalSince(commonShownAt) < 4 { return }
                select(tab)
                return
            }
            let rep = primary(of: tab)
            guard currentID != rep.id else {
                // Focus moved within the pair: just remember the side.
                if currentWorkspace.lastTabID != tab.id { updateCurrent { $0.lastTabID = tab.id } }
                return
            }
            currentID = rep.id
            updateCurrent { $0.lastTabID = tab.id }
            place(tab)
            return
        }
        refreshLiveWindows()
        if let tab = tabs.first(where: { $0.bundleID == bundleID && !isBound($0)
                    && (!isRestorable($0) || match($0, among: [w]) != nil) }),
           !claimedWindowIDs(except: tab.id).contains(wid) {
            focusOutside = false
            commonID = nil
            bind(tab.id, to: wid, title: AX.title(w))
            currentID = primary(of: tab).id
            updateCurrent { $0.lastTabID = tab.id }
            place(tab)
            return
        }
        if let c = common.first(where: { $0.bundleID == bundleID && !isBound($0)
                    && (!isRestorable($0) || match($0, among: [w]) != nil) }),
           !claimedWindowIDs(except: c.id).contains(wid) {
            bind(c.id, to: wid, title: AX.title(w))
            showCommon(c)
            return
        }
        // ⌘Tab / Dock to an app brings its last used window, maybe another workspace's.
        // If this workspace has a window of the app, show that one instead.
        if activation {
            let mine = tabs.filter { $0.bundleID == bundleID && isBound($0) }
            if let tab = mine.first(where: { $0.id == currentWorkspace.lastTabID }) ?? mine.first {
                select(tab)
                return
            }
            if let c = common.first(where: { $0.bundleID == bundleID && isBound($0) }), commonID != c.id {
                showCommon(c)
                return
            }
        }
        if !focusOutside { focusOutside = true }
        if follow { followFocus(to: wid, pid: pid) }
    }

    /// Moves the sidebar highlight to the tab showing this window, or clears it when no tab
    /// here does. Nothing on screen changes.
    private func highlightOnly(_ wid: CGWindowID) {
        if let c = common.first(where: { $0.windowID == wid }), !tabs.contains(where: { $0.windowID == wid }) {
            if focusOutside { focusOutside = false }
            if commonID != c.id { commonID = c.id }
            return
        }
        guard let tab = tabs.first(where: { $0.windowID == wid }) else {
            if !focusOutside { focusOutside = true }
            return
        }
        if focusOutside { focusOutside = false }
        if commonID != nil { commonID = nil }
        let rep = primary(of: tab)
        if currentID != rep.id { currentID = rep.id }
        if currentWorkspace.lastTabID != tab.id { updateCurrent { $0.lastTabID = tab.id } }
    }

    /// The focused window is a tab of exactly one other workspace (not shown on another
    /// display): switch there, once focus has stayed on it for a moment and was not just
    /// handed over by a closing window, a hidden app or a caught link.
    private func followFocus(to wid: CGWindowID, pid: pid_t) {
        let elsewhere = Set(otherDisplays.values.map(\.workspace))
        let owners = workspaces.filter { ws in
            ws.id != currentWorkspaceID && !elsewhere.contains(ws.id) && ws.tabs.contains { $0.windowID == wid }
        }
        guard owners.count == 1, let ws = owners.first,
              let tab = ws.tabs.first(where: { $0.windowID == wid }) else { return }
        followToken += 1
        let token = followToken
        after(0.4) { [weak self] in
            guard let self, token == self.followToken, self.pending == nil, !self.movingLink,
                  Date().timeIntervalSince(self.focusHandoffAt) > 1,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  let w = AX.focusedWindow(pid: pid), AX.windowID(w) == wid,
                  !self.tabs.contains(where: { $0.windowID == wid }),
                  self.workspaces.contains(where: { $0.id == ws.id }) else { return }
            self.switchWorkspace(ws.id, to: tab.id, immediate: true)
        }
    }

    /// Something other than the user is about to move focus (see `focusHandoffAt`).
    func noteFocusHandoff() { focusHandoffAt = Date() }

    /// Focus is watched for every running app that backs a tab in any workspace.
    func syncWatcher() {
        let ids = Set(allTabs.map(\.bundleID))
        let pids = Set(ids.compactMap { runningApp($0)?.processIdentifier })
        watcher.watch(AX.isTrusted ? pids : [])
    }

    private func refreshRunning() {
        let ids = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        if ids != runningIDs { runningIDs = ids }
    }

    private func refreshLiveWindows() {
        windowOwners = AX.existingWindowOwners()
        let ids = Set(windowOwners.keys)
        if ids != liveWindowIDs { liveWindowIDs = ids }
    }

    /// Keeps titles of the current workspace's windows fresh (a browser window's title
    /// follows its active tab).
    private func refreshTitles() {
        let bound = (tabs + common).filter { $0.windowID != nil }
        for bundleID in Set(bound.map(\.bundleID)) {
            guard let app = runningApp(bundleID) else { continue }
            var titles: [CGWindowID: String] = [:]
            for w in AX.windows(pid: app.processIdentifier) {
                if let id = AX.windowID(w) { titles[id] = AX.title(w) }
            }
            for tab in bound where tab.bundleID == bundleID {
                if let id = tab.windowID, let t = titles[id], !t.isEmpty, t != tab.title {
                    updateTab(tab.id) { $0.title = t }
                }
            }
        }
    }

    private var tickCount = 0

    private func tick() {
        tickCount += 1
        refreshRunning()
        throttle.tick()
        let t = AX.isTrusted
        if t != trusted {
            trusted = t
            syncWatcher()
        }
        refreshLiveWindows()
        if let last = currentWorkspace.usage?.last,
           Date().timeIntervalSince1970 - last > Frecency.dwellInterval { recordUse(currentWorkspaceID) }
        else if currentWorkspace.usage == nil { recordUse(currentWorkspaceID) }
        guard t else { return }
        sweepRestoredTerminals()
        bindUnboundTabs()
        refreshTitles()
        recheckFocus()
        if tickCount % 5 == 1 { captureRecipes() }
        if tickCount % 30 == 0 { sleepIdleWorkspaces() }
        if tickCount % 3 == 0, Displays.dockReservationIsStale {
            Displays.repairDockReservation { [weak self] in self?.layoutChanged() }
        }
        let b = AX.dockBadges()
        if b != badges { badges = b }
    }

    // MARK: Persistence

    private func load() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: Keys.workspaces),
           let saved = try? JSONDecoder().decode([Workspace].self, from: data), !saved.isEmpty {
            workspaces = saved
        } else {
            // First run, or upgrade from the single-list version.
            var first = Workspace(name: "默认")
            if let data = defaults.data(forKey: Keys.legacyTabs),
               let tabs = try? JSONDecoder().decode([AppTab].self, from: data) {
                first.tabs = tabs
            }
            workspaces = [first]
        }
        if let data = defaults.data(forKey: Keys.common),
           let saved = try? JSONDecoder().decode([AppTab].self, from: data) { common = saved }
        if let s = defaults.string(forKey: Keys.current), let id = UUID(uuidString: s),
           workspaces.contains(where: { $0.id == id }) {
            currentWorkspaceID = id
        } else {
            currentWorkspaceID = workspaces[0].id
        }
        currentID = currentWorkspace.lastTabID
        forgetWindowIDsAfterReboot()
        // Pin each workspace's color to the one it showed so far (it used to follow position).
        for i in workspaces.indices where workspaces[i].color == nil {
            workspaces[i].color = i % WorkspaceColor.palette.count
        }
        if let data = defaults.data(forKey: Keys.displays),
           let saved = try? JSONDecoder().decode([DisplayKey: DisplayState].self, from: data) {
            rememberedDisplays = saved
        }
        let connected = Displays.keys
        if let f = defaults.string(forKey: Keys.focusedDisplay), connected.contains(f) {
            focusedDisplay = f
        } else {
            focusedDisplay = Displays.primaryKey
        }
        assignDisplays() // also saves; persists ids given to tabs migrated from the app-level format
    }

    /// Window ids only mean something within one boot. After a restart every saved id is
    /// stale, and the small ids the new boot hands out may collide with them, so each one is
    /// moved out of the range real windows use. Tabs that shared a window keep sharing the
    /// same stale id, so they rebind together (`bind` moves followers) once their window is
    /// recognized again.
    private func forgetWindowIDsAfterReboot() {
        var tv = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &tv, &size, nil, 0) == 0 else { return }
        let boot = Int(tv.tv_sec)
        let defaults = UserDefaults.standard
        let last = defaults.integer(forKey: Keys.bootTime)
        defaults.set(boot, forKey: Keys.bootTime)
        guard last != 0, abs(last - boot) > 5 else { return }
        // Terminals are not restored after a restart: close the windows the system brings
        // back, as long as this runs soon after the boot (later, the user may be using them).
        let bootDate = Date(timeIntervalSince1970: TimeInterval(boot))
        if Date().timeIntervalSince(bootDate) < 300 {
            terminalSweep = (boot: bootDate, until: Date().addingTimeInterval(120))
        }
        var n = 0
        for w in workspaces.indices {
            for t in workspaces[w].tabs.indices {
                guard let id = workspaces[w].tabs[t].windowID, id & Self.staleBit == 0 else { continue }
                workspaces[w].tabs[t].windowID = id | Self.staleBit
                n += 1
            }
        }
        for c in common.indices {
            guard let id = common[c].windowID, id & Self.staleBit == 0 else { continue }
            common[c].windowID = id | Self.staleBit
            n += 1
        }
        debugLog("reboot detected: \(n) saved window ids marked stale")
    }

    /// Set on window ids saved before a reboot; no live window has an id this large.
    static let staleBit: CGWindowID = 0x8000_0000

    static let terminalBundle = "com.apple.Terminal"

    /// While set (just after a reboot), Terminal windows the system restores are closed.
    private var terminalSweep: (boot: Date, until: Date)?
    private var terminalSwept = false

    /// Closes the Terminal windows macOS reopened at login. Only a Terminal the system
    /// started (within three minutes of the boot) is touched, and only the windows it has
    /// right after launching; windows opened later are the user's.
    private func sweepRestoredTerminals() {
        guard let sweep = terminalSweep else { return }
        let now = Date()
        guard now < sweep.until else { terminalSweep = nil; return }
        guard let app = runningApp(Self.terminalBundle) else { return }
        // A Terminal tab the user just clicked is opening its own fresh window: leave it.
        guard !restoring.keys.contains(where: { id in allTabs.first { $0.id == id }?.bundleID == Self.terminalBundle })
        else { return }
        let launched = app.launchDate ?? now
        guard launched.timeIntervalSince(sweep.boot) < 180 else { terminalSweep = nil; return }
        if terminalSwept && now.timeIntervalSince(launched) > 20 { terminalSweep = nil; return }
        let windows = AX.windowsIncludingHidden(pid: app.processIdentifier)
        var closed = 0
        for w in windows where AX.close(w) { closed += 1 }
        if closed > 0 { debugLog("closed \(closed) Terminal windows restored after the reboot") }
        terminalSwept = true
    }

    func save() {
        if let data = try? JSONEncoder().encode(workspaces) {
            UserDefaults.standard.set(data, forKey: Keys.workspaces)
        }
        if let data = try? JSONEncoder().encode(common) {
            UserDefaults.standard.set(data, forKey: Keys.common)
        }
        UserDefaults.standard.set(currentWorkspaceID.uuidString, forKey: Keys.current)
        var displays = rememberedDisplays
        for (k, state) in otherDisplays { displays[k] = state }
        displays[focusedDisplay] = DisplayState(workspace: currentWorkspaceID, tab: currentID)
        if let data = try? JSONEncoder().encode(displays) {
            UserDefaults.standard.set(data, forKey: Keys.displays)
        }
        UserDefaults.standard.set(focusedDisplay, forKey: Keys.focusedDisplay)
    }

    // MARK: Side by side

    /// Displays whose visible area is at least this wide (points) show a paired tab's two
    /// windows side by side; narrower ones show just the focused half.
    static var splitMinWidth: CGFloat {
        CGFloat(UserDefaults.standard.object(forKey: "splitMinWidth") as? Double ?? 2400)
    }

    func isWide(_ display: DisplayKey) -> Bool {
        (Displays.screen(display)?.visibleFrame.width ?? 0) >= Self.splitMinWidth
    }

    private func workspace(containing tabID: UUID) -> Workspace? {
        workspaces.first { $0.tabs.contains { $0.id == tabID } }
    }

    /// The other half of a paired tab, if any (always in the same workspace).
    func partner(of tab: AppTab) -> AppTab? {
        guard let ws = workspace(containing: tab.id) else { return nil }
        if let id = tab.pairedWith, id != tab.id, let p = ws.tabs.first(where: { $0.id == id }) { return p }
        return ws.tabs.first { $0.pairedWith == tab.id && $0.id != tab.id }
    }

    /// The left half of the pair `tab` is in (the one the sidebar shows), or `tab` itself.
    func primary(of tab: AppTab) -> AppTab {
        if tab.pairedWith == nil, let p = partner(of: tab) { return p }
        return tab
    }

    /// The workspace's tabs as the sidebar shows them: a pair's right half is folded
    /// into its left one.
    func shownTabs(_ ws: Workspace) -> [AppTab] {
        ws.tabs.filter { t in t.pairedWith != nil || !ws.tabs.contains { $0.pairedWith == t.id && $0.id != t.id } }
    }

    /// Puts `right` next to `left` (both in the same workspace, neither paired yet).
    func pair(_ left: UUID, with right: UUID) {
        guard left != right, let ws = workspace(containing: left),
              let l = ws.tabs.first(where: { $0.id == left }), let r = ws.tabs.first(where: { $0.id == right }),
              partner(of: l) == nil, partner(of: r) == nil else { return }
        update(ws.id) { w in
            if let i = w.tabs.firstIndex(where: { $0.id == left }) { w.tabs[i].pairedWith = right }
        }
        if currentID == right { currentID = left }
        for d in otherDisplays.keys where otherDisplays[d]?.tab == right { otherDisplays[d]?.tab = left }
        if ws.id == currentWorkspaceID, currentID == left, let tab = allTabs.first(where: { $0.id == left }) {
            select(tab)
        }
    }

    /// Splits a pair back into two tabs.
    func unpair(_ tab: AppTab) {
        let p = primary(of: tab)
        updateTab(p.id) { $0.pairedWith = nil }
        layoutChanged()
    }

    /// Swaps the pair's left and right windows.
    func swapSides(_ tab: AppTab) {
        let left = primary(of: tab)
        guard let right = partner(of: left), let ws = workspace(containing: left.id) else { return }
        update(ws.id) { w in
            guard let i = w.tabs.firstIndex(where: { $0.id == left.id }),
                  let j = w.tabs.firstIndex(where: { $0.id == right.id }) else { return }
            w.tabs[i].pairedWith = nil
            w.tabs[j].pairedWith = left.id
            w.tabs.swapAt(i, j) // the pair keeps its place in the sidebar
        }
        if currentID == left.id { currentID = right.id }
        for d in otherDisplays.keys where otherDisplays[d]?.tab == left.id { otherDisplays[d]?.tab = right.id }
        layoutChanged()
    }

    /// Where a tab's window goes on a display: the whole content area, or its half when
    /// the tab is paired and the display is wide.
    func frame(for tab: AppTab, on display: DisplayKey) -> NSRect? {
        guard var f = contentFrame(on: display) else { return nil }
        guard isWide(display), partner(of: tab) != nil else { return f }
        let half = (f.width / 2).rounded(.down)
        if primary(of: tab).id != tab.id { f.origin.x += f.width - half }
        f.size.width = half
        return f
    }

    // MARK: Displays

    /// Each display shows its own workspace in its own sidebar. Hotkeys, menus and new
    /// windows act on the focused display (the one last clicked or worked in), whose
    /// workspace and tab are `currentWorkspaceID` / `currentID`.
    @Published private(set) var focusedDisplay: DisplayKey = Displays.primaryKey
    /// Workspace and selected tab of every other connected display.
    @Published private(set) var otherDisplays: [DisplayKey: DisplayState] = [:]
    /// What displays seen before showed, so a reconnected display gets its workspace back.
    private var rememberedDisplays: [DisplayKey: DisplayState] = [:]
    /// Called when the focused display changes. Set by the app delegate.
    var onFocusedDisplayChange: (() -> Void)?

    func workspaceID(on display: DisplayKey) -> UUID? {
        display == focusedDisplay ? currentWorkspaceID : otherDisplays[display]?.workspace
    }

    func selectedTabID(on display: DisplayKey) -> UUID? {
        display == focusedDisplay ? (focusOutside || commonID != nil ? nil : currentID) : otherDisplays[display]?.tab
    }

    func workspace(on display: DisplayKey) -> Workspace? {
        workspaceID(on: display).flatMap { id in workspaces.first { $0.id == id } }
    }

    /// The other display showing this workspace, if any.
    func otherDisplay(showing id: UUID) -> DisplayKey? {
        otherDisplays.first { $0.value.workspace == id }?.key
    }

    /// Apps with a tab in a workspace on another display: switching here must not hide them.
    private var appsOnOtherDisplays: Set<String> {
        let ids = Set(otherDisplays.values.map(\.workspace))
        return Set(workspaces.filter { ids.contains($0.id) }.flatMap { $0.tabs.map(\.bundleID) })
    }

    /// The other display a focused window belongs to: by its tab, else by where it is.
    private func display(ofWindow wid: CGWindowID, _ w: AXUIElement) -> DisplayKey? {
        guard !otherDisplays.isEmpty else { return nil }
        // A shared window (Claude) may be a tab here and there; here wins.
        if tabs.contains(where: { $0.windowID == wid }) { return nil }
        for (d, state) in otherDisplays {
            if workspaces.first(where: { $0.id == state.workspace })?.tabs.contains(where: { $0.windowID == wid }) == true {
                return d
            }
        }
        if tabs.contains(where: { $0.windowID == wid }) { return nil }
        guard let p = AX.position(w), let s = AX.size(w),
              let d = Displays.key(containingAX: CGRect(origin: p, size: s)), otherDisplays[d] != nil
        else { return nil }
        return d
    }

    func focusDisplay(_ display: DisplayKey) {
        guard display != focusedDisplay, let state = otherDisplays[display] else { return }
        otherDisplays[focusedDisplay] = DisplayState(workspace: currentWorkspaceID, tab: currentID)
        otherDisplays[display] = nil
        focusedDisplay = display
        currentWorkspaceID = state.workspace
        currentID = state.tab
        commonID = nil
        save()
        onFocusedDisplayChange?()
    }

    /// Gives every connected display a workspace of its own (no two show the same one):
    /// the one it showed before if still free, else the most used free one. Call after
    /// displays come or go and after workspaces are deleted.
    func assignDisplays() {
        for (k, state) in otherDisplays { rememberedDisplays[k] = state }
        rememberedDisplays[focusedDisplay] = DisplayState(workspace: currentWorkspaceID, tab: currentID)

        let connected = Displays.keys
        if !connected.contains(focusedDisplay) {
            // The focused display went away (its windows land on the others); keep working
            // in its workspace on the primary display.
            focusedDisplay = Displays.primaryKey
            onFocusedDisplayChange?()
        }
        let exists = Set(workspaces.map(\.id))
        if !exists.contains(currentWorkspaceID) {
            currentWorkspaceID = workspaces[0].id
            currentID = currentWorkspace.lastTabID
        }

        var used: Set<UUID> = [currentWorkspaceID]
        var next: [DisplayKey: DisplayState] = [:]
        for d in connected where d != focusedDisplay {
            if let state = otherDisplays[d] ?? rememberedDisplays[d],
               exists.contains(state.workspace), !used.contains(state.workspace) {
                next[d] = state
            } else if let ws = rankedWorkspaces(excluding: used).first {
                next[d] = DisplayState(workspace: ws.id, tab: ws.lastTabID)
            } else {
                continue // fewer workspaces than displays: this one gets no sidebar
            }
            used.insert(next[d]!.workspace)
        }
        // A display that went away hands its windows to the others: put them away.
        let vanished = Set(otherDisplays.values.map(\.workspace)).subtracting(next.values.map(\.workspace))
        if next != otherDisplays { otherDisplays = next }
        if !vanished.isEmpty {
            let keep = Set(tabs.map(\.bundleID)).union(appsOnOtherDisplays)
            let apps = Set(workspaces.filter { vanished.contains($0.id) }.flatMap { $0.tabs.map(\.bundleID) })
            for id in apps.subtracting(keep) { if let app = runningApp(id) { putAway(app) } }
        }
        recomputeActive()
        save()
    }

    /// Workspaces not in `used`, most used first.
    private func rankedWorkspaces(excluding used: Set<UUID>) -> [Workspace] {
        let now = Date().timeIntervalSince1970
        return workspaces.enumerated()
            .filter { !used.contains($0.element.id) }
            .sorted { a, b in
                let sa = Frecency.score(a.element, now: now), sb = Frecency.score(b.element, now: now)
                return sa != sb ? sa > sb : a.offset < b.offset
            }
            .map(\.element)
    }

    /// Where to go when the current workspace is deleted: preferably one no display shows.
    private func fallbackWorkspace(for removed: UUID) -> UUID {
        let shown = Set(otherDisplays.values.map(\.workspace)).union([removed])
        return (rankedWorkspaces(excluding: shown).first ?? workspaces.first { $0.id != removed }!).id
    }

    /// Brings each other display's selected window back to the front (without activating
    /// its app), after an activation here pulled windows of the same app over it.
    private func raiseOtherDisplays() {
        for (d, state) in otherDisplays {
            guard let tab = allTabs.first(where: { $0.id == state.tab }) else { continue }
            var shown = [tab]
            if isWide(d), let p = partner(of: tab) { shown.append(p) }
            for t in shown {
                guard let wid = t.windowID, let app = runningApp(t.bundleID), !app.isHidden,
                      let w = AX.windows(pid: app.processIdentifier).first(where: { AX.windowID($0) == wid })
                else { continue }
                AXUIElementPerformAction(w, kAXRaiseAction as CFString)
            }
        }
    }

    /// Moves a workspace's open windows into a display's content area (used when two
    /// displays trade workspaces), raising the selected one.
    private func gather(_ workspaceID: UUID, onto display: DisplayKey, raise tabID: UUID? = nil, except skip: UUID? = nil) {
        let woke = wake(workspaceID)
        if !woke.isEmpty {
            after(0.6) { [weak self] in self?.restoreMissingWindows(in: workspaceID, including: woke) }
        }
        guard AX.isTrusted, let ws = workspaces.first(where: { $0.id == workspaceID }) else { return }
        var top: AXUIElement?
        for bundleID in Set(ws.tabs.map(\.bundleID)) {
            guard let app = runningApp(bundleID) else { continue }
            let windows = AX.windows(pid: app.processIdentifier)
            for tab in ws.tabs where tab.bundleID == bundleID && tab.id != skip {
                guard let wid = tab.windowID,
                      let w = windows.first(where: { AX.windowID($0) == wid }), !AX.isFullScreen(w),
                      let frame = frame(for: tab, on: display).map(AX.toAX) else { continue }
                AX.setFrame(w, frame, center: false)
                if tab.id == tabID { top = w }
            }
        }
        if let top { AX.raise(top) }
    }

    // MARK: Links opened in a browser

    /// Browser windows and tabs seen when the workspace last changed, per browser. A tab
    /// missing here was opened since; in a window outside the current workspace that means
    /// a link from another app landed in the browser's frontmost window.
    private var knownBrowserTabs: [String: (windows: Set<Int>, tabs: Set<Int>)] = [:]
    private var movingLink = false

    func snapshotBrowsers() {
        for bundleID in AppKind.browserNames.keys where runningApp(bundleID) != nil {
            guard let wins = BrowserLinks.windows(bundleID) else { continue }
            knownBrowserTabs[bundleID] = (Set(wins.map(\.id)), Set(wins.flatMap(\.tabIDs)))
        }
    }

    /// A browser window outside the current workspace came to the front: if it just got a
    /// new tab (a link), moves that tab to this workspace's window of the browser, or to a
    /// new window added to this workspace when it has none.
    private func catchLink(_ bundleID: String) {
        guard !movingLink, let known = knownBrowserTabs[bundleID] else { return }
        movingLink = true
        after(0.3) { [weak self] in
            guard let self else { return }
            defer { self.movingLink = false }
            guard let wins = BrowserLinks.windows(bundleID), let front = wins.first,
                  known.windows.contains(front.id), !known.tabs.contains(front.activeTab),
                  ["http", "https", "file"].contains(URL(string: front.activeURL)?.scheme ?? "")
            else { return }
            let here = self.tabs.filter { $0.bundleID == bundleID && self.isBound($0) }
            // The workspace's own window is the front one already: nothing to move.
            if let app = self.runningApp(bundleID),
               let axFront = AX.focusedWindow(pid: app.processIdentifier), let wid = AX.windowID(axFront),
               here.contains(where: { $0.windowID == wid }) { return }
            let windows = self.runningApp(bundleID).map { AX.windows(pid: $0.processIdentifier) } ?? []
            func scripted(_ tab: AppTab) -> BrowserLinks.Window? {
                guard let w = windows.first(where: { AX.windowID($0) == tab.windowID }) else { return nil }
                // The AX title is the active tab's title plus the browser (and profile) name.
                let title = AX.title(w)
                return wins.filter { $0.id != front.id && !$0.title.isEmpty && title.hasPrefix($0.title) }
                    .max { $0.title.count < $1.title.count }
            }
            let target = here.first(where: { $0.id == self.currentWorkspace.lastTabID }).flatMap { t in scripted(t).map { (t, $0) } }
                ?? here.lazy.compactMap { t in scripted(t).map { (t, $0) } }.first
            if let (tab, win) = target {
                guard BrowserLinks.move(bundleID, tab: front.activeTab, of: front.id, url: front.activeURL, to: win.id) else { return }
                self.select(tab)
                self.after(1) { [weak self] in self?.snapshotBrowsers() }
            } else {
                let wsID = self.currentWorkspaceID
                self.openNewWindow(bundleID: bundleID, in: wsID, trigger: {
                    BrowserLinks.moveToNewWindow(bundleID, tab: front.activeTab, of: front.id, url: front.activeURL)
                }) { [weak self] _ in self?.snapshotBrowsers() }
            }
        }
    }

    // MARK: Claude sessions

    /// The session TabStack last sent Claude to, trusted over Claude's own record for a few
    /// seconds (Claude writes which session has focus with a delay).
    private var claudeSent: (id: String, at: Date)?
    /// The workspace in which Claude was last shown; only that one may record Claude's
    /// session when it is left (elsewhere Claude still shows another workspace's session).
    private var claudeVisited: UUID?

    /// What Claude shows now: the newer of what TabStack sent and Claude's own record.
    private static func shownSession(_ sessions: [ClaudeSessions.Session], sent: (id: String, at: Date)?) -> String? {
        let own = ClaudeSessions.focused(in: sessions)
        guard let sent else { return own?.id }
        guard let own else { return sent.id }
        return own.lastFocused / 1000 > sent.at.timeIntervalSince1970 ? own.id : sent.id
    }

    /// Leaving a workspace whose Claude tab was in use: remember the session Claude shows,
    /// to bring it back on return.
    private func rememberClaudeSession(leaving id: UUID) {
        guard ClaudeSessions.syncEnabled, claudeVisited == id,
              workspaces.first(where: { $0.id == id })?.tabs.contains(where: { $0.bundleID == ClaudeSessions.bundleID }) == true
        else { return }
        claudeVisited = nil
        let sent = claudeSent
        DispatchQueue.global(qos: .userInitiated).async {
            let sessions = ClaudeSessions.all()
            guard let shown = Self.shownSession(sessions, sent: sent) else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, let ws = self.workspaces.first(where: { $0.id == id }),
                      ws.claudeSession != shown else { return }
                // A session belongs to one workspace: one that another workspace remembers
                // was only looked at from here (e.g. to read a reply).
                guard !self.workspaces.contains(where: { $0.id != id && $0.claudeSession == shown }) else { return }
                self.update(id) { $0.claudeSession = shown }
            }
        }
    }

    /// When the Claude window is about to show (alone or as half of a pair), switches Claude
    /// to the current workspace's session.
    private func syncClaudeSession(showing tab: AppTab) {
        guard ClaudeSessions.syncEnabled else { return }
        let claude = ClaudeSessions.bundleID
        guard tab.bundleID == claude || (isWide(focusedDisplay) && partner(of: tab)?.bundleID == claude),
              runningApp(claude) != nil else { return }
        let ws = currentWorkspace
        // Claude was last shown in this same workspace: it still shows this workspace's
        // session (or one the user picked since), so leave it alone.
        guard claudeVisited != ws.id else { return }
        claudeVisited = ws.id
        let sent = claudeSent
        // Sessions other workspaces remember are theirs, even when they work in this project.
        let taken = Set(workspaces.filter { $0.id != ws.id }.compactMap(\.claudeSession))
        DispatchQueue.global(qos: .userInitiated).async {
            let sessions = ClaudeSessions.all()
            let shown = Self.shownSession(sessions, sent: sent)
            let target: String?
            if let last = ws.claudeSession, sessions.contains(where: { $0.id == last }) {
                target = last // where Claude was when this workspace was left
            } else {
                // Never left with Claude in use: the project's latest session, unless
                // Claude already shows one of the project's sessions.
                let matches = ClaudeSessions.matching(ws, in: sessions).filter { !taken.contains($0.id) }
                target = matches.contains { $0.id == shown } ? nil : matches.first?.id
            }
            guard let target, target != shown else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.currentWorkspaceID == ws.id else { return }
                self.claudeSent = (target, Date())
                ClaudeSessions.open(target)
            }
        }
    }

    /// Pins a workspace's Claude tab to a session (nil: pick by project folder) and shows it
    /// now if that tab is in front.
    func setClaudeSession(_ id: String?, for workspaceID: UUID) {
        update(workspaceID) { $0.claudeSession = id }
        guard workspaceID == currentWorkspaceID,
              let tab = tabs.first(where: { $0.id == currentID }) else { return }
        if let id {
            let claude = ClaudeSessions.bundleID
            guard tab.bundleID == claude || partner(of: tab)?.bundleID == claude else { return }
            claudeSent = (id, Date())
            ClaudeSessions.open(id)
        } else {
            syncClaudeSession(showing: tab)
        }
    }

    func after(_ seconds: Double, _ work: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }
}

/// Small modal dialogs. TabStack is a background (accessory) app, so it activates itself first.
enum Dialogs {
    static func prompt(title: String, message: String, value: String, allowEmpty: Bool = false) -> String? {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "确定")
        alert.addButton(withTitle: "取消")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = value
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty && !allowEmpty ? nil : text
    }

    static func confirm(title: String, message: String) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "删除")
        alert.addButton(withTitle: "取消")
        alert.buttons.first?.hasDestructiveAction = true
        return alert.runModal() == .alertFirstButtonReturn
    }
}
