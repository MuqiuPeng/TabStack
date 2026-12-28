import SwiftUI
import AppKit

/// Bottom of the sidebar, the same in every workspace: the common windows as one stack.
/// Resting the pointer on it (or ⌃⌥S) unfolds it upward, over the tabs, into one button per
/// window; it folds again once the pointer leaves. No window changes until one is clicked,
/// or picked with ⌃⌥↑ / ⌃⌥↓.
struct CommonSection: View {
    @ObservedObject var manager: WorkspaceManager
    @State private var hovering = false
    @Environment(\.sidebarDisplay) private var display

    var body: some View {
        let picked = display == manager.focusedDisplay ? manager.commonPickID : nil
        let selected = picked ?? manager.selectedCommonID(on: display)
        let open = hovering || (manager.commonOpen && display == manager.focusedDisplay)

        if manager.common.count == 1, let tab = manager.common.first {
            CommonButton(manager: manager, tab: tab, selected: tab.id == selected)
        } else if !manager.common.isEmpty {
            CommonStack(manager: manager, selected: manager.common.first { $0.id == selected }) { hovering = true }
                .opacity(open ? 0 : 1)
                // An overlay, so unfolding does not move the tabs above.
                .overlay(alignment: .bottom) {
                    if open {
                        unfolded(selected)
                            .transition(Motion.reduce ? .opacity
                                        : .scale(scale: 0.5, anchor: .bottom).combined(with: .opacity))
                    }
                }
                .background(alignment: .bottom) {
                    // As tall as what is shown, so the pointer can move up the unfolded stack.
                    PointerRegion(hovering: $hovering) {
                        // Being picked from with the keys: letting go of them folds it.
                        if manager.commonPickID == nil { manager.commonOpen = false }
                    }
                        .frame(width: 60, height: open ? unfoldedHeight : nil)
                }
                .animation(Motion.reduce ? .easeInOut(duration: 0.12) : Motion.selection, value: open)
        }
    }

    private static let row: CGFloat = 40

    private var unfoldedHeight: CGFloat { CGFloat(manager.common.count) * Self.row + 6 }

    private func unfolded(_ selected: UUID?) -> some View {
        VStack(spacing: 0) {
            ForEach(manager.common) { tab in
                CommonButton(manager: manager, tab: tab, selected: tab.id == selected)
                    .frame(height: Self.row)
            }
        }
        .padding(.vertical, 3)
        .frame(width: 58)
        .background(RoundedRectangle(cornerRadius: 13).fill(Color(nsColor: .windowBackgroundColor))
            .shadow(color: .black.opacity(0.35), radius: 8, y: 2))
        .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Color.primary.opacity(0.15), lineWidth: 1))
        .fixedSize()
        .animation(Motion.selection, value: manager.common)
    }
}

/// The folded stack: the window that is showing, else four small icons, unread ones first.
private struct CommonStack: View {
    @ObservedObject var manager: WorkspaceManager
    let selected: AppTab?
    let unfold: () -> Void

    var body: some View {
        Button(action: unfold) {
            Group {
                if let selected {
                    Image(nsImage: manager.icon(for: selected.bundleID))
                        .resizable().interpolation(.high).frame(width: 30, height: 30)
                        .overlay(alignment: .bottomTrailing) { CommonMark(tab: selected).offset(x: 5, y: 3) }
                } else {
                    let unread = manager.common.filter { manager.badge(for: $0) != nil }
                    let icons = Array((unread + manager.common.filter { !unread.contains($0) }).prefix(4))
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
                }
            }
            .frame(width: 40, height: 40)
            .background(RoundedRectangle(cornerRadius: 10)
                .fill(selected != nil ? Color.accentColor.opacity(0.28) : Color.primary.opacity(0.09)))
            .frame(width: 52, height: 44)
            .overlay(alignment: .topTrailing) { BadgeMark(text: manager.commonBadge) }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("常用窗口")
    }
}

private struct CommonButton: View {
    @ObservedObject var manager: WorkspaceManager
    let tab: AppTab
    let selected: Bool
    @State private var hovering = false

