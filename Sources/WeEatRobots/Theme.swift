import AppKit
import SwiftUI

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xff) / 255,
                  green: Double((hex >> 8) & 0xff) / 255,
                  blue: Double(hex & 0xff) / 255,
                  opacity: alpha)
    }

    init(r: Double, g: Double, b: Double, a: Double) {
        self.init(.sRGB, red: r / 255, green: g / 255, blue: b / 255, opacity: a)
    }
}

/// The A3 tokens (`.desk[data-theme=light|dark]` in a3-lanes.html).
struct Theme: Sendable {
    let ink: Color
    let ink2: Color
    let ink3: Color
    let ink4: Color
    let winBg: Color
    let glass: Color
    let glassBorder: Color
    let glassEdge: Color
    let laneTrack: Color
    let laneOpen: Color
    let lanePast: Color
    let meetPast: Color
    let runFill: Color
    let rule: Color
    let chip: Color
    let hatch: Color
    /// The open span of a slim-rest hairline: lane-open at twice the mock's
    /// opacity, since at 1 point the mock's value vanishes over a title bar.
    let hairlineOpen: Color

    static let blue = Color(hex: 0x14aae2)
    static let green = Color(hex: 0x7ac442)
    static let red = Color(hex: 0xe8212d)
    static let orange = Color(hex: 0xef7f21)
    static let magenta = Color(hex: 0xf272aa)

    static let light = Theme(
        ink: Color(hex: 0x2a282a), ink2: Color(hex: 0x4f4c4f), ink3: Color(hex: 0x7a787a), ink4: Color(hex: 0xa8a6a8),
        winBg: .white,
        glass: Color(r: 255, g: 255, b: 255, a: 0.68), glassBorder: Color(r: 255, g: 255, b: 255, a: 0.85),
        glassEdge: Color(r: 0, g: 0, b: 0, a: 0.09),
        laneTrack: Color(r: 40, g: 40, b: 50, a: 0.08), laneOpen: Color(r: 40, g: 40, b: 50, a: 0.16),
        lanePast: Color(r: 20, g: 170, b: 226, a: 0.38), meetPast: Color(r: 239, g: 127, b: 33, a: 0.4),
        runFill: Color(r: 42, g: 40, b: 42, a: 0.62), rule: Color(r: 0, g: 0, b: 0, a: 0.08),
        chip: Color(r: 0, g: 0, b: 0, a: 0.05), hatch: Color(r: 40, g: 40, b: 50, a: 0.28),
        hairlineOpen: Color(r: 40, g: 40, b: 50, a: 0.32))

    static let dark = Theme(
        ink: Color(hex: 0xf5f5f7), ink2: Color(hex: 0xd1d1d6), ink3: Color(hex: 0x98989f), ink4: Color(hex: 0x6e6e76),
        winBg: Color(hex: 0x2a2a2e),
        glass: Color(r: 34, g: 34, b: 40, a: 0.68), glassBorder: Color(r: 255, g: 255, b: 255, a: 0.16),
        glassEdge: Color(r: 0, g: 0, b: 0, a: 0.4),
        laneTrack: Color(r: 240, g: 240, b: 250, a: 0.08), laneOpen: Color(r: 240, g: 240, b: 250, a: 0.18),
        lanePast: Color(r: 20, g: 170, b: 226, a: 0.42), meetPast: Color(r: 239, g: 127, b: 33, a: 0.45),
        runFill: Color(r: 245, g: 245, b: 247, a: 0.7), rule: Color(r: 255, g: 255, b: 255, a: 0.1),
        chip: Color(r: 255, g: 255, b: 255, a: 0.08), hatch: Color(r: 240, g: 240, b: 250, a: 0.3),
        hairlineOpen: Color(r: 240, g: 240, b: 250, a: 0.36))

    static func of(_ scheme: ColorScheme) -> Theme { scheme == .dark ? .dark : .light }
}

/// Live panels animate; a PNG render freezes the animation at a visible phase.
enum RenderMode: Sendable {
    case live
    case still
}

extension EnvironmentValues {
    @Entry var renderMode: RenderMode = .live
    /// The hover content sits on Liquid Glass over whatever is behind the
    /// island: tracks, open time and secondary text draw stronger.
    @Entry var legibleOnGlass = false
}

