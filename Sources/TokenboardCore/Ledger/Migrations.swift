public enum Migrations {
    public static let v1 = Migration(
        version: 1,
        name: "initial ledger schema",
        sql: """
        CREATE TABLE IF NOT EXISTS schema_migrations(
          version INTEGER PRIMARY KEY,
          name TEXT NOT NULL,
          checksum TEXT NOT NULL,
          applied_at TEXT NOT NULL
        );
        CREATE TABLE daily_usage(
          local_day TEXT NOT NULL,
          time_zone TEXT NOT NULL,
          provider TEXT NOT NULL,
          observed_model_id TEXT NOT NULL,
          metric TEXT NOT NULL,
          aggregation TEXT NOT NULL,
          quantity INTEGER NOT NULL CHECK(quantity >= 0),
          PRIMARY KEY(local_day, time_zone, provider, observed_model_id, metric)
        );
        CREATE INDEX daily_usage_day_idx ON daily_usage(local_day, provider);
        CREATE TABLE source_checkpoints(
          fingerprint TEXT PRIMARY KEY,
          provider TEXT NOT NULL,
          parser_version INTEGER NOT NULL,
          byte_offset INTEGER NOT NULL CHECK(byte_offset >= 0),
          file_size INTEGER NOT NULL CHECK(file_size >= 0),
          modification_time TEXT,
          last_usage_identity_hash TEXT,
          last_committed_line_hash TEXT,
          cumulative_metrics_json TEXT NOT NULL,
          adapter_state_json TEXT NOT NULL
        );
        CREATE TABLE skipped_records(
          source_fingerprint TEXT NOT NULL,
          byte_offset INTEGER NOT NULL,
          record_hash TEXT NOT NULL,
          parser_version INTEGER NOT NULL,
          reason TEXT NOT NULL,
          PRIMARY KEY(source_fingerprint, byte_offset, record_hash)
        );
        CREATE TABLE price_rates(
          provider TEXT NOT NULL,
          canonical_model_id TEXT NOT NULL,
          metric TEXT NOT NULL,
          usd_per_million TEXT NOT NULL,
          effective_from TEXT NOT NULL,
          effective_to TEXT,
          provenance_url TEXT NOT NULL,
          verified_at TEXT NOT NULL,
          catalog_id TEXT NOT NULL,
          PRIMARY KEY(provider, canonical_model_id, metric, effective_from)
        );
        CREATE INDEX price_rate_lookup_idx ON price_rates(provider, canonical_model_id, metric, effective_from, effective_to);
        CREATE TABLE model_aliases(
          provider TEXT NOT NULL,
          observed_model_id TEXT NOT NULL,
          canonical_model_id TEXT NOT NULL,
          effective_from TEXT NOT NULL,
          effective_to TEXT,
          catalog_id TEXT NOT NULL,
          PRIMARY KEY(provider, observed_model_id, effective_from)
        );
        CREATE INDEX model_alias_lookup_idx ON model_aliases(provider, observed_model_id, effective_from, effective_to);
        CREATE TABLE catalog_imports(
          catalog_id TEXT PRIMARY KEY,
          schema_version INTEGER NOT NULL,
          origin TEXT NOT NULL,
          imported_at TEXT NOT NULL,
          applied INTEGER NOT NULL CHECK(applied IN (0, 1)),
          validation_summary TEXT NOT NULL,
          canonical_json TEXT NOT NULL
        );
        CREATE TABLE app_metadata(
          key TEXT PRIMARY KEY,
          value BLOB NOT NULL
        );
        """
    )

    public static let v2 = Migration(
        version: 2,
        name: "enforce integer daily usage quantities",
        sql: """
        CREATE TRIGGER daily_usage_quantity_integer_insert
        BEFORE INSERT ON daily_usage
        FOR EACH ROW WHEN typeof(NEW.quantity) <> 'integer'
        BEGIN
          SELECT RAISE(ABORT, 'daily_usage.quantity must be INTEGER');
        END;
        CREATE TRIGGER daily_usage_quantity_integer_update
        BEFORE UPDATE OF quantity ON daily_usage
        FOR EACH ROW WHEN typeof(NEW.quantity) <> 'integer'
        BEGIN
          SELECT RAISE(ABORT, 'daily_usage.quantity must be INTEGER');
        END;
        """
    )

    public static let v3 = Migration(
        version: 3,
        name: "store approved exchange rate snapshots",
        sql: """
        CREATE TABLE fx_rates(
          catalog_id TEXT NOT NULL,
          currency_code TEXT NOT NULL,
          units_per_usd TEXT NOT NULL,
          effective_date TEXT NOT NULL,
          provenance_url TEXT NOT NULL,
          verified_at TEXT NOT NULL,
          PRIMARY KEY(catalog_id, currency_code)
        );
        CREATE INDEX fx_rate_catalog_idx ON fx_rates(catalog_id, currency_code);
        """
    )

    public static let v4 = Migration(
        version: 4,
        name: "store hourly usage progression",
        sql: """
        CREATE TABLE hourly_usage(
          hour_start INTEGER NOT NULL,
          local_day TEXT NOT NULL,
          time_zone TEXT NOT NULL,
          provider TEXT NOT NULL,
          observed_model_id TEXT NOT NULL,
          metric TEXT NOT NULL,
          aggregation TEXT NOT NULL,
          quantity INTEGER NOT NULL CHECK(quantity >= 0),
          PRIMARY KEY(hour_start, time_zone, provider, observed_model_id, metric)
        );
        CREATE INDEX hourly_usage_range_idx ON hourly_usage(hour_start, provider);
        CREATE TRIGGER hourly_usage_quantity_integer_insert
        BEFORE INSERT ON hourly_usage
        FOR EACH ROW WHEN typeof(NEW.quantity) <> 'integer'
        BEGIN
          SELECT RAISE(ABORT, 'hourly_usage.quantity must be INTEGER');
        END;
        CREATE TRIGGER hourly_usage_quantity_integer_update
        BEFORE UPDATE OF quantity ON hourly_usage
        FOR EACH ROW WHEN typeof(NEW.quantity) <> 'integer'
        BEGIN
          SELECT RAISE(ABORT, 'hourly_usage.quantity must be INTEGER');
        END;
        """
    )

    public static let v5 = Migration(
        version: 5,
        name: "preserve immutable pricing import history",
        sql: """
        ALTER TABLE catalog_imports RENAME TO catalog_imports_legacy;
        CREATE TABLE catalog_imports(
          import_id INTEGER PRIMARY KEY AUTOINCREMENT,
          catalog_id TEXT NOT NULL,
          schema_version INTEGER NOT NULL,
          origin TEXT NOT NULL,
          imported_at TEXT NOT NULL,
          validation_summary TEXT NOT NULL,
          canonical_json TEXT NOT NULL
        );
        CREATE INDEX catalog_imports_catalog_idx
          ON catalog_imports(catalog_id, import_id);
        INSERT INTO catalog_imports(
          catalog_id, schema_version, origin, imported_at,
          validation_summary, canonical_json
        )
        SELECT catalog_id, schema_version, origin, imported_at,
               validation_summary, canonical_json
        FROM catalog_imports_legacy
        ORDER BY imported_at, rowid;
        CREATE TABLE active_catalog_import(
          singleton INTEGER PRIMARY KEY CHECK(singleton = 1),
          import_id INTEGER NOT NULL UNIQUE
            REFERENCES catalog_imports(import_id) ON DELETE RESTRICT
        );
        INSERT INTO active_catalog_import(singleton, import_id)
        SELECT 1, imports.import_id
        FROM catalog_imports AS imports
        WHERE imports.catalog_id = (
          SELECT catalog_id
          FROM catalog_imports_legacy
          WHERE applied = 1
          ORDER BY imported_at DESC, rowid DESC
          LIMIT 1
        )
        ORDER BY imports.import_id DESC
        LIMIT 1;
        DROP TABLE catalog_imports_legacy;
        CREATE TRIGGER catalog_imports_immutable_update
        BEFORE UPDATE ON catalog_imports
        BEGIN
          SELECT RAISE(ABORT, 'catalog import history is immutable');
        END;
        CREATE TRIGGER catalog_imports_immutable_delete
        BEFORE DELETE ON catalog_imports
        BEGIN
          SELECT RAISE(ABORT, 'catalog import history is immutable');
        END;
        """
    )

    public static let v6 = Migration(
        version: 6,
        name: "store privacy-limited activity slices",
        sql: """
        CREATE TABLE activity_slices(
          slice_start INTEGER NOT NULL CHECK(typeof(slice_start) = 'integer'),
          local_day TEXT NOT NULL,
          time_zone TEXT NOT NULL,
          provider TEXT NOT NULL,
          PRIMARY KEY(slice_start, time_zone, provider)
        );
        CREATE INDEX activity_slices_range_idx
          ON activity_slices(slice_start, provider);
        """
    )

    /// Daily per-model agent activity counters. Existing sources record how far they were already imported, so
    /// history before the upgrade can be counted exactly once by a separate backfill while new lines are
    /// counted as they are scanned.
    public static let v7 = Migration(
        version: 7,
        name: "store daily agent activity counters",
        sql: """
        CREATE TABLE daily_agent_activity(
          local_day TEXT NOT NULL,
          time_zone TEXT NOT NULL,
          provider TEXT NOT NULL,
          observed_model_id TEXT NOT NULL,
          counter TEXT NOT NULL,
          quantity INTEGER NOT NULL CHECK(typeof(quantity) = 'integer' AND quantity >= 0),
          PRIMARY KEY(local_day, time_zone, provider, observed_model_id, counter)
        );
        CREATE INDEX daily_agent_activity_day_idx
          ON daily_agent_activity(local_day, provider);
        ALTER TABLE source_checkpoints
          ADD COLUMN agent_activity_counted_from_offset INTEGER NOT NULL DEFAULT 0
          CHECK(typeof(agent_activity_counted_from_offset) = 'integer'
                AND agent_activity_counted_from_offset >= 0);
        UPDATE source_checkpoints SET agent_activity_counted_from_offset = byte_offset;
        """
    )

    /// Shipped by the web start page development build. Kept byte-for-byte so ledgers that ran it still open.
    public static let v8 = Migration(
        version: 8, name: "store opt-in web detail summaries", sql: """
        CREATE TABLE web_detail_checkpoints(
          fingerprint TEXT PRIMARY KEY,
          state_json TEXT NOT NULL
        );
        CREATE TABLE web_usage(
          hour_start INTEGER NOT NULL,
          provider TEXT NOT NULL,
          project_id TEXT NOT NULL,
          project_label TEXT NOT NULL,
          session_id TEXT NOT NULL,
          observed_model_id TEXT NOT NULL,
          metric TEXT NOT NULL,
          quantity INTEGER NOT NULL CHECK(typeof(quantity) = 'integer' AND quantity >= 0),
          first_observed REAL NOT NULL,
          last_observed REAL NOT NULL,
          PRIMARY KEY(hour_start, provider, project_id, session_id, observed_model_id, metric)
        );
        CREATE INDEX web_usage_project_idx ON web_usage(project_id, hour_start);
        CREATE INDEX web_usage_session_idx ON web_usage(session_id, hour_start);
        """
    )

    /// Usage and agent activity keyed by UTC-aligned quarter hours instead of the local day of the zone they were
    /// scanned in, so days and hours can be cut in whatever zone the user is in when viewing. Every current UTC
    /// offset is a multiple of 15 minutes, so any local day or hour is an exact union of buckets. The day-keyed
    /// tables stay for rollback; `SQLiteLedger` copies them into buckets once, after this migration.
    public static let v9 = Migration(
        version: 9,
        name: "store usage in utc quarter-hour buckets",
        sql: """
        CREATE TABLE usage_buckets(
          bucket_start INTEGER NOT NULL
            CHECK(typeof(bucket_start) = 'integer' AND bucket_start % 900 = 0),
          provider TEXT NOT NULL,
          observed_model_id TEXT NOT NULL,
          metric TEXT NOT NULL,
          aggregation TEXT NOT NULL,
          quantity INTEGER NOT NULL CHECK(typeof(quantity) = 'integer' AND quantity >= 0),
          PRIMARY KEY(bucket_start, provider, observed_model_id, metric)
        ) WITHOUT ROWID;
        CREATE TABLE agent_activity_buckets(
          bucket_start INTEGER NOT NULL
            CHECK(typeof(bucket_start) = 'integer' AND bucket_start % 900 = 0),
          provider TEXT NOT NULL,
          observed_model_id TEXT NOT NULL,
          counter TEXT NOT NULL,
          quantity INTEGER NOT NULL CHECK(typeof(quantity) = 'integer' AND quantity >= 0),
          PRIMARY KEY(bucket_start, provider, observed_model_id, counter)
        ) WITHOUT ROWID;
        """
    )

    /// Opt-in project detail at the same UTC quarter-hour grain as `usage_buckets`, so a project's day is cut in
    /// the viewing zone like every other number. v8's `web_usage` keyed hours in the zone a line was scanned in,
    /// which misplaces day edges for viewers in :30 and :45 zones; its tables stay for rollback but are no longer
    /// written, and their rows are deleted with project detail. A project is an opaque salted hash of its working directory plus that directory's last path
    /// component; full paths are never stored. Detail has its own resumable checkpoints because v8's describe
    /// how far `web_usage` was filled, not these tables.
    public static let v10 = Migration(
        version: 10,
        name: "store opt-in project detail in utc quarter-hour buckets",
        sql: """
        CREATE TABLE project_labels(
          project_id TEXT PRIMARY KEY,
          label TEXT NOT NULL CHECK(length(label) BETWEEN 1 AND 80)
        ) WITHOUT ROWID;
        CREATE TABLE project_usage_buckets(
          bucket_start INTEGER NOT NULL
            CHECK(typeof(bucket_start) = 'integer' AND bucket_start % 900 = 0),
          provider TEXT NOT NULL,
          project_id TEXT NOT NULL,
          session_id TEXT NOT NULL,
          observed_model_id TEXT NOT NULL,
          metric TEXT NOT NULL,
          quantity INTEGER NOT NULL CHECK(typeof(quantity) = 'integer' AND quantity >= 0),
          PRIMARY KEY(bucket_start, provider, project_id, session_id, observed_model_id, metric)
        ) WITHOUT ROWID;
        CREATE TABLE project_detail_checkpoints(
          fingerprint TEXT PRIMARY KEY,
          state_json TEXT NOT NULL
        ) WITHOUT ROWID;
        """
    )

    /// Tasks, tool calls and changed lines are reported by the adapters themselves, and no parser before version 2
    /// reported them. Each Claude Code source records how far such a parser imported it, so the agent-activity
    /// backfill can count those counters in history still on disk exactly once without adding the usage-derived
    /// counters (requests, context, activity tokens) a second time. New sources default to zero: they are counted
    /// as they are scanned.
    public static let v11 = Migration(
        version: 11,
        name: "count claude code adapter activity in history imported before it existed",
        sql: """
        ALTER TABLE source_checkpoints
          ADD COLUMN adapter_activity_counted_from_offset INTEGER NOT NULL DEFAULT 0
          CHECK(typeof(adapter_activity_counted_from_offset) = 'integer'
                AND adapter_activity_counted_from_offset >= 0);
        UPDATE source_checkpoints SET adapter_activity_counted_from_offset = byte_offset
          WHERE provider = 'claude_code' AND parser_version < 2;
        """
    )

    /// v11 for Codex, whose adapter started counting tasks and tool calls at parser version 2.
    public static let v12 = Migration(
        version: 12,
        name: "count codex adapter activity in history imported before it existed",
        sql: """
        UPDATE source_checkpoints SET adapter_activity_counted_from_offset = byte_offset
          WHERE provider = 'codex' AND parser_version < 2;
        """
    )

    /// Billed responses already counted, so a response Claude Code copied into another session's log counts once.
    /// Each row is a 16-byte salted identity, the 8-byte prefix of the counting source's fingerprint, that line's
    /// byte offset and the response time; rows are pruned 60 days after the response. Existing Claude Code sources
    /// record how far they were imported without it, so a one-time pass can find copies in that history.
    public static let v13 = Migration(
        version: 13,
        name: "count each billed response once across log files",
        sql: """
        CREATE TABLE billed_responses(
          response_id BLOB PRIMARY KEY CHECK(typeof(response_id) = 'blob' AND length(response_id) = 16),
          source_key BLOB NOT NULL CHECK(typeof(source_key) = 'blob' AND length(source_key) = 8),
          line_offset INTEGER NOT NULL CHECK(typeof(line_offset) = 'integer' AND line_offset >= 0),
          responded_at INTEGER NOT NULL CHECK(typeof(responded_at) = 'integer')
        ) WITHOUT ROWID;
        ALTER TABLE source_checkpoints
          ADD COLUMN billed_responses_recorded_from_offset INTEGER NOT NULL DEFAULT 0
          CHECK(typeof(billed_responses_recorded_from_offset) = 'integer'
                AND billed_responses_recorded_from_offset >= 0);
        UPDATE source_checkpoints SET billed_responses_recorded_from_offset = byte_offset
          WHERE provider = 'claude_code';
        """
    )

    /// Whether `root` is an absolute path. A ledger stays on the computer that made it, so each system checks its own
    /// kind: `C:/folder` or `//server/share` on Windows.
    #if os(Windows)
    private static let startsAtRoot = "(substr(root, 2, 2) = ':/' OR substr(root, 1, 2) = '//')"
    #else
    private static let startsAtRoot = "substr(root, 1, 1) = '/'"
    #endif

    /// The git repositories coding agents worked in, so lines can be counted from the user's commits there. Unlike
    /// every other table this stores full local paths: a root is a repository's absolute path, kept with when an
    /// agent last worked in it and pruned 120 days after that. Sources imported before it are marked so a one-time
    /// pass can find the repositories in their surviving logs.
    public static let v14 = Migration(
        version: 14,
        name: "remember the git repositories coding agents worked in",
        sql: """
        CREATE TABLE repository_roots(
          root TEXT PRIMARY KEY
            CHECK(\(startsAtRoot) AND length(CAST(root AS BLOB)) BETWEEN 2 AND 4096),
          last_seen INTEGER NOT NULL CHECK(typeof(last_seen) = 'integer')
        ) WITHOUT ROWID;
        CREATE TABLE repository_discovery_pending(
          fingerprint TEXT PRIMARY KEY,
          end_offset INTEGER NOT NULL CHECK(typeof(end_offset) = 'integer' AND end_offset > 0)
        ) WITHOUT ROWID;
        INSERT INTO repository_discovery_pending(fingerprint, end_offset)
          SELECT fingerprint, byte_offset FROM source_checkpoints WHERE byte_offset > 0;
        """
    )

    /// Tasks counted before this version also counted messages Claude Code injects into a session (background-task
    /// notifications, messages from other sessions) as human prompts. Counts from before the fix stay as they
    /// were, so a ledger that already counted tasks records when the corrected count began; comparisons of prompt
    /// rates start there. A new ledger counts all of its history with the corrected rule and needs no mark.
    public static let v15 = Migration(
        version: 15,
        name: "mark when human prompts were first counted without injected messages",
        sql: """
        INSERT INTO app_metadata(key, value)
          SELECT 'human_prompts_counted_from', CAST(CAST(strftime('%s', 'now') AS TEXT) AS BLOB)
          WHERE EXISTS(SELECT 1 FROM agent_activity_buckets WHERE counter = 'tasks' AND quantity > 0);
        """
    )

    public static let all = [v1, v2, v3, v4, v5, v6, v7, v8, v9, v10, v11, v12, v13, v14, v15]
}
