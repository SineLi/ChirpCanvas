#include "chirp/session.hpp"
#include "chirp/sqlite_hit_log.hpp"

#include <array>
#include <cstdio>
#include <cstdlib>
#include <string>

using namespace chirp;

namespace {

constexpr std::uint64_t kEpoch = 1767225600000ULL;

void check(bool result, const char* name) {
    if (result) return;
    std::fprintf(stderr, "FAIL: %s\n", name);
    std::exit(1);
}

void drain(HitLogRecorder& log) {
    while (log.pending()) check(log.write_one(), "persist queued block");
}

void golden_and_reopen(const std::string& path) {
    constexpr std::array<std::uint8_t, 34> expected{
        1, 1, 1, 0, 0, 0, 0, 0xa8, 0xda, 0x76, 0x9b, 1, 0, 0,
        0xb8, 0x0b, 0xb8, 0x0b, 1, 0, 2, 0, 3, 0, 2, 0,
        0, 2, 7, 42, 0xb8, 0x17, 1, 42,
    };
    const SpeciesId first[] = {42, 7, 42};
    const SpeciesId second[] = {42};
    {
        SqliteHitLogStore store({});
        check(store.open(path.c_str()), "open new log");
        HitLogRecorder log(store);
        HitLogBounds bounds;
        check(log.capture(nullptr, 0, {0, 0, 1}), "skip empty window");
        check(log.seal() && !log.pending(), "skip empty block");
        const HitLogFormat format{3000, 3000, 1, 2, 3};
        check(log.capture(first, 3, {1000, kEpoch, 1}, format), "first window");
        check(log.capture(second, 1, {4000, kEpoch + 3000, 1}, format), "second window");
        check(log.close_due_block(60999) && !log.pending(), "wait for duration");
        check(log.close_due_block(61000) && log.pending(), "seal at duration");
        check(store.bounds(bounds) && bounds.newest == 0, "pending block invisible");
        drain(log);
        const auto page = store.read({1, 1, 1, false}, 100);
        check(page.status == HitLogReadStatus::Ok && page.next == 0 && page.blocks.size() == 1,
              "first full block");
        check(page.blocks.front() == std::vector<std::uint8_t>(expected.begin(), expected.end()),
              "shared golden vector except store-assigned sequence");
    }
    SqliteHitLogStore store({});
    check(store.open(path.c_str()), "reopen existing log");
    HitLogRecorder log(store);
    check(log.capture(second, 1, {1, std::nullopt, 0}, {3000, 1000, 1, 2, 3}) && log.seal(),
          "new unknown-UTC block after reboot");
    drain(log);
    const auto newest = store.read({1, 2, 1, true}, 32);
    check(newest.status == HitLogReadStatus::Ok && newest.next == 1 && newest.blocks.size() == 1 &&
          newest.blocks.front()[1] == 0 && get_u32(newest.blocks.front().data() + 2) == 2 &&
          get_u16(newest.blocks.front().data() + 16) == 1000, "descending budget and persistent sequence");
    const auto retry = store.read({1, 2, 1, true}, 32);
    check(retry.blocks == newest.blocks && retry.next == newest.next, "idempotent retry");
}

void add_one(HitLogRecorder& log, MonotonicMs time, std::optional<std::uint64_t> utc) {
    const SpeciesId ids[] = {42};
    check(log.capture(ids, 1, {time, utc, 1}), "capture retention window");
    check(log.seal(), "seal retention window");
    drain(log);
}

void retention(const std::string& path) {
    SqliteHitLogStore store({1000, 3 * 29});
    check(store.open(path.c_str()), "open retention store");
    HitLogRecorder log(store);
    add_one(log, 1, std::nullopt);
    add_one(log, 2, kEpoch + 2000);
    add_one(log, 3, kEpoch);
    check(store.prune(kEpoch + 2500), "prune with clock rollback and unknown UTC");
    HitLogBounds bounds;
    check(store.bounds(bounds) && bounds.oldest == 1 && bounds.newest == 3, "no holes after UTC prune");
    add_one(log, 4, kEpoch + 2500);
    check(store.bounds(bounds) && bounds.oldest == 2 && bounds.newest == 4,
          "byte quota evicts oldest unknown-UTC block");
    auto page = store.read({1, 4, 1, true}, 100);
    check(page.status == HitLogReadStatus::Ok && page.next == 0 && page.blocks.size() == 3 &&
          get_u32(page.blocks.back().data() + 2) == 2, "descending clamps history");
    check(store.read({1, 1, 4, false}, 100).status == HitLogReadStatus::Expired, "expired cursor");
    check(store.prune(kEpoch + 4000), "evict whole expired prefix");
    check(store.bounds(bounds) && bounds.oldest == 0 && bounds.newest == 0, "empty after oldest-end trim");
    add_one(log, 5, kEpoch + 4100);
    check(store.bounds(bounds) && bounds.oldest == 5 && bounds.newest == 5, "no reuse after full eviction");
}

void delayed_blocks_do_not_advance_retention(const std::string& path) {
    SqliteHitLogStore store({1000, 0});
    check(store.open(path.c_str()), "open store for delayed blocks");
    HitLogRecorder log(store);
    add_one(log, 1, kEpoch);
    // A block enqueued before a backward sync arrives afterwards.
    add_one(log, 2, kEpoch + 86400000);
    check(store.prune(kEpoch + 500), "prune by the current clock");
    HitLogBounds bounds;
    check(store.bounds(bounds) && bounds.oldest == 1 && bounds.newest == 2,
          "old UTC anchor cannot advance retention during append");
    check(store.prune(kEpoch + 1500), "expire the oldest block by trusted time");
    check(store.bounds(bounds) && bounds.oldest == 2 && bounds.newest == 2,
          "a current trusted UTC can still expire an old block");
}

void split_on_size_clock_and_format(const std::string& path) {
    SqliteHitLogStore store({});
    check(store.open(path.c_str()), "open split store");
    HitLogRecorder log(store);
    std::array<SpeciesId, kSpeciesCount> ids{};
    for (std::size_t i = 0; i < ids.size(); ++i) ids[i] = static_cast<SpeciesId>(i);
    const HitLogFormat overlap{3000, 1000, 1, 1, 1};
    check(log.capture(ids.data(), ids.size(), {1000, kEpoch, 1}, overlap), "dense 1");
    check(log.capture(ids.data(), ids.size(), {2000, kEpoch + 1000, 1}, overlap), "dense 2");
    check(log.capture(ids.data(), ids.size(), {3000, kEpoch + 2000, 1}, overlap), "dense 3 splits");
    check(log.capture(ids.data(), 1, {4000, kEpoch - 1000, 2}, overlap), "clock anchor splits");
    check(log.capture(ids.data(), 1, {5000, kEpoch, 2}), "hop change splits");
    check(log.seal(), "seal final hop");
    drain(log);
    auto page = store.read({1, 1, 4, false}, 768 + 3);
    check(page.status == HitLogReadStatus::Ok && page.next == 2 && page.blocks.size() == 1 &&
          get_u16(page.blocks.front().data() + 24) == 2, "first block includes two dense windows");
    page = store.read({1, 4, 2, true}, 768);
    check(page.status == HitLogReadStatus::Ok && page.next == 0 && page.blocks.size() == 3 &&
          get_u16(page.blocks[0].data() + 16) == 3000 &&
          get_u64(page.blocks[1].data() + 6) == kEpoch - 1000 &&
          get_u64(page.blocks[2].data() + 6) == kEpoch + 2000, "split UTC anchors and hop");
}

void device_sync_and_reset(const std::string& path) {
    SqliteHitLogStore store({});
    check(store.open(path.c_str()), "open device log");
    HitLogRecorder recorder(store);
    MemoryConfigStore config;
    MemoryEventStorage summaries;
    DeviceCore core(config, summaries, {}, {}, &recorder);
    BindingService binding(config);
    FactoryResetService reset(config, core, binding, {2, 1});
    DeviceSession session(binding, core, reset, "ChirpCanvas", "0.1");
    core.boot(0, {});
    check(core.sync_time(1767225600) && core.set_inference_ready(true), "ready recognition");
    const SpeciesId ids[] = {42};
    check(core.on_window_confirmed(ids, 1, 1, 1767225600, true, 1), "device captures confirmed window");
    check(core.set_inference_ready(false), "seal on stop");
    drain(recorder);

    const Message get_bounds{7, MsgType::GetHitLogBounds, MsgStatus::Ok, {}};
    check(session.handle(get_bounds).status == MsgStatus::Unauthorized, "bounds requires authorization");
    auto info = session.handle({0, MsgType::GetDeviceInfo, MsgStatus::Ok, {}});
    DeviceInfoBody decoded;
    check(info.status == MsgStatus::Ok && decode_device_info(info.body.data(), info.body.size(), decoded) &&
          decoded.protocol_version == 2 && (decoded.capabilities & 4), "advertise V2 hit logs");
    OwnerId owner{};
    owner.fill(7);
    check(binding.bind(owner) == BindResult::Ok, "bind owner");
    session.set_owner(owner);
    auto bounds = session.handle(get_bounds);
    const std::vector<std::uint8_t> expected{9, 1, 0, 0, 0, 0, 0, 0, 0, 16, 1, 24, 1};
    check(bounds.request_id == 7 && bounds.status == MsgStatus::Ok && bounds.body == expected,
          "Protobuf bounds match the App fields");
    const Message request{8, MsgType::ReadHitLogPage, MsgStatus::Ok, expected};
    auto page = session.handle(request);
    check(page.request_id == 8 && page.status == MsgStatus::Ok &&
          page.body.size() == 44 && page.body[13] == 42 && page.body[14] == 29, "complete V2 page");
    check(!reset.feed_button(10, true) && !reset.feed_button(11, true) && reset.feed_button(13, true),
          "factory reset press");
    check(session.handle(request).status == MsgStatus::ResetPending, "pending reset blocks old session");
    check(reset.run_pending_reset(13), "durable reset");
    HitLogBounds cleared;
    check(store.bounds(cleared) && cleared.generation == 2 && !cleared.oldest && !cleared.newest,
          "new empty generation");
    check(session.handle(request).status == MsgStatus::Unauthorized, "old session lost its binding");
    owner.fill(8);
    check(binding.bind(owner) == BindResult::Ok, "rebind a new owner after reset");
    session.set_owner(owner);
    check(session.handle(request).status == MsgStatus::LogReset, "new owner cannot read the old page");
    check(store.read({1, 1, 1, false}, 100).status == HitLogReadStatus::Reset, "old generation invalidated");
}

}  // namespace

int main(int argc, char** argv) {
    check(argc == 2, "provide a scratch database path prefix");
    const std::string prefix(argv[1]);
    for (const auto* suffix : {".golden.db", ".retention.db", ".delayed.db", ".split.db", ".session.db"}) {
        std::remove((prefix + suffix).c_str());
    }
    golden_and_reopen(prefix + ".golden.db");
    retention(prefix + ".retention.db");
    delayed_blocks_do_not_advance_retention(prefix + ".delayed.db");
    split_on_size_clock_and_format(prefix + ".split.db");
    device_sync_and_reset(prefix + ".session.db");
    std::puts("Hit-log encoding, SQLite recovery and retention, V2 paging and factory reset passed");
}
