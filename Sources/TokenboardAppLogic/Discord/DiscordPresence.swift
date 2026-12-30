import Foundation
import TokenboardCore

package struct DiscordPresenceButton: Equatable, Sendable {
    package let label: String
    package let url: String
}

package struct DiscordPresenceActivity: Equatable, Sendable {
    package let details: String
    package let state: String
    package let largeImageKey: String
    package let largeImageText: String
    package let buttons: [DiscordPresenceButton]
}

package enum DiscordPresencePresentation {
    package static let consentVersion = 4
    /// The Rich Presence asset key of the Tokenboard mark uploaded to the Discord application.
    package static let largeImageKey = "tokenboard"
    /// Discord shows only images uploaded to its application beforehand, so the filling dial is one image per hour of
    /// focus, empty to full. The scale is a fixed eight hours and not the user's own limit: the image then says nothing
    /// that the focus time beside it does not.
    package static let dialHourCount = 8
    /// Whether `tokenboard-dial-0` to `tokenboard-dial-8` are uploaded to the Discord application (see
    /// `Resources/Discord/README.md`). Until they are, Discord has no image for those keys, so the still mark is sent.
    package static let areDialImagesUploaded = false

    package static func dialImageKey(hours: Int) -> String { "\(largeImageKey)-dial-\(hours)" }

    package static let disclosure = "Discord may show this activity on your profile, in friend lists, and in server member lists. Tokenboard publishes today's estimated focus time, task count, and token total with the Tokenboard mark. It never publishes project names, prompts, or file paths. Tokenboard publishes only this preview and a static link to its public GitHub repository through the local Discord desktop client."

    package static func activity(
        tokenTotal: Int64,
        estimatedFocusMinutes: Int?,
        taskCount: Int64 = 0,
        showsDial: Bool = areDialImagesUploaded
    ) -> DiscordPresenceActivity {
        let details: String
        if let estimatedFocusMinutes, estimatedFocusMinutes > 0 {
            details = "Focused \(ValueFormatter.duration(minutes: estimatedFocusMinutes)) today"
        } else {
            details = "Today's AI coding usage"
        }
        let state: String
        if tokenTotal == 0 {
            state = "No usage yet today"
        } else if taskCount > 0 {
            let tasks = taskCount == 1 ? "1 task" : "\(ValueFormatter.exactTokens(taskCount)) tasks"
            state = "\(tasks), \(ValueFormatter.compactTokens(tokenTotal)) tokens"
        } else {
            state = "\(ValueFormatter.compactTokens(tokenTotal)) tokens today"
        }
        return DiscordPresenceActivity(
            details: details,
            state: state,
            largeImageKey: showsDial
                ? dialImageKey(hours: min(max(estimatedFocusMinutes ?? 0, 0) / 60, dialHourCount))
                : largeImageKey,
            largeImageText: "Tokenboard",
            buttons: [
                DiscordPresenceButton(
                    label: "View on GitHub",
                    url: "https://github.com/Typiqally/tokenboard"
                )
            ]
        )
    }

    package static func accessibilityPreview(_ activity: DiscordPresenceActivity) -> String {
        let action = activity.buttons.first.map { " Action: \($0.label)." } ?? ""
        return "Playing Tokenboard. \(activity.details). \(activity.state).\(action)"
    }
}

package struct DiscordApplicationConfiguration: Equatable, Sendable {
    package let applicationID: String

    package init?(applicationID: String) {
        guard (17...20).contains(applicationID.count),
              applicationID.utf8.allSatisfy({ (48...57).contains($0) }),
              applicationID != String(repeating: "0", count: applicationID.count) else {
            return nil
        }
        self.applicationID = applicationID
    }

    package static func load(from bundle: Bundle = .main) -> DiscordApplicationConfiguration? {
        guard let value = bundle.object(
            forInfoDictionaryKey: "TokenboardDiscordApplicationID"
        ) as? String else { return nil }
        return DiscordApplicationConfiguration(applicationID: value)
    }
}

package enum DiscordPresenceStatus: Equatable, Sendable {
    case disabled
    case connecting
    case connected
    case discordNotRunning
    case failed
    case unavailable

    package var title: String {
        switch self {
        case .disabled: "Off"
        case .connecting: "Connecting…"
        case .connected: "Connected"
        case .discordNotRunning: "Discord isn't running"
        case .failed: "Couldn't connect"
        case .unavailable: "Unavailable in this build"
        }
    }
}

package enum DiscordPresenceClientError: Error, Equatable, Sendable {
    case discordNotRunning
    case connectionFailed
    case invalidConfiguration
    case malformedResponse
    case payloadTooLarge
}

