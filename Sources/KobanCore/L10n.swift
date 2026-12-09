import Foundation
import Synchronization

/// Localization lookup for strings produced outside SwiftUI.
///
/// Source copy is Simplified Chinese and doubles as the key, so a missing
/// translation degrades to readable Chinese instead of a raw identifier.
/// `Localizable.strings` is loaded from `Bundle.main`; `Bundle.module` would
/// point back into the build directory and not survive into a distributed `.app`.
public enum L10n {
    private static let cache = Mutex<[String: String]>([:])
    private static let mainLocale: Locale = {
        guard let identifier = Bundle.main.preferredLocalizations.first, !identifier.isEmpty else {
            return .current
        }
        return Locale(identifier: identifier)
    }()

    public static func text(_ key: String, bundle: Bundle = .main) -> String {
        guard bundle === Bundle.main else {
            return bundle.localizedString(forKey: key, value: key, table: nil)
        }
        if let hit = cache.withLock({ $0[key] }) {
            return hit
        }
        // Resolved outside our lock: `Bundle` takes its own, and holding both
        // would serialise UI lookups behind background ones.
        let resolved = bundle.localizedString(forKey: key, value: key, table: nil)
        cache.withLock { $0[key] = resolved }
        return resolved
    }

    public static func format(_ key: String, _ arguments: CVarArg..., bundle: Bundle = .main) -> String {
        String(format: text(key, bundle: bundle), locale: locale(for: bundle), arguments: arguments)
    }

    /// The app can carry a per-app language that differs from the Mac's region,
    /// so the bundle's own preference wins over `Locale.current`.
    @inline(__always)
    public static func locale(for bundle: Bundle = .main) -> Locale {
        if bundle === Bundle.main {
            return mainLocale
        }
        guard let identifier = bundle.preferredLocalizations.first, !identifier.isEmpty else {
            return .current
        }
        return Locale(identifier: identifier)
    }
}
