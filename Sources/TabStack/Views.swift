import SwiftUI
import AppKit

struct SidebarView: View {
    @ObservedObject var manager: WorkspaceManager
    @Namespace private var selectionNS
    @State private var dragging: UUID?
    @State private var dragY: CGFloat = 0
    @State private var dragStartMid: CGFloat = 0
    /// Where the dragged tab's slot is now (it moves as the others make room).
    @State private var draggedMid: CGFloat = 0
    @State private var draggedHeight: CGFloat = 46
    @State private var rowFrames: [UUID: CGRect] = [:]
    @Environment(\.sidebarDisplay) private var display

    /// This display's workspace (each display's sidebar shows its own).
    private var workspaceID: UUID? { manager.workspaceID(on: display) }
    private var tabs: [AppTab] { manager.workspace(on: display).map(manager.shownTabs) ?? [] }

    /// Drag a tab up or down to reorder; a plain click still selects it.
    private func reorderGesture(_ tab: AppTab) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named("tabColumn"))
            .onChanged { v in
                if dragging != tab.id {
                    let f = rowFrames[tab.id] ?? CGRect(x: 0, y: v.startLocation.y - 23, width: 52, height: 46)
                    dragging = tab.id
                    dragStartMid = f.midY
                    draggedMid = f.midY
                    draggedHeight = f.height
                }
                dragY = v.translation.height
                let y = dragStartMid + dragY
                let tabs = self.tabs
                guard let i = tabs.firstIndex(of: tab) else { return }
                // Swap with a neighbor once the pointer crosses that neighbor's middle.
                var j = i
                while j + 1 < tabs.count, let f = rowFrames[tabs[j + 1].id], y > f.midY { j += 1 }
                if j == i {
                    while j - 1 >= 0, let f = rowFrames[tabs[j - 1].id], y < f.midY { j -= 1 }
                }
                guard j != i, let f = rowFrames[tabs[j].id] else { return }
                draggedMid = j > i ? f.maxY - draggedHeight / 2 : f.minY + draggedHeight / 2
                withAnimation(Motion.selection) { manager.moveTab(tab.id, onto: tabs[j].id) }
            }
            .onEnded { _ in
                withAnimation(Motion.selection) { dragging = nil; dragY = 0 }
            }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(WorkspaceManager.autoHideKey) private var floating = false

    var body: some View {
        VStack(spacing: 6) {
            WorkspaceMenu(manager: manager)
                .padding(.top, 10)

            Rectangle().fill(Color.primary.opacity(0.12)).frame(width: 36, height: 1)

            ScrollView(.vertical, showsIndicators: false) {
                ZStack(alignment: .top) {
                    tabColumn
                        .id(workspaceID)
                        .transition(pageTransition)
                }
                .frame(maxWidth: .infinity)
            }
            .animation(reduceMotion ? .easeInOut(duration: 0.15) : Motion.page, value: workspaceID)

            if !manager.trusted {
                Button { AX.openSettings() } label: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                        .frame(width: 40, height: 28)
                }
                .buttonStyle(.plain)
                .help("需要“辅助功能”权限，点击打开系统设置")
                .transition(.opacity)
            }

            SettingsMenuButton(manager: manager)

            Spacer().frame(height: 6)
        }
        .animation(.easeInOut(duration: 0.2), value: manager.trusted)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(floating ? nil : VisualEffect())
        .overlay(alignment: .trailing) {
            if !floating { Rectangle().fill(Color.primary.opacity(0.1)).frame(width: 1) }
        }
    }

    private var tabColumn: some View {
        VStack(spacing: 6) {
            ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                let isDragged = dragging == tab.id
                TabButton(manager: manager, tab: tab, index: index,
                          selectionNS: selectionNS, reduceMotion: reduceMotion)
                    .background(GeometryReader { g in
                        Color.clear.preference(key: RowFrameKey.self, value: [tab.id: g.frame(in: .named("tabColumn"))])
                    })
                    // The dragged tab follows the pointer; the others slide into the gap.
                    .scaleEffect(isDragged ? 1.08 : 1)
                    .shadow(color: .black.opacity(isDragged ? 0.3 : 0), radius: 6, y: 2)
                    .offset(y: isDragged ? dragStartMid + dragY - draggedMid : 0)
                    .zIndex(isDragged ? 1 : 0)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.6).combined(with: .opacity))
                    .highPriorityGesture(reorderGesture(tab))
            }
            if let workspaceID {
                ForEach(manager.agentGroupsElsewhere(than: workspaceID), id: \.group.windowID) { item in
                    AgentWindowOffer(manager: manager, group: item.group, owner: item.workspace, into: workspaceID)
                        .transition(.opacity)
                }
            }
            AddMenu(manager: manager)
        }
        .padding(.vertical, 4)
        .coordinateSpace(name: "tabColumn")
        .onPreferenceChange(RowFrameKey.self) { rowFrames = $0 }
        .onChange(of: workspaceID) { _ in dragging = nil }
        .frame(maxWidth: .infinity)
        .animation(reduceMotion ? .easeInOut(duration: 0.12) : Motion.selection, value: manager.selectedTabID(on: display))
        .animation(Motion.selection, value: tabs)
    }

    /// The incoming workspace slides in from the direction you moved (next: from below,
    /// previous: from above); the outgoing one just fades back.
    private var pageTransition: AnyTransition {
        if reduceMotion { return .opacity }
        let dy = CGFloat(manager.workspaceDirection) * 22
        return .asymmetric(
            insertion: .offset(y: dy).combined(with: .opacity),
            removal: .scale(scale: 0.96).combined(with: .opacity))
    }
}

