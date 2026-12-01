#include "chirp/config_store.hpp"
#include "chirp/detection_log.hpp"
#include "chirp/device_time.hpp"

#include <iostream>

namespace {
int checks = 0;
void check(bool condition, const char* expression, int line) {
    ++checks;
    if (!condition) {
        std::cerr << "FAIL line " << line << ": " << expression << '\n';
        std::exit(1);
    }
}
#define CHECK(expression) check((expression), #expression, __LINE__)

void detection_log_module() {
    chirp::MemoryEventStorage storage;
    chirp::MemoryConfigStore store;
    chirp::DetectionLogLimits limits;
    limits.merge_window_seconds = 120;
    limits.page_max = 2;
    chirp::DetectionLog log(storage, store, limits);
    const chirp::LogCursor begin{log.generation(), 1};

    CHECK(log.add_hit(7, 1000, true, 1000));
    CHECK(log.add_hit(7, 1060, true, 1060));   // same species, 60 s apart: merge
    CHECK(log.add_hit(7, 1400, true, 1400));   // beyond the window: new event
    CHECK(log.add_hit(9, 1420, true, 1420));
    CHECK(log.add_hit(9, 1500, false, 1500));  // validity mismatch: never merge
    CHECK(log.last_seq() == 4 && log.retained() == 4);

    const auto page = log.read_page(begin, 2);
    CHECK(page.status == chirp::LogPageStatus::Ok);
    CHECK(page.events.size() == 2);
    CHECK(page.events[0].event_seq == 1 && page.events[0].hit_count == 2);
    CHECK(page.events[0].revision == 1 && page.events[0].species_id == 7);
    CHECK(page.events[0].started_at_utc == 1000 && page.events[0].ended_at_utc == 1060);
    CHECK(page.events[1].event_seq == 2);
    CHECK(page.has_more && page.next_cursor == 4);

    // Repeated page read is stable: same cursor, same events (client dedupes).
    const auto repeated = log.read_page(begin, 2);
    CHECK(repeated.status == chirp::LogPageStatus::Ok && repeated.next_cursor == 4);
    CHECK(repeated.events[1].event_seq == page.events[1].event_seq);
    const auto tail = log.read_page({log.generation(), page.next_cursor}, 2);
    CHECK(tail.events.size() == 2 && !tail.has_more);
    CHECK(tail.events[1].time_valid == false);
    const auto drained = log.read_page({log.generation(), tail.next_cursor}, 2);
    CHECK(drained.status == chirp::LogPageStatus::Ok && drained.events.empty() && !drained.has_more);

    // Checkpoint + "reboot": the next instance resumes seq numbers. Unconfirmed
    // windows start a new event after restart (monotonic distance is unknown);
    // trusted-time events still merge by wall clock adjacency.
    CHECK(log.checkpoint());
    chirp::DetectionLog rebooted(storage, store, limits);
    CHECK(rebooted.generation() == log.generation());
    store.fail_next_read = true;
    chirp::DetectionLog unreadable(storage, store, limits);
    CHECK(unreadable.read_page(begin, 2).status == chirp::LogPageStatus::TemporarilyUnavailable);
    CHECK(!unreadable.checkpoint());
    CHECK(rebooted.add_hit(9, 1600, false, 1600));
    CHECK(rebooted.last_seq() == log.last_seq() + 1);
    const auto history = rebooted.read_page(begin, 2);
    CHECK(history.events.size() == 2 && history.events[0].event_seq == 1);
    const auto merged_page = rebooted.read_page({rebooted.generation(), 5}, 2);
    CHECK(merged_page.events.size() == 2);
    CHECK(merged_page.events[0].event_seq == 4 && merged_page.events[0].hit_count == 1);
    CHECK(merged_page.events[0].revision == 0 && !merged_page.events[0].time_valid);
    CHECK(merged_page.events[1].event_seq == 5 && merged_page.events[1].hit_count == 1);

    // Trusted-time chain survives a reboot through the wall-clock window.
    chirp::MemoryEventStorage trusted_storage;
    chirp::MemoryConfigStore trusted_store;
    chirp::DetectionLogLimits trusted_limits;
    trusted_limits.merge_window_seconds = 120;
    chirp::DetectionLog first_boot(trusted_storage, trusted_store, trusted_limits);
    CHECK(first_boot.add_hit(3, 10000, true, 10000));
    CHECK(first_boot.checkpoint());
    chirp::DetectionLog second_boot(trusted_storage, trusted_store, trusted_limits);
    CHECK(second_boot.add_hit(3, 10100, true, 50));  // fresh monotonic timeline
    const auto page2 = second_boot.read_page({second_boot.generation(), 1}, 2);
    CHECK(page2.events.size() == 1 && page2.events[0].event_seq == 1);
    CHECK(page2.events[0].hit_count == 2 && page2.events[0].revision == 1);
    CHECK(page2.events[0].ended_at_utc == 10100);

    // Eviction: tiny caps force the cursor to expire with a new boundary.
    chirp::DetectionLogLimits tiny;
    tiny.max_events = 2;
    tiny.merge_window_seconds = 120;
    chirp::MemoryEventStorage small_storage;
    chirp::DetectionLog small_log(small_storage, store, tiny);
    CHECK(small_log.add_hit(1, 10, true, 10));
    CHECK(small_log.add_hit(2, 20, true, 20));
    const chirp::LogCursor stale{small_log.generation(), 1};
    CHECK(small_log.add_hit(3, 30, true, 30));
    const auto expired = small_log.read_page(stale, 2);
    CHECK(expired.status == chirp::LogPageStatus::CursorExpired);
    CHECK(expired.next_cursor == small_log.min_seq());
    const auto recovered = small_log.read_page({small_log.generation(), expired.next_cursor}, 2);
    CHECK(recovered.status == chirp::LogPageStatus::Ok && recovered.events.size() == 2);
    CHECK(recovered.events[0].species_id == 2 && recovered.events[1].species_id == 3);

    // Factory reset: new generation, old cursor rejected, sequence restarts.
    CHECK(small_log.reset_generation());
    const auto new_generation = small_log.generation();
    CHECK(small_log.retained() == 0);
    const auto reset_page = small_log.read_page(stale, 2);
    CHECK(reset_page.status == chirp::LogPageStatus::GenerationReset);
    CHECK(reset_page.next_cursor == 1);
    CHECK(small_log.add_hit(4, 40, true, 40));
    CHECK(small_log.read_page({new_generation, 1}, 2).events[0].event_seq == 1);

    // Storage faults: a dropped hit leaves no partial record and the log stays usable.
    chirp::MemoryEventStorage flaky;
    chirp::MemoryConfigStore clean_store;
    chirp::DetectionLog flaky_log(flaky, clean_store, limits);
    flaky.fail_next_append = true;
    CHECK(!flaky_log.add_hit(5, 100, true, 100));
    CHECK(flaky.count() == 0);
    CHECK(flaky_log.add_hit(5, 100, true, 100));
    flaky.fail_next_read = true;
    CHECK(flaky_log.read_page({flaky_log.generation(), 1}, 2).status ==
          chirp::LogPageStatus::TemporarilyUnavailable);
    CHECK(flaky_log.read_page({flaky_log.generation(), 1}, 2).events.size() == 1);
    flaky.fail_next_read = true;
    flaky.fail_next_append = false;
    const auto before = flaky_log.last_seq();
    CHECK(flaky_log.add_hit(6, 200, true, 200));  // unaffected by earlier read fault
    CHECK(flaky_log.last_seq() == before + 1);
}

void detection_log_recovery() {
    // Byte-cap eviction path (review P3-6a): records are 60 bytes, so a 120 B
    // cap holds two records and evicts the oldest on the third hit.
    chirp::MemoryEventStorage storage;
    chirp::MemoryConfigStore store;
    chirp::DetectionLogLimits limits;
    limits.max_events = 4096;
    limits.max_bytes = 120;
    chirp::DetectionLog log(storage, store, limits);
    CHECK(log.add_hit(1, 10, true, 10));
    CHECK(log.add_hit(2, 20, true, 20));
    CHECK(log.retained() == 2);
    const chirp::LogCursor stale{log.generation(), 1};
    CHECK(log.add_hit(3, 30, true, 30));  // 180 B > cap: oldest evicted
    CHECK(log.retained() == 2 && log.min_seq() == 2);
    const auto expired = log.read_page(stale, 4);
    CHECK(expired.status == chirp::LogPageStatus::CursorExpired);
    CHECK(expired.next_cursor == 2);

    // Lost checkpoint + intact records: rebuild from the records, open a new
    // generation, never wipe history (review P2-1).
    chirp::MemoryEventStorage rebuild_storage;
    chirp::MemoryConfigStore rebuild_store;
    chirp::DetectionLogLimits rebuild_limits;
    rebuild_limits.merge_window_seconds = 120;
    chirp::DetectionLog first(rebuild_storage, rebuild_store, rebuild_limits);
    CHECK(first.add_hit(5, 100, true, 100));
    CHECK(first.add_hit(6, 900, true, 900));
    const auto generation_before = first.generation();
    const chirp::LogCursor client_cursor{generation_before, 2};
    rebuild_store.remove(chirp::kRecLogState);  // model a torn/lost checkpoint

    chirp::DetectionLog second(rebuild_storage, rebuild_store, rebuild_limits);
    CHECK(second.generation() == generation_before + 1);  // never silently reused
    CHECK(second.retained() == 2);                        // history survived
    CHECK(second.last_seq() == 2);
    const auto reset_page = second.read_page(client_cursor, 4);
    CHECK(reset_page.status == chirp::LogPageStatus::GenerationReset);  // explicit, not silent
    CHECK(reset_page.next_cursor == 1);
    const auto fresh = second.read_page({second.generation(), 1}, 4);
    CHECK(fresh.status == chirp::LogPageStatus::Ok && fresh.events.size() == 2);
    CHECK(fresh.events[0].event_seq == 1 && fresh.events[1].event_seq == 2);
    CHECK(second.add_hit(5, 500, true, 500));
    CHECK(second.last_seq() == 3);

    // State-write failure right after a hit: the record stays readable for
    // this boot and the sequence is never reused (review P3-1/P3-6b).
    chirp::MemoryEventStorage flaky_storage;
    chirp::MemoryConfigStore flaky_store;
    chirp::DetectionLog flaky(flaky_storage, flaky_store, rebuild_limits);
    CHECK(flaky.add_hit(7, 10, true, 10));
    flaky_store.fail_next_write = true;
    CHECK(!flaky.add_hit(8, 20, true, 20));  // append ok, checkpoint write failed
    CHECK(flaky.retained() == 2 && flaky.last_seq() == 2);
    CHECK(flaky.read_page({flaky.generation(), 1}, 4).events.size() == 2);
    // Next boot rebuilds from records (checkpoint lagging by one) and opens
    // a new generation instead of clearing.
    chirp::DetectionLog after(flaky_storage, flaky_store, rebuild_limits);
    CHECK(after.generation() == flaky.generation() + 1);
    CHECK(after.retained() == 2 && after.last_seq() == 2);
}
void sync_legacy_event_after_upgrade() {
    chirp::MemoryEventStorage storage;
    chirp::MemoryConfigStore store;

    // A v1 snapshot already synced under (generation 3, event ID 1).
    std::uint8_t old_event[44]{};
    chirp::put_u64(old_event, 1);
    chirp::put_u64(old_event + 8, 1000);
    chirp::put_u64(old_event + 16, 1000);
    chirp::put_u16(old_event + 24, 7);
    chirp::put_u16(old_event + 26, 1);
    old_event[32] = 1;
    chirp::put_u64(old_event + 36, 3);
    CHECK(storage.append(old_event, sizeof(old_event)));

    std::uint8_t old_state[25] = {1};
    chirp::put_u64(old_state + 1, 3);
    chirp::put_u64(old_state + 9, 1);
    chirp::put_u64(old_state + 17, 1);
    std::uint8_t raw[sizeof(old_state) + chirp::kConfigRecordOverhead];
    CHECK(chirp::encode_record(old_state, sizeof(old_state), raw, sizeof(raw)) == sizeof(raw));
    CHECK(store.write(chirp::kRecLogState, raw, sizeof(raw)));

    chirp::DetectionLog upgraded(storage, store);
    CHECK(upgraded.generation() == 3);
    CHECK(upgraded.add_hit(7, 1001, true, 1000));
    CHECK(storage.bytes() == 60);

    chirp::DetectionLog after(storage, store);
    const auto page = after.read_page({3, 2}, 1);
    CHECK(page.events.size() == 1 && page.events[0].event_seq == 1);
    CHECK(page.events[0].revision == 1 && page.events[0].hit_count == 2);
    CHECK(page.next_cursor == 3);
}

void sync_renewed_event_after_reboot() {
    chirp::MemoryEventStorage storage;
    chirp::MemoryConfigStore store;
    chirp::DetectionLog log(storage, store);
    CHECK(log.add_hit(7, 1000, true, 1000));
    const auto synced = log.read_page({log.generation(), 1}, 1);
    CHECK(synced.events.size() == 1 && synced.next_cursor == 2);

    CHECK(log.add_hit(8, 1001, true, 2000));
    CHECK(log.add_hit(7, 1002, true, 3000));
    // The revision is durable even though the checkpoint was not rewritten.
    chirp::DetectionLog after(storage, store);
    CHECK(after.generation() == log.generation());
    const auto other = after.read_page({after.generation(), synced.next_cursor}, 1);
    CHECK(other.has_more && other.events.size() == 1 && other.events[0].species_id == 8);
    const auto renewed = after.read_page({after.generation(), other.next_cursor}, 1);
    CHECK(!renewed.has_more && renewed.events.size() == 1);
    CHECK(renewed.events[0].event_seq == synced.events[0].event_seq);
    CHECK(renewed.events[0].revision == 1 && renewed.events[0].hit_count == 2);
    CHECK(renewed.next_cursor == 4);
    CHECK(after.read_page({after.generation(), renewed.next_cursor}, 1).events.empty());
}
}  // namespace

int main() {
    detection_log_module();
    detection_log_recovery();
    sync_legacy_event_after_upgrade();
    sync_renewed_event_after_reboot();
    std::cout << "Log checks passed: " << checks << '\n';
    return 0;
}
