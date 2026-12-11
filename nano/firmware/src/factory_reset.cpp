#include "chirp/factory_reset.hpp"

#include "chirp/device_core.hpp"

#include <algorithm>

namespace chirp {
namespace {
constexpr std::uint8_t kStateVersion = 1;
constexpr std::uint8_t kBootStateVersion = 2;
constexpr std::size_t kBootIdBytes = 36;
}  // namespace

FactoryResetService::FactoryResetService(ConfigStore& store, DeviceCore& core,
                                         BindingService& binding, const FactoryResetConfig& config,
                                         std::string_view boot_id)
    : store_(store), core_(core), binding_(binding), config_(config), hit_log_(core.hit_log()),
      boot_id_(boot_id.size() == kBootIdBytes ? boot_id : std::string_view{}) {
    load_stage();
    if (stage_ == ResetStage::Done && !awaiting_power_cycle()) finish();
    if (hit_log_) hit_log_->set_reset_pending(reset_pending());
}

void FactoryResetService::load_stage() {
    // If the journal cannot be read, neither resume a guessed operation nor
    // accept a new owner. A retry or a deliberate long press can recover.
    stage_ = ResetStage::JournalUnavailable;
    intent_saved_ = false;
    reset_this_boot_ = false;
    std::uint8_t raw[kMaxRecordBytes];
    std::size_t total = 0;
    const auto status = store_.read_record(kRecResetState, raw, sizeof(raw), total);
    if (status == ConfigReadStatus::Missing) {
        stage_ = ResetStage::Idle;
        return;
    }
    if (status != ConfigReadStatus::Found) return;
    std::uint8_t decoded[kMaxRecordBytes];
    std::size_t size = 0;
    if (!decode_record(raw, total, decoded, sizeof(decoded), size)) return;
    const bool legacy = size == 2 && decoded[0] == kStateVersion;
    const bool with_boot = size == 2 + kBootIdBytes && decoded[0] == kBootStateVersion;
    if ((!legacy && !with_boot) || decoded[1] > static_cast<std::uint8_t>(ResetStage::Done)) return;
    reset_this_boot_ = with_boot && !boot_id_.empty() &&
                       std::equal(boot_id_.begin(), boot_id_.end(), decoded + 2);
    stage_ = static_cast<ResetStage>(decoded[1]);
    intent_saved_ = true;
}

bool FactoryResetService::save_stage(ResetStage stage) {
    std::uint8_t payload[2 + kBootIdBytes] = {
        reset_this_boot_ ? kBootStateVersion : kStateVersion, static_cast<std::uint8_t>(stage)
    };
    if (reset_this_boot_) std::copy(boot_id_.begin(), boot_id_.end(), payload + 2);
    std::uint8_t raw[kMaxRecordBytes];
    const auto size = reset_this_boot_ ? sizeof(payload) : std::size_t{2};
    const std::size_t total = encode_record(payload, size, raw, sizeof(raw));
    return total != 0 && store_.write(kRecResetState, raw, total);
}

bool FactoryResetService::feed_button(MonotonicMs now, bool pressed) {
    if (!pressed) {
        debounce_high_ = false;
        press_reported_ = false;
        press_start_ms_ = 0;
        return false;
    }
    if (awaiting_power_cycle() || press_reported_ || (reset_pending() && stage_ != ResetStage::JournalUnavailable)) return false;
    if (!debounce_high_ || now < debounce_start_ms_) {
        debounce_high_ = true;
        debounce_start_ms_ = now;
        press_start_ms_ = 0;
        return false;
    }
    // Count the long press from the first confirmed, debounced sample.
    if (now - debounce_start_ms_ < config_.debounce_ms) return false;
    if (press_start_ms_ == 0 || now < press_start_ms_) press_start_ms_ = now;
    if (now - press_start_ms_ < config_.long_press_ms) return false;

    press_reported_ = true;
    reset_this_boot_ = !boot_id_.empty();
    stage_ = ResetStage::ClearingBinding;
    if (hit_log_) hit_log_->set_reset_pending(true);
    intent_saved_ = save_stage(stage_);
    return true;
}

bool FactoryResetService::run_pending_reset(MonotonicMs) {
    if (stage_ == ResetStage::JournalUnavailable) {
        load_stage();
        if (hit_log_) hit_log_->set_reset_pending(reset_pending());
    }
    if (stage_ == ResetStage::JournalUnavailable) return false;
    if (stage_ == ResetStage::Done || stage_ == ResetStage::Idle) {
        // A completed reset stays latched for the rest of its initiating boot.
        if (stage_ == ResetStage::Done) {
            finish();
        }
        return true;
    }
    // Stage 1: invalidate the binding. The log generation is bumped BEFORE
    // completion so old events can never leak to a new client (RST-02).
    if (stage_ == ResetStage::ClearingBinding) {
        // Never change the owner until a reboot can find the reset journal.
        if (!intent_saved_) intent_saved_ = save_stage(stage_);
        if (!intent_saved_) return false;
        if (!binding_.clear_for_factory_reset()) return false;  // retryable
        if (!save_stage(ResetStage::ResettingLog)) return false;
        stage_ = ResetStage::ResettingLog;
    }
    // Stage 2: wipe records + open the next generation. The checkpoint MUST
    // land, so failure keeps the stage pending and the whole reset redoes on
    // the next run (an extra generation bump from redoing is harmless).
    if (stage_ == ResetStage::ResettingLog) {
        if (hit_log_ && !hit_log_->reset_generation()) return false;
        if (!core_.log().reset_generation()) return false;
        core_.clear_recent_detections();
        if (!save_stage(ResetStage::Done)) return false;
        stage_ = ResetStage::Done;
    }
    finish();
    return true;
}

void FactoryResetService::finish() {
    if (!awaiting_power_cycle()) {
        stage_ = ResetStage::Idle;
        intent_saved_ = false;
        store_.remove(kRecResetState);  // best effort; absence reads as Idle
    }
    if (hit_log_) hit_log_->set_reset_pending(false);
}
}  // namespace chirp
