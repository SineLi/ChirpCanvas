#include "chirp/sqlite_hit_log.hpp"

#include "chirp/config_store.hpp"

#include <sqlite3.h>

#include <algorithm>
#include <limits>

namespace chirp {
namespace {

bool execute(sqlite3* db, const char* sql) {
    return sqlite3_exec(db, sql, nullptr, nullptr, nullptr) == SQLITE_OK;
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
    bool bind(int n, const HitLogBlock& block) {
        return stmt_ && sqlite3_bind_blob(stmt_, n, block.bytes.data(), static_cast<int>(block.size),
                                          SQLITE_TRANSIENT) == SQLITE_OK;
    }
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

constexpr const char* kSchema =
    "CREATE TABLE IF NOT EXISTS hit_state("
    " id INTEGER PRIMARY KEY CHECK(id=1), generation INTEGER NOT NULL CHECK(generation>0),"
    " next_seq INTEGER NOT NULL CHECK(next_seq>0), payload_bytes INTEGER NOT NULL CHECK(payload_bytes>=0));"
    "INSERT OR IGNORE INTO hit_state VALUES(1,1,1,0);"
    "CREATE TABLE IF NOT EXISTS hit_blocks("
    " generation INTEGER NOT NULL, seq INTEGER NOT NULL CHECK(seq BETWEEN 1 AND 4294967295),"
    " start_utc_ms INTEGER, end_utc_ms INTEGER,"
    " body BLOB NOT NULL CHECK(length(body) BETWEEN 29 AND 768),"
    " PRIMARY KEY(generation,seq)) WITHOUT ROWID;"
    "CREATE INDEX IF NOT EXISTS hit_by_utc ON hit_blocks(generation,start_utc_ms,end_utc_ms)"
    " WHERE start_utc_ms IS NOT NULL;";

}  // namespace

struct SqliteHitLogStore::State {
    std::uint64_t generation = 0;
    std::uint64_t next_seq = 0;
    std::uint64_t payload_bytes = 0;
};

SqliteHitLogStore::~SqliteHitLogStore() {
    sqlite3_close(db_);
}

bool SqliteHitLogStore::open(const char* path) {
    if (db_ || !path || !*path) return false;
    sqlite3_hard_heap_limit64(1024 * 1024);
    if (sqlite3_open_v2(path, &db_, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nullptr) != SQLITE_OK ||
        !execute(db_, "PRAGMA page_size=4096; PRAGMA auto_vacuum=INCREMENTAL;"
                      "PRAGMA journal_mode=DELETE; PRAGMA synchronous=EXTRA;"
                      "PRAGMA cache_size=-256; PRAGMA mmap_size=0; PRAGMA temp_store=MEMORY;")) {
        return false;
    }
    Transaction transaction(db_);
    healthy_ = transaction && execute(db_, kSchema) && commit();
    return healthy_;
}

bool SqliteHitLogStore::commit() {
    if (execute(db_, "COMMIT")) return true;
    // An I/O error at COMMIT may occur after the journal was removed. Disable
    // this instance rather than retry a possibly committed block with a new ID.
    healthy_ = false;
    return false;
}

bool SqliteHitLogStore::state(State& result) {
    Statement row(db_, "SELECT generation,next_seq,payload_bytes FROM hit_state WHERE id=1");
    if (row.step() != SQLITE_ROW) return false;
    result = {row.number(0), row.number(1), row.number(2)};
    return result.generation && result.next_seq;
}

bool SqliteHitLogStore::trim(State& state, std::optional<std::uint64_t> now) {
    const auto date = now.value_or(0);
    const auto cutoff = retention_.age_ms && date > retention_.age_ms ? date - retention_.age_ms : 0;
    const auto over_quota = [&] {
        return retention_.payload_bytes && state.payload_bytes > retention_.payload_bytes;
    };
    if (!cutoff && !over_quota()) return true;

    std::uint64_t last_evict = 0;
    {
        Statement rows(db_, "SELECT seq,end_utc_ms,length(body) FROM hit_blocks"
                            " WHERE generation=? ORDER BY seq");
        if (!rows.bind(1, state.generation)) return false;
        int status;
        while ((status = rows.step()) == SQLITE_ROW) {
            const bool expired = cutoff && !rows.is_null(1) && rows.number(1) < cutoff;
            // Timestamp order can change after a clock sync. Age alone cannot
            // remove a block behind the first unexpired or unknown-UTC block.
            if (!expired && !over_quota()) break;
            const auto size = rows.number(2);
            if (size > state.payload_bytes) return false;
            last_evict = rows.number(0);
            state.payload_bytes -= size;
        }
        if (status != SQLITE_ROW && status != SQLITE_DONE) return false;
    }
    if (!last_evict) return true;

    Statement erase(db_, "DELETE FROM hit_blocks WHERE generation=? AND seq<=?");
    return erase.bind(1, state.generation) && erase.bind(2, last_evict) &&
           erase.step() == SQLITE_DONE;
}

bool SqliteHitLogStore::append(const HitLogBlock& block) {
    if (block.size < kHitLogHeaderBytes + 3 || block.size > kHitLogBlockBytes) return false;
    std::lock_guard<std::mutex> lock(lock_);
    if (!healthy_) return false;
    Transaction tx(db_);
    State current;
    if (!tx || !state(current) || current.next_seq > UINT32_MAX) return false;
    {
        // Assign the sequence inside the same transaction as the block and its checkpoint.
        auto persisted = block;
        put_u32(persisted.bytes.data() + 2, static_cast<std::uint32_t>(current.next_seq));
        Statement row(db_, "INSERT INTO hit_blocks VALUES(?,?,?,?,?)");
        const bool times_bound = block.utc_end_ms
            ? row.bind(3, get_u64(block.bytes.data() + 6)) && row.bind(4, *block.utc_end_ms)
            : row.bind_null(3) && row.bind_null(4);
        if (!times_bound || !row.bind(1, current.generation) || !row.bind(2, current.next_seq) ||
            !row.bind(5, persisted) || row.step() != SQLITE_DONE) return false;
    }
    current.payload_bytes += block.size;
    if (!trim(current, block.utc_end_ms)) return false;
    Statement update(db_, "UPDATE hit_state SET next_seq=?,payload_bytes=? WHERE id=1");
    return update.bind(1, current.next_seq + 1) && update.bind(2, current.payload_bytes) &&
           update.step() == SQLITE_DONE && commit();
}

bool SqliteHitLogStore::prune(std::optional<std::uint64_t> now) {
    std::lock_guard<std::mutex> lock(lock_);
    if (!healthy_) return false;
    Transaction tx(db_);
    State current;
    if (!tx || !state(current)) return false;
    const auto previous = current.payload_bytes;
    if (!trim(current, now)) return false;
    if (previous == current.payload_bytes) return true;

    Statement update(db_, "UPDATE hit_state SET payload_bytes=? WHERE id=1");
    return update.bind(1, current.payload_bytes) && update.step() == SQLITE_DONE && commit();
}

bool SqliteHitLogStore::read_bounds(HitLogBounds& result) {
    State current;
    if (!state(current)) return false;
    // Separate min/max queries let SQLite use the two ends of the primary key.
    Statement range(db_, "SELECT"
                         " coalesce((SELECT seq FROM hit_blocks WHERE generation=?1 ORDER BY seq LIMIT 1),0),"
                         " coalesce((SELECT seq FROM hit_blocks WHERE generation=?1 ORDER BY seq DESC LIMIT 1),0)");
    if (!range.bind(1, current.generation) || range.step() != SQLITE_ROW) return false;
    result = {current.generation, static_cast<std::uint32_t>(range.number(0)),
              static_cast<std::uint32_t>(range.number(1))};
    return true;
}

bool SqliteHitLogStore::bounds(HitLogBounds& result) {
    std::unique_lock<std::mutex> lock(lock_, std::try_to_lock);
    return lock.owns_lock() && healthy_ && read_bounds(result);
}

HitLogPage SqliteHitLogStore::read(const HitLogRequest& request, std::size_t budget) {
    HitLogPage page;
    std::unique_lock<std::mutex> lock(lock_, std::try_to_lock);
    if (!lock.owns_lock() || !healthy_ || !read_bounds(page.bounds)) return page;
    if (request.generation != page.bounds.generation) {
        page.status = HitLogReadStatus::Reset;
        return page;
    }
    if (page.bounds.oldest && request.from < page.bounds.oldest) {
        page.status = HitLogReadStatus::Expired;
        return page;
    }
    const auto low = std::max(page.bounds.oldest, request.descending ? request.to : request.from);
    const auto high = std::min(page.bounds.newest, request.descending ? request.from : request.to);
    page.status = HitLogReadStatus::Ok;
    if (low > high || !high) return page;

    const char* sql = request.descending
        ? "SELECT seq,body FROM hit_blocks WHERE generation=? AND seq BETWEEN ? AND ? ORDER BY seq DESC"
        : "SELECT seq,body FROM hit_blocks WHERE generation=? AND seq BETWEEN ? AND ? ORDER BY seq";
    Statement rows(db_, sql);
    if (!rows.bind(1, request.generation) || !rows.bind(2, low) || !rows.bind(3, high)) return {};
    std::uint32_t expected = request.descending ? high : low;
    while (expected) {
        if (rows.step() != SQLITE_ROW || rows.number(0) != expected) return {};
        const auto size = rows.size(1);
        const auto* data = rows.blob(1);
        if (!data || size < static_cast<int>(kHitLogHeaderBytes + 3) ||
            size > static_cast<int>(kHitLogBlockBytes) || get_u32(data + 2) != expected) return {};
        const auto cost = static_cast<std::size_t>(size) + (size < 128 ? 2u : 3u);
        if (cost > budget) {
            if (page.blocks.empty()) return {};
            page.next = expected;
            break;
        }
        page.blocks.emplace_back(data, data + size);
        budget -= cost;
        if (expected == (request.descending ? low : high)) break;
        expected = request.descending ? expected - 1 : expected + 1;
    }
    return page;
}

bool SqliteHitLogStore::reset_generation() {
    std::lock_guard<std::mutex> lock(lock_);
    if (!healthy_) return false;
    Transaction tx(db_);
    State prior;
    return tx && state(prior) && prior.generation < static_cast<std::uint64_t>(INT64_MAX) &&
           execute(db_, "DELETE FROM hit_blocks;"
                        "UPDATE hit_state SET generation=generation+1,next_seq=1,payload_bytes=0 WHERE id=1") &&
           commit();
}

}  // namespace chirp
