import AppKit
import ApplicationServices
import WERCore

/// Reads the page the Claude desktop app's window shows (`DesktopPage`): the window's
/// title and the address of its page, through Accessibility. The one read in the
/// collector that needs a grant (Privacy & Security, Accessibility, for the app that
/// starts the collector); without it this reads nothing and the chat files alone say
/// which chat is shown. No text of the page is read.
final class DesktopPageReader {
    /// The page's element in the window, kept while it still answers.
    private var area: (pid: pid_t, element: AXUIElement)?
    private(set) var trusted = false

    /// Asks macOS for the grant once, with its own dialog, when it is missing.
    func askOnce() {
        // The value of `kAXTrustedCheckOptionPrompt`, which Swift 6 will not read as a global.
        trusted = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    func read() -> DesktopPage? {
        trusted = AXIsProcessTrusted()
        guard trusted, let app = NSRunningApplication.runningApplications(withBundleIdentifier: DesktopShown.bundleId).first
        else { return nil }
        let pid = app.processIdentifier
        let root = AXUIElementCreateApplication(pid)
        // A hung app must not hold the collector's tick.
        AXUIElementSetMessagingTimeout(root, 0.25)
        guard let window = (attr(root, kAXFocusedWindowAttribute) ?? attr(root, kAXMainWindowAttribute)).map({ $0 as! AXUIElement })
        else { return nil }
        let title = attr(window, kAXTitleAttribute) as? String ?? ""
        if let kept = area, kept.pid == pid, let url = address(kept.element) { return DesktopPage(url: url, windowTitle: title) }
        area = nil
        guard let found = find(window, depth: 0), let url = address(found) else { return nil }
        area = (pid, found)
        return DesktopPage(url: url, windowTitle: title)
    }

    private func attr(_ e: AXUIElement, _ name: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }

    /// The address of a page element when it is one of the app's own pages.
    private func address(_ e: AXUIElement) -> String? {
        guard attr(e, kAXRoleAttribute) as? String == "AXWebArea" else { return nil }
        let url = (attr(e, kAXURLAttribute) as? URL) ?? (attr(e, kAXURLAttribute) as? String).flatMap(URL.init(string:))
        guard let url, url.scheme == "https", url.host == "claude.ai" else { return nil }
        return url.absoluteString
    }

    /// The first page of the app's own in the window. The tree is shallow above it.
    private func find(_ e: AXUIElement, depth: Int) -> AXUIElement? {
        if address(e) != nil { return e }
        guard depth < 14, let kids = attr(e, kAXChildrenAttribute) as? [AXUIElement] else { return nil }
        for k in kids.prefix(40) { if let f = find(k, depth: depth + 1) { return f } }
        return nil
    }
}
