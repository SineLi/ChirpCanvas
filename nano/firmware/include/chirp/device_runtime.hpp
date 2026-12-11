#pragma once

#include "chirp/hit_log_writer.hpp"
#include "chirp/inference_worker.hpp"
#include "chirp/session.hpp"

#include <condition_variable>
#include <functional>
#include <thread>

namespace chirp {

constexpr std::uint32_t kAudioSampleRate = 32000;
constexpr std::size_t kAudioSamplesPerMs = kAudioSampleRate / 1000;

using ConfirmDetections = std::function<std::size_t(
    const InferenceWindowResult&, std::array<SpeciesId, kSpeciesCount>&)>;

struct RuntimeStats {
    std::uint64_t submitted = 0;
    std::uint64_t skipped_busy = 0;
    std::uint64_t audio_gaps = 0;
    std::uint64_t discarded = 0;
    std::uint64_t inference_errors = 0;
    std::uint64_t processed = 0;
    std::uint64_t accepted_hits = 0;
    std::uint64_t rejected_hits = 0;
    MonotonicMs max_window_latency_ms = 0;
};

// The caller owns one event loop and invokes all methods on its thread.
// Only the already-initialized inference adapter is used on another thread.
// The core, reset and session must refer to the same device and outlive this loop.
class DeviceRuntime {
public:
    DeviceRuntime(DeviceCore& core, FactoryResetService& reset, DeviceSession& session,
                  InferenceWorker& inference, ConfirmDetections confirm, bool require_binding = false);
    ~DeviceRuntime();

    bool start(MonotonicMs now, const std::array<AssetInfo, kSpeciesCount>& assets,
               DeviceNow rtc = {});
    bool stop();

    std::optional<RefreshRequest> poll(MonotonicMs now);
    bool refresh_complete(MonotonicMs now, bool success, const Selection* shown = nullptr);
    Message handle(MonotonicMs now, const Message& request);
    void set_owner(const OwnerId& owner) { session_.set_owner(owner); }
    void disconnect() { session_.clear_owner(); }
    void feed_reset_button(MonotonicMs now, bool pressed);
    bool reset_display_active() const { return !reset_.accepts_new_bindings(); }

    // Feed contiguous Q23 PCM after poll() has reached end_ms. The timestamp
    // describes the trailing edge of the final sample, never the delivery time.
    // Call audio_gap() on a restart, driver overrun, or lost samples.
    // Returns the number of samples admitted to the current capture epoch.
    std::size_t push_audio(const std::int32_t* pcm, std::size_t count, MonotonicMs end_ms);
    void audio_gap();
    RuntimeStats stats() const { return stats_; }
    HitLogWriterStats log_stats() const { return writer_ ? writer_->stats() : HitLogWriterStats{}; }

private:
    enum class Slot { Idle, Queued, Running, Complete };

    bool advance(MonotonicMs now);
    void update_recognition();
    void invalidate_audio();
    void launch_window(MonotonicMs end_ms);
    void inference_loop();
    void collect_result();

    DeviceCore& core_;
    FactoryResetService& reset_;
    DeviceSession& session_;
    InferenceWorker& inference_;
    ConfirmDetections confirm_;
    const std::size_t hop_samples_;
    const bool require_binding_;
    MonotonicMs now_ = 0;
    MonotonicMs capture_since_ = 0;
    MonotonicMs next_reset_attempt_ = 0;
    std::optional<MonotonicMs> last_audio_end_;
    std::uint64_t epoch_ = 0;
    std::uint64_t sequence_ = 0;
    bool capturing_ = false;
    bool started_ = false;
    bool stopped_ = false;
    bool seal_requested_ = false;
    bool logs_flushed_ = true;
    std::unique_ptr<HitLogWriter> writer_;
    RuntimeStats stats_{};
    std::size_t ring_head_ = 0;
    std::size_t until_window_ = kPcmWindowSamples;
    std::array<std::int32_t, kPcmWindowSamples> ring_{};
    std::array<std::int32_t, kPcmWindowSamples> window_{};

    // Only the slot metadata crosses threads. PCM is immutable while the
    // slot is occupied, and the capture thread never waits for inference.
    std::mutex mutex_;
    std::condition_variable available_;
    Slot slot_ = Slot::Idle;
    bool terminate_ = false;
    MonotonicMs window_end_ = 0;
    std::uint64_t window_epoch_ = 0;
    std::uint64_t window_sequence_ = 0;
    InferenceError result_status_ = InferenceError::NotInitialized;
    InferenceWindowResult result_{};
    std::thread worker_;
};

}  // namespace chirp
