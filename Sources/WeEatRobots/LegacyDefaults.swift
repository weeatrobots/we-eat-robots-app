import Foundation

/// The app's own settings (what the Settings page keeps in the defaults) lived under the
/// bundle identifiers it had before: `com.weeatrobots.app`, and as Focus Sprinter
/// `dev.focussprinter.app`. A bundle with a new identifier reads a new, empty domain, so
/// the first launch copies the old values over, once; the newer domain wins. The old
/// domains are left as they are, for a run of an older build.
enum LegacyDefaults {
    /// Newest first.
    static let legacyDomains = ["com.weeatrobots.app", "dev.focussprinter.app"]
    static let marker = "legacyDefaultsAdopted"

    static func adopt(defaults: UserDefaults = .standard, bundleID: String? = Bundle.main.bundleIdentifier) {
        // A build run from the package has no bundle identifier and no domain of its own.
        // A bundle that still carries one of the older identifiers adopts only from those before it.
        guard let bundleID, !defaults.bool(forKey: marker) else { return }
        let older = legacyDomains.firstIndex(of: bundleID).map { Array(legacyDomains[($0 + 1)...]) } ?? legacyDomains
        guard !older.isEmpty else { return }
        var own = defaults.persistentDomain(forName: bundleID) ?? [:]
        for domain in older {
            for (key, value) in defaults.persistentDomain(forName: domain) ?? [:] where own[key] == nil {
                defaults.set(value, forKey: key)
                own[key] = value
            }
        }
        defaults.set(true, forKey: marker)
    }
}