private struct RowFrameKey: PreferenceKey {
    static var defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

// MARK: Workspaces

enum WorkspaceColor {
    static let palette: [Color] = [.blue, .purple, .pink, .orange, .green, .teal, .indigo, .red]
    static func color(at index: Int) -> Color { palette[index % palette.count] }
    static func color(for ws: Workspace, fallback index: Int) -> Color { color(at: ws.color ?? index) }
}

struct WorkspaceMenu: View {
    @ObservedObject var manager: WorkspaceManager
    @State private var hovering = false
    @Environment(\.sidebarDisplay) private var display

    var body: some View {
        let current = manager.workspace(on: display) ?? manager.currentWorkspace
        let index = manager.workspaces.firstIndex(of: current) ?? 0

        Button { manager.onExpandSidebar?() } label: {
            VStack(spacing: 3) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9).fill(WorkspaceColor.color(for: current, fallback: index))
                    Text(String(current.name.prefix(1)).uppercased())
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(.white)
                        .id(current.id)
                        .transition(.asymmetric(
                            insertion: .scale(scale: 0.5).combined(with: .opacity),
                            removal: .scale(scale: 1.4).combined(with: .opacity)))
                }
                .frame(width: 34, height: 34)
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.white.opacity(hovering ? 0.6 : 0), lineWidth: 1.5))
                .scaleEffect(hovering ? 1.06 : 1)

                Text(current.name)
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .frame(width: Layout.sidebarWidth - 8)
                    .id(current.name)
                    .transition(.opacity)
            }
            .contentShape(Rectangle())
            .animation(Motion.page, value: current.id)
            .animation(Motion.page, value: current.color)
            .animation(Motion.page, value: current.name)
            .animation(Motion.press, value: hovering)
        }
        .buttonStyle(PressStyle())
        .onHover { hovering = $0 }
        .help("工作区：\(current.name)（点击展开所有工作区）")
    }

    /// Built with AppKit: SwiftUI's borderless Menu flattens custom labels.
    static func showMenu(_ m: WorkspaceManager) {
        let current = m.currentWorkspace
        let index = m.workspaces.firstIndex(of: current) ?? 0
        let menu = NSMenu()
        menu.autoenablesItems = false

        WorkspaceMenuItems.add(to: menu, manager: m)
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem("新建工作区…") { m.newWorkspace() })
        menu.addItem(ClosureMenuItem("工作区设置…") { m.onOpenSettings?(current.id) })
        menu.addItem(ClosureMenuItem("重命名“\(current.name)”…") { m.renameCurrentWorkspace() })
        menu.addItem(ClosureMenuItem("上移工作区", enabled: index > 0) { m.moveCurrentWorkspace(by: -1) })
        menu.addItem(ClosureMenuItem("下移工作区", enabled: index < m.workspaces.count - 1) { m.moveCurrentWorkspace(by: 1) })
        menu.addItem(ClosureMenuItem("删除“\(current.name)”…", enabled: m.workspaces.count > 1) { m.deleteCurrentWorkspace() })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem("恢复本工作区窗口") { m.restoreMissingWindows(in: current.id) })
        let toggle = ClosureMenuItem("隐藏侧边栏") { m.onToggleSidebar?() }
        toggle.keyEquivalent = "0"
        toggle.keyEquivalentModifierMask = [.command, .option]
        menu.addItem(toggle)
        menu.addItem(ClosureMenuItem("辅助功能设置…") { AX.openSettings() })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem("退出 TabStack") { NSApp.terminate(nil) })

        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }
}

