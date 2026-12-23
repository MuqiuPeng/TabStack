import SwiftUI
import AppKit

/// Bottom of the sidebar, the same in every workspace: the common windows. The chat apps
/// are folded into one button with their unread total; clicking it only unfolds them into
/// one button per app, and a window shows once an app is clicked.
struct CommonSection: View {
    @ObservedObject var manager: WorkspaceManager
    @Environment(\.sidebarDisplay) private var display

    var body: some View {
        let chats = manager.chatTabs
        let others = manager.common.filter { !manager.isChat($0) }
        let selected = manager.selectedCommonID(on: display)
        let open = manager.chatsOpen

        if !manager.common.isEmpty {
            VStack(spacing: 4) {
                Rectangle().fill(Color.primary.opacity(0.12)).frame(width: 36, height: 1)
                    .padding(.bottom, 2)
                if chats.count == 1 || open {
                    ForEach(chats) { tab in
                        CommonButton(manager: manager, tab: tab, selected: tab.id == selected, compact: chats.count > 1)
                    }
                    .transition(.scale(scale: 0.6, anchor: .bottom).combined(with: .opacity))
                }
                if chats.count > 1 {
                    ChatGroupButton(manager: manager, chats: chats, open: open,
                                    selected: chats.contains { $0.id == selected })
                }
                ForEach(others) { tab in
                    CommonButton(manager: manager, tab: tab, selected: tab.id == selected)
                }
            }
            .animation(Motion.reduce ? .easeInOut(duration: 0.12) : Motion.selection, value: open)
            .animation(Motion.selection, value: manager.common)
        }
    }
}

/// The chat apps as one folder-like button.
private struct ChatGroupButton: View {
    @ObservedObject var manager: WorkspaceManager
    let chats: [AppTab]
    let open: Bool
    /// One of the chats is showing (marked here while the group is folded).
    let selected: Bool
    @State private var hovering = false

    var body: some View {
        Button { manager.chatsOpen.toggle() } label: {
            Group {
                if open {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.secondary)
                        .frame(width: 34, height: 18)
                } else {
                    let icons = Array(chats.prefix(4))
                    VStack(spacing: 2) {
                        ForEach(0..<2, id: \.self) { row in
                            HStack(spacing: 2) {
                                ForEach(0..<2, id: \.self) { column in
                                    let i = row * 2 + column
                                    if i < icons.count {
                                        Image(nsImage: manager.icon(for: icons[i].bundleID))
                                            .resizable().interpolation(.high).frame(width: 15, height: 15)
                                    } else {
                                        Color.clear.frame(width: 15, height: 15)
                                    }
                                }
                            }
                        }
                    }
                    .frame(width: 38, height: 38)
                    .background(RoundedRectangle(cornerRadius: 10).fill(selected ? Color.accentColor.opacity(0.28)
                                                                              : Color.primary.opacity(hovering ? 0.16 : 0.09)))
                }
            }
            .frame(width: 52, height: open ? 20 : 44)
            .overlay(alignment: .topTrailing) { if !open { BadgeMark(text: manager.chatBadge) } }
            .contentShape(Rectangle())
            .animation(Motion.press, value: hovering)
        }
        .buttonStyle(PressStyle())
        .onHover { hovering = $0 }
        .help(open ? "收起社交软件   ⌃⌥S" : "社交：\(chats.map(\.displayName).joined(separator: "、"))   ⌃⌥S")
        .contextMenu {
            ForEach(chats) { tab in
                Button(manager.badge(for: tab).map { "\(tab.displayName)（\($0)）" } ?? tab.displayName) {
                    manager.showCommon(tab)
                }
            }
        }
    }
}

private struct CommonButton: View {
    @ObservedObject var manager: WorkspaceManager
    let tab: AppTab
    let selected: Bool
    var compact = false
    @State private var hovering = false

    var body: some View {
        let available = manager.isAvailable(tab)
        let size: CGFloat = compact ? 28 : 34
        Button { manager.toggleCommon(tab) } label: {
            VStack(spacing: 2) {
                Image(nsImage: manager.icon(for: tab.bundleID))
                    .resizable().interpolation(.high)
                    .frame(width: size, height: size)
                    .opacity(available ? 1 : 0.45)
                    .saturation(available ? 1 : 0.3)
                if let name = tab.customName, !name.isEmpty {
                    Text(name).font(.system(size: 8.5)).foregroundColor(selected ? .primary : .secondary)
                        .lineLimit(1).frame(width: 50)
                }
            }
            .padding(.vertical, compact ? 4 : 5)
            .frame(width: 52)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color(nsColor: .windowBackgroundColor))
                        .overlay(RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(0.28)))
                } else if hovering {
                    RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.08))
                }
            }
            .overlay(alignment: .topTrailing) { BadgeMark(text: manager.badge(for: tab)) }
            .contentShape(Rectangle())
            .animation(Motion.press, value: hovering)
        }
        .buttonStyle(PressStyle())
        .onHover { hovering = $0 }
        .help(tooltip)
        .contextMenu {
            Button("重命名…") { manager.rename(tab) }
            Button(manager.isChat(tab) ? "移出社交组" : "归入社交组") { manager.setChat(tab, !manager.isChat(tab)) }
            Button("上移") { manager.moveCommon(tab, by: -1) }
            Button("下移") { manager.moveCommon(tab, by: 1) }
            Divider()
            Button("移到工作区“\(manager.currentWorkspace.name)”") { manager.removeCommon(tab, to: manager.currentWorkspaceID) }
            Button("不再作为常用窗口") { manager.removeCommon(tab) }
        }
    }

    private var tooltip: String {
        var text = tab.name
        if let title = tab.customName ?? tab.title, !title.isEmpty, title != tab.name { text += " — \(title)" }
        return text + (selected ? "（再点一次收起）" : "（常用窗口，所有工作区可用）")
    }
}

private struct BadgeMark: View {
    let text: String?

    var body: some View {
        if let text {
            Text(text)
                .font(.system(size: 10, weight: .bold))
                .foregroundColor(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Capsule().fill(Color.red))
                .offset(x: 3, y: -2)
        }
    }
}
