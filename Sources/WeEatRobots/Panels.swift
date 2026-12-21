import AppKit
import WERCore
import WERStrip
import SwiftUI

/// The overlay window: borderless, non-activating, above the menu bar (`.statusBar`),
/// on every Space including other apps' full-screen Spaces, fixed through Mission
/// Control, out of the window cycle. Click-through until expanded; it becomes key
/// only while expanded (the dashboard's field), so the app under it keeps focus.
final class StripPanel: NSPanel {
    var keyable = false

    init(level: NSWindow.Level = .statusBar) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        self.level = level
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        acceptsMouseMovedEvents = true
        isMovable = false
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { keyable }
    override var canBecomeMain: Bool { false }
}

/// Hosts the SwiftUI content and owns the tracking area that collapses the expanded
/// island when the pointer leaves it.
final class TrackingView: NSView {
    var onExit: (@MainActor () -> Void)?
    private var area: NSTrackingArea?

    /// A click on the open island acts at once, though its panel never becomes the
    /// active app's key window.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func armTracking() {
        disarmTracking()
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect, .assumeInside],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        self.area = area
    }

    func disarmTracking() {
        if let area { removeTrackingArea(area) }
        area = nil
    }

    override func mouseExited(with event: NSEvent) { onExit?() }
}

extension NSScreen {
    var displayID: UInt32 {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    /// The screen as the island lays it out: a display without a notch gets one of the
    /// MacBook's size drawn in its menu bar (Tim's pick), so every screen shows the same island.
    var stripInfo: ScreenInfo { stripInfo(center: nil) }

    func stripInfo(center: Double?) -> ScreenInfo {
        let font = NSFont.menuBarFont(ofSize: 0)
        var info = ScreenInfo(frame: frame, visibleFrame: visibleFrame, safeTop: safeAreaInsets.top,
                              auxiliaryTopLeft: auxiliaryTopLeftArea, auxiliaryTopRight: auxiliaryTopRightArea)
        info.menuTextBottom = ScreenInfo.menuTextBottom(menuBarInset: info.menuBarInset,
                                                        fontLineHeight: font.ascender - font.descender)
        return info.withVirtualNotch(width: 185, center: center)
    }
}

/// Hosts the island so that its buttons take the first click in a panel that is not key.
final class IslandHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// One screen's island: its panel, the grown size for the moment, expand and collapse.
@MainActor
final class ScreenStrip {
    let id: UInt32
    let info: ScreenInfo
    let panel = StripPanel()
    /// The line past its target, right of the closed island (backlog 111): a window of
    /// its own from the notch to the screen's edge, which lets every click through.
    let tail = StripPanel()
    private let container = TrackingView()
    private let model: StripModel
    /// What the content reads to lay itself out; the height is measured with it.
    private let actions: StripActions
    private(set) var isExpanded = false
    private var contentHeight: Double = 0
    private var openWidth: Double = 0
    /// How far right of the notch's center the open island's center lies (a notice's panel).
    private var openShift: Double = 0
    private var layoutKey = ""

    /// `aside`: where the drawn notch is centered while Skydive's bar has the middle.
    init(screen: NSScreen, aside: Double? = nil, model: StripModel, actions: StripActions, onExit: @escaping @MainActor (UInt32) -> Void) {
        id = screen.displayID
        info = screen.stripInfo(center: aside)
        self.model = model
        self.actions = actions
        measure()
        let id = id
        let host = IslandHostingView(rootView: IslandRoot(model: model, screenID: id, screen: info, actions: actions))
        container.wantsLayer = true
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        container.onExit = { onExit(id) }
        panel.contentView = container
        // The panel takes the keyboard only for Preparation's task field (a click in it,
        // or Preparation opening with the cursor there), so opening the island for
        // anything else never takes focus from the app being typed in.
        panel.becomesKeyOnlyIfNeeded = true
        panel.setFrame(frame, display: false)
        host.frame = container.bounds
        panel.orderFrontRegardless()
        let tailHost = NSHostingView(rootView: OverTailRoot(model: model, screenID: id, screen: info))
        tailHost.sizingOptions = []
        tail.contentView = tailHost
        tail.setFrame(tailFrame, display: false)
        // Above the island's own window, whose rounded corner the sleeve covers.
        tail.order(.above, relativeTo: panel.windowNumber)
        watch()
        watchFocus()
    }

