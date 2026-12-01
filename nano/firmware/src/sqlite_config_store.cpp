#include "chirp/sqlite_config_store.hpp"

#include "sqlite_support.hpp"

#include <algorithm>

namespace chirp {
using sqlite_detail::execute;
using sqlite_detail::CommitResult;
using sqlite_detail::Statement;
using sqlite_detail::Transaction;

SqliteConfigStore::~SqliteConfigStore() { sqlite3_close(db_); }

bool SqliteConfigStore::open(const char* path) {
    if (db_ || !path || !*path) return false;
    sqlite3* db = nullptr;
    if (sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nullptr) != SQLITE_OK ||
        !execute(db, "PRAGMA journal_mode=DELETE; PRAGMA synchronous=EXTRA;"
                     "PRAGMA cache_size=-32; PRAGMA mmap_size=0; PRAGMA temp_store=MEMORY;"
                     "CREATE TABLE IF NOT EXISTS config_records("
                     " id INTEGER PRIMARY KEY CHECK(id BETWEEN 0 AND 255),"
                     " body BLOB NOT NULL CHECK(typeof(body)='blob' AND length(body)<=512));")) {
        sqlite3_close(db);
        return false;
    }
    db_ = db;
    healthy_ = true;
    return true;
}

ConfigReadStatus SqliteConfigStore::read_record(std::uint8_t id, std::uint8_t* out, std::size_t capacity,
                                                std::size_t& size) {
    if (!healthy_) return ConfigReadStatus::Unavailable;
    Statement read(db_, "SELECT body FROM config_records WHERE id=?");
    if (!read.bind(1, id)) return ConfigReadStatus::Unavailable;
    const auto status = read.step();
    if (status == SQLITE_DONE) return ConfigReadStatus::Missing;
    if (status != SQLITE_ROW || !read.is_blob(0)) return ConfigReadStatus::Unavailable;
    const auto bytes = static_cast<std::size_t>(read.size(0));
    if (bytes > capacity || bytes > kMaxRecordBytes) return ConfigReadStatus::Unavailable;
    if (bytes != 0) {
        const auto* blob = read.blob(0);
        if (!blob || !out) return ConfigReadStatus::Unavailable;
        std::copy_n(blob, bytes, out);
    }
    size = bytes;
    return ConfigReadStatus::Found;
}

bool SqliteConfigStore::write(std::uint8_t id, const std::uint8_t* bytes, std::size_t size) {
    if (size > kMaxRecordBytes || (!bytes && size)) return false;
    // Use a non-null sentinel to distinguish an empty blob from removal.
    static constexpr std::uint8_t empty = 0;
    return change(id, "INSERT INTO config_records VALUES(?,?) ON CONFLICT(id) DO UPDATE SET body=excluded.body",
                  bytes ? bytes : &empty, size);
}

bool SqliteConfigStore::remove(std::uint8_t id) {
    return change(id, "DELETE FROM config_records WHERE id=?");
}

bool SqliteConfigStore::change(std::uint8_t id, const char* sql, const std::uint8_t* bytes,
                                std::size_t size) {
    if (!healthy_) return false;
    Transaction transaction(db_);
    if (!transaction) return false;
    {
        Statement statement(db_, sql);
        if (!statement.bind(1, id) || (bytes && !statement.bind_blob(2, bytes, size)) ||
            statement.step() != SQLITE_DONE) return false;
    }
    const auto result = sqlite_detail::commit(db_);
    if (result == CommitResult::Committed) return true;
    if (result == CommitResult::Busy) return false;  // The transaction rolls back.
    // A failed COMMIT can have an uncertain durability result. Fail closed
    // until the next boot can recover the database and read the real state.
    healthy_ = false;
    return false;
}

}  // namespace chirp
