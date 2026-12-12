#include "chirp/device_runtime.hpp"

#include <algorithm>
#include <utility>

namespace chirp {
namespace {
constexpr MonotonicMs kResetRetryMs = 1000;
constexpr MonotonicMs kPlanMinuteMs = 60000;

bool changes_capture_epoch(MsgType type) {
    return type == MsgType::SyncTime || type == MsgType::SetPlan || type == MsgType::SetTimezone;
}
}  // namespace

DeviceRuntime::DeviceRuntime(DeviceCore& core, FactoryResetService& reset, DeviceSession& session,
                             InferenceWorker& inference, ConfirmDetections confirm, bool require_binding)
    : core_(core), reset_(reset), session_(session), inference_(inference),
      confirm_(std::move(confirm)), hop_samples_(core.hit_log_format().hop_ms * kAudioSamplesPerMs),
      require_binding_(require_binding) {}

DeviceRuntime::~DeviceRuntime() { stop(); }

bool DeviceRuntime::start(MonotonicMs now, const std::array<AssetInfo, kSpeciesCount>& assets,
                          DeviceNow rtc) {
    if (started_ || stopped_ || core_.hit_log_format().window_ms != 3000 ||
        (hop_samples_ != kAudioSampleRate && hop_samples_ != kPcmWindowSamples)) return false;
    now_ = now;
    core_.boot(now, assets, rtc);
    if (core_.hit_log()) {
        writer_ = std::make_unique<HitLogWriter>(*core_.hit_log());
        writer_->invalidate_prune(now);
    }
    const bool ready = inference_.ready() && static_cast<bool>(confirm_);
    if (ready) worker_ = std::thread(&DeviceRuntime::inference_loop, this);
    core_.set_inference_ready(ready);
    started_ = true;
    update_recognition();
    return true;
}

bool DeviceRuntime::stop() {
    if (!started_ || stopped_) return logs_flushed_;
    stopped_ = true;
    invalidate_audio();
    {
        std::lock_guard<std::mutex> lock(mutex_);
        terminate_ = true;
    }
    available_.notify_one();
    if (worker_.joinable()) worker_.join();
    core_.set_inference_ready(false);
    if (writer_) logs_flushed_ = writer_->drain_and_stop();
    return logs_flushed_;
}

bool DeviceRuntime::advance(MonotonicMs now) {
    if (!started_ || stopped_ || now < now_) return false;
    const auto elapsed = now - now_;
    now_ = now;
    // A stalled loop can miss a whole minute-wide pause and see Running
    // both before and after it. Rebuild the window after such a stall.
    if (elapsed >= kPlanMinuteMs) invalidate_audio();
    core_.time().advance_to(now);
    update_recognition();
    return true;
}

void DeviceRuntime::update_recognition() {
    const bool allowed = worker_.joinable() && reset_.accepts_new_bindings() &&
                         (!require_binding_ || session_.bound()) &&
                         core_.recognition_plan_state() == RecognitionState::Running;
    if (allowed == capturing_) return;
    capturing_ = allowed;
    invalidate_audio();
}

void DeviceRuntime::invalidate_audio() {
    ++epoch_;
    ring_head_ = 0;
    until_window_ = kPcmWindowSamples;
    capture_since_ = now_;
    last_audio_end_.reset();
}

void DeviceRuntime::audio_gap() {
    ++stats_.audio_gaps;
    invalidate_audio();
}

std::optional<RefreshRequest> DeviceRuntime::poll(MonotonicMs now) {
    if (!advance(now)) return std::nullopt;
    if (reset_.reset_pending() && now >= next_reset_attempt_) {
        next_reset_attempt_ = now + kResetRetryMs;
        reset_.run_pending_reset(now);
        if (!reset_display_active()) core_.request_display_update();
        update_recognition();
    }
    if (seal_requested_) seal_requested_ = !core_.hit_log()->seal();
    collect_result();
    const auto refresh = core_.tick(now);
    if (writer_) writer_->service(now, core_.time().utc_ms_at(now));
    return refresh;
}

bool DeviceRuntime::refresh_complete(MonotonicMs now, bool success, const Selection* shown) {
    return advance(now) && core_.refresh_complete(now, success, shown);
}

Message DeviceRuntime::handle(MonotonicMs now, const Message& request) {
    if (!advance(now)) return {request.request_id, request.type, MsgStatus::BadRequest, {}};
    if (writer_ && request.type == MsgType::SyncTime) writer_->cancel_prune();
    auto response = session_.handle(request);
    if (response.status == MsgStatus::Ok && changes_capture_epoch(request.type)) {
        invalidate_audio();
        if (request.type == MsgType::SyncTime && core_.hit_log()) {
            seal_requested_ = !core_.hit_log()->seal();
            writer_->invalidate_prune(now);
        }
    }
    update_recognition();
    return response;
}

void DeviceRuntime::feed_reset_button(MonotonicMs now, bool pressed) {
    if (!advance(now) || !reset_.feed_button(now, pressed)) return;
    next_reset_attempt_ = now;
    core_.request_display_update();
    if (writer_) writer_->invalidate_prune(now);
    session_.clear_owner();
    update_recognition();
}

std::size_t DeviceRuntime::push_audio(const std::int32_t* pcm, std::size_t count, MonotonicMs end_ms) {
    if (!capturing_ || stopped_ || !pcm || end_ms > now_ || end_ms < capture_since_) return 0;
    if (last_audio_end_ && end_ms < *last_audio_end_) return 0;
    last_audio_end_ = end_ms;

    // A driver period can straddle a resume or sync. Only keep the tail
    // acquired in the new epoch. Use integer milliseconds for wire stamps.
    const auto epoch_ms = end_ms - capture_since_;
    if (epoch_ms <= count / kAudioSamplesPerMs) {
        const auto valid = static_cast<std::size_t>(epoch_ms) * kAudioSamplesPerMs;
        pcm += count - valid;
        count = valid;
    }
    const auto admitted = count;
    while (count != 0) {
        const auto copied = std::min({count, until_window_, ring_.size() - ring_head_});
        std::copy_n(pcm, copied, ring_.data() + ring_head_);
        pcm += copied;
        count -= copied;
        ring_head_ = (ring_head_ + copied) % ring_.size();
        until_window_ -= copied;
        if (until_window_ != 0) continue;
        launch_window(end_ms - count / kAudioSamplesPerMs);
        until_window_ = hop_samples_;
    }
    return admitted;
}

void DeviceRuntime::launch_window(MonotonicMs end_ms) {
    ++sequence_;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (slot_ != Slot::Idle) {
            ++stats_.skipped_busy;
            return;
        }
        const auto tail = ring_.size() - ring_head_;
        std::copy_n(ring_.data() + ring_head_, tail, window_.data());
        std::copy_n(ring_.data(), ring_head_, window_.data() + tail);
        window_end_ = end_ms;
        window_epoch_ = epoch_;
        window_sequence_ = sequence_;
        slot_ = Slot::Queued;
    }
    ++stats_.submitted;
    available_.notify_one();
}

