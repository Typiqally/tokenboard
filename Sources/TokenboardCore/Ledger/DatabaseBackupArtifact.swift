import CSQLite
import Foundation

enum DatabaseBackupArtifactError: Error, Equatable {
    case unsafe
    case tooLarge
}

struct DatabaseBackupArtifactIdentity: Equatable {
    let device: UInt64
    let inode: FileNumber
    let size: Int64
    let modificationSeconds: Int64
    let modificationNanoseconds: Int64
    let digest: String

    init(information: FileInformation, digest: String) {
        device = information.device
        inode = information.inode
        size = information.size
        modificationSeconds = information.modificationSeconds
        modificationNanoseconds = information.modificationNanoseconds
        self.digest = digest
    }

    func binds(_ information: FileInformation) -> Bool {
        information.isUnsharedRegularFile
            && information.device == device
            && information.inode == inode
            && information.size == size
            && information.modificationSeconds == modificationSeconds
            && information.modificationNanoseconds == modificationNanoseconds
    }
}

enum DatabaseBackupArtifact {
    static func validate(
        descriptor: Int32,
        maximumBytes: Int,
        migrations: [Migration],
        afterSnapshotCapture: () throws -> Void = {},
        afterDatabaseValidation: () throws -> Void = {}
    ) throws -> DatabaseBackupArtifactIdentity {
        guard let before = SystemCall.information(of: descriptor),
              before.isUnsharedRegularFile,
              before.size >= 20 else {
            throw DatabaseBackupArtifactError.unsafe
        }
        guard before.size <= Int64(maximumBytes) else {
            throw DatabaseBackupArtifactError.tooLarge
        }
        // A sparse file could claim any size.
        guard before.allocatedSize >= before.size else {
            throw DatabaseBackupArtifactError.unsafe
        }
        guard let byteCount = Int(exactly: before.size) else {
            throw DatabaseBackupArtifactError.tooLarge
        }
        let captured = try SQLiteConnection.capturedRecoveryConnection(
            descriptor: descriptor,
            byteCount: byteCount,
            maximumBytes: maximumBytes
        )
        try afterSnapshotCapture()

        let connection = captured.connection
        do {
            let quickCheck = try connection.queryStrings("PRAGMA quick_check;")
            guard quickCheck == ["ok"] else {
                throw DatabaseBackupArtifactError.unsafe
            }
            try validateSupportedSchema(connection: connection, migrations: migrations)
            try connection.close()
            try afterDatabaseValidation()
        } catch {
            try? connection.close()
            throw error
        }

        let digest: String
        do {
            digest = try BoundedDescriptorRead.digest(
                descriptor: descriptor,
                exactByteCount: before.size
            )
        } catch is BoundedDescriptorReadError {
            throw DatabaseBackupArtifactError.unsafe
        }
        guard let after = SystemCall.information(of: descriptor),
              after.isUnchanged(since: before),
              digest == captured.digest else {
            throw DatabaseBackupArtifactError.unsafe
        }
        return DatabaseBackupArtifactIdentity(information: after, digest: digest)
    }

    private static func validateSupportedSchema(
        connection: SQLiteConnection,
        migrations: [Migration]
    ) throws {
        let version = try connection.userVersion
        guard version > 0, version <= Int32(migrations.count) else {
            throw DatabaseBackupArtifactError.unsafe
        }
        let tables = try connection.queryStrings(
            "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'schema_migrations';"
        )
        guard tables == ["schema_migrations"] else {
            throw DatabaseBackupArtifactError.unsafe
        }
        let persistedVersions = try connection.queryStrings(
            "SELECT version FROM schema_migrations ORDER BY version;"
        )
        let versions = persistedVersions.compactMap(Int32.init)
        guard persistedVersions.count == Int(version),
              versions.count == persistedVersions.count,
              versions == (1...version).map({ $0 }) else {
            throw DatabaseBackupArtifactError.unsafe
        }
        for migration in migrations where migration.version <= version {
            guard try connection.queryStrings(
                "SELECT name FROM schema_migrations WHERE version = \(migration.version);"
            ) == [migration.name],
            try connection.queryStrings(
                "SELECT checksum FROM schema_migrations WHERE version = \(migration.version);"
            ) == [databaseMigrationChecksum(migration.sql)] else {
                throw DatabaseBackupArtifactError.unsafe
            }
        }
        guard try schemaManifest(connection) == expectedSchemaManifest(
            through: version,
            migrations: migrations
        ) else {
            throw DatabaseBackupArtifactError.unsafe
        }
    }

    private static func expectedSchemaManifest(
        through version: Int32,
        migrations: [Migration]
    ) throws -> [String] {
        let expected = try SQLiteConnection.transient()
        do {
            try expected.execute(databaseSchemaMigrationsSQL)
            for migration in migrations
                .filter({ $0.version <= version })
                .sorted(by: { $0.version < $1.version }) {
                try expected.execute(migration.sql)
            }
            let manifest = try schemaManifest(expected)
            try expected.close()
            return manifest
        } catch {
            try? expected.close()
            throw error
        }
    }

    private static func schemaManifest(_ connection: SQLiteConnection) throws -> [String] {
        var manifest = try connection.queryStrings("""
        SELECT type || ':' || hex(name) || ':' || hex(tbl_name) || ':' || hex(COALESCE(sql, ''))
        FROM sqlite_master
        WHERE name NOT LIKE 'sqlite_%'
          AND NOT (type = 'table' AND name = 'schema_migrations')
        ORDER BY type, name, tbl_name, sql;
        """)
        manifest.append(contentsOf: try connection.queryStrings("""
        SELECT 'schema_migrations:column:' || cid || ':' || hex(name) || ':'
               || upper(type) || ':' || [notnull] || ':'
               || hex(COALESCE(dflt_value, '')) || ':' || pk || ':' || hidden
        FROM pragma_table_xinfo('schema_migrations')
        ORDER BY cid;
        """))
        manifest.append(contentsOf: try connection.queryStrings("""
        SELECT 'schema_migrations:flags:' || wr || ':' || strict
        FROM pragma_table_list('schema_migrations')
        WHERE type = 'table' AND name = 'schema_migrations';
        """))
        return manifest.sorted()
    }
}

func databaseMigrationChecksum(_ sql: String) -> String {
    ContentDigest.hex(of: Data(sql.utf8))
}
