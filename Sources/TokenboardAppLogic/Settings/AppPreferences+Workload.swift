import Foundation
import TokenboardCore

/// Workload guard preferences: the ⚙︎ → Workload choices and what the guard remembers between launches.
/// Each is one versioned JSON value. Anything unreadable or out of range falls back to a safe default.
extension AppPreferences {
    package enum WorkloadKey {
        package static let settings = "workload.settings.v1"
        package static let state = "workload.state.v1"
    }

    private static let workloadLogger = CoreLogger(subsystem: "com.tokenboard.Tokenboard", category: "workload")

    package var workloadSettings: WorkloadSettings {
        get { decode(WorkloadSettings.self, forKey: WorkloadKey.settings)?.validated() ?? .default }
        set { encode(newValue.validated(), forKey: WorkloadKey.settings) }
    }

    package func workloadState(now: Date) -> WorkloadNudgeState {
        decode(WorkloadNudgeState.self, forKey: WorkloadKey.state)?.validated(now: now) ?? WorkloadNudgeState()
    }

    package func setWorkloadState(_ state: WorkloadNudgeState) {
        encode(state, forKey: WorkloadKey.state)
    }

    /// One versioned JSON preference; `nil` when missing or unreadable.
    package func decode<Value: Decodable>(_ type: Value.Type, forKey key: String) -> Value? {
        guard let data = defaults.data(forKey: key) else { return nil }
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            Self.workloadLogger.error("Ignoring unreadable \(key, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    package func encode<Value: Encodable>(_ value: Value, forKey key: String) {
        do {
            defaults.set(try JSONEncoder().encode(value), forKey: key)
        } catch {
            Self.workloadLogger.error("Could not store \(key, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }
}
