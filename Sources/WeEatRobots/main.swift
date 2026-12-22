import AppKit
import WERCore

// Line-buffered stdout, so the log file stays current.
setvbuf(stdout, nil, _IOLBF, 0)

let args = Array(CommandLine.arguments.dropFirst())
let paths = Paths.fromEnvironment()

if args.first == "--help" {
    print("""
        We Eat Robots (WeEatRobots): the notch island on every screen, a client of the collector at
        WER_HOME (default ~/Library/Application Support/WeEatRobots).

          WeEatRobots                                   run
          WeEatRobots --render <state> <out.png> [--payload <file.json>]
              state: island, collapsed, cover, or a sample's name (an unknown name lists them)
              The payload is the collector's live `strip` reply, or a JSON file of one.
          WeEatRobots --render <window> <out.png> [--payload <file.json>|live]
              window: \(ShellRenderer.states.joined(separator: ", "))
        """)
    exit(0)
}

// `--login-item on|off|status`: the login item from the command line, for an install
// script; the same call the Settings toggle makes.
if args.first == "--login-item" {
    switch args.dropFirst().first {
    case "on", "off":
        if let refusal = LoginItem.set(args[1] == "on") {
            FileHandle.standardError.write(Data("WeEatRobots: login item: \(refusal)\n".utf8))
            exit(1)
        }
    case "status": break
    default:
        FileHandle.standardError.write(Data("usage: --login-item on|off|status\n".utf8))
        exit(2)
    }
    print("login item: \(LoginItem.state)")
    exit(0)
}

// IBM Plex, before any view is drawn (a still or the live panels).
Fonts.register()

// `--align-check`: where each pill's and button's label sits against its shape.
if args.first == "--align-check" {
    _ = NSApplication.shared
    exit(MainActor.assumeIsolated { AlignCheck.run() } ? 0 : 1)
}

// `--cover-check`: the recovery break's cover with no collector. It asks on a key and
// on a click, ends and continues on its buttons and keys, and lifts at the planned end.
// The cover is on every screen for about three seconds.
if args.first == "--cover-check" {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    // Whatever happens, the covers go with the process.
    DispatchQueue.global().asyncAfter(deadline: .now() + 20) {
        FileHandle.standardError.write(Data("WeEatRobots: cover check ran out of time\n".utf8))
        exit(3)
    }
    exit(MainActor.assumeIsolated { CoverCheck.run() } ? 0 : 1)
}

// `--usage-check`: the usage log's click path on a small test panel, written to a
// throwaway home. The panel shows for about two seconds.
if args.first == "--usage-check" {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    // As in the running app: SwiftUI answers accessibility once the app has launched.
    app.finishLaunching()
    DispatchQueue.global().asyncAfter(deadline: .now() + 20) {
        FileHandle.standardError.write(Data("WeEatRobots: usage check ran out of time\n".utf8))
        exit(3)
    }
    exit(MainActor.assumeIsolated { UsageCheck.run() } ? 0 : 1)
}

// `--island-check`: the island's windows for a notice's panel, the target's row, and
// the line past its target, on samples with no collector. A sample island shows on
// the main screen for about five seconds.
if args.first == "--island-check" {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.finishLaunching()
    DispatchQueue.global().asyncAfter(deadline: .now() + 30) {
        FileHandle.standardError.write(Data("WeEatRobots: island check ran out of time\n".utf8))
        exit(3)
    }
    exit(MainActor.assumeIsolated { IslandCheck.run() } ? 0 : 1)
}

// `--onboarding-check`: the first run against a real collector and the plugin's hook,
// in the empty home `WER_HOME` names. Its window shows for some ten seconds.
if args.first == "--onboarding-check" {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.finishLaunching()
    exit(MainActor.assumeIsolated { OnboardingCheck.run(paths: paths) } ? 0 : 1)
}

if args.first == "--render" {
    guard args.count >= 3 else { FileHandle.standardError.write(Data("usage: --render <state> <out.png>\n".utf8)); exit(2) }
    _ = NSApplication.shared
    let payloadFile = args.firstIndex(of: "--payload").flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
    do {
        try MainActor.assumeIsolated {
            if ShellRenderer.states.contains(args[1]) {
                try ShellRenderer.render(state: args[1], to: args[2], socket: paths.socket.path, payloadFile: payloadFile)
            } else {
                try Renderer.render(state: args[1], to: args[2], socket: paths.socket.path, payloadFile: payloadFile)
            }
        }
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("WeEatRobots: \(error)\n".utf8))
        exit(1)
    }
}

// A real launch (not a render or a check above): the data folder and the settings come
// over from the app's older name, once, before the collector is looked for.
let legacyMove = Paths.adoptLegacyHomeAtStart()
LegacyDefaults.adopt()
let app = NSApplication.shared
// A regular app has a Dock icon, and a Dock click opens the island. The island's
// panels are non-activating and join every Space, other apps' full-screen Spaces
// included. `showsDockIcon` false runs the app as an accessory, with no Dock icon;
// WER_ACTIVATION=accessory or regular overrides it for one run (UI checks).
let showsDockIcon = true
let activation = ProcessInfo.processInfo.environment["WER_ACTIVATION"]
let regular = activation == "regular" || (activation != "accessory" && showsDockIcon)
app.setActivationPolicy(regular ? .regular : .accessory)
// A build run from the package has no bundle icon: the Dock shows the kit's.
if regular, Bundle.main.bundleURL.pathExtension != "app",
   let icon = Resources.directory("Icon").flatMap({ NSImage(contentsOf: $0.appendingPathComponent("app-icon-flat-1024.png")) }) {
    app.applicationIconImage = icon
}
let delegate = MainActor.assumeIsolated { AppDelegate(model: StripModel(socketPath: paths.socket.path)) }
app.delegate = delegate
app.run()
