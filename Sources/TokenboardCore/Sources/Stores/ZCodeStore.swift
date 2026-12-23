import Foundation

/// Reads ZCode's `db.sqlite`, from `repositories/usage.ts` and the store's migrations in github.com/zai-org/ZCode.
///
/// `model_usage` gets one row per request once the request has ended, failed and cancelled ones included when they
/// used tokens.
struct ZCodeStore: ResponseStore {
    static let parserVersion = 1

    func responses(in file: URL, _ selection: StoreSelection) throws -> StorePage {
        try ForeignDatabase.read(file) { database in
            try database.require(["id", "directory", "parent_id", "task_type"], of: "session")
            try database.require(
                ["id", "session_id", "turn_id", "model_id", "status", "completed_at", "tool_call_count", "input_tokens",
                 "output_tokens", "reasoning_tokens", "cache_creation_input_tokens", "cache_read_input_tokens",
                 "computed_total_tokens"], of: "model_usage"
            )
            var page = StorePage(lastPosition: try database.lastPosition(of: "model_usage", selection))
            _ = try database.rows(Self.query(selection)) { row in
                guard row.text(3) != "running", let id = row.text(1), let session = row.text(2),
                      let completed = row.integer(5), let total = row.integer(11), total > 0 else { return }
                let input = row.integer(6) ?? 0, cacheWrite = row.integer(9) ?? 0, cacheRead = row.integer(10) ?? 0
                page.responses.append(StoredResponse(
                    response: LoggedResponse(
                        provider: .zcode,
                        model: row.text(4),
                        timestamp: Date(timeIntervalSince1970: TimeInterval(completed) / 1_000),
                        sourceID: session,
                        id: "\(session)/\(id)",
                        // Input includes both cache counts, output includes reasoning.
                        tokens: ResponseTokens(
                            inputUncached: ResponseTokens.uncached(input: input, cacheRead: cacheRead, cacheWrite: cacheWrite),
                            cacheRead: cacheRead, cacheWrite: cacheWrite,
                            output: row.integer(7) ?? 0, reasoning: row.integer(8) ?? 0
                        ),
                        statedTotal: total
                    ),
                    activity: AgentActivityDelta(tasks: row.integer(13) ?? 0, toolCalls: row.integer(12) ?? 0),
                    directory: row.text(14)
                ))
            }
            return page
        }
    }

    /// A user's turn is one prompt, counted with the first of its requests to end.
    private static func query(_ selection: StoreSelection) -> String {
        """
        SELECT u.rowid, u.id, u.session_id, u.status, u.model_id, u.completed_at, u.input_tokens, u.output_tokens,
          u.reasoning_tokens, u.cache_creation_input_tokens, u.cache_read_input_tokens, u.computed_total_tokens,
          u.tool_call_count,
          u.turn_id IS NOT NULL AND s.parent_id IS NULL AND s.task_type = 'interactive' AND NOT EXISTS (
            SELECT 1 FROM model_usage AS earlier
            WHERE earlier.session_id = u.session_id AND earlier.turn_id = u.turn_id AND earlier.status <> 'running'
              AND earlier.computed_total_tokens > 0
              AND (earlier.completed_at, earlier.id) < (u.completed_at, u.id)
          ),
          s.directory
        FROM model_usage AS u JOIN session AS s ON s.id = u.session_id
        WHERE \(selection.condition(on: "u.rowid", newestFrom: "model_usage"))
        ORDER BY u.rowid
        """
    }
}
