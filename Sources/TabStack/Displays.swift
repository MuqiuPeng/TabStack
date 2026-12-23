import Cocoa
import SwiftUI

/// Stable identity of a display (survives reboots and reconnecting), used to remember
/// which workspace each display shows.
typealias DisplayKey = String

/// The workspace a display shows and the tab selected there.
struct DisplayState: Codable, Equatable {
    var workspace: UUID
    var tab: UUID?
}

enum Displays {
    static func key(_ screen: NSScreen) -> DisplayKey {
        guard let n = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        else { return "main" }
        let id = CGDirectDisplayID(n.uint32Value)
        if let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue(),
           let text = CFUUIDCreateString(nil, uuid) {
            return text as String
        }
        return "display-\(id)"
    }

    /// Connected displays, primary (menu bar) first.
    static var keys: [DisplayKey] { NSScreen.screens.map(key) }

    static var primaryKey: DisplayKey { NSScreen.screens.first.map(key) ?? "main" }

    static func screen(_ key: DisplayKey) -> NSScreen? {
        NSScreen.screens.first { self.key($0) == key }
    }

    /// The display holding most of a window frame given in AX coordinates.
    static func key(containingAX rect: CGRect) -> DisplayKey? {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let cocoa = NSRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
        func overlap(_ s: NSScreen) -> CGFloat {
            let r = s.frame.intersection(cocoa)
            return r.isNull ? 0 : r.width * r.height
        }
        guard let best = NSScreen.screens.max(by: { overlap($0) < overlap($1) }), overlap(best) > 0
        else { return nil }
        return key(best)
    }
}

extension Displays {
    /// The area of a screen the sidebar and windows are laid out in. Like `visibleFrame`, but
    /// an auto-hidden Dock takes no room: macOS can go on reserving the Dock's strip after
    /// it has hidden, until the Dock is restarted, which left everything short by its height.
    static func usableFrame(_ screen: NSScreen) -> NSRect {
        usableFrame(frame: screen.frame, visible: screen.visibleFrame, dockAutoHides: dockAutoHides)
    }

    /// Only the Dock reserves room at the bottom and sides; the menu bar (and notch) is on top.
    static func usableFrame(frame: NSRect, visible: NSRect, dockAutoHides: Bool) -> NSRect {
        guard dockAutoHides else { return visible }
        return NSRect(x: frame.minX, y: frame.minY, width: frame.width, height: visible.maxY - frame.minY)
    }

    /// Asks the Dock's own setting, which is current as soon as it is toggled. Looked up at
    /// run time: if a macOS release drops it, fall back to the saved preference.
    private static var dockAutoHides: Bool {
        if let f = coreDockGetAutoHide { return f() }
        let domain = "com.apple.dock" as CFString
        CFPreferencesAppSynchronize(domain)
        return CFPreferencesGetAppBooleanValue("autohide" as CFString, domain, nil)
    }

    /// Whether macOS still reserves room for an auto-hidden Dock on some screen: the stale
    /// state described at `usableFrame`. Apps then refuse to grow into that strip (Claude,
    /// Chrome, WeChat stayed short and were centered), which TabStack's own layout can't fix.
    static var dockReservationIsStale: Bool {
        guard dockAutoHides else { return false }
        return NSScreen.screens.contains { s in
            let f = s.frame, v = s.visibleFrame
            return v.minY - f.minY > 8 || v.minX - f.minX > 8 || f.maxX - v.maxX > 8
        }
    }

    private static var lastDockRepair: Date?

    /// Clears a stale Dock reservation by turning auto-hide off and back on, which makes the
    /// Dock recompute it (the Dock shows for a moment). At most once every five minutes, so
    /// a reservation that comes straight back can't make the Dock flicker. `done` runs once
    /// the screens report the new area.
    static func repairDockReservation(_ done: @escaping () -> Void) {
        guard dockReservationIsStale, let get = coreDockGetAutoHide, let set = coreDockSetAutoHide, get() else { return }
        if let last = lastDockRepair, Date().timeIntervalSince(last) < 300 { return }
        lastDockRepair = Date()
        debugLog("Dock auto-hides but its strip is still reserved: toggling auto-hide to clear it")
        set(false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            set(true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                debugLog("Dock strip \(dockReservationIsStale ? "still reserved" : "cleared")")
                done()
            }
        }
    }

    private static let coreDockSetAutoHide: (@convention(c) (Bool) -> Void)? = {
        let path = "/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices"
        guard let lib = dlopen(path, RTLD_LAZY), let f = dlsym(lib, "CoreDockSetAutoHideEnabled") else { return nil }
        return unsafeBitCast(f, to: (@convention(c) (Bool) -> Void).self)
    }()

    private static let coreDockGetAutoHide: (@convention(c) () -> Bool)? = {
        let path = "/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices"
        guard let lib = dlopen(path, RTLD_LAZY), let f = dlsym(lib, "CoreDockGetAutoHideEnabled") else { return nil }
        return unsafeBitCast(f, to: (@convention(c) () -> Bool).self)
    }()
}

/// Which display a sidebar panel (and so its SwiftUI tree) belongs to.
private struct SidebarDisplayKey: EnvironmentKey {
    static let defaultValue: DisplayKey = ""
}

extension EnvironmentValues {
    var sidebarDisplay: DisplayKey {
        get { self[SidebarDisplayKey.self] }
        set { self[SidebarDisplayKey.self] = newValue }
    }
}
