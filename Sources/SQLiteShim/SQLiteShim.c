#include "SQLiteShim.h"

int kopi_sqlite3_schema_protection(sqlite3 *database, int isProtected) {
    int current = -1;
    if (sqlite3_db_config(database, SQLITE_DBCONFIG_DEFENSIVE, isProtected, &current) != SQLITE_OK) return -1;
    return current;
}