package protocol DiscordPresenceClient: Sendable {
    func connect(applicationID: String) async throws
    func setActivity(_ activity: DiscordPresenceActivity?) async throws
    func disconnect() async
}

@MainActor
package final class DiscordPresenceCoordinator {
    package private(set) var status: DiscordPresenceStatus = .disabled
    package private(set) var isEnabled = false
    package private(set) var currentActivity: DiscordPresenceActivity?

    package var isConfigured: Bool { configuration != nil }

    private let configuration: DiscordApplicationConfiguration?
    private let client: any DiscordPresenceClient
    private var publishedActivity: DiscordPresenceActivity?

    package init(
        configuration: DiscordApplicationConfiguration?,
        client: any DiscordPresenceClient
    ) {
        self.configuration = configuration
        self.client = client
        status = configuration == nil ? .unavailable : .disabled
    }

    // One worker owns all client calls. Main-actor reentrancy may change the
    // desired activity while connect/send suspends; the worker drains the
    // newest value before finishing and never lets an old task reconnect later.
    private var worker: Task<Void, Never>?
    private var connected = false
    private var shouldConnect = false
    private var disconnectRequested = false
    private var clearRequested = false
    private var disconnectedStatus: DiscordPresenceStatus = .disabled
    private var intentRevision: UInt64 = 0

    package func setEnabled(_ enabled: Bool, activity: DiscordPresenceActivity) async {
        currentActivity = activity
        intentRevision &+= 1
        isEnabled = enabled && configuration != nil
        shouldConnect = isEnabled
        if !isEnabled {
            disconnectRequested = true
            clearRequested = true
            disconnectedStatus = enabled ? .unavailable : .disabled
        }
        await synchronize()
    }

    package func update(_ activity: DiscordPresenceActivity) async {
        currentActivity = activity
        guard isEnabled, worker == nil, connected else { return }
        await synchronize()
    }

    package func retry() async {
        guard isEnabled else { return }
        intentRevision &+= 1
        disconnectRequested = true
        shouldConnect = true
        await synchronize()
    }

    package func discordBecameUnavailable() async {
        guard isEnabled else { return }
        intentRevision &+= 1
        disconnectRequested = true
        shouldConnect = false
        disconnectedStatus = .discordNotRunning
        await synchronize()
    }

    package func shutdown() async {
        intentRevision &+= 1
        isEnabled = false
        shouldConnect = false
        disconnectRequested = true
        clearRequested = true
        disconnectedStatus = .disabled
        await synchronize()
    }

    private func synchronize() async {
        if let worker {
            await worker.value
            return
        }
        let task = Task { @MainActor [weak self] in
            await self?.drain()
            self?.worker = nil
        }
        worker = task
        await task.value
    }

    private func drain() async {
        while true {
            if disconnectRequested {
                disconnectRequested = false
                let shouldClear = clearRequested
                clearRequested = false
                if connected && shouldClear {
                    try? await client.setActivity(nil)
                }
                await client.disconnect()
                connected = false
                publishedActivity = nil
                status = disconnectedStatus
                continue
            }
            guard isEnabled, shouldConnect, let configuration else { return }
            let revision = intentRevision
            do {
                if !connected {
                    status = .connecting
                    try await client.connect(applicationID: configuration.applicationID)
                    connected = true
                    // Disable, shutdown, or Retry may have arrived while opening.
                    if disconnectRequested || !isEnabled { continue }
                    status = .connected
                }
                guard let activity = currentActivity, publishedActivity != activity else { return }
                try await client.setActivity(activity)
                publishedActivity = activity
                // Loop: an update received during the send replaces this value.
            } catch {
                await client.disconnect()
                connected = false
                publishedActivity = nil
                if intentRevision == revision {
                    shouldConnect = false
                    status = Self.status(for: error)
                }
            }
        }
    }

    private static func status(for error: Error) -> DiscordPresenceStatus {
        guard let error = error as? DiscordPresenceClientError else { return .failed }
        return error == .discordNotRunning ? .discordNotRunning : .failed
    }
}

package enum DiscordIPCOpcode: UInt32, Equatable, Sendable {
    case handshake = 0
    case frame = 1
    case close = 2
    case ping = 3
    case pong = 4
}

package struct DiscordIPCFrame: Equatable, Sendable {
    package let opcode: DiscordIPCOpcode
    package let payload: Data
}

