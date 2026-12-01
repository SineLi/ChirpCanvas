#pragma once

#include <sqlite3.h>

#include <climits>
#include <cstddef>
#include <cstdint>

namespace chirp::sqlite_detail {

inline bool execute(sqlite3* db, const char* sql) {
    return sqlite3_exec(db, sql, nullptr, nullptr, nullptr) == SQLITE_OK;
}

enum class CommitResult { Committed, Busy, Uncertain };

inline CommitResult commit(sqlite3* db) {
    if (execute(db, "COMMIT")) return CommitResult::Committed;
    const auto status = sqlite3_errcode(db);
    if (status == SQLITE_BUSY || status == SQLITE_LOCKED) return CommitResult::Busy;
    return CommitResult::Uncertain;
}

class Statement {
public:
    Statement(sqlite3* db, const char* sql) {
        sqlite3_prepare_v2(db, sql, -1, &stmt_, nullptr);
    }
    ~Statement() { sqlite3_finalize(stmt_); }
    Statement(const Statement&) = delete;
    Statement& operator=(const Statement&) = delete;

    bool bind(int n, std::uint64_t value) {
        return stmt_ && value <= static_cast<std::uint64_t>(INT64_MAX) &&
               sqlite3_bind_int64(stmt_, n, static_cast<sqlite3_int64>(value)) == SQLITE_OK;
    }
    bool bind_null(int n) { return stmt_ && sqlite3_bind_null(stmt_, n) == SQLITE_OK; }
    bool bind_blob(int n, const std::uint8_t* bytes, std::size_t size) {
        return stmt_ && size <= static_cast<std::size_t>(INT_MAX) &&
               sqlite3_bind_blob(stmt_, n, bytes, static_cast<int>(size), SQLITE_TRANSIENT) == SQLITE_OK;
    }
    bool is_blob(int i) const { return sqlite3_column_type(stmt_, i) == SQLITE_BLOB; }
    int step() { return stmt_ ? sqlite3_step(stmt_) : SQLITE_ERROR; }
    std::uint64_t number(int i) const { return static_cast<std::uint64_t>(sqlite3_column_int64(stmt_, i)); }
    bool is_null(int i) const { return sqlite3_column_type(stmt_, i) == SQLITE_NULL; }
    int size(int i) const { return sqlite3_column_bytes(stmt_, i); }
    const std::uint8_t* blob(int i) const {
        return static_cast<const std::uint8_t*>(sqlite3_column_blob(stmt_, i));
    }

private:
    sqlite3_stmt* stmt_ = nullptr;
};

class Transaction {
public:
    explicit Transaction(sqlite3* db) : db_(db), started_(execute(db, "BEGIN IMMEDIATE")) {}
    ~Transaction() {
        if (started_ && !sqlite3_get_autocommit(db_)) execute(db_, "ROLLBACK");
    }
    explicit operator bool() const { return started_; }

private:
    sqlite3* db_;
    bool started_;
};

}  // namespace chirp::sqlite_detail
