import Foundation

package actor DiscordIPCClient: DiscordPresenceClient {
    private let environment: [String: String]?
    private var connection: DiscordSocketConnection?

    package init(environment: [String: String]? = nil) {
        self.environment = environment
    }

    package func connect(applicationID: String) async throws {
        guard DiscordApplicationConfiguration(applicationID: applicationID) != nil else {
            throw DiscordPresenceClientError.invalidConfiguration
        }
        await disconnect()
        let candidates = DiscordIPCEndpointDiscovery.candidates(
            environment: environment ?? ProcessInfo.processInfo.environment
        )
        let opened = try await Task.detached(priority: .utility) {
            try DiscordSocketConnection.open(candidates: candidates)
        }.value
        do {
            let handshake = try DiscordIPCFrameCodec.encode(
                opcode: .handshake,
                payload: DiscordRPCMessage.handshake(applicationID: applicationID)
            )
            try await Task.detached(priority: .utility) {
                try opened.send(handshake)
                try opened.awaitReady()
            }.value
        } catch {
            opened.close()
            throw error
        }
        connection = opened
        // Discord may stay silent for hours, so the blocking read gets its own thread instead of holding one of the
        // few that all async work shares. Closing the connection ends it.
        Thread.detachNewThread { [weak self] in
            do {
                while true {
                    let frame = try opened.readFrame()
                    switch frame.opcode {
                    case .ping:
                        try opened.send(DiscordIPCFrameCodec.encode(
                            opcode: .pong,
                            payload: frame.payload
                        ))
                    case .close:
                        throw DiscordPresenceClientError.connectionFailed
                    case .handshake, .frame, .pong:
                        break
                    }
                }
            } catch {
                // The coordinator reconciles status on app lifecycle events or the next update.
            }
            Task { await self?.connectionEnded(opened) }
        }
    }

    package func setActivity(_ activity: DiscordPresenceActivity?) async throws {
        guard let connection else { throw DiscordPresenceClientError.discordNotRunning }
        let message = try DiscordRPCMessage.activity(
            activity,
            processID: getpid(),
            nonce: UUID().uuidString.lowercased()
        )
        let frame = try DiscordIPCFrameCodec.encode(opcode: .frame, payload: message)
        try await Task.detached(priority: .utility) {
            try connection.send(frame)
        }.value
    }

    package func disconnect() async {
        connection?.close()
        connection = nil
    }

    private func connectionEnded(_ ended: DiscordSocketConnection) {
        guard connection === ended else { return }
        connection = nil
    }
}

private final class DiscordSocketConnection: @unchecked Sendable {
    private let descriptorLock = NSLock()
    private let writeLock = NSLock()
    private var descriptor: Int32

    private init(descriptor: Int32) {
        self.descriptor = descriptor
    }

    static func open(candidates: [String]) throws -> DiscordSocketConnection {
        var foundOwnedSocket = false
        for path in candidates {
            var metadata = stat()
            guard lstat(path, &metadata) == 0,
                  metadata.st_mode & S_IFMT == S_IFSOCK,
                  metadata.st_uid == geteuid() else { continue }
            foundOwnedSocket = true

            let descriptor = LocalSocket.open()
            guard descriptor >= 0 else { continue }
            guard LocalSocket.connect(descriptor, to: path),
                  LocalSocket.peerUserID(descriptor) == geteuid() else {
                LocalSocket.close(descriptor)
                continue
            }
            return DiscordSocketConnection(descriptor: descriptor)
        }
        throw foundOwnedSocket
            ? DiscordPresenceClientError.connectionFailed
            : DiscordPresenceClientError.discordNotRunning
    }

    func send(_ data: Data) throws {
        try writeLock.withLock {
            let descriptor = try activeDescriptor()
            try data.withUnsafeBytes { rawBuffer in
                guard var pointer = rawBuffer.baseAddress else { return }
                var remaining = rawBuffer.count
                while remaining > 0 {
                    let written = LocalSocket.send(descriptor, pointer, remaining)
                    if written < 0, errno == EINTR { continue }
                    guard written > 0 else {
                        throw DiscordPresenceClientError.connectionFailed
                    }
                    remaining -= written
                    pointer = pointer.advanced(by: written)
                }
            }
        }
    }

    func awaitReady() throws {
        for _ in 0..<4 {
            let frame = try readFrame(timeoutMilliseconds: 2_000)
            switch frame.opcode {
            case .ping:
                try send(DiscordIPCFrameCodec.encode(opcode: .pong, payload: frame.payload))
            case .frame:
                let object = try JSONSerialization.jsonObject(with: frame.payload)
                guard let payload = object as? [String: Any],
                      payload["evt"] as? String == "READY" else {
                    throw DiscordPresenceClientError.malformedResponse
                }
                return
            case .close, .handshake, .pong:
                throw DiscordPresenceClientError.malformedResponse
            }
        }
        throw DiscordPresenceClientError.malformedResponse
    }

    func readFrame(timeoutMilliseconds: Int32? = nil) throws -> DiscordIPCFrame {
        let header = try readExactly(8, timeoutMilliseconds: timeoutMilliseconds)
        var buffer = header
        let payloadSize = Int(UInt32(buffer[4])
            | (UInt32(buffer[5]) << 8)
            | (UInt32(buffer[6]) << 16)
            | (UInt32(buffer[7]) << 24))
        guard payloadSize <= DiscordIPCFrameCodec.maximumPayloadSize else {
            throw DiscordPresenceClientError.payloadTooLarge
        }
        buffer.append(try readExactly(
            payloadSize,
            timeoutMilliseconds: timeoutMilliseconds
        ))
        let frames = try DiscordIPCFrameCodec.decodeAvailableFrames(from: &buffer)
        guard frames.count == 1, buffer.isEmpty, let frame = frames.first else {
            throw DiscordPresenceClientError.malformedResponse
        }
        return frame
    }

    func close() {
        writeLock.withLock {
            let descriptor = descriptorLock.withLock { () -> Int32 in
                let current = self.descriptor
                self.descriptor = -1
                return current
            }
            guard descriptor >= 0 else { return }
            LocalSocket.shutdownAndClose(descriptor)
        }
    }

    private func readExactly(
        _ count: Int,
        timeoutMilliseconds: Int32?
    ) throws -> Data {
        guard count > 0 else { return Data() }
        let descriptor = try activeDescriptor()
        var result = Data(count: count)
        var offset = 0
        try result.withUnsafeMutableBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            while offset < count {
                if let timeoutMilliseconds,
                   !LocalSocket.waitUntilReadable(descriptor, timeoutMilliseconds: timeoutMilliseconds) {
                    throw DiscordPresenceClientError.connectionFailed
                }
                let received = LocalSocket.receive(descriptor, baseAddress.advanced(by: offset), count - offset)
                if received < 0, errno == EINTR { continue }
                guard received > 0 else {
                    throw DiscordPresenceClientError.connectionFailed
                }
                offset += received
            }
        }
        return result
    }

    private func activeDescriptor() throws -> Int32 {
        let current = descriptorLock.withLock { descriptor }
        guard current >= 0 else { throw DiscordPresenceClientError.connectionFailed }
        return current
    }
}
