import AppKit
import CoreAudio
import CoreGraphics
import Darwin
import Foundation
import IOKit
import WERCore

/// Headless collector. Listens on the local socket, drains the spool, watches the
/// registry and reads transcripts of in-scope sessions (phase 2); each second it also
/// samples presence and the frontmost app and keeps the Day (phase 3). It refuses to
/// start without a readable scope file, so nothing is captured unscoped.
///
/// The chat in front comes from each host's own record: the Claude desktop app's chat
/// files, Rex's answer about its focused block, a terminal's time of last input, and
/// Codex's state file (thread ids and hashes; no draft text is kept). None of these
/// needs a permission. One read does: the page the Claude desktop app's window shows
/// (its title and its page's address, through Accessibility), since a project's thread
/// runs in the cloud and leaves no file here. Without the grant it reads nothing.
///
/// Presence uses no permission: the HID idle counters (seconds since any input and
/// since a key-down; no event tap, no key codes), the screen-lock flag, display
/// sleep, the frontmost app's bundle id, and Core Audio's flags
/// for whether an input device runs and which apps run one (no audio is read).

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("wer-capture: \(message)\n".utf8))
    exit(1)
}

func log(_ message: String) {
    FileHandle.standardError.write(Data("[\(Clock.iso())] \(message)\n".utf8))
}