    var body: some View {
        let available = manager.isAvailable(tab)
        // Only a name that says more than the icon does.
        let name = tab.customName.flatMap { $0.isEmpty || $0 == tab.name ? nil : $0 }
        let size: CGFloat = name == nil ? 30 : 24
        Button { manager.toggleCommon(tab) } label: {
            VStack(spacing: 1) {
                Image(nsImage: manager.icon(for: tab.bundleID))
                    .resizable().interpolation(.high)
                    .frame(width: size, height: size)
                    .opacity(available ? 1 : 0.45)
                    .saturation(available ? 1 : 0.3)
                    .overlay(alignment: .bottomTrailing) { CommonMark(tab: tab).offset(x: 5, y: 3) }
                if let name {
                    Text(name).font(.system(size: 8.5)).foregroundColor(selected ? .primary : .secondary)
                        .lineLimit(1).frame(width: 48)
                }
            }
            .frame(width: 50, height: 38)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color(nsColor: .windowBackgroundColor))
                        .overlay(RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(0.28)))
                } else if hovering {
                    RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.1))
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

/// Corner mark for icons that alone do not say which window it is: Feishu and Lark share one
/// icon, and a common browser window looks like the workspaces' tabs of the same browser.
private struct CommonMark: View {
    let tab: AppTab

    var body: some View {
        switch tab.bundleID {
        case "com.electron.lark": mark(.blue) { Text("飞").font(.system(size: 9, weight: .bold)) }
        case "com.larksuite.macos.lark": mark(.orange) { Text("L").font(.system(size: 9, weight: .heavy)) }
        case let id where AppKind.of(id) == .browser:
            mark(.accentColor) { Image(systemName: "star.fill").font(.system(size: 7.5, weight: .bold)) }
        default: EmptyView()
        }
    }

    private func mark<Content: View>(_ color: Color, @ViewBuilder _ content: () -> Content) -> some View {
        content()
            .foregroundColor(.white)
            .frame(width: 14, height: 14)
            .background(Circle().fill(color))
            .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 1))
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
                .fixedSize()
                .offset(x: 3, y: -2)
        }
    }
}

/// Tells whether the pointer rests on this area. Leaving is read from the pointer's position,
/// not from an exit event, so it cannot get stuck the way hover tracking can.
private struct PointerRegion: NSViewRepresentable {
    @Binding var hovering: Bool
    let onLeave: () -> Void

    func makeNSView(context: Context) -> Tracker { Tracker() }

    func updateNSView(_ view: Tracker, context: Context) {
        view.changed = { inside in
            hovering = inside
            if !inside { onLeave() }
        }
    }

    static func dismantleNSView(_ view: Tracker, coordinator: ()) { view.stop() }

    final class Tracker: NSView {
        /// Resting this long unfolds, so passing over on the way elsewhere does not.
        private static let dwell: TimeInterval = 0.12
        /// Off the area this long folds.
        private static let leave: TimeInterval = 0.3

        var changed: ((Bool) -> Void)?
        private var timer: Timer?
        private var entered = Date()
        private var lastInside = Date()
        private var reported = false

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                           owner: self))
        }

        override func mouseEntered(with event: NSEvent) { start() }
        override func mouseMoved(with event: NSEvent) { start() }

        private var inside: Bool {
            guard let window, window.isVisible else { return false }
            return window.convertToScreen(convert(bounds, to: nil)).contains(NSEvent.mouseLocation)
        }

        private func start() {
            guard timer == nil, inside else { return }
            entered = Date()
            lastInside = entered
            // Default run loop mode only: it pauses while a context menu is open.
            let t = Timer(timeInterval: 0.06, repeats: true) { [weak self] _ in self?.check() }
            RunLoop.main.add(t, forMode: .default)
            timer = t
        }

        private func check() {
            let now = Date()
            if inside {
                lastInside = now
                if !reported, now.timeIntervalSince(entered) >= Self.dwell { reported = true; changed?(true) }
            } else if !reported || now.timeIntervalSince(lastInside) >= Self.leave {
                stop()
                if reported { reported = false; changed?(false) }
            }
        }

        func stop() {
            timer?.invalidate()
            timer = nil
        }
    }
}
