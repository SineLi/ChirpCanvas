#pragma once
#include "chirp/asset_pack.hpp"
#include "chirp/activity.hpp"
#include "chirp/device_time.hpp"
#include "chirp/detection_log.hpp"
#include "chirp/fuzzy_clock.hpp"
#include "chirp/hit_log.hpp"
#include "chirp/location.hpp"
#include "chirp/recognition_plan.hpp"
#include "chirp/refresh_scheduler.hpp"
#include "chirp/sun_times.hpp"

#include <array>
#include <optional>

namespace chirp {
// REC-03 states: the master switch, the plan evaluation and the inference
// readiness are distinct facts and must stay distinguishable.
enum class RecognitionState : std::uint8_t {
    Stopped = 0,     // master switch off
    Paused = 1,      // switch on, but inside the plan's pause union (or local time unknown)
    Running = 2,     // switch on, plan allows, inference ready
    Unavailable = 3, // inference/backend not ready: state cannot be promised
};

// Tunable draft values. Anything marked (待确认) in the requirements stays
// configurable here and must not be frozen without the missing decisions.
struct DeviceCoreDefaults {
    // Requirement suggestion accepted: the timezone record outlives a cleared
    // sun position. Until the protocol freezes, a device with no timezone
    // record uses this test default (China Standard Time).
    std::int32_t default_tz_offset_seconds = 8 * 3600;  // (待确认)
};

// Device orchestration: ties the frozen business pieces into one host-verifiable
// loop. The caller still owns authorization (M3) and the physical adapters.
class DeviceCore {
public:
    DeviceCore(ConfigStore& store, EventStorage& events,
               const DeviceCoreDefaults& defaults = {},
               const DetectionLogLimits& log_limits = {}, HitLogRecorder* hit_log = nullptr,
               HitLogFormat hit_log_format = {});

    // Restores persisted config, opens the log generation and schedules the
    // initial refresh. `now` starts the device monotonic timeline.
    void boot(MonotonicMs now, const std::array<AssetInfo, kSpeciesCount>& assets, DeviceNow rtc = {});

    // --- authorized session operations (authorization checked by caller) ---
    // Call tick() before handling a sync to anchor it to this loop iteration.
    bool sync_time(UtcSeconds utc);  // TIME-01
    bool set_inference_ready(bool ready);  // REC-03 readiness, test/board injected

    // One audio window the upstream policy has confirmed. Gated by the plan
    // (REC-01): inactive states drop the hit. Board adapters can pass
    // the subsecond part from the captured window end timestamp.
    bool on_window_confirmed(const SpeciesId* confirmed, std::size_t count, MonotonicMs now,
                             UtcSeconds window_end_utc, bool time_valid,
                             std::uint16_t window_end_subsecond_ms = 0);

    // --- periodic service ---
    std::optional<RefreshRequest> tick(MonotonicMs now);
    // Forwards to the scheduler; on a successful Scene refresh the displayed
    // selection is committed so later ticks compare against what is shown.
    bool refresh_complete(MonotonicMs now, bool success, const Selection* shown = nullptr);
    void clear_recent_detections() noexcept;

    // --- views for the display adapter ---
    ClockText clock_text() const { return clock_text_; }
    CivilTime local_civil_time() const { return civil_; }
    DayPeriod background_period() const { return background_; }
    PanelSky background_sky() const { return sky_; }
    SunTimes today_sun() const { return sun_; }
    Selection displayed_scene() const { return displayed_selection_; }
    Selection pending_scene() const { return pending_selection_; }
    void request_display_update() { ++desired_.display; }
    RecognitionState recognition_state() const;
    RecognitionState recognition_plan_state() const;

    TimeService& time() { return time_; }
    LocationService& location() { return location_; }
    PlanService& plan() { return plan_; }
    DetectionLog& log() { return log_; }
    HitLogRecorder* hit_log() { return hit_log_; }
    HitLogFormat hit_log_format() const { return hit_log_format_; }
    RefreshScheduler& refresh() { return refresh_; }

private:
    std::int32_t tz_offset() const;
    std::uint16_t local_minute_of_day() const;  // valid only when time is trusted
    const ViewRevision& compute_desired(MonotonicMs now);
    ObserveStatus tracker_observe(const SpeciesId* confirmed, std::size_t count, MonotonicMs now);
    Selection tracker_select(MonotonicMs now);

    TimeService time_;
    LocationService location_;
    PlanService plan_;
    DetectionLog log_;
    RefreshScheduler refresh_;
    DeviceCoreDefaults defaults_{};
    HitLogRecorder* hit_log_;
    HitLogFormat hit_log_format_;

    // Persistent desired-revision counters: the scheduler compares these
    // against what was last committed, so they only ever move when content
    // actually changes (never per-tick).
    ViewRevision desired_{};
    Selection scene_content_{};
    ActivityTracker tracker_{};
    std::array<AssetInfo, kSpeciesCount> assets_{};
    ClockText clock_text_{};
    CivilTime civil_{};
    SunTimes sun_{};
    DayPeriod background_ = DayPeriod::Night;
    PanelSky sky_ = PanelSky::Night;
    struct BirdRotation {
        std::size_t slot;
        UtcSeconds local_day;
    };
    std::array<std::optional<UtcSeconds>, 2> last_bird_rotation_day_{};
    std::optional<BirdRotation> pending_bird_rotation_;
    std::optional<BirdRotation> due_bird_rotation() const;
    Selection displayed_selection_{};
    Selection pending_selection_{};
    std::uint16_t last_clock_minute_ = 0xFFFF;
    TimeValidity last_clock_validity_ = TimeValidity::Unconfirmed;
    std::uint64_t window_sequence_ = 1;
    bool in_flight_is_scene_ = false;
    bool inference_ready_ = false;
    bool booted_ = false;
};
}  // namespace chirp