    /// The tail's window: from the notch's right edge to the screen's, just under the menu bar.
    private var tailFrame: CGRect {
        let left = OverTailRoot.left(info), top = IslandLayout.top(info) - Island2Layout.headroom(info)
        return CGRect(x: left, y: top - OverTailRoot.height, width: max(0, info.frame.maxX - left), height: OverTailRoot.height)
    }

    /// The line past its target as it stands outside the island (AppKit coordinates),
    /// or nil when there is none: what the pointer nears to pull it back.
    func overRect(now: Double) -> CGRect? {
        guard !isExpanded, model.ui.closeMoment == nil, model.ui.targetMoment == nil,
              let i = model.payload?.flow?.interval, OverLine.applies(i, now: now) else { return nil }
        let island = compactIsland
        let over = OverLine(plannedS: i.plannedS, overS: now - i.start - i.plannedS, islandWidth: island.width,
                            room: info.frame.maxX - island.maxX - 8 - OverTail.lead)
        return CGRect(x: island.maxX, y: island.minY, width: over.length + OverTail.lead, height: OverLine.sleeve)
    }

    /// The pointer is near the line past its target: within the margin of its ends, or the radius under it.
    func inOverZone(_ p: CGPoint) -> Bool {
        guard let r = overRect(now: Date().timeIntervalSince1970) else { return false }
        return ApproachZone.contains(p, island: r, screen: info)
    }

