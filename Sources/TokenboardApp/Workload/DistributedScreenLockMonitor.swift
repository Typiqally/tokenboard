import AppKit
import TokenboardAppLogic

/// Observes the `com.apple.screenIsLocked` / `com.apple.screenIsUnlocked` distributed notifications.
@MainActor
final class DistributedScreenLockMonitor: ScreenLockMonitoring {
    static let lockedName = Notification.Name("com.apple.screenIsLocked")
    static let unlockedName = Notification.Name("com.apple.screenIsUnlocked")

    private let center: DistributedNotificationCenter
    private let readLockedState: @MainActor () -> Bool
    private var observers: [NSObjectProtocol] = []
    private(set) var isLocked = false

    /// - Parameter readLockedState: the session's current state, read when observation starts, since the
    ///   distributed notifications only report changes.
    init(
        center: DistributedNotificationCenter = .default(),
        readLockedState: @escaping @MainActor () -> Bool = DistributedScreenLockMonitor.sessionIsLocked
    ) {
        self.center = center
        self.readLockedState = readLockedState
    }

    /// Whether the login session's screen is locked now, from `CGSessionCopyCurrentDictionary`.
    static func sessionIsLocked() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (session["CGSSessionScreenIsLocked"] as? Bool) ?? false
    }

    func start(onChange: @escaping @MainActor (Bool) -> Void) {
        guard observers.isEmpty else { return }
        isLocked = readLockedState()
        for (name, locked) in [(Self.lockedName, true), (Self.unlockedName, false)] {
            // Delivered on the posting thread; hop to the main actor before touching state.
            observers.append(center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isLocked = locked
                    onChange(locked)
                }
            })
        }
    }

    func stop() {
        observers.forEach(center.removeObserver)
        observers = []
        isLocked = false
    }
}
