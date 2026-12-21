import AppKit
import SwiftUI

/// The We Eat Robots design tokens for the app (docs/plans/2026-11-15-we-eat-robots-v1.md,
/// "Design language"). Loud surfaces carry the mark and the yellow; working views are
/// quiet: Plex on black or on the window's background, with yellow for what is marked.
enum WER {
    // MARK: Brand

    /// Acid yellow: a ground or fill behind black, never text or a thin line on white.
    static let yellow = Color(hex: 0xE8F21F)
    static let black = Color(hex: 0x000000)

    // MARK: Roles (the kit's palette only: yellow, black, white, and the neutrals)

    /// The marked value: an interval's time on its line, and the one primary action.
    static let interval = yellow
    /// Rest: taken, due, and a break's countdown. Pink wherever it stands.
    static let rest = Color(hex: 0xFF5CA5)
    /// Meetings: a context value, hatched where it is drawn as a bar.
    static let meeting = Color(hex: 0xB9B9BE)
    /// Something needs a look.
    static let warning = yellow
    /// Labels on a yellow or white fill.
    static let onFill = black

    // MARK: Island (always dark)

    static let ground = Color(hex: 0x000000)
    static let ink = Color(hex: 0xF5F5F7)
    static let ink2 = Color(hex: 0xD1D1D6)
    static let ink3 = Color(hex: 0x98989F)
    static let ink4 = Color(hex: 0x6E6E76)
    static let rule = Color.white.opacity(0.10)
    static let outline = Color.white.opacity(0.25)
    /// Other screen time on a line, and a line's unfilled track.
    static let track = Color.white.opacity(0.14)
    static let neutralFill = Color(hex: 0xF2F2F2)
    /// On the interval's line: time that went to another task.
    static let other = Color.white.opacity(0.34)

    // MARK: Widths

    /// The open island, in every moment.
    static let focused: CGFloat = 680
    static let pad: CGFloat = 28

    // MARK: Type

    /// Figures: timer, numbers, clock labels.
    static func figure(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font { Fonts.mono(max(10, size), weight) }
    /// Words.
    static func words(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { Fonts.sans(max(10, size), weight) }

    static let timer = figure(44, .semibold)
    static let headline = words(28, .bold)
    static let title = words(17, .semibold)
    static let body = words(13)
    static let bodyStrong = words(13, .semibold)
    static let label = figure(11, .regular)
    static let button = words(14, .semibold)
}

/// How far a label must move down for its capitals, not its line box, to sit on the
/// vertical center of its container (negative moves it up).
enum CapCenter {
    static func offset(postScriptName: String, size: CGFloat) -> CGFloat {
        guard let f = NSFont(name: postScriptName, size: size) else { return 0 }
        // The line box runs from the descender to the ascender; its center sits at
        // (ascender + descender) / 2 above the baseline (descender is negative), the
        // capitals' center at capHeight / 2.
        return (f.ascender + f.descender) / 2 - f.capHeight / 2
    }
}

/// The three button weights: one yellow primary per moment, outlines, and text. The label is Plex Sans 600 at 14 pt, centered by its
/// capital height in a 36 pt button.
struct WERButtonStyle: ButtonStyle {
    enum Kind { case primary, outline, text }
    var kind: Kind
    var height: CGFloat = 36

    func makeBody(configuration: Configuration) -> some View {
        let shift = CapCenter.offset(postScriptName: Fonts.postScriptName("IBMPlexSans", .semibold), size: 14)
        return configuration.label
            .font(WER.button)
            .foregroundStyle(foreground)
            .offset(y: shift)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, isText ? 6 : 18)
            .frame(height: height)
            .background(background)
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(border, lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Rectangle())
    }

    private var isText: Bool { if case .text = kind { return true } else { return false } }

    private var foreground: Color {
        switch kind {
        case .primary: return WER.onFill
        case .outline: return WER.ink
        case .text: return WER.ink2
        }
    }

    private var background: Color {
        switch kind {
        case .primary: return WER.yellow
        case .outline, .text: return .clear
        }
    }

    private var border: Color {
        if case .outline = kind { return WER.outline }
        return .clear
    }
}

extension ButtonStyle where Self == WERButtonStyle {
    static func wer(_ kind: WERButtonStyle.Kind) -> WERButtonStyle { WERButtonStyle(kind: kind) }
}

/// The kit's artwork, used as drawn: never recolored, redrawn, tilted or shadowed.
/// Files live in `Resources/Logo` (the packaged app carries them in
/// `Contents/Resources/Logo`).
enum Artwork {
    case robotBlack, robotWhite, robotYellow, robotAsleepWhite, robotAsleepBlack, robotHappyYellow, nameBlack, nameHighlight, nameHighlightDark, taglineLockupOnYellow, lockupBlack, lockupWhite, lockupHighlight,
         lockupHighlightDark, avatar

    var file: String {
        switch self {
        case .robotBlack: return "robot-black.svg"
        case .robotWhite: return "robot-white.svg"
        case .robotYellow: return "robot-yellow.svg"
        // The kit's robot with its eyes closed and two z's (backlog 101): a drawing of
        // its own, since the kit's artwork is never redrawn in code.
        case .robotAsleepWhite: return "robot-asleep-white.svg"
        case .robotAsleepBlack: return "robot-asleep-black.svg"
        // The kit's robot with its eyes as two raised arcs, in yellow (backlog 125): the
        // moment something is earned. A drawing of its own, as the asleep robot is.
        case .robotHappyYellow: return "robot-happy-yellow.svg"
        case .nameBlack: return "name-black.svg"
        case .nameHighlight: return "name-highlight.svg"
        case .nameHighlightDark: return "name-highlight-dark.svg"
        case .taglineLockupOnYellow: return "tagline-lockup-on-yellow.svg"
        case .lockupBlack: return "lockup-black.svg"
        case .lockupWhite: return "lockup-white.svg"
        case .lockupHighlight: return "lockup-highlight.svg"
        case .lockupHighlightDark: return "lockup-highlight-dark.svg"
        case .avatar: return "avatar.svg"
        }
    }

    @MainActor private static var cache: [String: NSImage] = [:]

    /// The artwork, or nil (with a line on stderr) when its file is missing.
    @MainActor var image: NSImage? {
        if let hit = Self.cache[file] { return hit }
        guard let dir = Resources.directory("Logo"), let img = NSImage(contentsOf: dir.appendingPathComponent(file)) else {
            FileHandle.standardError.write(Data("WeEatRobots: artwork \(file) not found\n".utf8))
            return nil
        }
        Self.cache[file] = img
        return img
    }

    /// The artwork at a height, keeping its proportions.
    @MainActor @ViewBuilder func view(height: CGFloat) -> some View {
        if let image {
            let ratio = image.size.height > 0 ? image.size.width / image.size.height : 1
            Image(nsImage: image).resizable().interpolation(.high).frame(width: height * ratio, height: height)
        }
    }
}

/// Finds a folder of `Resources`: inside the packaged app, or above the executable
/// when the build runs from the package.
enum Resources {
    static func directory(_ name: String) -> URL? {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent(name),
           fm.fileExists(atPath: bundled.path, isDirectory: &isDir), isDir.boolValue {
            return bundled
        }
        guard var dir = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent() else { return nil }
        for _ in 0..<6 {
            let candidate = dir.appendingPathComponent("Resources").appendingPathComponent(name)
            if fm.fileExists(atPath: candidate.path, isDirectory: &isDir), isDir.boolValue { return candidate }
            dir = dir.deletingLastPathComponent()
        }
        return nil
    }
}
