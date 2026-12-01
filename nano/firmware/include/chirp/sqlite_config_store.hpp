#pragma once

#include "chirp/config_store.hpp"

struct sqlite3;

namespace chirp {

// Durable settings for the device loop. Keep this connection on the same
// thread that owns the session, recognition plan and factory reset state.
class SqliteConfigStore final : public ConfigStore {
public:
    SqliteConfigStore() = default;
    ~SqliteConfigStore() override;
    SqliteConfigStore(const SqliteConfigStore&) = delete;
    SqliteConfigStore& operator=(const SqliteConfigStore&) = delete;

    bool open(const char* path);
    ConfigReadStatus read_record(std::uint8_t id, std::uint8_t* out, std::size_t capacity,
                                 std::size_t& size) override;
    bool write(std::uint8_t id, const std::uint8_t* bytes, std::size_t size) override;
    bool remove(std::uint8_t id) override;

private:
    bool change(std::uint8_t id, const char* sql, const std::uint8_t* bytes = nullptr,
                std::size_t size = 0);
    sqlite3* db_ = nullptr;
    bool healthy_ = false;
};

}  // namespace chirp
