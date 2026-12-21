import Darwin
import Foundation
import IOKit
import WERCore

/// The physical input devices' own counters, from the I/O Registry: no permission, no
/// event, only how long ago each keyboard, trackpad and mouse last reported.
struct HardwareClock {
    private var counts: [UInt64: (count: Int, changed: Double)] = [:]

    mutating func read(now: Double = ProcessInfo.processInfo.systemUptime) -> (any: Double, key: Double)? {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOHIDEventService"), &it) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(it) }
        var any = Double.infinity, key = Double.infinity, found = false
        while case let s = IOIteratorNext(it), s != 0 {
            defer { IOObjectRelease(s) }
            let pairs = Self.property(s, "DeviceUsagePairs") as? [[String: Any]] ?? []
            func uses(_ usage: Int) -> Bool {
                pairs.contains { $0["DeviceUsagePage"] as? Int == 1 && $0["DeviceUsage"] as? Int == usage }
            }
            let keyboard = uses(6)
            guard keyboard || uses(2) || Self.className(s).contains("Trackpad") else { continue }
            var age: Double?
            if let n = (Self.property(s, "DebugState") as? [String: Any])?["LastReportTime"] as? NSNumber {
                age = n.doubleValue / 1e9
            } else if let count = Self.enqueued(s) {
                var id: UInt64 = 0
                IORegistryEntryGetRegistryEntryID(s, &id)
                if let was = counts[id], was.count == count { age = now - was.changed } else {
                    age = counts[id] == nil ? .infinity : 0
                    counts[id] = (count, counts[id] == nil ? -.infinity : now)
                }
            }
            guard let age else { continue }
            found = true
            any = min(any, age)
            if keyboard { key = min(key, age) }
        }
        // A day stands in for "not since the devices were first read".
        return found ? (min(any, 86_400), min(key, 86_400)) : nil
    }

    private static func property(_ e: io_registry_entry_t, _ name: String) -> Any? {
        IORegistryEntryCreateCFProperty(e, name as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    private static func className(_ e: io_registry_entry_t) -> String {
        var name = [CChar](repeating: 0, count: 128)
        return IOObjectGetClass(e, &name) == KERN_SUCCESS ? String(cString: name) : ""
    }

    /// The events a device's clients were sent: it only grows with the device's own.
    private static func enqueued(_ s: io_registry_entry_t) -> Int? {
        var it: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(s, kIOServicePlane, &it) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(it) }
        var best: Int?
        while case let c = IOIteratorNext(it), c != 0 {
            defer { IOObjectRelease(c) }
            if let n = (property(c, "DebugState") as? [String: Any])?["EnqueueEventCount"] as? NSNumber { best = max(best ?? 0, n.intValue) }
        }
        return best
    }
}

/// Whether a process of this name runs, looked up every few seconds.
struct ProcessWatch {
    let name: String
    private var pid: pid_t = 0
    private var looked = -Double.infinity

    init(name: String) { self.name = name }

    mutating func runs(now: Double = ProcessInfo.processInfo.systemUptime) -> Bool {
        if pid != 0, Self.called(pid) == name { return true }
        pid = 0
        guard now - looked >= 5 else { return false }
        looked = now
        var pids = [pid_t](repeating: 0, count: 8192)
        let bytes = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        for p in pids.prefix(max(0, Int(bytes))) where p > 0 && Self.called(p) == name { pid = p; return true }
        return false
    }

    private static func called(_ p: pid_t) -> String? {
        var name = [CChar](repeating: 0, count: 256)
        return proc_name(p, &name, UInt32(name.count)) > 0 ? String(cString: name) : nil
    }
}

/// The bundle id of the app a process belongs to: the outermost app on its path, so a
/// browser's audio helper counts as the browser.
@MainActor var appOfPid: [pid_t: String] = [:]
@MainActor func owningApp(_ pid: pid_t) -> String? {
    if let hit = appOfPid[pid] { return hit }
    var path = [CChar](repeating: 0, count: 4096)
    guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return nil }
    let full = String(cString: path)
    guard let end = full.range(of: ".app/") else { return nil }
    guard let id = Bundle(path: String(full[..<end.lowerBound]) + ".app")?.bundleIdentifier else { return nil }
    appOfPid[pid] = id
    return id
}
