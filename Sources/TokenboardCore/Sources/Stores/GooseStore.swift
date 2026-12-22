import Foundation

/// Reads Goose's `sessions.db`, from `session_manager.rs` in github.com/aaif-goose/goose.
///
/// `usage_ledger` (Goose 1.42 and later) gets one row per model call and never changes it. Earlier versions keep only
/// a running total per session, which says neither when nor by which model, so they are not counted. The same goes
/// for the `carried_forward` rows that bring such totals into the ledger.
struct GooseStore: ResponseStore {
    static let parserVersion = 1

    func responses(in file: URL, _ selection: StoreSelection) throws -> StorePage {
        try ForeignDatabase.read(file) { database in
            // Written by every version, so a missing ledger is an old Goose rather than another program's file.
            try database.require(["id", "working_dir"], of: "sessions")
            let ledger = try database.columns(of: "usage_ledger")
            guard !ledger.isEmpty else { return StorePage() }
            try database.require(
                ["session_id", "created_timestamp", "model", "input_tokens", "output_tokens", "cache_read_tokens",
                 "cache_write_tokens", "cost_source"], of: "usage_ledger"
            )
            try database.require(["session_id", "role", "content_json", "created_timestamp", "metadata_json"], of: "messages")
            var page = StorePage(lastPosition: try database.lastPosition(of: "usage_ledger", selection))
            _ = try database.rows(Self.query(selection)) { row in
                guard let id = row.integer(0) else { return }
                guard row.text(8) != "carried_forward", let session = row.text(1), let seconds = row.integer(2) else { return }
                let input = row.integer(4) ?? 0, cacheRead = row.integer(6) ?? 0, cacheWrite = row.integer(7) ?? 0
                page.responses.append(StoredResponse(
                    response: LoggedResponse(
                        provider: .goose,
                        model: row.text(3),
                        timestamp: Date(timeIntervalSince1970: TimeInterval(seconds)),
                        sourceID: session,
                        id: "\(session)/\(id)/\(seconds)",
                        // Input includes both cache counts.
                        tokens: ResponseTokens(
                            inputUncached: ResponseTokens.uncached(input: input, cacheRead: cacheRead, cacheWrite: cacheWrite),
                            cacheRead: cacheRead, cacheWrite: cacheWrite,
                            output: row.integer(5) ?? 0
                        )
                    ),
                    activity: AgentActivityDelta(
                        tasks: row.text(9) == "user" && (row.integer(10) ?? 0) > 0 ? 1 : 0, toolCalls: row.integer(11) ?? 0
                    ),
                    directory: row.text(12)
                ))
            }
            return page
        }
    }

    /// The ledger does not name the message it paid for, so a call takes the prompt and tool calls written since the
    /// session's previous one. Messages from before the session are copies from the one it was made from.
    private static func query(_ selection: StoreSelection) -> String {
        // One damaged value must not fail the query.
        let content = "CASE WHEN json_valid(m.content_json) THEN m.content_json END"
        let metadata = "CASE WHEN json_valid(m.metadata_json) THEN m.metadata_json END"
        // Goose has written message times in milliseconds too, and tells them apart the same way.
        let time = "iif(m.created_timestamp > 10000000000, m.created_timestamp / 1000, m.created_timestamp)"
        return """
        WITH call AS (
          SELECT u.*, s.session_type, s.working_dir, max(
            coalesce((SELECT max(p.created_timestamp) FROM usage_ledger AS p WHERE p.session_id = u.session_id AND p.id < u.id), 0),
            coalesce(CAST(strftime('%s', s.created_at) AS INTEGER), 0) - 1
          ) AS since
          FROM usage_ledger AS u JOIN sessions AS s ON s.id = u.session_id
          WHERE \(selection.condition(on: "u.id", newestFrom: "usage_ledger"))
        )
        SELECT id, session_id, created_timestamp, model, input_tokens, output_tokens, cache_read_tokens,
          cache_write_tokens, cost_source, session_type,
          (SELECT count(*) FROM messages AS m
            WHERE m.session_id = call.session_id AND m.role = 'user'
              AND \(time) > call.since AND \(time) <= call.created_timestamp
              AND json_extract(\(metadata), '$.userVisible') = 1
              AND json_extract(\(metadata), '$.turnContext') IS NULL
              AND json_extract(\(metadata), '$.steer') IS NULL
              AND json_extract(\(metadata), '$.compactionSummary') IS NULL
              AND EXISTS (SELECT 1 FROM json_each(\(content)) AS part
                WHERE part.type = 'object' AND json_extract(part.value, '$.type') = 'text')),
          (SELECT count(DISTINCT json_extract(part.value, '$.id'))
            FROM messages AS m, json_each(\(content)) AS part
            WHERE m.session_id = call.session_id AND m.role = 'assistant'
              AND \(time) > call.since AND \(time) <= call.created_timestamp
              AND part.type = 'object' AND json_extract(part.value, '$.type') = 'toolRequest'),
          working_dir
        FROM call ORDER BY id
        """
    }
}