/// Bottom of the sidebar: the workspace / settings menu.
struct SettingsMenuButton: View {
    @ObservedObject var manager: WorkspaceManager
    @State private var hovering = false

    var body: some View {
        Button { WorkspaceMenu.showMenu(manager) } label: {
            Image(systemName: "gearshape")
                .font(.system(size: 15, weight: .regular))
                .foregroundColor(hovering ? .primary : .secondary)
                .frame(width: 40, height: 32)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(hovering ? 0.08 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .onHover { hovering = $0 }
        .animation(Motion.press, value: hovering)
        .help("工作区与设置")
    }
}

/// The shown workspaces with their ⌃⌥ numbers, then the stored ones in a submenu and a
/// search entry. Shared by the sidebar's workspace menu and the menu-bar menu.
enum WorkspaceMenuItems {
    static func add(to menu: NSMenu, manager m: WorkspaceManager) {
        for (i, ws) in m.activeWorkspaces.enumerated() {
            let item = ClosureMenuItem(ws.name) { m.switchWorkspace(ws.id) }
            item.state = ws.id == m.currentWorkspaceID ? .on : m.otherDisplay(showing: ws.id) != nil ? .mixed : .off
            if m.otherDisplay(showing: ws.id) != nil { item.toolTip = "显示在另一块屏幕上，选择后两块屏幕交换工作区" }
            if i < 9 {
                item.keyEquivalent = "\(i + 1)"
                item.keyEquivalentModifierMask = [.control, .option]
            }
            menu.addItem(item)
        }
        let stored = m.storedWorkspaces
        if !stored.isEmpty {
            let more = NSMenuItem(title: "其他工作区（\(stored.count)）", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            for ws in stored { sub.addItem(ClosureMenuItem(ws.name) { m.switchWorkspace(ws.id) }) }
            more.submenu = sub
            menu.addItem(more)
        }
        let search = ClosureMenuItem("搜索工作区…") { m.onSearch?() }
        search.keyEquivalent = "f"
        search.keyEquivalentModifierMask = [.control, .option]
        menu.addItem(search)
    }
}

/// NSMenuItem that runs a closure. Key equivalents are display-only here; the real
/// shortcuts are the global hotkeys.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, enabled: Bool = true, _ handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
        isEnabled = enabled
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func run() {
        // Let the menu finish closing before a modal dialog may open.
        DispatchQueue.main.async { self.handler() }
    }
}

// MARK: Tabs

struct TabButton: View {
    @ObservedObject var manager: WorkspaceManager
    let tab: AppTab
    let index: Int
    let selectionNS: Namespace.ID
    let reduceMotion: Bool
    @State private var hovering = false
    @Environment(\.sidebarDisplay) private var display

    var body: some View {
        let selected = manager.selectedTabID(on: display) == tab.id
        let available = manager.isAvailable(tab)
        let running = manager.runningIDs.contains(tab.bundleID)
        let badge = manager.badge(for: tab)
        let label = manager.label(for: tab)
        // Scoped per workspace so the outgoing and incoming pages never share a highlight.
        let matchID = "selection-\(manager.workspaceID(on: display)?.uuidString ?? "")"

        Button { manager.select(focusSide) } label: {
            VStack(spacing: 2) {
                icons
                    .opacity(available ? 1 : 0.45)
                    .saturation(available ? 1 : 0.3)
                    .scaleEffect(hovering && !reduceMotion ? 1.06 : 1)
                if let label {
                    Text(label)
                        .font(.system(size: 8.5))
                        .foregroundColor(selected ? .primary : .secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(width: 50)
                        .transition(.opacity)
                }
            }
            .frame(width: 52, height: label == nil ? 46 : 56)
            .background {
                ZStack {
                    if hovering && !selected {
                        RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.08))
                            .transition(.opacity)
                    }
                    if selected {
                        // Opaque: the tint sits on a solid base, so the frosted sidebar
                        // does not show through the highlight.
                        RoundedRectangle(cornerRadius: 10)
                            .fill(Color(nsColor: .windowBackgroundColor))
                            .overlay(RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(0.28)))
                            .matchedGeometryEffect(id: matchID, in: selectionNS)
                    }
                }
            }
            .overlay(alignment: .topTrailing) {
                if let badge {
                    Text(badge)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.red))
                        .offset(x: 3, y: -2)
                        .transition(.scale(scale: 0.3, anchor: .center).combined(with: .opacity))
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if agentGroup != nil { AgentMark().offset(x: 1, y: 1).transition(.opacity) }
            }
            .overlay(alignment: .leading) {
                if selected {
                    Capsule().fill(Color.accentColor)
                        .frame(width: 3, height: 22)
                        .offset(x: -6)
                        .matchedGeometryEffect(id: matchID + "-bar", in: selectionNS)
                }
            }
            .contentShape(Rectangle())
            .animation(Motion.press, value: hovering)
            .animation(Motion.press, value: badge)
            .animation(.easeInOut(duration: 0.3), value: available)
            .animation(.easeInOut(duration: 0.2), value: label)
        }
        .buttonStyle(PressStyle())
        .onHover { hovering = $0 }
        .help(tooltip)
        .contextMenu {
            Button("重命名…") { manager.rename(tab) }
            if running {
                Button("绑定到 \(tab.name) 当前窗口") { manager.rebindToFocusedWindow(tab) }
            }
            Divider()
            pairMenu
            if tab.bundleID == ClaudeSessions.bundleID || partner?.bundleID == ClaudeSessions.bundleID,
               let ws = manager.workspace(on: display) {
                ClaudeSessionMenu(manager: manager, workspace: ws)
            }
            Divider()
            Button("上移") { manager.move(tab, by: -1) }.disabled(index == 0)
            Button("下移") { manager.move(tab, by: 1) }
                .disabled(index == (manager.workspace(on: display)?.tabs.count ?? 0) - 1)
            Divider()
            if running {
                Button("退出 \(tab.name)（所有窗口）") { manager.quit(tab) }
            }
            Button("从工作区移除") { manager.remove(tab) }
            if let partner { Button("从工作区移除 \(partner.displayName)") { manager.remove(partner) } }
        }
    }

    @ViewBuilder private var pairMenu: some View {
        if partner != nil {
            Button("交换左右") { manager.swapSides(tab) }
            Button("取消并排") { manager.unpair(tab) }
        } else {
            let others = (manager.workspace(on: display).map(manager.shownTabs) ?? [])
                .filter { $0.id != tab.id && manager.partner(of: $0) == nil }
            Menu("与…并排显示") {
                ForEach(others) { other in
                    Button(other.displayName) { manager.pair(tab.id, with: other.id) }
                }
                if !manager.isWide(display) {
                    Divider()
                    Text("这块屏幕不够宽，只会显示其中一个")
                }
            }
            .disabled(others.isEmpty)
        }
    }

    /// Claude in Chrome's tab group in this tab's window (or its partner's).
    private var agentGroup: ChromeAgent.Group? {
        [tab.windowID, partner?.windowID].compactMap { $0 }.lazy.compactMap { manager.agentGroups[$0] }.first
    }

    /// The other half when this tab is a side-by-side pair.
    private var partner: AppTab? { manager.partner(of: tab) }

    /// Of a pair, the half that had focus last; clicking the pair returns to it.
    private var focusSide: AppTab {
        guard let partner, manager.workspace(on: display)?.lastTabID == partner.id else { return tab }
        return partner
    }

    @ViewBuilder private var icons: some View {
        if let partner {
            // Two windows side by side: two smaller icons with a split line between.
            HStack(spacing: 2) {
                Image(nsImage: manager.icon(for: tab.bundleID)).resizable().interpolation(.high)
                    .frame(width: 23, height: 23)
                Rectangle().fill(Color.primary.opacity(0.25)).frame(width: 1, height: 18)
                Image(nsImage: manager.icon(for: partner.bundleID)).resizable().interpolation(.high)
                    .frame(width: 23, height: 23)
            }
            .frame(height: 34)
        } else {
            Image(nsImage: manager.icon(for: tab.bundleID))
                .resizable()
                .interpolation(.high)
                .frame(width: 34, height: 34)
        }
    }

    private var tooltip: String {
        if let partner {
            var text = "\(tab.displayName)  |  \(partner.displayName)"
            if !manager.isWide(display) { text += "（屏幕不够宽，只显示其中一个）" }
            if index < 9 { text += "   ⌥⌘\(index + 1)" }
            return text
        }
        var text = tab.name
        if let title = tab.customName ?? tab.title, !title.isEmpty, title != tab.name { text += " — \(title)" }
        if !manager.isBound(tab) {
            if manager.isRestorable(tab) { text += "（窗口未打开，点击恢复）" }
            else if manager.runningIDs.contains(tab.bundleID) && tab.windowID != nil { text += "（窗口已关闭，点击重新绑定）" }
        }
        if let g = agentGroup { text += "\nClaude in Chrome 正在这个窗口里操作：\(g.sessionTitle)" }
        if index < 9 { text += "   ⌥⌘\(index + 1)" }
        return text
    }
}

