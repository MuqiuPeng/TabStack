import SwiftUI
import AppKit

/// Owns the settings window. TabStack normally runs as a background (accessory) app; while
/// this window is open it becomes a regular app, so it shows in ⌘Tab and gets a menu bar
/// (copy/paste in text fields, ⌘W).
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let manager: WorkspaceManager
    private let model = SettingsModel()
    private var window: NSWindow?

    init(manager: WorkspaceManager) {
        self.manager = manager
    }

    /// Opens the window, optionally on one workspace.
    func show(workspace: UUID? = nil) {
        if let workspace { model.selection = workspace.uuidString }
        if window == nil {
            let w = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 840, height: 580),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered, defer: false)
            w.title = "TabStack 设置"
            w.isReleasedWhenClosed = false
            w.minSize = NSSize(width: 700, height: 440)
            w.contentView = NSHostingView(rootView: SettingsView(manager: manager, model: model))
            w.center()
            w.setFrameAutosaveName("TabStackSettings")
            w.delegate = self
            window = w
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }
}

final class SettingsModel: ObservableObject {
    /// "general" or a workspace id.
    @Published var selection: String? = "general"
}

struct SettingsView: View {
    @ObservedObject var manager: WorkspaceManager
    @ObservedObject var model: SettingsModel

    var body: some View {
        NavigationSplitView {
            List(selection: $model.selection) {
                Label("通用", systemImage: "gearshape")
                    .tag("general")

                Section("工作区") {
                    ForEach(Array(manager.workspaces.enumerated()), id: \.element.id) { i, ws in
                        HStack(spacing: 8) {
                            WorkspaceBadge(workspace: ws, index: i, size: 20)
                            Text(ws.name.isEmpty ? "未命名" : ws.name)
                                .lineLimit(1)
                            Spacer()
                            if ws.pinned == true {
                                Image(systemName: "pin.fill").font(.caption2).foregroundColor(.secondary)
                                    .help("固定显示在侧边栏")
                            }
                            if ws.id == manager.currentWorkspaceID {
                                Circle().fill(Color.accentColor).frame(width: 6, height: 6)
                                    .help("当前工作区")
                            } else if !manager.activeIDs.contains(ws.id) {
                                Text("已收起").font(.caption2).foregroundColor(.secondary)
                                    .help("不在侧边栏显示，用 ⌃⌥F 搜索打开")
                            }
                            Text("\(ws.tabs.count)")
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .monospacedDigit()
                        }
                        .tag(ws.id.uuidString)
                    }
                    .onMove { manager.moveWorkspaces(from: $0, to: $1) }
                }
            }
            .navigationSplitViewColumnWidth(min: 210, ideal: 230, max: 300)
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 2) {
                    Button { addWorkspace() } label: {
                        Image(systemName: "plus").frame(width: 22, height: 20)
                    }
                    .help("新建工作区")
                    Button { deleteSelected() } label: {
                        Image(systemName: "minus").frame(width: 22, height: 20)
                    }
                    .help("删除所选工作区")
                    .disabled(selectedWorkspaceID == nil || manager.workspaces.count < 2)
                    Spacer()
                    Text("拖动可排序")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.borderless)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
        } detail: {
            if model.selection == "general" {
                GeneralSettings(manager: manager)
            } else if let id = selectedWorkspaceID {
                WorkspaceDetail(manager: manager, workspaceID: id)
                    .id(id)
            } else {
                Text("选择左侧的一个工作区")
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var selectedWorkspaceID: UUID? {
        guard let s = model.selection, let id = UUID(uuidString: s),
              manager.workspaces.contains(where: { $0.id == id }) else { return nil }
        return id
    }

    private func addWorkspace() {
        let id = manager.createWorkspace(named: "新工作区")
        model.selection = id.uuidString
    }

    private func deleteSelected() {
        guard let id = selectedWorkspaceID,
              let index = manager.workspaces.firstIndex(where: { $0.id == id }) else { return }
        manager.deleteWorkspace(id)
        if !manager.workspaces.contains(where: { $0.id == id }) {
            let next = manager.workspaces[min(index, manager.workspaces.count - 1)]
            model.selection = next.id.uuidString
        }
    }
}

// MARK: Workspace detail

private struct WorkspaceDetail: View {
    @ObservedObject var manager: WorkspaceManager
    let workspaceID: UUID

    var body: some View {
        if let index = manager.workspaces.firstIndex(where: { $0.id == workspaceID }) {
            let ws = manager.workspaces[index]
            let others = manager.workspaces.filter { $0.id != workspaceID }

            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top, spacing: 14) {
                    WorkspaceBadge(workspace: ws, index: index, size: 48)
                    VStack(alignment: .leading, spacing: 10) {
                        TextField("工作区名称", text: Binding(
                            get: { ws.name },
                            set: { manager.renameWorkspace(workspaceID, to: $0) }))
                            .textFieldStyle(.roundedBorder)
                            .font(.title3)
                            .frame(maxWidth: 320)
                        HStack(spacing: 8) {
                            ForEach(WorkspaceColor.palette.indices, id: \.self) { c in
                                Circle()
                                    .fill(WorkspaceColor.palette[c])
                                    .frame(width: 18, height: 18)
                                    .overlay(Circle().stroke(Color.primary.opacity(0.7),
                                                             lineWidth: (ws.color ?? index) == c ? 2 : 0)
                                                .padding(-3))
                                    .onTapGesture { manager.setColor(workspaceID, c) }
                            }
                        }
                        .padding(.leading, 3)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 6) {
                        if ws.id == manager.currentWorkspaceID {
                            Label("当前工作区", systemImage: "checkmark.circle.fill")
                                .foregroundColor(.secondary)
                        } else {
                            Button("切换到此工作区") { manager.switchWorkspace(ws.id) }
                        }
                        if let shown = manager.activeWorkspaces.firstIndex(where: { $0.id == workspaceID }) {
                            Text(shown < 9 ? "侧边栏第 \(shown + 1) 个 · ⌃⌥\(shown + 1)" : "侧边栏第 \(shown + 1) 个")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        } else {
                            Text("已收起 · 用 ⌃⌥F 搜索打开")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Toggle("固定显示在侧边栏", isOn: Binding(
                            get: { ws.pinned == true },
                            set: { manager.setPinned(workspaceID, $0) }))
                            .toggleStyle(.checkbox)
                            .font(.caption)
                        Toggle("闲置时休眠（关闭窗口释放内存）", isOn: Binding(
                            get: { manager.sleepsWhenIdle(ws) },
                            set: { manager.setSleepsWhenIdle(workspaceID, $0) }))
                            .toggleStyle(.checkbox)
                            .font(.caption)
                            .help("闲置超过设定时间后，关闭这个工作区里能恢复的窗口，切回来时重新打开。固定的工作区默认不休眠。")
                        if manager.canSleep(ws) {
                            Button("现在休眠") { manager.sleep(workspaceID) }
                                .font(.caption)
                        } else if manager.isAsleep(ws) {
                            Label("已休眠，切换过去时恢复", systemImage: "moon.zzz.fill")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }

                HStack {
                    Text("窗口").font(.headline)
                    Text("\(ws.tabs.count) 个 · 拖动可排序")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                    Button {
                        manager.restoreMissingWindows(in: workspaceID)
                    } label: {
                        Label("恢复缺失窗口", systemImage: "arrow.counterclockwise")
                    }
                    .help("重新打开这个工作区里已关闭的窗口（比如重启之后）")
                    Button {
                        WindowPicker.popUp(manager: manager, workspaceID: workspaceID)
                    } label: {
                        Label("添加窗口…", systemImage: "plus")
                    }
                }

                List {
                    ForEach(ws.tabs) { tab in
                        TabSettingsRow(manager: manager, tab: tab, workspaceID: workspaceID, others: others)
                    }
                    .onMove { manager.moveTabs(in: workspaceID, from: $0, to: $1) }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
                .overlay {
                    if ws.tabs.isEmpty {
                        Text("还没有窗口，点击“添加窗口…”")
                            .foregroundColor(.secondary)
                    }
                }
            }
            .padding(22)
        }
    }
}

private struct TabSettingsRow: View {
    @ObservedObject var manager: WorkspaceManager
    let tab: AppTab
    let workspaceID: UUID
    let others: [Workspace]

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: manager.icon(for: tab.bundleID))
                .resizable()
                .interpolation(.high)
                .frame(width: 26, height: 26)
                .opacity(manager.isAvailable(tab) ? 1 : 0.5)

            VStack(alignment: .leading, spacing: 2) {
                TextField("", text: Binding(
                    get: { tab.customName ?? "" },
                    set: { manager.renameTab(tab.id, to: $0) }),
                    prompt: Text(tab.title?.isEmpty == false ? tab.title! : tab.name))
                    .textFieldStyle(.plain)
                    .help("标签名称，留空则显示窗口标题")
                Text(status)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Menu {
                ForEach(others) { ws in
                    Button(ws.name.isEmpty ? "未命名" : ws.name) {
                        manager.moveTab(tab.id, from: workspaceID, to: ws.id)
                    }
                }
            } label: {
                Text("移到")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(others.isEmpty)

            Button {
                manager.removeTab(tab.id, from: workspaceID)
            } label: {
                Image(systemName: "minus.circle.fill")
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.borderless)
            .help("从工作区移除")
        }
        .padding(.vertical, 3)
    }

    private var status: String {
        let state: String
        if !manager.runningIDs.contains(tab.bundleID) {
            state = "应用未运行"
        } else if manager.isBound(tab) {
            state = (tab.customName != nil && tab.title?.isEmpty == false) ? tab.title! : "窗口已绑定"
        } else if let summary = tab.reopen?.summary {
            state = "窗口未打开 · 可恢复：\(summary)"
        } else if tab.windowID == nil {
            state = "等待绑定窗口"
        } else {
            state = "窗口已关闭，下次使用时重新绑定"
        }
        var text = "\(tab.name) · \(state)"
        if tab.slept != nil { text += " · 已休眠" }
        else if let why = tab.keptAwake { text += " · 休眠时保留：\(why)" }
        if manager.isBound(tab), let summary = tab.reopen?.summary { text += " · 重启后可恢复：\(summary)" }
        return text
    }
}

// MARK: General

private struct GeneralSettings: View {
    @ObservedObject var manager: WorkspaceManager
    @AppStorage("switchAnimation") private var curtain = true
    @AppStorage("restoreOnSwitch") private var restoreOnSwitch = true
    @AppStorage(WorkspaceSleep.enabledKey) private var sleepEnabled = true
    @AppStorage(WorkspaceSleep.minutesKey) private var sleepMinutes = 30.0
    @AppStorage("syncClaudeSession") private var syncClaudeSession = true
    @AppStorage(SmartLabels.enabledKey) private var smartLabels = true
    @AppStorage(WorkspaceManager.onlyThisWorkspaceKey) private var onlyThisWorkspace = true
    @AppStorage(WorkspaceManager.switchDelayKey) private var switchDelay = 0.4
    @AppStorage("activeWorkspaceLimit") private var limit = 5
    @AppStorage(WorkspaceManager.autoHideKey) private var autoHide = false
    @AppStorage("splitMinWidth") private var splitMinWidth = 2400.0

    private var widthHint: String {
        let widths = NSScreen.screens.map { "\($0.localizedName) \(Int($0.visibleFrame.width)) 点" }
        return "在标签上右键选“与…并排显示”，两个窗口会合成一个标签，在足够宽的屏幕上左右各占一半；窄屏幕上只显示其中一个。当前屏幕：" + widths.joined(separator: "，")
    }

    var body: some View {
        Form {
            Section("切换") {
                Toggle("切换窗口时显示磨砂过渡", isOn: $curtain)
                Text("系统开启“减弱动态效果”时，所有动画会改为淡入淡出。")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Stepper(switchDelay > 0 ? "切换工作区后等 \(String(format: "%.1f", switchDelay)) 秒再换窗口" : "切换工作区后立刻换窗口",
                        value: $switchDelay, in: 0...2, step: 0.1)
                Text("用快捷键或侧边栏连续翻工作区时，只有侧边栏跟着动；停下来一会儿（并松开 ⌃⌥）后才显示那个工作区的窗口、收起其他窗口。等待期间点一下侧边栏里的标签会立刻切换。用 ⌃⌥F 搜索、跟随焦点或脚本切换时不等待。")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Toggle("调度中心只显示当前工作区的窗口", isOn: $onlyThisWorkspace)
                    .onChange(of: onlyThisWorkspace) { _ in manager.onlyThisWorkspaceChanged() }
                Text("三指上滑时只看到这个工作区的窗口：其他工作区的应用会被隐藏，同一个应用（比如浏览器）在其他工作区的窗口会被最小化，切回去时自动恢复。想让程序坞不被这些最小化的窗口占满，可以在“系统设置 → 桌面与程序坞”里打开“将窗口最小化至应用程序图标”。关闭这一项后只显示当前标签的应用。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Section("侧边栏") {
                Toggle("自动隐藏侧边栏", isOn: $autoHide)
                    .onChange(of: autoHide) { _ in manager.onAutoHideChanged?() }
                Text("窗口铺满整个屏幕，鼠标贴到屏幕左边缘停一下侧边栏就会滑出，离开后自动收起；用快捷键切换工作区时也会短暂滑出。左边紧挨着另一块屏幕时那条边不会触发，可以按 ⌥⌘0 滑出。")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Stepper("最多显示 \(limit) 个工作区", value: Binding(
                    get: { limit },
                    set: { limit = $0; manager.recomputeActive() }), in: 2...9)
                Text("当前工作区和固定的工作区总会显示，其余按使用频率和最近使用时间推荐：每次使用都计分，分数每 3 天减半，停留越久分越高。没显示的工作区不会删除，用 ⌃⌥F 搜索即可打开。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Section("并排") {
                Stepper("屏幕宽度达到 \(Int(splitMinWidth)) 点时并排显示", value: Binding(
                    get: { splitMinWidth },
                    set: { splitMinWidth = $0; manager.layoutChanged() }), in: 1200...6000, step: 200)
                Text(widthHint)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Section("Apple 智能") {
                Toggle("用系统自带模型缩短标签上的窗口标题", isOn: $smartLabels)
                    .disabled(!SmartLabels.available)
                    .onChange(of: smartLabels) { _ in manager.refreshLabels() }
                Text(SmartLabels.available
                     ? "同一个工作区里有好几个同类窗口时，图标下会显示窗口标题。打开这一项后，太长的标题（比如浏览器网页）会在本机缩成几个字，不联网。鼠标停在标签上仍能看到完整标题；自己改过名字的标签不受影响。"
                     : "需要 macOS 26 以上，并在系统设置里打开 Apple 智能。现在只会去掉标题里的浏览器名和账户名。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Section("Claude") {
                Toggle("显示 Claude 标签时切换到工作区对应的会话", isOn: $syncClaudeSession)
                Text("Claude 的窗口可以同时放进多个工作区。离开工作区时记住 Claude 正在看的会话，回来时重新打开它；第一次进入时按项目文件夹找最近的 Claude Code 会话。在标签上右键 →「Claude 会话」也可以直接换一个。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Section("恢复") {
                Toggle("切换工作区时自动恢复缺失的窗口", isOn: $restoreOnSwitch)
                Text("TabStack 会记住每个窗口怎么重新打开：VS Code 记项目文件夹，Chrome 记所有标签页网址，文档窗口记文件。重启后会先认回已经自动恢复的窗口，真正缺失的才重新打开。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Section("休眠") {
                Toggle("闲置的工作区自动休眠", isOn: $sleepEnabled)
                Stepper("离开 \(Int(sleepMinutes)) 分钟后休眠", value: $sleepMinutes, in: 5...480, step: 5)
                    .disabled(!sleepEnabled)
                Text("隐藏的窗口仍然占着内存。工作区闲置到设定时间后，TabStack 先把每个窗口怎么重新打开记到磁盘上（VS Code 记项目文件夹，浏览器记所有标签页、当前标签和账号，终端和 Finder 记文件夹），再关掉这些窗口；切回这个工作区时按记录重新打开。有未保存修改的窗口、终端里有程序在运行的窗口、其他工作区也在用的窗口和不认识的应用不会被关闭，只隐藏，标签上会标出原因。固定的工作区默认不休眠，可以在工作区设置里单独打开或关闭。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            ThrottleSettings(manager: manager, throttle: manager.throttle)

            Section("权限") {
                HStack {
                    Label(manager.trusted ? "已获得辅助功能权限" : "未获得辅助功能权限",
                          systemImage: manager.trusted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundColor(manager.trusted ? .green : .orange)
                    Spacer()
                    Button("打开系统设置") { AX.openSettings() }
                }
            }

            Section("快捷键") {
                ShortcutRow(keys: "⌥⌘1 … 9", action: "切换到当前工作区的第 1–9 个窗口")
                ShortcutRow(keys: "⌃⌥↑ / ↓", action: "上一个 / 下一个窗口")
                ShortcutRow(keys: "⌃⌥1 … 9", action: "切换到侧边栏的第 1–9 个工作区")
                ShortcutRow(keys: "⌃⌥← / →", action: "上一个 / 下一个工作区（展开工作区总览）")
                ShortcutRow(keys: "⌃⌥F", action: "搜索工作区（包括已收起的）")
                ShortcutRow(keys: "⌃⌥S", action: "展开 / 收起侧边栏底部的常用窗口（不切换窗口，点具体应用才打开）")
                ShortcutRow(keys: "⌃⌥S，再按 ↑ / ↓", action: "按住 ⌃⌥ 选择常用窗口，松开后打开；再按 S 取消")
                ShortcutRow(keys: "⌃⌥Z", action: "从常用窗口切回原来的窗口；再按一次回到刚才的常用窗口")
                ShortcutRow(keys: "⌃⌥B", action: "显示 / 收起常用浏览器窗口")
                ShortcutRow(keys: "⌃⌥D", action: "关闭当前窗口并从列表移除")
                ShortcutRow(keys: "⌃⌥A", action: "添加窗口或应用到当前工作区")
                ShortcutRow(keys: "⌥⌘0", action: "显示 / 隐藏侧边栏")
            }
        }
        .formStyle(.grouped)
    }
}

private struct ThrottleSettings: View {
    let manager: WorkspaceManager
    @ObservedObject var throttle: AppThrottle

    /// Apps in some workspace that are not chosen yet, by name.
    private var candidates: [(id: String, name: String)] {
        Dictionary(manager.allTabs.map { ($0.bundleID, $0.name) }, uniquingKeysWith: { a, _ in a })
            .filter { !throttle.apps.contains($0.key) }
            .map { (id: $0.key, name: $0.value) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func name(_ id: String) -> String {
        if let tab = manager.allTabs.first(where: { $0.bundleID == id }) { return tab.name }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return id }
        return FileManager.default.displayName(atPath: url.path)
    }

    var body: some View {
        Section("隐藏时降速") {
            ForEach(throttle.apps, id: \.self) { id in
                HStack {
                    Image(nsImage: manager.icon(for: id)).resizable().frame(width: 20, height: 20)
                    Text(name(id))
                    Spacer()
                    Button("移除") { throttle.setEnabled(id, false) }
                }
            }
            Menu("添加应用…") {
                ForEach(candidates, id: \.id) { app in
                    Button(app.name) { throttle.setEnabled(app.id, true) }
                }
            }
            .disabled(candidates.isEmpty)
            Text("有些应用（比如 QQ）隐藏后还会在后台全速重画界面，让风扇一直转。加到这里的应用隐藏 5 秒后会切到系统的后台模式，只用能效核；切回来时立即恢复。降速期间消息提醒和文件传输可能变慢。正在播放声音或通话的应用不会降速（需要 macOS 14.2 以上）。")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }
}

private struct ShortcutRow: View {
    let keys: String
    let action: String

    var body: some View {
        HStack {
            Text(action)
            Spacer()
            Text(keys)
                .font(.system(.body, design: .rounded))
                .foregroundColor(.secondary)
        }
    }
}

// MARK: Shared

struct WorkspaceBadge: View {
    let workspace: Workspace
    let index: Int
    let size: CGFloat

    var body: some View {
        Text(String(workspace.name.prefix(1)).uppercased())
            .font(.system(size: size * 0.45, weight: .bold))
            .foregroundColor(.white)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.26)
                .fill(WorkspaceColor.color(for: workspace, fallback: index)))
    }
}
