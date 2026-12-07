import Foundation
import TokenboardCore

/// ⚙︎ → Notifications choices and what the alerts remember between launches, each one versioned JSON value.
extension AppPreferences {
    enum AlertKey {
        static let settings = "alerts.settings.v1"
        static let memory = "alerts.memory.v1"
    }

    var alertSettings: AlertSettings {
        get { decode(AlertSettings.self, forKey: AlertKey.settings)?.validated() ?? .default }
        set { encode(newValue.validated(), forKey: AlertKey.settings) }
    }

    var alertMemory: AlertMemory {
        get { decode(AlertMemory.self, forKey: AlertKey.memory) ?? AlertMemory() }
        set { encode(newValue, forKey: AlertKey.memory) }
    }
}