/// Small mark on a tab whose window holds a Claude in Chrome tab group.
struct AgentMark: View {
    var body: some View {
        Image(systemName: "sparkle")
            .font(.system(size: 7, weight: .bold))
            .foregroundColor(.white)
            .frame(width: 13, height: 13)
            .background(Circle().fill(Color(red: 0.85, green: 0.47, blue: 0.34)))
            .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5))
    }
}

/// Another workspace's Chrome window in which Claude in Chrome works: shown faded with a
/// dashed outline; a click makes it a tab here too (until the group closes).
struct AgentWindowOffer: View {
    @ObservedObject var manager: WorkspaceManager
    let group: ChromeAgent.Group
    let owner: Workspace
    let into: UUID
    @State private var hovering = false

    var body: some View {
        Button { withAnimation(Motion.selection) { manager.adoptAgentWindow(group.windowID, into: into) } } label: {
            Image(nsImage: manager.icon(for: ChromeAgent.bundleID))
                .resizable()
                .interpolation(.high)
                .frame(width: 30, height: 30)
                .opacity(hovering ? 0.9 : 0.55)
                .frame(width: 52, height: 46)
                .background(RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.primary.opacity(hovering ? 0.4 : 0.25), style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
                .overlay(alignment: .bottomTrailing) { AgentMark().offset(x: 1, y: 1) }
                .contentShape(Rectangle())
                .animation(Motion.press, value: hovering)
        }
        .buttonStyle(PressStyle())
        .onHover { hovering = $0 }
        .help("Claude in Chrome 正在“\(owner.name)”的 Chrome 窗口里操作：\(group.sessionTitle)\n点击把这个窗口也放进当前工作区，标签组关闭后自动移除")
    }
}

/// Presses in slightly and springs back, like a physical key.
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !Motion.reduce ? 0.9 : 1)
            .brightness(configuration.isPressed ? -0.05 : 0)
            .animation(Motion.press, value: configuration.isPressed)
    }
}

