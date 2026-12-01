#include "chirp/hit_log_writer.hpp"
#include "chirp/config_store.hpp"

#include <chrono>
#include <cstdlib>
#include <iostream>
#include <vector>

namespace {
using namespace chirp;
using namespace std::chrono_literals;

#define CHECK(expr) do { if (!(expr)) {                                      \
    std::cerr << "line " << __LINE__ << ": " << #expr << '\n'; std::abort();   \
} } while (false)

class ControlledStore final : public HitLogStore {
public:
    bool append(const HitLogBlock& block) override {
        std::unique_lock<std::mutex> lock(mutex);
        ++attempts;
        wake.notify_all();
        wake.wait(lock, [this] { return !hold; });
        if (reject_writes || attempts == fail_attempt) return false;
        commits.push_back(get_u64(block.bytes.data() + 6));
        wake.notify_all();
        return true;
    }
    bool bounds(HitLogBounds&) override { return false; }
    HitLogPage read(const HitLogRequest&, std::size_t) override { return {}; }
    bool reset_generation() override { return true; }
    bool prune(std::optional<std::uint64_t> now) override {
        std::lock_guard<std::mutex> lock(mutex);
        pruned = now;
        wake.notify_all();
        return true;
    }
    void wait_for_attempt() {
        std::unique_lock<std::mutex> lock(mutex);
        CHECK(wake.wait_for(lock, 5s, [this] { return attempts != 0; }));
    }
    void wait_for_commits(std::size_t count) {
        std::unique_lock<std::mutex> lock(mutex);
        CHECK(wake.wait_for(lock, 5s, [this, count] { return commits.size() == count; }));
    }
    void release() {
        std::lock_guard<std::mutex> lock(mutex);
        hold = false;
        wake.notify_all();
    }
    void wait_for_prune(std::uint64_t expected) {
        std::unique_lock<std::mutex> lock(mutex);
        CHECK(wake.wait_for(lock, 5s, [this, expected] { return pruned == expected; }));
    }

    std::mutex mutex;
    std::condition_variable wake;
    bool hold = false;
    bool reject_writes = false;
    unsigned fail_attempt = 0;
    unsigned attempts = 0;
    std::optional<std::uint64_t> pruned;
    std::vector<std::uint64_t> commits;
};

bool capture(HitLogRecorder& recorder, MonotonicMs when) {
    constexpr SpeciesId species = 17;
    return recorder.capture(&species, 1, {when, when + 1700000000000ULL, 0});
}

void blocked_storage_leaves_capture_live_and_flushes_partial_block() {
    ControlledStore store;
    store.hold = true;
    HitLogRecorder recorder(store);
    HitLogWriter writer(recorder);
    CHECK(capture(recorder, 3000) && recorder.seal());
    writer.service(3000, 1700000003000ULL);
    store.wait_for_attempt();

    // Four blocks can be pending, including the one being committed. The
    // fifth is still held as the active partial block when seal reports full.
    for (MonotonicMs end = 6000; end <= 12000; end += 3000) {
        CHECK(capture(recorder, end) && recorder.seal());
    }
    CHECK(capture(recorder, 15000) && !recorder.seal());
    CHECK(!capture(recorder, 75000));
    store.release();
    CHECK(writer.drain_and_stop());
    CHECK(store.commits == (std::vector<std::uint64_t>{
        1700000003000ULL, 1700000006000ULL, 1700000009000ULL,
        1700000012000ULL, 1700000015000ULL}));
}

void write_retries_keep_order_and_run_retention_when_quiet() {
    ControlledStore store;
    store.fail_attempt = 1;
    HitLogRecorder recorder(store);
    HitLogWriter writer(recorder);
    CHECK(capture(recorder, 3000) && recorder.seal());
    writer.service(3000, 1700000003000ULL);
    // Retry requires no additional calls to service().
    store.wait_for_commits(1);
    // The store reports its commit before the recorder removes the head.
    const auto deadline = std::chrono::steady_clock::now() + 5s;
    while (!recorder.idle()) {
        CHECK(std::chrono::steady_clock::now() < deadline);
        std::this_thread::sleep_for(1ms);
    }
    writer.service(60000, 1700000060000ULL);
    store.wait_for_prune(1700000060000ULL);
    CHECK(writer.drain_and_stop());
    CHECK(writer.stats().write_failures == 1 && store.attempts == 2);
}

void shutdown_reports_a_failed_commit() {
    ControlledStore store;
    store.reject_writes = true;
    HitLogRecorder recorder(store);
    HitLogWriter writer(recorder);
    CHECK(capture(recorder, 3000));
    CHECK(!writer.drain_and_stop());
    CHECK(recorder.pending() && writer.stats().write_failures == 3);
}
}  // namespace

int main() {
    blocked_storage_leaves_capture_live_and_flushes_partial_block();
    write_retries_keep_order_and_run_retention_when_quiet();
    shutdown_reports_a_failed_commit();
    std::cout << "hit log writer tests passed\n";
}
