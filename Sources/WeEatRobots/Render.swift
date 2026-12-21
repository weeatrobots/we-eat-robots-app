import AppKit
import WERCore
import WERStrip
import SwiftUI

/// Renders a screen to PNG in-process with ImageRenderer: no window, no Screen
/// Recording permission, the same views as the live app. The island renders over the
/// top of a 14-inch MacBook Pro's screen (its notch and menu bar). A state named after
/// a sample (`FlowSamples.names`) draws that sample with no collector; `island`,
/// `collapsed` and `cover` draw the collector's payload, or a
/// payload file's, which is labelled PREVIEW on the image. `--plain` anywhere on the
/// command line draws the screen on white with no label, for a printed document.
@MainActor
enum Renderer {
    struct Failure: Error, CustomStringConvertible { let description: String }

    static func render(state: String, to path: String, socket: String, payloadFile: String?) throws {
        let info = macBook14
        let plain = CommandLine.arguments.contains("--plain")
        var label: String?
        let model: StripModel
        var expanded = state != "collapsed"
        var kind = state
        if let sample = FlowSamples.sample(state) {
            model = StripModel(socketPath: socket, payload: sample.payload)
            model.ui.collapsedFace = sample.face ?? .ring
            if let prep = sample.payload.flow?.prep { model.ui.load(prep) }
            model.ui.page = sample.page
            sample.configure?(model.ui)
            expanded = sample.expanded
            if sample.pulled { model.overFoldedScreens = [1] }
            kind = Screens.cover(sample.payload).kind != .none ? "cover" : "island"
            label = "SAMPLE · \(state), not the collector"
        } else {
            let data: Data
            if let f = payloadFile { data = try Data(contentsOf: URL(fileURLWithPath: f)) }
            else { data = try StripModel.request(socket, ["cmd": "strip"]) }
            model = StripModel(socketPath: socket, payload: try JSONDecoder().decode(StripPayload.self, from: data))
            if let f = payloadFile { label = "PREVIEW · payload from \(URL(fileURLWithPath: f).lastPathComponent), not the collector" }
            if state == "collapsed" { kind = "island" }
        }
        guard let payload = model.payload else { throw Failure(description: "no payload") }
        // A still of Settings draws the stored defaults and asks no collector.
        var actions = StripActions.none
        let stillSettings = ShellSettings(socketPath: socket)
        actions.settingsParts = { (stillSettings, nil) }
        let content: AnyView
        switch kind {
        case "island":
            let h = FlowIsland.height(model: model, screen: info, actions: actions)
            model.expandedScreen = expanded ? 1 : nil
            let scene = ZStack(alignment: .top) {
                if plain {
                    Color.white
                } else {
                    LinearGradient(colors: [Color(hex: 0x39414d), Color(hex: 0x1b2029)], startPoint: .top, endPoint: .bottom)
                    Rectangle().fill(.black.opacity(0.25)).frame(height: info.menuBarInset).frame(maxHeight: .infinity, alignment: .top)
                }
                IslandView(model: model, screen: info, expanded: expanded, contentHeight: h, actions: actions)
                    .offset(x: IslandLayout.centerX(info) - info.frame.width / 2)
                // The line past its target, as its own window draws it right of the notch (backlog 111).
                OverTailRoot(model: model, screenID: 1, screen: info)
                    .frame(width: info.frame.maxX - OverTailRoot.left(info), height: OverTailRoot.height)
                    .offset(x: (OverTailRoot.left(info) + info.frame.maxX) / 2 - info.frame.width / 2, y: Island2Layout.headroom(info))
            }
            .frame(width: info.frame.width, height: expanded ? info.menuBarInset + h + 96 : collapsedHeight(model, info), alignment: .top)
            .clipped()
            content = AnyView(scene)
        case "cover":
            let hold = Screens.cover(payload).kind == .lock ? CoverHold.of(enforcement: payload.settings.enforcement)
                : CoverHold.committedBreak
            content = AnyView(CoverView(model: model, actions: .none, hold: hold, screen: Self.macBook14).frame(width: 1512, height: 982))
        default:
            throw Failure(description: "state must be island, collapsed, cover, a window (\(ShellRenderer.states.joined(separator: ", "))), "
                          + "or a sample: " + FlowSamples.names.joined(separator: ", "))
        }
        let labelled = ZStack(alignment: .bottomTrailing) {
            content
            if !plain { VStack(alignment: .trailing, spacing: 4) {
                if let label {
                    Text(label).font(Fonts.mono(11)).padding(6).background(Color.white.opacity(0.85)).foregroundStyle(.black)
                }
                Text("STILL · text fields are drawn as plain text")
                    .font(Fonts.mono(10)).padding(5).background(Color.white.opacity(0.85)).foregroundStyle(.black)
            }
            .padding(8) }
        }
        .environment(\.renderMode, .still)
        let renderer = ImageRenderer(content: labelled)
        // Drawn into an sRGB bitmap of its own: the renderer's comes in PQ once an app's
        // icon is in it, where the kit's colors read dull.
        var drawn: CGImage?
        renderer.render { size, draw in
            guard let ctx = CGContext(data: nil, width: Int(size.width * 2), height: Int(size.height * 2), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            ctx.scaleBy(x: 2, y: 2)
            draw(ctx)
            drawn = ctx.makeImage()
        }
        guard let image = drawn,
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw Failure(description: "ImageRenderer produced no image for \(state)")
        }
        try png.write(to: URL(fileURLWithPath: path))
        print("rendered \(state): \(image.width) x \(image.height) px: \(path)")
    }

    /// The collapsed still's height: 150 points, or more for an offer with its choice open.
    private static func collapsedHeight(_ model: StripModel, _ info: ScreenInfo) -> CGFloat {
        let rect = CompactState(model.payload, face: model.ui.collapsedFace, offerChoice: model.ui.offerChoice, closed: model.ui.closeMoment,
                                target: model.ui.targetMoment).rect(info)
        return max(150, ceil(rect.height) + 60)
    }

    /// A 14-inch MacBook Pro on macOS 27 as NSScreen reports it: 1512 by 982 points,
    /// a 32-point notch from x 663.5 to 848.5, a 33-point menu bar.
    static var macBook14: ScreenInfo {
        let font = NSFont.menuBarFont(ofSize: 0)
        var info = ScreenInfo(frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                              visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 949), safeTop: 32,
                              auxiliaryTopLeft: CGRect(x: 0, y: 950, width: 663.5, height: 32),
                              auxiliaryTopRight: CGRect(x: 848.5, y: 950, width: 663.5, height: 32))
        info.menuTextBottom = ScreenInfo.menuTextBottom(menuBarInset: info.menuBarInset,
                                                        fontLineHeight: font.ascender - font.descender)
        return info
    }
}