struct AddMenu: View {
    @ObservedObject var manager: WorkspaceManager
    @Environment(\.sidebarDisplay) private var display

    var body: some View {
        Button { showMenu() } label: {
            Image(systemName: "plus")
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(.secondary)
                .frame(width: 40, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .help("添加窗口到“\((manager.workspace(on: display) ?? manager.currentWorkspace).name)”")
    }

    private func showMenu() {
        WindowPicker.popUp(manager: manager, workspaceID: manager.workspaceID(on: display) ?? manager.currentWorkspaceID)
    }
}

/// Lists every running app with its windows. Built when clicked: reading windows through
/// Accessibility is too slow to do on every SwiftUI render.
enum WindowPicker {
    static func popUp(manager m: WorkspaceManager, workspaceID: UUID) {
        let menu = NSMenu()
        menu.autoenablesItems = false

        // Fresh windows of interchangeable apps (Finder, terminals, browsers).
        let fresh = NSMenuItem(title: "新建窗口", action: nil, keyEquivalent: "")
        fresh.isEnabled = false
        menu.addItem(fresh)
        for app in NewWindow.apps() {
            let icon = m.icon(for: app.bundleID).copy() as! NSImage
            icon.size = NSSize(width: 16, height: 16)
            let title = "新建\(app.name)窗口"
            if app.targets.count == 1, let target = app.targets.first {
                let item = ClosureMenuItem(title) { m.createWindow(target, in: workspaceID) }
                item.image = icon
                item.indentationLevel = 1
                menu.addItem(item)
            } else {
                // Browser with several profiles: pick which account the window opens in.
                let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                item.image = icon
                item.indentationLevel = 1
                let sub = NSMenu()
                for target in app.targets {
                    sub.addItem(ClosureMenuItem(target.profile?.label ?? app.name) {
                        m.createWindow(target, in: workspaceID)
                    })
                }
                item.submenu = sub
                menu.addItem(item)
            }
        }
        menu.addItem(.separator())

        let existing = NSMenuItem(title: "已打开的窗口", action: nil, keyEquivalent: "")
        existing.isEnabled = false
        menu.addItem(existing)

        let apps = m.addableApps()
        if apps.isEmpty {
            let none = NSMenuItem(title: "没有可添加的窗口", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
        for (i, entry) in apps.enumerated() {
            let app = entry.app
            let name = app.localizedName ?? app.bundleIdentifier ?? "?"
            let icon = m.icon(for: app.bundleIdentifier ?? "").copy() as! NSImage
            icon.size = NSSize(width: 16, height: 16)
            if i > 0 { menu.addItem(.separator()) }

            if entry.windows.isEmpty {
                // No window to pick: add the app, it binds to a window once one exists.
                let item = ClosureMenuItem("\(name)（无窗口）") {
                    m.addApp(app.bundleIdentifier ?? "", name: name, to: workspaceID)
                }
                item.image = icon
                menu.addItem(item)
                continue
            }

            let header = NSMenuItem(title: name, action: nil, keyEquivalent: "")
            header.image = icon
            header.isEnabled = false
            menu.addItem(header)
            for w in entry.windows {
                let title = w.title.isEmpty ? "未命名窗口" : w.title
                let item = ClosureMenuItem(title.count > 60 ? String(title.prefix(60)) + "…" : title) {
                    m.addWindow(w.id, title: w.title, of: app, to: workspaceID)
                }
                item.indentationLevel = 1
                item.toolTip = w.title
                menu.addItem(item)
            }
        }
        let elsewhere = m.windowsInOtherWorkspaces(than: workspaceID)
        if !elsewhere.isEmpty {
            menu.addItem(.separator())
            let item = NSMenuItem(title: "其他工作区的窗口", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            let header = NSMenuItem(title: "两边都会保留这个窗口", action: nil, keyEquivalent: "")
            header.isEnabled = false
            sub.addItem(header)
            for (tab, ws) in elsewhere {
                let icon = m.icon(for: tab.bundleID).copy() as! NSImage
                icon.size = NSSize(width: 16, height: 16)
                let title = tab.displayName.count > 50 ? String(tab.displayName.prefix(50)) + "…" : tab.displayName
                let entry = ClosureMenuItem("\(title)（\(ws.name)）") { m.shareWindow(of: tab, into: workspaceID) }
                entry.image = icon
                sub.addItem(entry)
            }
            item.submenu = sub
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem("从“应用程序”文件夹选择…") { m.chooseApplication(to: workspaceID) })

        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }
}

struct VisualEffect: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .sidebar
    /// Rounds the blur itself (a SwiftUI clip does not reach a behind-window blur).
    var cornerRadius: CGFloat = 0

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.blendingMode = .behindWindow
        v.state = .active
        updateNSView(v, context: context)
        return v
    }

    func updateNSView(_ v: NSVisualEffectView, context: Context) {
        v.material = material
        v.maskImage = cornerRadius > 0 ? Self.mask(cornerRadius) : nil
    }

    private static func mask(_ r: CGFloat) -> NSImage {
        let size = NSSize(width: r * 2 + 1, height: r * 2 + 1)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r)
        image.resizingMode = .stretch
        return image
    }
}

/// Liquid Glass behind the floating sidebar: the content behind it is refracted (bent and
/// magnified toward the edges) as well as blurred. Falls back to the frosted material on
/// systems without it.
struct GlassBackground: View {
    var cornerRadius: CGFloat

    var body: some View {
        if #available(macOS 26.0, *) {
            Glass(cornerRadius: cornerRadius)
        } else {
            VisualEffect(material: .hudWindow, cornerRadius: cornerRadius)
        }
    }

    @available(macOS 26.0, *)
    private struct Glass: NSViewRepresentable {
        var cornerRadius: CGFloat

        func makeNSView(context: Context) -> NSGlassEffectView {
            let v = NSGlassEffectView()
            updateNSView(v, context: context)
            return v
        }

        func updateNSView(_ v: NSGlassEffectView, context: Context) {
            v.cornerRadius = cornerRadius
            v.style = .clear
        }
    }
}

/// Corner radius of the floating (auto-hide) sidebar.
let floatingSidebarRadius: CGFloat = 14

// MARK: Expanded workspace list

/// Root of the sidebar panel: the narrow tab column, or — briefly, while switching
/// workspaces from the keyboard — a wider list of every workspace.
struct SidebarRoot: View {
    @ObservedObject var manager: WorkspaceManager
    @Environment(\.sidebarDisplay) private var display
    /// Auto-hide: a floating, rounded frosted card like the Dock instead of a full-height strip.
    @AppStorage(WorkspaceManager.autoHideKey) private var floating = false