    /// Follows the island's page and the payload as they change, so the panel has
    /// the moment's size before the next tick.
    private func watch() {
        withObservationTracking({
            _ = FlowIsland.layoutKey(model: self.model)
            _ = model.payload
            _ = model.problem
        }, onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.panel.isVisible else { return }
                    self.refresh()
                    self.watch()
                }
            }
        })
    }

    /// Preparation opened with the cursor in its task field: the open island takes
    /// the keyboard, without making this app the active one.
    private func watchFocus() {
        withObservationTracking({ _ = model.ui.prepFocus }, onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.panel.isVisible else { return }
                    if self.isExpanded, self.model.ui.prepFocus > 0, FlowIsland.setsUp(self.model), !self.panel.isKeyWindow { self.panel.makeKey() }
                    self.watchFocus()
                }
            }
        })
    }

    /// Gives the keyboard back to the app in front while the island stays on screen.
    /// A panel that is key keeps the keys until it leaves the screen, so it is taken
    /// off and put back in the same frame.
    func releaseKeys() {
        guard panel.isKeyWindow else { return }
        panel.keyable = false
        panel.orderOut(nil)
        panel.orderFrontRegardless()
        panel.keyable = isExpanded
    }

    /// The panel holds the grown island and its ears; the compact capsule sits at its
    /// top. With a notice's panel out the island grows to the right only, and the
    /// window with it: an open window takes every click in its frame, so it never
    /// reaches past the island on the left.
    var frame: CGRect {
        openRect.insetBy(dx: -IslandLayout.ear, dy: 0)
    }

    var compactIsland: CGRect {
        CompactState(model.payload, face: model.ui.collapsedFace, offerChoice: model.ui.offerChoice, closed: model.ui.closeMoment,
                     target: model.ui.targetMoment).rect(info)
    }

    /// The closed island is the target's row (backlog 143): it takes clicks, as the offer does.
    var showsTarget: Bool {
        guard !isExpanded, model.ui.closeMoment == nil, let m = model.ui.targetMoment else { return false }
        return TargetPlan.holds(m, in: model.payload)
    }

    /// The closed island holds controls of its own: the offer, or the target's row.
    private var takesClicks: Bool { showsOffer || showsTarget }

    /// Sessions first: the collapsed island shows the offer. A close's row lies over it for its moment.
    var showsOffer: Bool { !isExpanded && model.ui.closeMoment == nil && OfferPlan.shown(model.payload) != nil }

    /// While the offer shows, the collapsed panel takes clicks over the offer only, so
    /// Start, the mode and the cross work and every other click passes to the app
    /// under it. It never becomes key: the keyboard stays where it is.
    func pointerMoved(_ p: CGPoint) {
        guard !isExpanded else { return }
        let takes = takesClicks && compactIsland.contains(p)
        if panel.ignoresMouseEvents == takes { panel.ignoresMouseEvents = !takes }
    }

    /// Where a resting pointer opens the island: the notch, the wing beside it, and
    /// the strip under it that holds the progress line or the handle. While the offer
    /// shows, only the band beside the notch, so the pointer can rest on the offer.
    var hotZone: CGRect {
        let c = compactIsland
        if takesClicks {
            let band = Island2Layout.headroom(info)
            return CGRect(x: c.minX, y: c.maxY - band, width: c.width, height: band)
        }
        let reach = CompactIsland.handleGap + CompactIsland.handleThickness + 4
        let h = max(c.height, Island2Layout.headroom(info) + reach)
        return CGRect(x: c.minX, y: c.maxY - h, width: c.width, height: h)
    }

    /// The pointer is near the collapsed island while it shows lanes: they fold away.
    func inApproachZone(_ p: CGPoint) -> Bool {
        let state = CompactState(model.payload, face: model.ui.collapsedFace)
        return !isExpanded && !state.lanes.isEmpty && ApproachZone.contains(p, island: state.fullRect(info), screen: info)
    }

    /// The open island and a margin around it: a pointer just past its edge is still in it.
    func keepsExpanded(at p: CGPoint) -> Bool {
        openRect.insetBy(dx: -12, dy: -12).contains(p) || hotZone.contains(p)
    }

    /// The open island's rectangle, for the usage log's click positions and pointer time.
    var openRect: CGRect {
        IslandLayout.expandedRect(info, width: openWidth, contentHeight: contentHeight).offsetBy(dx: openShift, dy: 0)
    }

    /// The task field has the keyboard: the island stays open while it is typed in.
    var isTyping: Bool { isExpanded && panel.isKeyWindow && FlowIsland.setsUp(model) }

    /// Measures the open content again when its layout key changes; true when the size changed.
    @discardableResult
    private func measure() -> Bool {
        let width = Double(FlowIsland.width(model: model, screen: info))
        let key = "\(width)|" + FlowIsland.layoutKey(model: model)
        guard key != layoutKey else { return false }
        layoutKey = key
        let height = FlowIsland.height(model: model, screen: info, actions: actions)
        let changed = height != contentHeight || width != openWidth
        contentHeight = height
        openWidth = width
        openShift = Double(FlowIsland.shift(model: model, screen: info))
        if model.openShifts[id] != openShift { model.openShifts[id] = openShift }
        if model.contentHeights[id] != height { model.contentHeights[id] = height }
        return changed
    }

    func expand() {
        guard !isExpanded else { return }
        isExpanded = true
        panel.ignoresMouseEvents = false
        panel.keyable = true
        container.armTracking()
    }

    func collapse() {
        guard isExpanded else { return }
        isExpanded = false
        container.disarmTracking()
        panel.ignoresMouseEvents = !(takesClicks && compactIsland.contains(NSEvent.mouseLocation))
        panel.keyable = false
        if panel.isKeyWindow { panel.resignKey() }
    }

    /// Follows the payload at 1 Hz: the grown size for the current moment.
    func refresh() {
        if measure() { panel.setFrame(frame, display: true) }
        // The tail stays above the island's window, whatever brought that one forward.
        tail.order(.above, relativeTo: panel.windowNumber)
    }

    func close() {
        container.disarmTracking()
        tail.orderOut(nil)
        tail.close()
        panel.orderOut(nil)
        panel.close()
        model.contentHeights[id] = nil
        model.openShifts[id] = nil
    }
}

/// What one screen's panel draws: the island, grown on the expanded screen.
struct IslandRoot: View {
    let model: StripModel
    let screenID: UInt32
    let screen: ScreenInfo
    let actions: StripActions

    var body: some View {
        // The island is laid out around the notch; its window is centered on the open
        // island, which lies right of the notch by the shift while a notice's panel is out.
        let shift = model.openShifts[screenID] ?? 0
        IslandView(model: model, screen: screen, expanded: model.expandedScreen == screenID,
                   contentHeight: model.contentHeights[screenID] ?? 0,
                   folded: model.foldedScreens.contains(screenID), openShift: shift, actions: actions)
            .fixedSize(horizontal: true, vertical: false)
            .offset(x: -shift)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}
