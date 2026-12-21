import Foundation
import ServiceManagement

/// Opening the app at login, through the system's own list of login items
/// (`SMAppService.mainApp`). Only the packaged app can register; a build run from
/// the package has no bundle for the system to open.
enum LoginItem {
    enum State: Equatable {
        case on
        case off
        /// Registered, waiting for the user's approval in System Settings, Login Items.
        case needsApproval
        case unavailable(String)
    }

    static var isBundled: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    static var state: State {
        guard isBundled else { return .unavailable("Available in the installed app.") }
        switch SMAppService.mainApp.status {
        case .enabled: return .on
        case .requiresApproval: return .needsApproval
        case .notRegistered, .notFound: return .off
        @unknown default: return .off
        }
    }

    /// Registers or unregisters the app; returns the reason when the system refuses.
    @discardableResult
    static func set(_ on: Bool) -> String? {
        guard isBundled else { return "Available in the installed app." }
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}