    var body: some View {
        ZStack(alignment: .leading) {
            if manager.expanded && display == manager.focusedDisplay {
                WorkspaceColumns(manager: manager)
                    .transition(.opacity)
            } else {
                SidebarView(manager: manager)
                    .frame(width: Layout.sidebarWidth)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background {
            if floating { GlassBackground(cornerRadius: floatingSidebarRadius) } else { VisualEffect() }
        }
        .overlay {
            if floating {
                RoundedRectangle(cornerRadius: floatingSidebarRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
            }
        }
        .animation(.easeInOut(duration: Motion.reduce ? 0.1 : 0.18), value: manager.expanded && display == manager.focusedDisplay)
    }
}

/// Every workspace as its own column, side by side — the narrow sidebar repeated for
/// each workspace, so ⌃⌥←/→ visibly moves left and right between them.
struct WorkspaceColumns: View {
    @ObservedObject var manager: WorkspaceManager
    @Namespace private var ns

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: Layout.columnSpacing) {
                    ForEach(Array(manager.activeWorkspaces.enumerated()), id: \.element.id) { i, ws in
                        WorkspaceColumn(manager: manager, workspace: ws, index: i,
                                        current: ws.id == manager.currentWorkspaceID, ns: ns)
                            .id(ws.id)
                    }
                }
                .padding(.horizontal, Layout.columnPadding)
                .padding(.vertical, 8)
                .frame(maxHeight: .infinity, alignment: .top)
            }
            .onAppear { proxy.scrollTo(manager.currentWorkspaceID, anchor: .center) }
            .onChange(of: manager.currentWorkspaceID) { id in
                withAnimation(Motion.page) { proxy.scrollTo(id, anchor: .center) }
            }
        }
        .animation(Motion.reduce ? .easeInOut(duration: 0.12) : Motion.selection, value: manager.currentWorkspaceID)
        .overlay(alignment: .trailing) {
            Rectangle().fill(Color.primary.opacity(0.1)).frame(width: 1)
        }
    }
}

