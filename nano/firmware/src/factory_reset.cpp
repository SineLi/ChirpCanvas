#include "chirp/factory_reset.hpp"

namespace chirp {
namespace {
constexpr std::uint8_t kStateVersion = 1;
}  // namespace

FactoryResetService::FactoryResetService(ConfigStore& store, DetectionLog& log,
                                         BindingService& binding,
                                         const FactoryResetConfig& config)
    : store_(store), log_(log), binding_(binding), config_(config) {
    if (!load_stage()) stage_ = ResetStage::Idle;
}

bool FactoryResetService::load_stage() {
    std::uint8_t raw[kMaxRecordBytes];
    std::size_t total = 0;
    if (!store_.read(kRecResetState, raw, sizeof(raw), total)) return false;
    std::uint8_t decoded[kMaxRecordBytes];
    std::size_t size = 0;
    if (!decode_record(raw, total, decoded, sizeof(decoded), size) || size != 2 ||
        decoded[0] != kStateVersion || decoded[1] > static_cast<std::uint8_t>(ResetStage::Done)) {
        return false;
    }
    stage_ = static_cast<ResetStage>(decoded[1]);
    return true;
}

bool FactoryResetService::save_stage(ResetStage stage) {
    const std::uint8_t payload[2] = {kStateVersion, static_cast<std::uint8_t>(stage)};
    std::uint8_t raw[kMaxRecordBytes];
    const std::size_t total = encode_record(payload, sizeof(payload), raw, sizeof(raw));
    return total != 0 && store_.write(kRecResetState, raw, total);
}

bool FactoryResetService::feed_button(MonotonicMs now, bool pressed) {
    if (pressed) {
        if (!debounce_high_) {
            debounce_high_ = true;
            debounce_start_ms_ = now;
            return false;
        }
        // Debounce: require the level to have been stable first.
        if (now < debounce_start_ms_ || now - debounce_start_ms_ < config_.debounce_ms) {
            return false;
        }
        if (!press_reported_) {
            if (press_start_ms_ == 0 || now < press_start_ms_) press_start_ms_ = now;
            if (now - press_start_ms_ >= config_.long_press_ms) {
                press_reported_ = true;
                press_start_ms_ = 0;
                // Mark the pending stage immediately (persisted best effort so
                // a cut before the first stage still resumes on next boot).
                stage_ = ResetStage::ClearingBinding;
                save_stage(stage_);
                return true;
            }
        }
        return false;
    }
    debounce_high_ = false;
    press_reported_ = false;
    press_start_ms_ = 0;
    return false;
}

bool FactoryResetService::run_pending_reset(MonotonicMs) {
    if (stage_ == ResetStage::Done || stage_ == ResetStage::Idle) {
        // Nothing pending (Done is folded back to Idle once observed).
        if (stage_ == ResetStage::Done) {
            finish();
        }
        return true;
    }
    // Stage 1: invalidate the binding. The log generation is bumped BEFORE
    // completion so old events can never leak to a new client (RST-02).
    if (stage_ == ResetStage::ClearingBinding) {
        if (!binding_.clear_for_factory_reset()) return false;  // retryable
        if (!save_stage(ResetStage::ResettingLog)) return false;
        stage_ = ResetStage::ResettingLog;
    }
    // Stage 2: wipe records + open the next generation. The checkpoint MUST
    // land, so failure keeps the stage pending and the whole reset redoes on
    // the next run (an extra generation bump from redoing is harmless).
    if (stage_ == ResetStage::ResettingLog) {
        if (!log_.reset_generation()) return false;
        if (!save_stage(ResetStage::Done)) return false;
        stage_ = ResetStage::Done;
    }
    finish();
    return true;
}

void FactoryResetService::finish() {
    stage_ = ResetStage::Idle;
    store_.remove(kRecResetState);  // best effort; absence reads as Idle
}
}  // namespace chirp
