import Foundation

/// Reads Cline's session files, from `services/session-data.ts` in github.com/cline/cline, and the task files of its
/// editor extension before version 4.
///
/// Both are one JSON document per session that Cline writes again after every response. A forked or restored session
/// starts with copies of the earlier messages, which keep their IDs.
struct ClineStore: ResponseStore {
    static let parserVersion = 1
    static let sessionSuffix = ".messages.json"
    static let taskFileName = "ui_messages.json"
    private static let maximumBytes: Int64 = 128 * 1024 * 1024
    /// Decoding takes memory per value, not per byte. A long session has some thirty values per message.
    static let maximumValues = 1_000_000
    /// How long a task file must rest before its last request is taken as finished; nothing in it says so.
    static let restInterval: TimeInterval = 600

    var now: @Sendable () -> Date = { Date() }

    var isReadWhole: Bool { true }

    /// A subagent's file is named after the agent alone, inside the folder of the session that started it.
    func sourceID(of file: URL) -> String {
        file.deletingLastPathComponent().lastPathComponent + "/" + file.lastPathComponent
    }

    func responses(in file: URL, _ selection: StoreSelection) throws -> StorePage {
        let source: RetainedSourceFile
        do { source = try RetainedSourceFile(url: file) } catch { throw ForeignDatabaseError.unsafeSource }
        guard source.size <= Self.maximumBytes else { throw UnknownStoreFormat() }
        // Cline writes in place, so a read can meet half a document.
        guard let data = try? source.read(at: 0, count: Int(source.size)) else { throw ForeignDatabaseError.notReady }
        guard Self.isDecodable(data) else { throw UnknownStoreFormat() }
        do {
            return file.lastPathComponent == Self.taskFileName
                ? try task(data, file: file, isResting: now().timeIntervalSince(source.modificationTime) > Self.restInterval)
                : try session(data, file: file)
        } catch is DecodingError {
            throw ForeignDatabaseError.notReady
        }
    }

    /// Whether a document holds few enough values to decode. Every value but the first follows one of these bytes.
    static func isDecodable(_ data: Data) -> Bool {
        data.withUnsafeBytes { bytes in
            var values = 0
            var isInString = false
            var isEscaped = false
            for byte in bytes {
                if isInString {
                    if isEscaped { isEscaped = false }
                    else if byte == UInt8(ascii: "\\") { isEscaped = true }
                    else if byte == UInt8(ascii: "\"") { isInString = false }
                } else if byte == UInt8(ascii: "\"") {
                    isInString = true
                } else if byte == UInt8(ascii: ",") || byte == UInt8(ascii: "[") || byte == UInt8(ascii: "{") {
                    values += 1
                    if values > maximumValues { return false }
                }
            }
            return true
        }
    }

    // MARK: Sessions

    private struct Session: Decodable {
        struct Origin: Decodable { let mode: String? }
        let agent: String?
        let origin: Origin?
        let messages: [Lenient<Message>]
    }

    private struct Message: Decodable {
        struct Model: Decodable { let id: String? }
        struct Metrics: Decodable {
            let inputTokens, outputTokens: Int64
            let cacheReadTokens, cacheWriteTokens: Int64?
        }
        struct Metadata: Decodable {
            let userRunSpan: Int?
            let displayRole, kind: String?
        }
        struct Block: Decodable { let type, id, text: String? }
        enum Content: Decodable {
            case text(String)
            case blocks([Lenient<Block>])

            init(from decoder: any Decoder) throws {
                let value = try decoder.singleValueContainer()
                self = if let text = try? value.decode(String.self) { .text(text) } else { .blocks(try value.decode([Lenient<Block>].self)) }
            }

            var blocks: [Block] {
                switch self {
                case let .text(text): [Block(type: "text", id: nil, text: text)]
                case let .blocks(blocks): blocks.compactMap(\.value)
                }
            }
        }
        let id, role: String?
        let ts: Int64?
        let modelInfo: Model?
        let metrics: Metrics?
        // Lenient, so an odd one does not hide the counts beside it.
        let metadata: Lenient<Metadata>?
        let content: Lenient<Content>?

        var blocks: [Block] { content?.value?.blocks ?? [] }

        /// Whether a person wrote it, rather than Cline or a tool.
        var isPrompt: Bool {
            let metadata = metadata?.value
            guard role == "user", metadata?.userRunSpan != 0, metadata?.kind == nil,
                  metadata?.displayRole == nil || metadata?.displayRole == "user" else { return false }
            return !blocks.contains { $0.type == "tool_result" || $0.text?.hasPrefix("[TASK RESUMPTION]") == true }
                && blocks.contains { ["text", "image", "file"].contains($0.type) }
        }
    }

