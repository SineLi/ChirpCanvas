#include "chirp/device_runtime.hpp"

#include <algorithm>
#include <chrono>
#include <cstdlib>
#include <iostream>
#include <memory>
#include <numeric>
#include <vector>

namespace {
using namespace chirp;
using namespace std::chrono_literals;
constexpr UtcSeconds kUtc = 1700000000;

#define CHECK(expr) do { if (!(expr)) {                                          \
    std::cerr << "line " << __LINE__ << ": " << #expr << '\n'; std::abort();       \
} } while (false)

class ControlledInference final : public InferenceWorker {
public:
    InferenceError init(const InferenceArtifacts&) override { return InferenceError::Ok; }
    bool ready() const noexcept override { return true; }
    void shutdown() noexcept override {}
    InferenceError submit(std::uint64_t seq, MonotonicMs end, const std::int32_t* pcm,
                          InferenceWindowResult& out) override {
        std::unique_lock<std::mutex> lock(mutex_);
        windows_.push_back({seq, end, pcm[0], pcm[kPcmWindowSamples - 1]});
        wake_.notify_all();
        wake_.wait(lock, [this] { return released_ >= windows_.size(); });
        // Check that capture did not alter the data while inference was using it.
        CHECK(windows_.back().first == pcm[0] && windows_.back().last == pcm[kPcmWindowSamples - 1]);
        out.sequence = seq;
        out.submitted_ms = end;
        out.ready_outputs = kModelOutputs;
        return seq == fail_sequence ? InferenceError::RuntimeFailed : InferenceError::Ok;
    }
    struct Window {
        std::uint64_t sequence;
        MonotonicMs end;
        std::int32_t first;
        std::int32_t last;
    };
    Window wait_for(std::size_t n) {
        std::unique_lock<std::mutex> lock(mutex_);
        CHECK(wake_.wait_for(lock, 5s, [this, n] { return windows_.size() >= n; }));
        return windows_[n - 1];
    }
    void release(std::size_t n) {
        std::lock_guard<std::mutex> lock(mutex_);
        released_ = n;
        wake_.notify_all();
    }
    std::uint64_t fail_sequence = 0;
private:
    std::mutex mutex_;
    std::condition_variable wake_;
    std::vector<Window> windows_;
    std::size_t released_ = 0;
};

struct Fixture {
    explicit Fixture(std::uint16_t hop = 3000, UtcSeconds utc = kUtc)
        : core(config, events, {}, {}, nullptr, HitLogFormat{3000, hop}),
          reset(config, core, binding, {10, 1}),
          runtime(std::make_unique<DeviceRuntime>(core, reset, session, inference, confirm)) {
        std::iota(pcm.begin(), pcm.end(), 0);
        CHECK(runtime->start(1000, {}, {utc, TimeValidity::Valid}));
    }

    static std::size_t confirm(const InferenceWindowResult&, std::array<SpeciesId, kSpeciesCount>& ids) {
        ids[0] = 37;
        return 1;
    }

    void feed(std::size_t first, std::size_t count, MonotonicMs end) {
        runtime->poll(end);
        runtime->push_audio(pcm.data() + first, count, end);
    }
    void bind() {
        Message request{1, MsgType::Bind, MsgStatus::Ok, std::vector<std::uint8_t>(kOwnerBytes, 1)};
        CHECK(runtime->handle(1000, request).status == MsgStatus::Ok);
    }
    void sync(MonotonicMs at, UtcSeconds utc) {
        Message request{2, MsgType::SyncTime, MsgStatus::Ok, std::vector<std::uint8_t>(8)};
        put_u64(request.body.data(), static_cast<std::uint64_t>(utc));
        CHECK(runtime->handle(at, request).status == MsgStatus::Ok);
    }
    void set_plan(MonotonicMs at, const RecognitionPlan& plan) {
        Message request{3, MsgType::SetPlan, MsgStatus::Ok, {}};
        CHECK(encode_plan(plan, request.body));
        CHECK(runtime->handle(at, request).status == MsgStatus::Ok);
    }
    void settle(std::size_t n, MonotonicMs report_at) {
        inference.release(n);
        const auto until = std::chrono::steady_clock::now() + 5s;
        while (true) {
            runtime->poll(report_at);
            const auto stats = runtime->stats();
            if (stats.processed + stats.discarded + stats.inference_errors >= n) return;
            CHECK(std::chrono::steady_clock::now() < until);
            std::this_thread::sleep_for(1ms);
        }
    }

    MemoryConfigStore config;
    MemoryEventStorage events;
    DeviceCore core;
    BindingService binding{config};
    FactoryResetService reset;
    DeviceSession session{binding, core, reset, "Frame", "test"};
    ControlledInference inference;
    std::unique_ptr<DeviceRuntime> runtime;
    std::vector<std::int32_t> pcm = std::vector<std::int32_t>(kPcmWindowSamples * 3);
};

