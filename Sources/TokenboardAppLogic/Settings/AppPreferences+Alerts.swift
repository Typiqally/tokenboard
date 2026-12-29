import Foundation
import TokenboardCore

/// ⚙︎ → Notifications choices and what the alerts remember between launches, each one versioned JSON value.
extension AppPreferences {
    package enum AlertKey {
        package static let settings = "alerts.settings.v1"
        package static let memory = "alerts.memory.v1"
    }

    package var alertSettings: AlertSettings {
        get { decode(AlertSettings.self, forKey: AlertKey.settings)?.validated() ?? .default }
        set { encode(newValue.validated(), forKey: AlertKey.settings) }
    }

    package var alertMemory: AlertMemory {
        get { decode(AlertMemory.self, forKey: AlertKey.memory) ?? AlertMemory() }
        set { encode(newValue, forKey: AlertKey.memory) }
    }
}