package enum DiscordIPCFrameCodec {
    package static let maximumPayloadSize = 65_536

    package static func encode(
        opcode: DiscordIPCOpcode,
        payload: Data
    ) throws -> Data {
        guard payload.count <= maximumPayloadSize else {
            throw DiscordPresenceClientError.payloadTooLarge
        }
        var result = Data(capacity: 8 + payload.count)
        appendLittleEndian(opcode.rawValue, to: &result)
        appendLittleEndian(UInt32(payload.count), to: &result)
        result.append(payload)
        return result
    }

    package static func decodeAvailableFrames(
        from buffer: inout Data
    ) throws -> [DiscordIPCFrame] {
        var frames: [DiscordIPCFrame] = []
        while buffer.count >= 8 {
            let start = buffer.startIndex
            let opcodeValue = littleEndianUInt32(buffer, offset: 0)
            let payloadSize = Int(littleEndianUInt32(buffer, offset: 4))
            guard payloadSize <= maximumPayloadSize else {
                throw DiscordPresenceClientError.payloadTooLarge
            }
            guard let opcode = DiscordIPCOpcode(rawValue: opcodeValue) else {
                throw DiscordPresenceClientError.malformedResponse
            }
            guard buffer.count >= 8 + payloadSize else { break }
            let payloadStart = buffer.index(start, offsetBy: 8)
            let payloadEnd = buffer.index(payloadStart, offsetBy: payloadSize)
            let payload = Data(buffer[payloadStart..<payloadEnd])
            frames.append(DiscordIPCFrame(opcode: opcode, payload: payload))
            buffer.removeFirst(8 + payloadSize)
        }
        return frames
    }

    private static func appendLittleEndian(_ value: UInt32, to data: inout Data) {
        let littleEndian = value.littleEndian
        withUnsafeBytes(of: littleEndian) { data.append(contentsOf: $0) }
    }

    private static func littleEndianUInt32(_ data: Data, offset: Int) -> UInt32 {
        let index = data.index(data.startIndex, offsetBy: offset)
        return UInt32(data[index])
            | (UInt32(data[data.index(index, offsetBy: 1)]) << 8)
            | (UInt32(data[data.index(index, offsetBy: 2)]) << 16)
            | (UInt32(data[data.index(index, offsetBy: 3)]) << 24)
    }
}

package enum DiscordIPCEndpointDiscovery {
    /// Where Discord keeps its sockets inside Linux's session folder: directly, as a Flatpak, or as a Snap.
    package static let runtimeFolders = ["", "app/com.discordapp.Discord", "snap.discord"]

    package static func candidates(environment: [String: String]) -> [String] {
        #if os(Windows)
        // Pipes have one namespace, whatever the environment says.
        return (0..<10).map { "//./pipe/discord-ipc-\($0)" }
        #else
        let names = ["XDG_RUNTIME_DIR", "TMPDIR", "TMP", "TEMP"]
        var roots = names.compactMap { environment[$0] }
        if let runtime = environment["XDG_RUNTIME_DIR"] {
            roots.insert(contentsOf: runtimeFolders.dropFirst().map { "\(runtime)/\($0)" }, at: 1)
        }
        roots.append("/tmp")
        var seen: Set<String> = []
        return roots.flatMap { root -> [String] in
            guard root.hasPrefix("/"), !root.contains("\0") else { return [] }
            let standardized = (root as NSString).standardizingPath
            guard seen.insert(standardized).inserted else { return [] }
            return (0..<10).map { "\(standardized)/discord-ipc-\($0)" }
        }
        #endif
    }
}

package enum DiscordRPCMessage {
    package static func handshake(applicationID: String) throws -> Data {
        try JSONSerialization.data(
            withJSONObject: ["v": 1, "client_id": applicationID],
            options: [.sortedKeys]
        )
    }

    package static func activity(
        _ activity: DiscordPresenceActivity?,
        processID: Int32,
        nonce: String
    ) throws -> Data {
        let activityValue: Any
        if let activity {
            activityValue = [
                "type": 0,
                "details": activity.details,
                "state": activity.state,
                "assets": [
                    "large_image": activity.largeImageKey,
                    "large_text": activity.largeImageText,
                ],
                "buttons": activity.buttons.map { button in
                    ["label": button.label, "url": button.url]
                },
            ] as [String: Any]
        } else {
            activityValue = NSNull()
        }
        return try JSONSerialization.data(
            withJSONObject: [
                "cmd": "SET_ACTIVITY",
                "args": ["pid": Int(processID), "activity": activityValue],
                "nonce": nonce,
            ] as [String: Any],
            options: [.sortedKeys]
        )
    }
}
