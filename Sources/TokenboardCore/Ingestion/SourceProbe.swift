import Foundation

public enum SourceProbeError: Error, Equatable, Sendable {
    case missingStableIdentity
}

/// Who a log file belongs to: the key its checkpoint is stored under.
public struct SourceIdentity: Equatable, Sendable {
    public let stableID: String
    /// The key this source was stored under before it got an identity of its own, when that differs. Claude Code
    /// subagent transcripts carry their parent's `sessionId`, so earlier versions keyed them by it.
    public let legacyStableID: String?
    /// Whether another agent or the tool itself started this session, so its prompts are not human tasks. Read
    /// from the identifying line on every scan, because a checkpoint written before this was tracked lacks it.
    public let startedByAgent: Bool

    public init(stableID: String, legacyStableID: String? = nil, startedByAgent: Bool = false) {
        self.stableID = stableID
        self.legacyStableID = legacyStableID
        self.startedByAgent = startedByAgent
    }
}

public struct SourceProbe: Sendable {
    private static let maximumBytes = 8 * 1024 * 1024
    private static let chunkSize = 64 * 1024

    public init() {}

    public func stableID(at file: URL, provider: Provider) throws -> String {
        try identity(at: file, provider: provider).stableID
    }

    public func identity(at file: URL, provider: Provider) throws -> SourceIdentity {
        try identity(in: RetainedSourceFile(url: file), provider: provider)
    }

    func identity(in source: RetainedSourceFile, provider: Provider) throws -> SourceIdentity {
        var bytesRead = 0
        var partialLine = Data()
        let capturedLimit = min(source.size, Int64(Self.maximumBytes))
        while Int64(bytesRead) < capturedLimit {
            let requested = min(
                Self.chunkSize,
                Int(capturedLimit - Int64(bytesRead))
            )
            let chunk = try source.read(at: Int64(bytesRead), count: requested)
            if chunk.isEmpty { break }
            bytesRead += chunk.count

            var segmentStart = chunk.startIndex
            var index = chunk.startIndex
            while index < chunk.endIndex {
                if chunk[index] == 0x0A {
                    partialLine.append(contentsOf: chunk[segmentStart..<index])
                    if let identity = identity(in: partialLine, provider: provider) {
                        return identity
                    }
                    partialLine.removeAll(keepingCapacity: true)
                    segmentStart = chunk.index(after: index)
                }
                index = chunk.index(after: index)
            }
            partialLine.append(contentsOf: chunk[segmentStart..<chunk.endIndex])
        }

        throw SourceProbeError.missingStableIdentity
    }

    /// The identity named by the first line that carries one.
    ///
    /// A Claude Code subagent transcript (`<session>/subagents/agent-<id>.jsonl`) repeats its parent's `sessionId`
    /// and starts with a sidechain line carrying its `agentId`; that pair names it. Main transcripts keep the bare
    /// session id, so their existing checkpoints stay valid.
    private func identity(in line: Data, provider: Provider) -> SourceIdentity? {
        guard !line.isEmpty,
              let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
            return nil
        }

        switch provider {
        case .claudeCode:
            guard let session = nonEmpty(object["sessionId"] as? String ?? object["session_id"] as? String) else {
                return nil
            }
            guard object["isSidechain"] as? Bool == true, let agent = nonEmpty(object["agentId"]) else {
                return SourceIdentity(stableID: session)
            }
            return SourceIdentity(stableID: "\(session)/agent/\(agent)", legacyStableID: session, startedByAgent: true)
        case .codex:
            guard object["type"] as? String == "session_meta",
                  let payload = object["payload"] as? [String: Any],
                  let session = nonEmpty(payload["id"] as? String ?? payload["session_id"] as? String) else {
                return nil
            }
            let sourceKeys = (payload["source"] as? [String: Any])?.keys.map { $0.lowercased() } ?? []
            return SourceIdentity(
                stableID: session,
                startedByAgent: sourceKeys.contains(where: CodexAdapter.automatedSessionSources.contains)
            )
        case .geminiCLI:
            return nonEmpty(object["sessionId"]).map {
                SourceIdentity(stableID: $0, startedByAgent: object["kind"] as? String == GeminiAdapter.subagentKind)
            }
        case .pi:
            guard object["type"] as? String == "session" else { return nil }
            return nonEmpty(object["id"]).map { SourceIdentity(stableID: $0) }
        }
    }

    private func nonEmpty(_ value: Any?) -> String? {
        guard let value = value as? String, !value.isEmpty else { return nil }
        return value
    }
}
