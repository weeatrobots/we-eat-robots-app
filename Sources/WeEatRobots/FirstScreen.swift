import AppKit
import SwiftUI

/// The first screen, shown once: a loud surface. Yellow ground, the tagline lockup
/// as drawn, the thesis in two sentences, what the app does in three lines, and one
/// black button. Black on yellow only.
struct FirstScreenView: View {
    let start: () -> Void

    private static let does = [
        "It shows your sessions and tasks as they run.",
        "It keeps count of the rest you have earned.",
        "It stops with you at the end of the day.",
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The artwork carries its own clear space on the yellow ground.
            Artwork.taglineLockupOnYellow.view(height: 178)
                .padding(.leading, 21)
                .padding(.top, 34)

            Text("To work and live well with AI, we need to become more human, less robot.")
                .font(WER.words(22, .bold))
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 22)
                .padding(.horizontal, 44)

            Text("We Eat Robots helps you tame the bots and fine-tune yourself, so you get back the rest, focus, and life that bring out the best in both of you.")
                .font(WER.words(15))
                .lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 14)
                .padding(.horizontal, 44)

            Rectangle().fill(.black).frame(height: 2).padding(.top, 28).padding(.horizontal, 44)

            VStack(alignment: .leading, spacing: 12) {
                ForEach(Self.does, id: \.self) { line in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Rectangle().fill(.black).frame(width: 7, height: 7).alignmentGuide(.firstTextBaseline) { $0[.bottom] + 1.5 }
                        Text(line).font(WER.words(15, .medium))
                    }
                }
            }
            .padding(.top, 22)
            .padding(.horizontal, 44)

            Spacer(minLength: 24)

            Button(action: start) { Text("Fine-tune yourself") }
                .buttonStyle(FirstScreenButtonStyle())
                .keyboardShortcut(.defaultAction)
                .padding(.horizontal, 44)
                .padding(.bottom, 40)
        }
        .foregroundStyle(.black)
        .frame(width: FirstScreenController.size.width, height: FirstScreenController.size.height, alignment: .topLeading)
        .background(WER.yellow)
    }
}

/// The one button a yellow ground takes: a black fill, the label in white, on the
/// button's center by its capital height.
struct FirstScreenButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        let shift = CapCenter.offset(postScriptName: Fonts.postScriptName("IBMPlexSans", .semibold), size: 16)
        return configuration.label
            .font(WER.words(16, .semibold))
            .foregroundStyle(.white)
            .offset(y: shift)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 26)
            .frame(height: 46)
            .background(Color.black)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(Rectangle())
    }
}

@MainActor
final class FirstScreenController: NSObject, NSWindowDelegate {
    static let size = CGSize(width: 520, height: 640)
    private var window: NSWindow?
    private let openIsland: () -> Void

    init(openIsland: @escaping () -> Void) { self.openIsland = openIsland }

    /// Shows the first screen unless it was shown before. A run in a throwaway home
    /// (`WER_HOME` set: dev runs and checks) skips it, so no check has a
    /// window take the keys; `WER_SHOW_FIRST=1` shows it there.
    func showOnce() {
        let env = ProcessInfo.processInfo.environment
        if env["WER_HOME"] != nil && env["WER_SHOW_FIRST"] != "1" { return }
        guard !UserDefaults.standard.bool(forKey: ShellDefaults.firstScreenShown) else { return }
        show()
    }

    func show() {
        let w = window ?? {
            let w = NSWindow(contentRect: CGRect(origin: .zero, size: Self.size),
                             styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            w.title = "We Eat Robots"
            w.identifier = NSUserInterfaceItemIdentifier("usage:window.welcome")
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            // The yellow ground is a light surface in either appearance.
            w.appearance = NSAppearance(named: .aqua)
            w.backgroundColor = NSColor(srgbRed: 0xE8 / 255, green: 0xF2 / 255, blue: 0x1F / 255, alpha: 1)
            w.contentView = NSHostingView(rootView: FirstScreenView(start: { [weak self] in self?.start() }))
            w.delegate = self
            w.center()
            return w
        }()
        window = w
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
        w.orderFrontRegardless()
    }

    private func start() {
        UserDefaults.standard.set(true, forKey: ShellDefaults.firstScreenShown)
        window?.orderOut(nil)
        openIsland()
    }

    /// Closing the window counts as seen; the island is one hover away.
    func windowWillClose(_ notification: Notification) {
        UserDefaults.standard.set(true, forKey: ShellDefaults.firstScreenShown)
    }
}
