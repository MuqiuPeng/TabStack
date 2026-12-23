import Cocoa
import CoreAudio
import Darwin

/// Slows chosen apps down while they are hidden. Hiding an app takes its windows off screen
/// but not its work: QQ, for one, keeps redrawing at full speed with nothing to show. While
/// such an app is hidden, its processes run in the system's background mode (what
/// `taskpolicy -b` sets): efficiency cores only, low disk and network priority. Showing or
/// activating the app puts them back.
///
/// The mode outlives TabStack and can't be read back from another process, so every process
/// slowed down is recorded on disk first; a launch after a crash undoes what is recorded.
final class AppThrottle: ObservableObject {
    static let appsKey = "throttleWhenHidden"
    private static let recordKey = "throttledProcesses"
    /// How long an app stays hidden before it is slowed down, so that quick switches and the
    /// short hides TabStack itself does don't count.
    private static let delay: TimeInterval = 5
    /// How often the processes of a slowed app are looked at again (new children, sound).
    private static let recheck: TimeInterval = 10

    /// Bundle ids of the apps to slow down. None by default.
    @Published private(set) var apps: [String] = UserDefaults.standard.stringArray(forKey: appsKey) ?? []

    /// A process by pid and start time: pids are reused.
    private struct Process: Hashable { let pid: pid_t; let start: String }

    private var hiddenSince: [String: Date] = [:]
    private var checkedAt: [String: Date] = [:]
    private var slowed: [String: Set<Process>] = [:]

    init() {
        // Left over from a run that did not get to undo it.
        let left = (UserDefaults.standard.stringArray(forKey: Self.recordKey) ?? []).compactMap(Self.decode)
        for p in left { Self.setBackground(p, false) }
        if !left.isEmpty { debugLog("throttle: restored \(left.count) processes left slowed by the last run") }
        UserDefaults.standard.removeObject(forKey: Self.recordKey)
    }

    func setEnabled(_ id: String, _ on: Bool) {
        if on, !apps.contains(id) { apps.append(id) }
        if !on {
            apps.removeAll { $0 == id }
            release(id)
        }
        UserDefaults.standard.set(apps, forKey: Self.appsKey)
    }

    /// Called from the manager's timer.
    func tick() {
        let now = Date()
        for id in apps {
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: id)
            guard !running.isEmpty, running.allSatisfy(\.isHidden) else { release(id); continue }
            let since = hiddenSince[id] ?? now
            hiddenSince[id] = since
            guard now.timeIntervalSince(since) >= Self.delay,
                  now.timeIntervalSince(checkedAt[id] ?? .distantPast) >= Self.recheck else { continue }
            checkedAt[id] = now

            let tree = Self.processTree(of: running.map(\.processIdentifier))
            // A call or music goes on behind a hidden window and must not stutter.
            if Self.usesAudio(tree) { restore(id); continue }
            let known = slowed[id] ?? []
            let new = tree.subtracting(known)
            guard !new.isEmpty else { continue }
            slowed[id] = known.intersection(tree).union(new)
            saveRecord()
            for p in new { Self.setBackground(p, true) }
            if known.isEmpty { debugLog("throttle: slowed \(id) (\(new.count) processes)") }
        }
    }

    /// The app is shown or about to be: full speed now, and the wait starts over.
    func release(_ id: String) {
        hiddenSince[id] = nil
        checkedAt[id] = nil
        restore(id)
    }

    func releaseAll() {
        for id in Array(slowed.keys) { release(id) }
    }

    private func restore(_ id: String) {
        guard let was = slowed.removeValue(forKey: id) else { return }
        // Children started meanwhile may have inherited the mode.
        let roots = NSRunningApplication.runningApplications(withBundleIdentifier: id).map(\.processIdentifier)
        for p in was.union(Self.processTree(of: roots)) { Self.setBackground(p, false) }
        saveRecord()
        debugLog("throttle: restored \(id)")
    }

    private func saveRecord() {
        let all = slowed.values.flatMap { $0 }.map { "\($0.pid) \($0.start)" }
        UserDefaults.standard.set(all, forKey: Self.recordKey)
    }

    private static func decode(_ s: String) -> Process? {
        let parts = s.split(separator: " ")
        guard parts.count == 2, let pid = pid_t(parts[0]) else { return nil }
        return Process(pid: pid, start: String(parts[1]))
    }

    // MARK: Processes

    private static func setBackground(_ p: Process, _ on: Bool) {
        guard let info = info(p.pid), info.start == p.start else { return }
        if setpriority(PRIO_DARWIN_PROCESS, id_t(p.pid), on ? PRIO_DARWIN_BG : 0) != 0, errno != ESRCH {
            debugLog("throttle: pid \(p.pid): \(String(cString: strerror(errno)))")
        }
    }

    private static func info(_ pid: pid_t) -> (parent: pid_t, start: String)? {
        var b = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &b, size) == size else { return nil }
        return (pid_t(b.pbi_ppid), "\(b.pbi_start_tvsec).\(b.pbi_start_tvusec)")
    }

    /// The processes themselves and everything they started, directly or not. Services that
    /// launchd runs on an app's behalf (XPC) are not among them.
    private static func processTree(of roots: [pid_t]) -> Set<Process> {
        guard !roots.isEmpty else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard count > 0 else { return [] }
        var starts: [pid_t: String] = [:]
        var children: [pid_t: [pid_t]] = [:]
        for pid in pids.prefix(Int(count)) where pid > 0 {
            guard let i = info(pid) else { continue }
            starts[pid] = i.start
            children[i.parent, default: []].append(pid)
        }
        var tree: Set<Process> = []
        var queue = roots
        while let pid = queue.popLast() {
            guard let start = starts[pid], tree.insert(Process(pid: pid, start: start)).inserted else { continue }
            queue += children[pid] ?? []
        }
        return tree
    }

    // MARK: Sound

    /// Whether any of the processes is playing or recording right now. Before macOS 14.2
    /// there is no way to ask, and the answer is no.
    private static func usesAudio(_ tree: Set<Process>) -> Bool {
        guard #available(macOS 14.2, *) else { return false }
        return tree.contains { p in
            var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                                                     mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
            var pid = p.pid
            var object = AudioObjectID(kAudioObjectUnknown)
            var size = UInt32(MemoryLayout<AudioObjectID>.size)
            guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                             UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object) == noErr,
                  object != kAudioObjectUnknown else { return false }
            address.mSelector = kAudioProcessPropertyIsRunning
            var on: UInt32 = 0
            size = UInt32(MemoryLayout<UInt32>.size)
            return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &on) == noErr && on != 0
        }
    }
}
