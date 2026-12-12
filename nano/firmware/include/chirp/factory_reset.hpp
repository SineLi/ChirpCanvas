#pragma once
#include "chirp/binding.hpp"
#include "chirp/config_store.hpp"
#include "chirp/detection_log.hpp"

#include <cstdint>
#include <string>
#include <string_view>

namespace chirp {
class DeviceCore;
class HitLogRecorder;
// RST-01/RST-02: long-press factory reset clears ONLY recognition records and
// pairing records — the log record area + generation (via DetectionLog), the
// binding record, and (once hardware confirms) the BLE module's own pairing
// credentials. Firmware, model, factory assets, location, timezone, RTC
// state and the recognition plan are preserved.
//
// The cleanup is staged and its progress is persisted so a power cut mid-
// reset resumes (or safely redoes) on the next boot; new bindings are only
// accepted once the reset completes. Sessions reject protected requests while
// reset is pending, including the interval before the log is cleared.
enum class ResetStage : std::uint8_t {
    Idle = 0,
    ClearingBinding = 1,
    ResettingLog = 2,
    Done = 3,
    JournalUnavailable,  // runtime only, never written as a persisted stage
};

// Board defaults: hold RST for ten seconds after the button is debounced.
struct FactoryResetConfig {
    std::uint32_t long_press_ms = 10000;
    std::uint32_t debounce_ms = 50;
};

class FactoryResetService {
public:
    FactoryResetService(ConfigStore& store, DeviceCore& core, BindingService& binding,
                        const FactoryResetConfig& config = {}, std::string_view boot_id = {});

    // Button input from the GPIO poller: `pressed` is the raw active level
    // (GPIO3_A1 low on the first board). Tracks debounce and the long-press
    // window on the caller's monotonic timeline; returns true exactly once
    // when the long press triggers.
    bool feed_button(MonotonicMs now, bool pressed);

    // Performs (or resumes) the staged cleanup. Returns true when the frame
    // is clean (Idle/Done) afterwards. Storage failures leave a resumable
    // pending state and return false; the next boot retries safely.
    bool run_pending_reset(MonotonicMs now);

    bool reset_pending() const { return stage_ != ResetStage::Idle && stage_ != ResetStage::Done; }
    ResetStage stage() const { return stage_; }
    bool awaiting_power_cycle() const { return stage_ == ResetStage::Done && reset_this_boot_; }
    bool accepts_new_bindings() const { return !reset_pending() && !awaiting_power_cycle(); }

private:
    void load_stage();
    bool save_stage(ResetStage stage);
    void finish();

    ConfigStore& store_;
    DeviceCore& core_;
    BindingService& binding_;
    FactoryResetConfig config_{};
    HitLogRecorder* hit_log_;
    const std::string boot_id_;
    bool reset_this_boot_ = false;
    ResetStage stage_ = ResetStage::Idle;
    bool intent_saved_ = false;
    bool press_reported_ = false;
    MonotonicMs press_start_ms_ = 0;
    bool debounce_high_ = false;
    MonotonicMs debounce_start_ms_ = 0;
};
}  // namespace chirp
