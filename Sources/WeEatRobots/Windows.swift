import AppKit
import WERCore
import WERStrip
import SwiftUI

/// A small floating window that can take keys without activating the app: the text
/// prompts.
final class KeyPanel: NSPanel {
    var onReturn: (() -> Void)?
    var onEscape: (() -> Void)?

    init(title: String, size: CGSize) {
        super.init(contentRect: CGRect(origin: .zero, size: size),
                   styleMask: [.titled, .closable, .nonactivatingPanel, .utilityWindow], backing: .buffered, defer: false)
        self.title = title
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
    }

    /// Only Enter and Escape are taken; other keys are dropped quietly rather than beeping.
    var takesOnlyReturnAndEscape = false

    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onEscape?() }
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76: onReturn?()
        case 53: onEscape?()
        default: if !takesOnlyReturnAndEscape { super.keyDown(with: event) }
        }
    }
}

/// The one window the app opens beside the island: a text prompt.
@MainActor
final class WindowController {
    private var input: KeyPanel?

    // MARK: Text prompts

    func ask(_ title: String, _ initial: String, _ validate: @escaping (String) -> String?, _ done: @escaping (String) -> Void) {
        input?.orderOut(nil)
        let panel = KeyPanel(title: title, size: CGSize(width: 320, height: 110))
        let close: () -> Void = { [weak panel] in panel?.orderOut(nil) }
        panel.contentView = NSHostingView(rootView: InputView(initial: initial, validate: validate,
                                                              done: { v in close(); done(v) }, cancel: close))
        panel.onEscape = close
        panel.center()
        panel.orderFrontRegardless()
        panel.makeKey()
        input = panel
    }
}

/// A text prompt that stays open, with the reason shown, until its value passes.
struct InputView: View {
    @State var text: String
    @State private var error: String?
    let validate: (String) -> String?
    let done: (String) -> Void
    let cancel: () -> Void

    init(initial: String, validate: @escaping (String) -> String?, done: @escaping (String) -> Void,
         cancel: @escaping () -> Void) {
        _text = State(initialValue: initial)
        self.validate = validate
        self.done = done
        self.cancel = cancel
    }

    private func submit() {
        error = validate(text)
        if error == nil { done(text) }
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            TextField("", text: $text).textFieldStyle(.roundedBorder).onSubmit(submit)
            if let error {
                Text(error).font(.system(size: 12)).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Button("Cancel", action: cancel)
                Button("OK", action: submit).keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
    }
}

/// Stills of the shell's windows: `--render capture|capture-dark <out.png>`, and the
/// first run's pages and states (`OnboardingSamples`).
/// Each is the real view in a real, unshown window, drawn into a bitmap, so standard
/// controls are drawn as they are on screen.
@MainActor
enum ShellRenderer {
    static let states = ["capture", "capture-dark"] + OnboardingSamples.names

    struct Failure: Error, CustomStringConvertible { let description: String }

    static func render(state: String, to path: String, socket: String, payloadFile: String?) throws {
        let dark = state.hasSuffix("-dark")
        let png: Data
        switch state {
        case "capture", "capture-dark":
            let store = ShellSettings(socketPath: socket)
            let launcher = CollectorLauncher(paths: Paths.fromEnvironment())
            png = try snapshot(SettingsView(store: store, launcher: launcher, still: true),
                               size: SettingsWindowController.size, dark: dark, ground: .windowBackgroundColor)
        default:
            if let m = OnboardingSamples.model(state) {
                png = try snapshot(OnboardingView(m: m), size: OnboardingController.size, dark: false, ground: NSColor(Paper.ground))
                break
            }
            throw Failure(description: "state must be one of \(states.joined(separator: ", "))")
        }
        try png.write(to: URL(fileURLWithPath: path))
        print("rendered \(state): \(path)")
    }

    /// The view laid out in an unshown window of the given appearance, as a PNG.
    static func snapshot<V: View>(_ view: V, size: CGSize, dark: Bool, ground: NSColor) throws -> Data {
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered,
                              defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.backgroundColor = ground
        let host = NSHostingView(rootView: view.environment(\.renderMode, .still))
        host.frame = CGRect(origin: .zero, size: size)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        // SwiftUI settles its layout over a few passes of the run loop.
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            throw Failure(description: "no bitmap for the window's content")
        }
        host.cacheDisplay(in: host.bounds, to: rep)
        // The display's color space would shift every brand color in the file.
        let srgb = rep.converting(to: .sRGB, renderingIntent: .default) ?? rep
        guard let png = srgb.representation(using: .png, properties: [:]) else {
            throw Failure(description: "the bitmap did not encode as PNG")
        }
        return png
    }
}
