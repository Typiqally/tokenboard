// The same module the other systems build from their own SQLite. Windows has none to link to, so it comes from
// swift-toolchain-sqlite.
#include <sqlite3.h>
// That package also exports the header for SQLite extensions, which renames every function for use inside one.
#undef sqlite3_db_config
#include "../../CSQLite/sqlite_shim.h"