void DeviceRuntime::inference_loop() {
    std::unique_lock<std::mutex> lock(mutex_);
    while (true) {
        available_.wait(lock, [this] { return terminate_ || slot_ == Slot::Queued; });
        if (terminate_) return;
        slot_ = Slot::Running;
        lock.unlock();
        const auto status = inference_.submit(window_sequence_, window_end_, window_.data(), result_);
        lock.lock();
        result_status_ = status;
        slot_ = Slot::Complete;
    }
}

void DeviceRuntime::collect_result() {
    // Keep the critical section independent of policy and storage latency.
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (slot_ != Slot::Complete) return;
        slot_ = Slot::Idle;
    }
    if (!capturing_ || window_epoch_ != epoch_) {
        ++stats_.discarded;
        return;
    }
    if (result_status_ != InferenceError::Ok || result_.ready_outputs != kModelOutputs ||
        result_.sequence != window_sequence_ || result_.submitted_ms != window_end_) {
        ++stats_.inference_errors;
        core_.set_inference_ready(false);
        return;
    }
    core_.set_inference_ready(true);
    ++stats_.processed;
    stats_.max_window_latency_ms = std::max(stats_.max_window_latency_ms, now_ - window_end_);
    std::array<SpeciesId, kSpeciesCount> ids{};
    result_.audio_epoch = window_epoch_;
    const auto count = confirm_(result_, ids);
    if (count == 0) return;
    const auto utc = core_.time().utc_ms_at(window_end_);
    if (count <= ids.size() &&
        core_.on_window_confirmed(ids.data(), count, window_end_,
                                  static_cast<UtcSeconds>(utc.value_or(0) / 1000), utc.has_value(),
                                  static_cast<std::uint16_t>(utc.value_or(0) % 1000))) {
        ++stats_.accepted_hits;
    } else {
        ++stats_.rejected_hits;
    }
}

}  // namespace chirp