extension Theme {
    /// The same tokens with the faint ones doubled, for content on glass.
    func legible(_ on: Bool) -> Theme {
        guard on else { return self }
        return Theme(ink: ink, ink2: ink2, ink3: ink2, ink4: ink3, winBg: winBg,
                     glass: glass, glassBorder: glassBorder, glassEdge: glassEdge,
                     laneTrack: Self.boost(laneTrack, 2), laneOpen: hairlineOpen, lanePast: Self.boost(lanePast, 1.6),
                     meetPast: meetPast, runFill: runFill, rule: Self.boost(rule, 2), chip: Self.boost(chip, 2),
                     hatch: hatch, hairlineOpen: hairlineOpen)
    }

    /// The colour with its alpha multiplied, capped at opaque.
    static func boost(_ color: Color, _ factor: Double) -> Color {
        guard let c = NSColor(color).usingColorSpace(.sRGB) else { return color }
        return Color(.sRGB, red: c.redComponent, green: c.greenComponent, blue: c.blueComponent,
                     opacity: min(1, c.alphaComponent * factor))
    }
}

/// The app's own type (brand kit, treatment 3): IBM Plex Sans for words, IBM Plex
/// Mono for figures. The menu bar, the island's status line and standard controls
/// keep the system font and do not come through here.
enum Fonts {
    /// Figures: the timer, numbers, short durations and time labels.
    static func mono(_ size: CGFloat, _ weight: Font.Weight = .bold) -> Font {
        .custom(postScriptName("IBMPlexMono", weight), fixedSize: size)
    }

    /// Words: task names, units, captions and button labels.
    static func sans(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .custom(postScriptName("IBMPlexSans", weight), fixedSize: size)
    }

    /// The PostScript name inside IBM's file for a weight. The kit carries 400, 500,
    /// 600 and 700; a lighter or heavier request takes the nearest of them.
    static func postScriptName(_ family: String, _ weight: Font.Weight) -> String {
        switch weight {
        case .medium: return family + "-Medm"
        case .semibold: return family + "-SmBld"
        case .bold, .heavy, .black: return family + "-Bold"
        default: return family
        }
    }

    /// Registers the bundled font files for this process, once. Call before any view
    /// is drawn; SwiftUI draws the system font for a name it cannot find.
    static func register() { _ = registered }

    private static let registered: Bool = {
        guard let dir = fontsDirectory() else {
            FileHandle.standardError.write(Data("WeEatRobots: no Fonts folder found; the system font is drawn instead of IBM Plex\n".utf8))
            return false
        }
        var urls: [URL] = []
        if let files = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil) {
            for case let url as URL in files where url.pathExtension.lowercased() == "otf" { urls.append(url) }
        }
        var failures: [String] = []
        for url in urls {
            var error: Unmanaged<CFError>?
            if !CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) {
                failures.append("\(url.lastPathComponent): \(error.map { "\($0.takeRetainedValue())" } ?? "unknown error")")
            }
        }
        if urls.count < 8 { failures.append("\(urls.count) font files in \(dir.path), 8 expected") }
        if !failures.isEmpty {
            FileHandle.standardError.write(Data("WeEatRobots: IBM Plex is not fully registered: \(failures.joined(separator: "; "))\n".utf8))
        }
        return failures.isEmpty
    }()

    /// The packaged app carries `Contents/Resources/Fonts`; a build run from the
    /// package (`swift run`, `.build/…/WeEatRobots`) finds `Resources/Fonts`
    /// above its executable.
    private static func fontsDirectory() -> URL? {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("Fonts"),
           fm.fileExists(atPath: bundled.path, isDirectory: &isDir), isDir.boolValue {
            return bundled
        }
        guard var dir = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent() else { return nil }
        for _ in 0..<6 {
            let candidate = dir.appendingPathComponent("Resources/Fonts")
            if fm.fileExists(atPath: candidate.path, isDirectory: &isDir), isDir.boolValue { return candidate }
            dir = dir.deletingLastPathComponent()
        }
        return nil
    }
}
