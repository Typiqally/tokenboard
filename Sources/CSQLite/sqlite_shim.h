#include <sqlite3.h>

/// Sets one boolean `SQLITE_DBCONFIG_*` option. `sqlite3_db_config` is variadic, which Swift cannot call.
static inline int tokenboard_sqlite3_db_config_flag(sqlite3 *database, int option, int enabled) {
    return sqlite3_db_config(database, option, enabled, (int *)0);
}