private struct WorkspaceColumn: View {
    @ObservedObject var manager: WorkspaceManager
    let workspace: Workspace
    let index: Int
    let current: Bool
    let ns: Namespace.ID
    @State private var hovering = false

    private var onOtherDisplay: Bool { manager.otherDisplay(showing: workspace.id) != nil }

    var body: some View {
        VStack(spacing: 6) {
            VStack(spacing: 3) {
                Text(String(workspace.name.prefix(1)).uppercased())
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 34, height: 34)
                    .background(RoundedRectangle(cornerRadius: 9).fill(WorkspaceColor.color(for: workspace, fallback: index)))
                    .scaleEffect(current && !Motion.reduce ? 1.08 : 1)
                Text(workspace.name)
                    .font(.system(size: 9, weight: current ? .semibold : .regular))
                    .foregroundColor(current ? .primary : .secondary)
                    .lineLimit(1)
                    .frame(width: Layout.sidebarWidth - 8)
                HStack(spacing: 2) {
                    if onOtherDisplay { Image(systemName: "display").font(.system(size: 7)) }
                    Text(index < 9 ? "⌃⌥\(index + 1)" : " ")
                }
                .font(.system(size: 8, design: .rounded))
                .foregroundColor(.secondary)
            }
            .padding(.top, 6)
            .contentShape(Rectangle())
            // Click a column's header to switch there; the current one's closes the columns.
            .onTapGesture {
                if current { manager.onExpandSidebar?() } else { manager.switchWorkspace(workspace.id) }
            }
            .help(current ? "收起" : onOtherDisplay ? "在另一块屏幕上，点击后两块屏幕交换" : "切换到“\(workspace.name)”")

            Rectangle().fill(Color.primary.opacity(0.12)).frame(width: 28, height: 1)

            ForEach(manager.shownTabs(workspace)) { tab in
                Button { manager.switchWorkspace(workspace.id, to: tab.id) } label: {
                    Image(nsImage: manager.icon(for: tab.bundleID))
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 30, height: 30)
                        .opacity(manager.isAvailable(tab) ? 1 : 0.45)
                        .frame(width: 44, height: 38)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(Color.primary.opacity(tab.id == workspace.lastTabID ? 0.12 : 0))
                        )
                }
                .buttonStyle(PressStyle())
                .help(tab.displayName)
            }

            Spacer(minLength: 0)
        }
        .frame(width: Layout.sidebarWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .background {
            ZStack {
                if hovering && !current {
                    RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.06))
                }
                if current {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(Color.accentColor.opacity(0.22))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.accentColor.opacity(0.5), lineWidth: 1))
                        .matchedGeometryEffect(id: "workspace-column", in: ns)
                }
            }
        }
        .opacity(current ? 1 : 0.72)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { manager.switchWorkspace(workspace.id) }
        .animation(Motion.press, value: hovering)
        .help("\(workspace.name)（点击切换）")
    }
}


