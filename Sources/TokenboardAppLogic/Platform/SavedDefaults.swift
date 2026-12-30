#if !canImport(Darwin)
import Foundation
import TokenboardCore

/// `UserDefaults` that are on disk as soon as they are set. macOS saves changes by itself; the Foundation of other
/// systems keeps them in memory until `synchronize()`, so without this every choice would be gone after Quit.
package final class SavedDefaults: UserDefaults {
    private static let logger = CoreLogger(subsystem: "com.tokenboard.Tokenboard", category: "preferences")

    /// The typed setters end here too.
    package override func set(_ value: Any?, forKey defaultName: String) {
        guard let value else { return removeObject(forKey: defaultName) }
        // A value that is set again needs no write.
        if let current = object(forKey: defaultName) as? NSObject, current.isEqual(value) { return }
        super.set(value, forKey: defaultName)
        save()
    }

    package override func removeObject(forKey defaultName: String) {
        guard object(forKey: defaultName) != nil else { return }
        super.removeObject(forKey: defaultName)
        save()
    }

    private func save() {
        guard !synchronize() else { return }
        Self.logger.error("The settings could not be saved")
    }
}
#endif
