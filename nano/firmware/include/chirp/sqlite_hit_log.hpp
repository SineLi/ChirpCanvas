#pragma once

#include "chirp/hit_log.hpp"

struct sqlite3;

namespace chirp {

struct HitLogRetention {
    std::uint64_t age_ms = 0;          // Zero disables this limit.
    std::uint64_t payload_bytes = 0;  // Counts encoded block bytes only.
};

// Optional local SQLite backend. Open once during boot, before using from
// service threads. All DB calls serialize on this connection.
class SqliteHitLogStore final : public HitLogStore {
public:
    explicit SqliteHitLogStore(HitLogRetention retention) : retention_(retention) {}
    ~SqliteHitLogStore() override;
    SqliteHitLogStore(const SqliteHitLogStore&) = delete;
    SqliteHitLogStore& operator=(const SqliteHitLogStore&) = delete;

    bool open(const char* path);
    bool append(const HitLogBlock& block) override;
    bool bounds(HitLogBounds& result) override;
    HitLogPage read(const HitLogRequest& request, std::size_t block_wire_budget) override;
    bool reset_generation() override;
    // Periodic retention, including days when no bird was heard.
    bool prune(std::optional<std::uint64_t> now_utc_ms) override;

private:
    struct State;
    bool state(State& result);
    bool read_bounds(HitLogBounds& result);
    bool trim(State& state, std::optional<std::uint64_t> now_utc_ms);
    bool commit();

    sqlite3* db_ = nullptr;
    HitLogRetention retention_;
    std::mutex lock_;
    bool healthy_ = false;
};

}  // namespace chirp