// The data folder's move from its older name, once, before anything in it is opened.
let legacyMove = Paths.adoptLegacyHomeAtStart()
let paths = Paths.fromEnvironment()
switch legacyMove {
case .nothingToMove: break
case .moved: log("home moved from \(Paths.legacyFolderName) to \(paths.base.path); a link stays at the old place")
case .bothExist: log("two homes: \(Paths.legacyFolderName) and \(Paths.folderName) both hold data; using \(paths.base.path), nothing moved")
case .failed(let why): fail("the home's move from its older name failed: \(why)")
}
do {
    try FileManager.default.createDirectory(at: paths.spoolDir, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
    chmod(paths.base.path, 0o700)
} catch { fail("cannot create \(paths.base.path): \(error)") }

// One collector per home: an exclusive lock held for the process's life. A second one,
// however it was started, stops here and names the holder.
let lockPath = paths.base.appendingPathComponent("capture.lock").path
let lockFd = open(lockPath, O_RDWR | O_CREAT, 0o600)
guard lockFd >= 0 else { fail("cannot open \(lockPath): \(String(cString: strerror(errno)))") }
if flock(lockFd, LOCK_EX | LOCK_NB) != 0 {
    let holder = (try? String(contentsOfFile: lockPath, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "?"
    fail("another collector holds \(lockPath) (pid \(holder.isEmpty ? "?" : holder))")
}
ftruncate(lockFd, 0)
_ = "\(getpid())\n".withCString { write(lockFd, $0, strlen($0)) }

let scope: Scope
do { scope = try Scope.load(from: paths.scope) } catch { fail("no readable scope at \(paths.scope.path): \(error)") }

let exePath = Bundle.main.executablePath ?? CommandLine.arguments[0]
let identity: CollectorVersion
do {
    identity = CollectorVersion(protocol: CollectorVersion.currentProtocol, build: try CollectorVersion.build(of: exePath),
                                exe: exePath, pid: Int(getpid()), startedAt: Clock.iso(), home: paths.base.path)
} catch { fail("cannot read its own executable \(exePath): \(error)") }

let store: Store
do { store = try Store(url: paths.store) } catch { fail("\(error)") }
chmod(paths.store.path, 0o600)

nonisolated(unsafe) let collector = Collector(paths: paths, scope: scope, store: store)
let book: DayBook
do { book = try DayBook(store: store, paths: paths) } catch { fail("\(error)") }
nonisolated(unsafe) let runner = DayRunner(collector: collector, book: book)
// The chat the Claude desktop app shows, from the app's own chat files: ids and times
// only, no permission (docs/plans/2026-11-17-desktop-chat-in-front-spike.md).
// One index of those files serves every reader, and looks at them again only after a
// change in their folder (backlog 187).
nonisolated(unsafe) let desktopIndex = DesktopChatIndex.watched()
nonisolated(unsafe) let desktopShown = DesktopShown(index: desktopIndex)
runner.desktopShown = { desktopShown.shown() }
// A project in front, which the chat files cannot say (backlog 181): the window's
// title and its page's address, through Accessibility.
nonisolated(unsafe) let desktopPage = DesktopPageReader()
desktopPage.askOnce()
log("desktop page: Accessibility \(desktopPage.trusted ? "granted" : "not granted; a project in front is not seen")")
runner.desktopPage = { desktopPage.read() }
// The chat in front in Rex and in Codex, and Codex's threads and turns, from each
// app's own files and Rex's local answer: ids and times only, no permission
// (docs/plans/2026-11-19-hosts-and-bots.md).
nonisolated(unsafe) let rexShown = RexShown()
rexShown.onChange = { log("focus: \($0)") }
runner.rexShown = { rexShown.focusedBlock(now: $0) }
nonisolated(unsafe) let codexDrafts = CodexDrafts()
runner.codexTyped = { codexDrafts.typed() }
runner.codexLeft = { codexDrafts.reset() }
nonisolated(unsafe) let codexSource = CodexSource()
// ChatGPT threads in the Codex app: its catalog and the send marks in its state file
// (docs/plans/2026-11-23-chatgpt-threads.md).
nonisolated(unsafe) let chatGPTSource = ChatGPTSource()
// Sessions first: closing and parents, from the same files. The desktop app's archive
// mark and Codex's archive time close a session on the stack; the chat that started a
// desktop chat puts the two in one group (docs/plans/2026-11-20-sessions-first-proposal.md).
nonisolated(unsafe) let desktopChats = DesktopChats(index: desktopIndex)
runner.hostCloses = {
    DayBook.HostCloses(desktop: desktopChats.archive(),
                       codex: codexSource.archived().merging(chatGPTSource.archived()) { codex, _ in codex })
}
runner.hostTitles = { desktopChats.titles() }
runner.desktopParent = { desktopChats.parent(of: $0) }

let listenFd: Int32
do { listenFd = try LocalSocket.listen(paths.socket.path) } catch { fail("\(error)") }
log("listening on \(paths.socket.path); scope \(scope.configDirs.count) config folder(s), \(scope.denyPaths.count) denied folder(s); "
    + "build \(identity.build.prefix(12)) from \(exePath)")

// A client that leaves before its reply must not kill the collector.
signal(SIGPIPE, SIG_IGN)

func handle(_ conn: Int32) {
    var on: Int32 = 1
    setsockopt(conn, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    var tv = timeval(tv_sec: 1, tv_usec: 0)
    setsockopt(conn, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    let data = LocalSocket.readAll(conn)
    defer { close(conn) }
    for line in data.split(separator: 0x0A) where !line.isEmpty {
        if let obj = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any], let cmd = obj["cmd"] as? String {
            let reply: [String: Any]
            switch cmd {
            case "ping": reply = ["ok": true]
            case "version":
                reply = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(identity))) as? [String: Any] ?? [:]
            case "shutdown":
                // "Stop capture" and the replacement of another build: answer, then stop as
                // on SIGTERM; hooks spool while it is down. The request names the identity
                // its sender saw; a different collector (one that replaced that one) refuses.
                if let why = identity.mismatch(obj["expect"] as? [String: Any] ?? [:]) {
                    reply = ["error": why]
                    break
                }
                if let out = try? JSONSerialization.data(withJSONObject: ["ok": true]) {
                    try? LocalSocket.writeAll(conn, out + Data("\n".utf8))
                }
                log("stopping (shutdown command)")
                unlink(paths.socket.path)
                exit(0)
            case "trails":
                collector.drainSpool()
                collector.syncTranscripts()
                reply = ["trails": collector.trailsReport()]
            case "status":
                collector.drainSpool()
                collector.syncTranscripts()
                var r = collector.status()
                r["day"] = runner.status()
                reply = r
            case let c where DayRunner.commands.contains(c):
                reply = runner.command(obj)
            case "intake":
                // the shadow feed: events forwarded from another store, acknowledged per id
                reply = ["outcomes": collector.intake(obj["events"] as? [[String: Any]] ?? [], provenance: "shadow")]
            default: reply = ["error": "unknown command \(cmd)"]
            }
            if let out = try? JSONSerialization.data(withJSONObject: reply, options: [.sortedKeys]) {
                try? LocalSocket.writeAll(conn, out + Data("\n".utf8))
            }
        } else {
            collector.ingest(line: Data(line), provenance: "hook")
        }
    }
}

let acceptSource = DispatchSource.makeReadSource(fileDescriptor: listenFd, queue: .main)
acceptSource.setEventHandler {
    while true {
        let conn = accept(listenFd, nil, nil)
        if conn < 0 { break }
        _ = fcntl(conn, F_SETFL, fcntl(conn, F_GETFL) & ~O_NONBLOCK)
        handle(conn)
    }
}
acceptSource.resume()

collector.drainSpool()   // the live spool and any file a previous run left mid-drain
collector.scanRegistry()

/// Seconds since any input as the kernel's HID system counts them. Unlike the session's
/// counters below it does not depend on this process's link to the login session, which
/// has been seen to go stale in a long-running collector (2026-11-15).
func hidIdleSeconds() -> Double? {
    var iterator: io_iterator_t = 0
    guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"), &iterator) == KERN_SUCCESS else { return nil }
    defer { IOObjectRelease(iterator) }
    let entry = IOIteratorNext(iterator)
    guard entry != 0 else { return nil }
    defer { IOObjectRelease(entry) }
    guard let v = IORegistryEntryCreateCFProperty(entry, "HIDIdleTime" as CFString, kCFAllocatorDefault, 0)?
        .takeRetainedValue() as? NSNumber else { return nil }
    return v.doubleValue / 1_000_000_000
}

/// Whether some app runs the microphone in a way that counts (`MicPresence`), and the
/// apps that count. Core Audio's flags only: each audio process's "running input" (any
/// input device), and the default input device's "running somewhere" when the process
/// list cannot be read. Reading them needs no microphone permission and opens no audio
/// stream.
func micReading() -> (inUse: Bool, apps: [String]) {
    func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }
    let system = AudioObjectID(kAudioObjectSystemObject)
    var deviceRunning = false
    var a = address(kAudioHardwarePropertyDefaultInputDevice)
    var device = AudioDeviceID(0)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    if AudioObjectGetPropertyData(system, &a, 0, nil, &size, &device) == noErr, device != kAudioObjectUnknown {
        var r = address(kAudioDevicePropertyDeviceIsRunningSomewhere)
        var running = UInt32(0)
        size = UInt32(MemoryLayout<UInt32>.size)
        if AudioObjectGetPropertyData(device, &r, 0, nil, &size, &running) == noErr { deviceRunning = running != 0 }
    }
    var apps: [String]?
    var l = address(kAudioHardwarePropertyProcessObjectList)
    size = 0
    if AudioObjectGetPropertyDataSize(system, &l, 0, nil, &size) == noErr, size > 0 {
        var processes = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        if AudioObjectGetPropertyData(system, &l, 0, nil, &size, &processes) == noErr {
            var named: [String] = []
            defer { apps = named }
            for p in processes {
                var r = address(kAudioProcessPropertyIsRunningInput)
                var running = UInt32(0)
                var n = UInt32(MemoryLayout<UInt32>.size)
                guard AudioObjectGetPropertyData(p, &r, 0, nil, &n, &running) == noErr, running != 0 else { continue }
                var b = address(kAudioProcessPropertyBundleID)
                var bundle: Unmanaged<CFString>?
                n = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
                if AudioObjectGetPropertyData(p, &b, 0, nil, &n, &bundle) == noErr, let id = bundle?.takeRetainedValue() as String?,
                   !id.isEmpty {
                    named.append(id)
                    continue
                }
                var pa = address(kAudioProcessPropertyPID)
                var pid = pid_t(0)
                n = UInt32(MemoryLayout<pid_t>.size)
                guard AudioObjectGetPropertyData(p, &pa, 0, nil, &n, &pid) == noErr else { named.append("?"); continue }
                if let app = MainActor.assumeIsolated({ owningApp(pid) }) { named.append(app); continue }
                var name = [CChar](repeating: 0, count: 256)
                named.append(proc_name(pid, &name, UInt32(name.count)) > 0 ? String(cString: name) : "pid \(pid)")
            }
        }
    }
    return (MicPresence.inUse(apps: apps, deviceRunning: deviceRunning), Array(Set(MicPresence.counted(apps: apps))).sorted())
}

/// The apps running the microphone, logged when they change, so a later rule can
/// leave one out. Names only.
nonisolated(unsafe) var lastMicLine: String?
func logMic(_ m: (inUse: Bool, apps: [String])) {
    let line = !m.inUse ? "presence: microphone free"
        : "presence: microphone in use by \(m.apps.isEmpty ? "an app macOS does not name" : m.apps.joined(separator: ", "))"
    defer { lastMicLine = line }
    // A free microphone at the collector's start goes unsaid.
    guard line != lastMicLine, lastMicLine != nil || m.inUse else { return }
    log(line)
}

nonisolated(unsafe) var staleSessionLogged = false

nonisolated(unsafe) var hardware = HardwareClock()
nonisolated(unsafe) var skydive = ProcessWatch(name: Agent.process)
nonisolated(unsafe) var human = HumanInput()

func sample() -> PresenceSample {
    let anyInput = CGEventType(rawValue: ~0)!   // kCGAnyInputEventType
    let session = CGSessionCopyCurrentDictionary() as? [String: Any]
    var idleAny = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: anyInput)
    var idleKey = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown)
    // The kernel's counter wins when it reports input the session's counters missed.
    // The key counter has no kernel twin: with stale session counters the last key is
    // unknown, so the input the kernel saw is taken as the last key as well.
    if let kernel = hidIdleSeconds(), kernel + 30 < idleAny {
        if !staleSessionLogged {
            staleSessionLogged = true
            log("presence: the session's input counters are stale (\(Int(idleAny)) s against the kernel's \(Int(kernel)) s); "
                + "reading activity from the kernel. The frontmost app may be stale too; restart the collector to refresh it.")
        }
        idleAny = kernel
        idleKey = min(idleKey, kernel)
    }
    let agentRuns = skydive.runs()
    let hand = human.read(idleAny: idleAny, idleKey: idleKey, hardware: agentRuns ? hardware.read() : nil, agentRuns: agentRuns)
    let mic = micReading()
    logMic(mic)
    return PresenceSample(
        now: Date(),
        idleAny: hand.idleAny,
        idleKey: hand.idleKey,
        locked: (session?["CGSSessionScreenIsLocked"] as? Bool) ?? false,
        displayAsleep: CGDisplayIsAsleep(CGMainDisplayID()) != 0,
        frontmost: NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
        micInUse: mic.inUse,
        inCall: CallApps.inCall(mic.apps), agentRuns: agentRuns, agentPosted: hand.posted)
}

