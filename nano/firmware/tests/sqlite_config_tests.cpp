#include "chirp/device_core.hpp"
#include "chirp/factory_reset.hpp"
#include "chirp/sqlite_config_store.hpp"

#include <sqlite3.h>

#include <cstdio>
#include <cstdlib>

namespace {
using namespace chirp;

#define CHECK(expr) do { if (!(expr)) {                                    \
    std::fprintf(stderr, "line %d: %s\n", __LINE__, #expr); std::abort();    \
} } while (false)

const OwnerId owner{1, 2, 3};

void retry_after_reader_releases_lock(const char* path, SqliteConfigStore& store) {
    sqlite3* reader = nullptr;
    CHECK(sqlite3_open_v2(path, &reader, SQLITE_OPEN_READONLY, nullptr) == SQLITE_OK);
    CHECK(sqlite3_exec(reader, "BEGIN; SELECT body FROM config_records WHERE id=97",
                       nullptr, nullptr, nullptr) == SQLITE_OK);
    const std::uint8_t replacement = 5;
    CHECK(!store.write(97, &replacement, 1));

    std::uint8_t actual = 0;
    std::size_t size = 0;
    CHECK(store.read_record(97, &actual, 1, size) == ConfigReadStatus::Found && actual == 3);
    CHECK(sqlite3_exec(reader, "COMMIT", nullptr, nullptr, nullptr) == SQLITE_OK);
    CHECK(sqlite3_close(reader) == SQLITE_OK);
    CHECK(store.write(97, &replacement, 1));
    CHECK(store.read_record(97, &actual, 1, size) == ConfigReadStatus::Found && actual == replacement);
}

void initialize(const char* path) {
    SqliteConfigStore store;
    std::size_t size = 0;
    CHECK(store.read_record(99, nullptr, 0, size) == ConfigReadStatus::Unavailable);
    CHECK(store.open(path));
    CHECK(store.read_record(99, nullptr, 0, size) == ConfigReadStatus::Missing);
    CHECK(store.write(99, nullptr, 0));
    CHECK(store.read_record(99, nullptr, 0, size) == ConfigReadStatus::Found && size == 0);

    LocationService location(store);
    CHECK(location.set(22.3, 114.2));
    CHECK(location.set_timezone(28800));
    RecognitionPlan plan;
    plan.enabled = false;
    plan.segment_count = 1;
    plan.segments[0] = {120, 240};
    CHECK(PlanService(store).replace(plan));
    CHECK(BindingService(store).bind(owner) == BindResult::Ok);

    const std::uint8_t marker = 3;
    std::uint8_t actual = 0;
    CHECK(store.write(97, &marker, 1));
    CHECK(!store.write(97, &marker, kMaxRecordBytes + 1));
    CHECK(store.read_record(97, nullptr, 0, size) == ConfigReadStatus::Unavailable);
    CHECK(store.read_record(97, &actual, 1, size) == ConfigReadStatus::Found && actual == marker);
    retry_after_reader_releases_lock(path, store);
}

void check_saved_preferences(SqliteConfigStore& store) {
    LocationService location(store);
    CHECK(location.read().set && location.read_timezone().offset_seconds == 28800);
    const auto plan = PlanService(store).read();
    CHECK(plan && !plan->enabled && plan->segment_count == 1 && plan->segments[0].end_minute == 240);
}

void complete_reset(const char* path) {
    SqliteConfigStore store;
    CHECK(store.open(path));
    check_saved_preferences(store);
    CHECK(store.remove(99) && store.remove(99));

    MemoryEventStorage events;
    DeviceCore core(store, events);
    BindingService binding(store);
    CHECK(binding.authorize(owner) == AuthResult::OwnerOk);
    FactoryResetService reset(store, core, binding, {10, 1});
    reset.feed_button(100, true);
    reset.feed_button(101, true);
    CHECK(reset.feed_button(111, true));
    // Destroy the process-side state while the reset intent is still pending.
}

void resume_reset(const char* path) {
    SqliteConfigStore store;
    CHECK(store.open(path));
    MemoryEventStorage events;
    DeviceCore core(store, events);
    BindingService binding(store);
    FactoryResetService reset(store, core, binding);
    CHECK(reset.reset_pending());
    CHECK(reset.run_pending_reset(1));
    CHECK(binding.authorize(owner) == AuthResult::Unbound);
    CHECK(core.log().generation() == 2);
    check_saved_preferences(store);
}

void check_reset_persisted(const char* path) {
    SqliteConfigStore store;
    CHECK(store.open(path));
    MemoryEventStorage events;
    DeviceCore core(store, events);
    BindingService binding(store);
    FactoryResetService reset(store, core, binding);
    CHECK(!reset.reset_pending() && !binding.bound());
    CHECK(core.log().generation() == 2);
    check_saved_preferences(store);
}
}  // namespace

int main(int argc, char** argv) {
    CHECK(argc == 2);
    std::remove(argv[1]);
    initialize(argv[1]);
    complete_reset(argv[1]);
    resume_reset(argv[1]);
    check_reset_persisted(argv[1]);
    std::remove(argv[1]);
    std::puts("SQLite configuration and restartable factory reset passed");
}
