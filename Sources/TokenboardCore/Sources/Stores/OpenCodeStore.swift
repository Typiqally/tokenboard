import Foundation

/// Reads the database of OpenCode (github.com/anomalyco/opencode) and of Kilo, which is built on it.
///
/// OpenCode 1 and Kilo keep `message` and `part`; OpenCode 2 keeps `session_message` and `session_part`, and leaves
/// the older tables in place after converting them. Both are read, so a history counts whether or not it was
/// converted.
///
/// A fork copies messages under new IDs, and the conversion replaces the completion time. What every copy of a
/// response keeps is when it started, its model and its counts, so those identify it.
struct OpenCodeStore: ResponseStore {
    static let parserVersion = 1

    let provider: Provider

    func responses(in file: URL, _ selection: StoreSelection) throws -> StorePage {
        try ForeignDatabase.read(file) { database in
            let hasFirst = try !database.columns(of: "message").isEmpty
            let hasSecond = try !database.columns(of: "session_v2").isEmpty
            guard hasFirst || hasSecond else { throw UnknownStoreFormat() }
            switch selection {
            case .newest:
                var page = StorePage()
                if hasFirst { page.responses += try firstGeneration(database, selection).responses }
                if hasSecond { page.responses += try secondGeneration(database, selection).responses }
                return page
            case let .page(after, limit):
                if hasFirst, after < Self.secondGenerationStart {
                    let page = try firstGeneration(database, selection)
                    if page.lastPosition != nil { return page }
                }
                guard hasSecond else { return StorePage() }
                let row = max(after - Self.secondGenerationStart, 0)
                var page = try secondGeneration(database, .page(after: row, limit: limit))
                // No tool assigns a row number that high; past it the read ends.
                page.lastPosition = page.lastPosition.flatMap {
                    let (position, overflow) = $0.addingReportingOverflow(Self.secondGenerationStart)
                    return overflow ? nil : position
                }
                return page
            }
        }
    }

    /// Positions of the newer tables follow every position of the older ones.
    private static let secondGenerationStart: Int64 = 1 << 62

    private func firstGeneration(_ database: ForeignDatabaseReader, _ selection: StoreSelection) throws -> StorePage {
        try database.require(["id", "session_id", "time_created", "data"], of: "message")
        try database.require(["message_id", "data"], of: "part")
        try database.require(["id", "parent_id", "directory"], of: "session")
        return try page(of: "message", selection, database, query: """
            WITH chosen AS (
              SELECT rowid AS position, id, session_id, time_created, CASE WHEN json_valid(data) THEN data END AS data
              FROM message WHERE \(selection.condition(on: "rowid", newestFrom: "message"))
            ), response AS (
              SELECT position, id, session_id, time_created, json_extract(data, '$.time.completed') AS completed,
                json_extract(data, '$.providerID') AS provider, json_extract(data, '$.modelID') AS model,
                \(Self.tokens(of: "data"))
              FROM chosen WHERE json_extract(data, '$.role') = 'assistant'
            ), piece AS (
              SELECT response.position, json_extract(part.data, '$.type') AS type,
                json_extract(part.data, '$.model.modelID') AS model, \(Self.tokens(of: "part.data"))
              FROM response JOIN (
                SELECT message_id, CASE WHEN json_valid(data) THEN data END AS data FROM part
              ) AS part ON part.message_id = response.id
              WHERE response.completed IS NOT NULL
            ), summed AS (
              -- A message keeps the counts of its last step only; its steps keep their own.
              -- total() cannot fail on an absurd count, which sum() can.
              SELECT position, count(*) FILTER (WHERE type = 'step-finish') AS steps,
                count(*) FILTER (WHERE type = 'tool') AS tools, max(model) FILTER (WHERE type = 'step-finish') AS model,
                CAST(total(input) FILTER (WHERE type = 'step-finish') AS INTEGER) AS input,
                CAST(total(output) FILTER (WHERE type = 'step-finish') AS INTEGER) AS output,
                CAST(total(reasoning) FILTER (WHERE type = 'step-finish') AS INTEGER) AS reasoning,
                CAST(total(cache_read) FILTER (WHERE type = 'step-finish') AS INTEGER) AS cache_read,
                CAST(total(cache_write) FILTER (WHERE type = 'step-finish') AS INTEGER) AS cache_write
              FROM piece GROUP BY position
            )
            SELECT r.position, r.session_id, r.time_created, r.completed, r.provider, r.model,
              r.input, r.output, r.reasoning, r.cache_read, r.cache_write,
              coalesce(summed.model, r.model),
              iif(summed.steps > 0, summed.input, r.input), iif(summed.steps > 0, summed.output, r.output),
              iif(summed.steps > 0, summed.reasoning, r.reasoning),
              iif(summed.steps > 0, summed.cache_read, r.cache_read),
              iif(summed.steps > 0, summed.cache_write, r.cache_write),
              iif(s.parent_id IS NULL, (
                SELECT count(*) FROM message AS prompt
                WHERE prompt.session_id = r.session_id AND prompt.time_created <= r.time_created
                  AND prompt.time_created > coalesce((
                    SELECT earlier.time_created FROM message AS earlier
                    WHERE earlier.session_id = r.session_id AND earlier.time_created < r.time_created
                      AND \(Self.isCounted("CASE WHEN json_valid(earlier.data) THEN earlier.data END"))
                    ORDER BY earlier.time_created DESC LIMIT 1
                  ), 0)
                  AND json_extract(CASE WHEN json_valid(prompt.data) THEN prompt.data END, '$.role') = 'user'
                  AND EXISTS (
                    SELECT 1 FROM (
                      SELECT CASE WHEN json_valid(data) THEN data END AS data FROM part WHERE message_id = prompt.id
                    ) AS content
                    WHERE json_extract(content.data, '$.type') IN ('text', 'file')
                      AND NOT coalesce(json_extract(content.data, '$.synthetic'), 0)
                      AND NOT coalesce(json_extract(content.data, '$.ignored'), 0)
                  )
              ), 0),
              coalesce(summed.tools, 0), s.directory
            FROM response AS r JOIN session AS s ON s.id = r.session_id LEFT JOIN summed ON summed.position = r.position
            WHERE r.completed IS NOT NULL ORDER BY r.position
            """)
    }