// The same error each tick is logged once a minute.
nonisolated(unsafe) var lastLogged: [String: Date] = [:]
func logErrors(_ errors: [String]) {
    let now = Date()
    for e in errors where now.timeIntervalSince(lastLogged[e] ?? .distantPast) >= 60 {
        lastLogged[e] = now
        log("day: \(e)")
    }
}

nonisolated(unsafe) let wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
    forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
    MainActor.assumeIsolated {
        do { try runner.wake(at: Date()) } catch { log("day: wake: \(error)") }
    }
}

nonisolated(unsafe) let sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
    forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
    MainActor.assumeIsolated {
        do { try runner.sleep(at: Date()) } catch { log("day: sleep: \(error)") }
    }
}

nonisolated(unsafe) let calendar = CalendarReader()
nonisolated(unsafe) let hardStopWriter = HardStopWriter()
var tick = 0
let timer = DispatchSource.makeTimerSource(queue: .main)
timer.schedule(deadline: .now() + 1, repeating: 1)
timer.setEventHandler {
    tick += 1
    collector.scanRegistry()
    if tick % 2 == 0 {
        collector.drainSpool()
        collector.syncTranscripts()
    }
    if tick % 30 == 0 {
        let live = (try? store.rows("SELECT session_id FROM registry WHERE gone_at IS NULL")) ?? []
        collector.syncTranscripts(Set(live.compactMap { $0["session_id"] as? String }))
    }
    if tick % 5 == 0 {
        logErrors(codexSource.sync(store: store, scope: scope, since: book.actorSince))
        logErrors(chatGPTSource.sync(store: store, scope: scope, since: book.actorSince))
    }
    logErrors(runner.tick(sample()))
    if let line = calendar.tick(book: book, now: Date()) { log(line) }
    if let line = hardStopWriter.tick(book: book, now: Date()) { log(line) }
}
timer.resume()

nonisolated(unsafe) var signalSources: [DispatchSourceSignal] = []
for sig in [SIGTERM, SIGINT] {
    signal(sig, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    source.setEventHandler {
        log("stopping")
        unlink(paths.socket.path)
        exit(0)
    }
    source.resume()
    signalSources.append(source)
}

// A run loop rather than dispatchMain, so NSWorkspace keeps the frontmost app current
// and delivers wake notifications.
RunLoop.main.run()