/// Which Claude Code session a workspace's Claude tab shows.
struct ClaudeSessionMenu: View {
    @ObservedObject var manager: WorkspaceManager
    let workspace: Workspace

    var body: some View {
        let sessions = ClaudeSessions.recent()
        let matches = ClaudeSessions.matching(workspace, in: sessions)
        let others = sessions.filter { s in !matches.contains(s) }.prefix(12)
        let chosen = workspace.claudeSession
        Menu("Claude 会话") {
            Toggle(isOn: Binding(get: { chosen == nil },
                                 set: { if $0 { manager.setClaudeSession(nil, for: workspace.id) } })) {
                Text(matches.first.map { "自动：\($0.title)" } ?? "自动（按项目文件夹）")
            }
            if !matches.isEmpty {
                Divider()
                Text("这个项目")
                ForEach(matches.prefix(12)) { item($0, chosen) }
            }
            if !others.isEmpty {
                Divider()
                Text("其他最近的会话")
                ForEach(Array(others)) { item($0, chosen) }
            }
        }
    }

    private func item(_ s: ClaudeSessions.Session, _ chosen: String?) -> some View {
        Toggle(isOn: Binding(get: { chosen == s.id },
                             set: { _ in manager.setClaudeSession(s.id, for: workspace.id) })) {
            Text("\(s.title) — \((s.cwd as NSString).lastPathComponent)")
        }
    }
}