    private func secondGeneration(_ database: ForeignDatabaseReader, _ selection: StoreSelection) throws -> StorePage {
        try database.require(["id", "session_id", "type", "seq", "time_created", "data"], of: "session_message")
        try database.require(["id", "parent_id", "directory"], of: "session_v2")
        // Releases before the part table keep tool calls inside the message.
        let parts = try database.columns(of: "session_part").isSuperset(of: ["message_id", "type"])
            ? "(SELECT count(*) FROM session_part AS part WHERE part.message_id = r.id AND part.type = 'tool')" : "0"
        return try page(of: "session_message", selection, database, query: """
            WITH chosen AS (
              SELECT rowid AS position, id, session_id, type, seq, time_created,
                CASE WHEN json_valid(data) THEN data END AS data
              FROM session_message WHERE \(selection.condition(on: "rowid", newestFrom: "session_message"))
                AND type IN ('assistant', 'compaction')
            ), response AS (
              SELECT position, id, session_id, type, seq, time_created, data,
                -- A compaction has a status instead of a completion time.
                iif(type = 'assistant', json_extract(data, '$.time.completed'),
                  iif(json_extract(data, '$.status') <> 'running', time_created, NULL)) AS completed,
                json_extract(data, '$.model.providerID') AS provider, json_extract(data, '$.model.id') AS model,
                \(Self.tokens(of: "data"))
              FROM chosen
            )
            SELECT r.position, r.session_id, r.time_created, r.completed, r.provider, r.model,
              r.input, r.output, r.reasoning, r.cache_read, r.cache_write,
              r.model, r.input, r.output, r.reasoning, r.cache_read, r.cache_write,
              iif(r.type = 'assistant' AND s.parent_id IS NULL, (
                SELECT count(*) FROM session_message AS prompt
                WHERE prompt.session_id = r.session_id AND prompt.type = 'user' AND prompt.seq < r.seq
                  AND prompt.seq > coalesce((
                    SELECT earlier.seq FROM session_message AS earlier
                    WHERE earlier.session_id = r.session_id AND earlier.type = 'assistant' AND earlier.seq < r.seq
                      AND \(Self.isCounted("CASE WHEN json_valid(earlier.data) THEN earlier.data END"))
                    ORDER BY earlier.seq DESC LIMIT 1
                  ), -1)
              ), 0),
              \(parts) + (
                SELECT count(*) FROM json_each(r.data, '$.content') AS content
                WHERE content.type = 'object' AND json_extract(content.value, '$.type') = 'tool'
              ),
              s.directory
            FROM response AS r JOIN session_v2 AS s ON s.id = r.session_id
            WHERE r.completed IS NOT NULL ORDER BY r.position
            """)
    }

    private static func tokens(of data: String) -> String {
        [("input", "input"), ("output", "output"), ("reasoning", "reasoning"), ("cache.read", "cache_read"),
         ("cache.write", "cache_write")].map { path, name in
            "CAST(coalesce(json_extract(\(data), '$.tokens.\(path)'), 0) AS INTEGER) AS \(name)"
        }.joined(separator: ", ")
    }

    /// Whether a message is a finished response with counts: one that has taken the prompts before it.
    private static func isCounted(_ data: String) -> String {
        """
        json_extract(\(data), '$.time.completed') IS NOT NULL AND coalesce(json_extract(\(data), '$.tokens.input'), 0)
          + coalesce(json_extract(\(data), '$.tokens.output'), 0) + coalesce(json_extract(\(data), '$.tokens.cache.read'), 0)
          + coalesce(json_extract(\(data), '$.tokens.cache.write'), 0) > 0
        """
    }

    private func page(
        of table: String, _ selection: StoreSelection, _ database: ForeignDatabaseReader, query: String
    ) throws -> StorePage {
        var page = StorePage(lastPosition: try database.lastPosition(of: table, selection))
        _ = try database.rows(query) { row in
            // Claude Code writes its own log of what it does for OpenCode, and that log is counted as Claude Code.
            guard row.text(4) != "claude-agent", let session = row.text(1), let started = row.integer(2),
                  let completed = row.integer(3) else { return }
            let output = row.integer(13) ?? 0, reasoning = row.integer(14) ?? 0
            let tokens = ResponseTokens(
                inputUncached: row.integer(12) ?? 0, cacheRead: row.integer(15) ?? 0, cacheWrite: row.integer(16) ?? 0,
                // Output leaves reasoning out.
                output: output.addingReportingOverflow(reasoning).partialValue, reasoning: reasoning
            )
            guard tokens != ResponseTokens() else { return }
            let counts = (6...10).map { String(row.integer($0) ?? 0) }.joined(separator: "/")
            page.responses.append(StoredResponse(
                response: LoggedResponse(
                    provider: provider,
                    model: row.text(11),
                    timestamp: Date(timeIntervalSince1970: TimeInterval(completed) / 1_000),
                    sourceID: session,
                    id: "\(started)/\(row.text(5) ?? "")/\(counts)",
                    tokens: tokens
                ),
                activity: AgentActivityDelta(tasks: row.integer(17) ?? 0, toolCalls: row.integer(18) ?? 0),
                directory: row.text(19)
            ))
        }
        return page
    }
}