    private func session(_ data: Data, file: URL) throws -> StorePage {
        let session = try JSONDecoder().decode(Session.self, from: data)
        // History brought in from another tool, which that tool's own log already counts.
        guard session.origin?.mode != "import" else { return StorePage() }
        let folder = file.deletingLastPathComponent()
        let directory = Self.directory(inManifest: folder.appending(path: folder.lastPathComponent + ".json"))
        var page = StorePage()
        var tasks: Int64 = 0
        var toolCalls = Set<String>()
        for message in session.messages.compactMap(\.value) {
            if message.isPrompt, session.agent == nil || session.agent == "lead" { tasks += 1 }
            guard message.role == "assistant" else { continue }
            toolCalls.formUnion(message.blocks.filter { $0.type == "tool_use" }.compactMap(\.id))
            guard let id = message.id, let time = message.ts, let metrics = message.metrics else { continue }
            let read = metrics.cacheReadTokens ?? 0, write = metrics.cacheWriteTokens ?? 0
            // Input includes both cache counts.
            let tokens = ResponseTokens(
                inputUncached: ResponseTokens.uncached(input: metrics.inputTokens, cacheRead: read, cacheWrite: write),
                cacheRead: read, cacheWrite: write, output: metrics.outputTokens
            )
            guard tokens != ResponseTokens() else { continue }
            page.responses.append(response(
                id: "\(id)/\(time)", source: sourceID(of: file), model: message.modelInfo?.id, time: time, tokens: tokens,
                activity: AgentActivityDelta(tasks: tasks, toolCalls: Int64(toolCalls.count)), directory: directory
            ))
            tasks = 0
            toolCalls = []
        }
        return page
    }

    /// The folder a session works in, the one thing read from the summary Cline keeps next to its messages.
    private static func directory(inManifest file: URL) -> String? {
        struct Manifest: Decodable { let cwd: String? }
        guard let source = try? RetainedSourceFile(url: file), source.size <= 8 * 1024 * 1024,
              let data = try? source.read(at: 0, count: Int(source.size)) else { return nil }
        return try? JSONDecoder().decode(Manifest.self, from: data).cwd
    }

    // MARK: Tasks of the older extension

    private struct Entry: Decodable {
        struct Model: Decodable { let modelId: String? }
        let ts: Int64?
        let type, say, ask, text: String?
        let partial: Bool?
        let modelInfo: Model?
    }

    private struct Request: Decodable {
        let tokensIn, tokensOut, cacheReads, cacheWrites: Int64?
        let cancelReason: String?
    }

    private func task(_ data: Data, file: URL, isResting: Bool) throws -> StorePage {
        let entries = try JSONDecoder().decode([Lenient<Entry>].self, from: data).compactMap(\.value)
        let requests = entries.indices.filter { entries[$0].type == "say" && entries[$0].say == "api_req_started" }
        let folder = file.deletingLastPathComponent().lastPathComponent
        var page = StorePage()
        for (order, index) in requests.enumerated() {
            let entry = entries[index]
            let isLast = order == requests.count - 1
            guard let time = entry.ts, let text = entry.text.map({ Data($0.utf8) }), Self.isDecodable(text),
                  let request = try? JSONDecoder().decode(Request.self, from: text) else { continue }
            // Its counts grow while the response streams in.
            guard !isLast || request.cancelReason != nil || isResting else {
                page.isUnfinished = true
                continue
            }
            // Cline's forks write the same file without a model, and count its input differently.
            guard let model = entry.modelInfo?.modelId else { continue }
            let tokens = ResponseTokens(
                inputUncached: request.tokensIn ?? 0, cacheRead: request.cacheReads ?? 0,
                cacheWrite: request.cacheWrites ?? 0, output: request.tokensOut ?? 0
            )
            guard tokens != ResponseTokens() else { continue }
            let before = entries[(order == 0 ? 0 : requests[order - 1] + 1)..<index]
            let after = entries[(index + 1)..<(isLast ? entries.count : requests[order + 1])]
            page.responses.append(response(
                id: "\(folder)/\(time)", source: sourceID(of: file), model: model, time: time, tokens: tokens,
                activity: AgentActivityDelta(
                    tasks: Int64(before.count { $0.say == "task" || $0.say == "user_feedback" }),
                    toolCalls: Int64(after.count {
                        $0.partial != true && ["tool", "command", "use_mcp_server"].contains($0.say ?? $0.ask)
                    })
                ),
                directory: nil
            ))
        }
        return page
    }

    private func response(
        id: String, source: String, model: String?, time: Int64, tokens: ResponseTokens, activity: AgentActivityDelta,
        directory: String?
    ) -> StoredResponse {
        StoredResponse(
            response: LoggedResponse(
                provider: .cline, model: model, timestamp: Date(timeIntervalSince1970: TimeInterval(time) / 1_000),
                sourceID: source, id: id, tokens: tokens
            ),
            activity: activity, directory: directory
        )
    }
}
