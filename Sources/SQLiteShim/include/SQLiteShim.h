#ifndef KOPI_SQLITE_SHIM_H
#define KOPI_SQLITE_SHIM_H

#include <sqlite3.h>

/// Whether a connection keeps SQL from changing the list of its tables, which macOS has it do.
///
/// Swift cannot call `sqlite3_db_config` itself, since that takes a varying number of arguments.
///
/// - Parameter isProtected: 1 or 0 to change it, or -1 to only ask.
/// - Returns: How it is now, or -1 when SQLite did not answer.
int kopi_sqlite3_schema_protection(sqlite3 *database, int isProtected);

#endif