void overlap_keeps_capture_running_during_inference() {
    Fixture f(1000);
    f.feed(0, 96000, 4000);
    const auto first = f.inference.wait_for(1);
    CHECK(first.sequence == 1 && first.end == 4000 && first.first == 0 && first.last == 95999);
    f.feed(96000, 32000, 5000);
    CHECK(f.runtime->stats().skipped_busy == 1);
    f.settle(1, 5200);

    f.feed(128000, 32000, 6000);
    const auto second = f.inference.wait_for(2);
    CHECK(second.sequence == 3 && second.end == 6000 && second.first == 64000 && second.last == 159999);
    f.settle(2, 8100);

    const auto page = f.core.log().read_page({f.core.log().generation(), 1}, 10);
    CHECK(page.events.size() == 1);
    CHECK(page.events[0].hit_count == 2 && page.events[0].ended_at_utc == kUtc + 5);
    CHECK(f.runtime->stats().max_window_latency_ms == 2100);
}

void time_sync_discards_old_work_and_trims_old_samples() {
    Fixture f;
    f.bind();
    f.feed(0, 96000, 4000);
    f.inference.wait_for(1);
    f.sync(4250, kUtc - 1000);
    f.settle(1, 4260);
    CHECK(f.runtime->stats().discarded == 1 && f.core.log().retained() == 0);

    f.feed(96000, 40000, 5250); // 250 ms in this period belong to the previous clock.
    f.feed(136000, 64000, 7250);
    const auto window = f.inference.wait_for(2);
    CHECK(window.first == 104000 && window.last == 199999 && window.end == 7250);
    f.settle(2, 7650);
    const auto page = f.core.log().read_page({f.core.log().generation(), 1}, 10);
    CHECK(page.events.size() == 1 && page.events[0].started_at_utc == kUtc - 997);
    CHECK(f.core.time().utc_ms_at(7317) == (kUtc - 997) * 1000ULL + 67);
    CHECK(!f.core.time().utc_ms_at(4249));
}

void pause_and_reset_keep_old_hits_out() {
    Fixture f;
    f.bind();
    f.feed(0, 96000, 4000);
    f.inference.wait_for(1);
    RecognitionPlan plan;
    plan.enabled = false;
    f.set_plan(4050, plan);
    f.settle(1, 4060);
    CHECK(f.runtime->stats().discarded == 1 && f.core.log().retained() == 0);

    plan.enabled = true;
    f.set_plan(5000, plan);
    f.feed(0, 96000, 8000);
    f.inference.wait_for(2);
    f.runtime->feed_reset_button(8050, true);
    f.runtime->feed_reset_button(8051, true);
    f.runtime->feed_reset_button(8061, true);
    f.settle(2, 8062);
    CHECK(f.runtime->stats().discarded == 2 && f.core.log().retained() == 0);
    CHECK(!f.binding.bound());
    CHECK(f.core.log().generation() != 1);
    CHECK(f.core.plan().read()->enabled);

    f.runtime->disconnect();
    f.feed(0, 96000, 11062);
    f.inference.wait_for(3);
    f.settle(3, 11100);
    CHECK(f.core.log().retained() == 1);
}

void gap_discards_a_partial_window() {
    Fixture f;
    f.feed(0, 48000, 2500);
    f.runtime->audio_gap();
    f.feed(48000, 48000, 4000);
    CHECK(f.runtime->stats().submitted == 0);
    f.feed(96000, 48000, 5500);
    const auto window = f.inference.wait_for(1);
    CHECK(window.first == 48000 && window.end == 5500);
    f.settle(1, 5600);
    CHECK(f.runtime->stats().audio_gaps == 1);
}

void a_stalled_loop_does_not_keep_windows_across_a_scheduled_pause() {
    constexpr UtcSeconds midnight = kUtc - (kUtc + 8 * 3600) % 86400;
    Fixture f(3000, midnight);
    f.bind();
    RecognitionPlan plan;
    plan.segment_count = 1;
    plan.segments[0] = {1, 2};
    f.set_plan(1000, plan);
    f.feed(0, 96000, 4000);
    f.inference.wait_for(1);
    f.settle(1, 122000);
    CHECK(f.runtime->stats().discarded == 1);
    f.feed(0, 96000, 122000);
    CHECK(f.runtime->stats().submitted == 1);
    f.feed(96000, 96000, 125000);
    CHECK(f.inference.wait_for(2).first == 96000);
    f.settle(2, 125100);
    CHECK(f.runtime->stats().accepted_hits == 1);
}

void inference_failure_reports_unavailable_and_a_success_recovers() {
    Fixture f;
    f.inference.fail_sequence = 1;
    f.feed(0, 96000, 4000);
    f.inference.wait_for(1);
    f.settle(1, 4200);
    CHECK(f.core.recognition_state() == RecognitionState::Unavailable);
    f.feed(96000, 96000, 7000);
    f.inference.wait_for(2);
    f.settle(2, 7200);
    CHECK(f.core.recognition_state() == RecognitionState::Running);
    CHECK(f.runtime->stats().inference_errors == 1 && f.runtime->stats().accepted_hits == 1);
}
}  // namespace

int main() {
    overlap_keeps_capture_running_during_inference();
    time_sync_discards_old_work_and_trims_old_samples();
    pause_and_reset_keep_old_hits_out();
    gap_discards_a_partial_window();
    a_stalled_loop_does_not_keep_windows_across_a_scheduled_pause();
    inference_failure_reports_unavailable_and_a_success_recovers();
    std::cout << "runtime tests passed\n";
}
