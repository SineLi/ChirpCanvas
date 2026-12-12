#include "chirp/device_core.hpp"

namespace chirp {
namespace {
// Layer order matters to the composition; compare the full content, not only
// the species list.
bool same_scene(const Selection& a, const Selection& b) noexcept {
    if (a.count != b.count) return false;
    for (std::size_t i = 0; i < a.count; ++i) {
        if (a.birds[i].species != b.birds[i].species) return false;
        if (a.birds[i].size != b.birds[i].size) return false;
        if (a.birds[i].hits_30min != b.birds[i].hits_30min) return false;
    }
    return true;
}
}  // namespace

DeviceCore::DeviceCore(ConfigStore& store, EventStorage& events,
                       const DeviceCoreDefaults& defaults, const DetectionLogLimits& log_limits,
                       HitLogRecorder* hit_log, HitLogFormat hit_log_format)
    : location_(store), plan_(store), log_(events, store, log_limits), defaults_(defaults),
      hit_log_(hit_log), hit_log_format_(hit_log_format) {}

void DeviceCore::boot(MonotonicMs now, const std::array<AssetInfo, kSpeciesCount>& assets,
                      DeviceNow rtc) {
    assets_ = assets;
    // The RTC reading and its trustworthiness come from the board port; until
    // that port exists the host sim syncs explicitly. Default: unconfirmed.
    time_.advance_to(now);
    time_.restore(rtc.utc, rtc.validity == TimeValidity::Valid);
    clock_text_ = fuzzy_clock(0, 0, false);
    background_ = DayPeriod::Night;
    sky_ = PanelSky::Night;
    last_bird_rotation_day_ = {};
    pending_bird_rotation_.reset();
    displayed_selection_ = Selection{};
    booted_ = true;
    // Prepare the first view, then let tick send it to the display adapter.
    // Only refresh_complete may acknowledge that it was drawn.
    compute_desired(now);
}

bool DeviceCore::sync_time(UtcSeconds utc) { return time_.apply_sync(utc); }

bool DeviceCore::set_inference_ready(bool ready) {
    inference_ready_ = ready;
    return ready || !hit_log_ || hit_log_->seal();
}

std::int32_t DeviceCore::tz_offset() const {
    const auto tz = location_.read_timezone();
    return tz.set ? tz.offset_seconds : defaults_.default_tz_offset_seconds;
}

std::uint16_t DeviceCore::local_minute_of_day() const {
    const auto now = time_.now();
    if (now.validity != TimeValidity::Valid) return 0;
    return static_cast<std::uint16_t>(to_civil(now.utc, tz_offset()).minute_of_day);
}

RecognitionState DeviceCore::recognition_state() const {
    // Documented priority decision (review P3-4): an unready inference
    // backend outranks the master switch, so the app sees "state unknown"
    // rather than a confident 识别已停止 while the backend is down.
    if (!inference_ready_) return RecognitionState::Unavailable;
    return recognition_plan_state();
}

RecognitionState DeviceCore::recognition_plan_state() const {
    const auto plan = plan_.read();
    if (!plan) return RecognitionState::Unavailable;
    if (!plan->enabled) return RecognitionState::Stopped;
    // Without trusted local time the daily plan cannot be evaluated; fail
    // safe means "paused" so no events are produced (待确认 fallback).
    if (time_.validity() != TimeValidity::Valid) return RecognitionState::Paused;
    return recognition_active(*plan, local_minute_of_day()) ? RecognitionState::Running
                                                          : RecognitionState::Paused;
}

bool DeviceCore::on_window_confirmed(const SpeciesId* confirmed, std::size_t count,
                                     MonotonicMs now, UtcSeconds window_end_utc,
                                     bool time_valid, std::uint16_t window_end_subsecond_ms) {
    time_.advance_to(now);
    if (recognition_state() != RecognitionState::Running) return false;
    if (tracker_observe(confirmed, count, now) != ObserveStatus::Accepted) return false;
    if (hit_log_) {
        std::optional<std::uint64_t> utc_ms;
        if (time_valid) {
            if (window_end_utc < 0 || window_end_utc > (INT64_MAX - 999) / 1000 ||
                window_end_subsecond_ms >= 1000) return false;
            utc_ms = static_cast<std::uint64_t>(window_end_utc) * 1000 + window_end_subsecond_ms;
        }
        return hit_log_->capture(confirmed, count, {now, utc_ms, time_.sync_count()}, hit_log_format_);
    }
    bool logged = true;
    for (std::size_t i = 0; i < count; ++i) {
        if (!log_.add_hit(confirmed[i], window_end_utc, time_valid, now)) logged = false;
    }
    return logged;
}

ObserveStatus DeviceCore::tracker_observe(const SpeciesId* confirmed, std::size_t count,
                                          MonotonicMs now) {
    return tracker_.observe(window_sequence_++, now, confirmed, count);
}

Selection DeviceCore::tracker_select(MonotonicMs now) {
    return tracker_.select(now, assets_, kBirdGridCapacity, &displayed_selection_);
}

const ViewRevision& DeviceCore::compute_desired(MonotonicMs now) {
    const auto now_time = time_.now();
    const bool valid = now_time.validity == TimeValidity::Valid;
    if (valid) {
        const auto offset = tz_offset();
        const auto civil = to_civil(now_time.utc, offset);
        const auto minute = static_cast<std::uint16_t>(civil.minute_of_day);
        const bool was_valid = last_clock_validity_ == TimeValidity::Valid;
        const bool date_changed = was_valid && (civil.year != civil_.year ||
                                  civil.month != civil_.month || civil.day != civil_.day);
        if (date_changed) ++desired_.display;
        civil_ = civil;
        if (minute != last_clock_minute_ || !was_valid || date_changed) {
            last_clock_minute_ = minute;
            // Use existing event-loop timing jitter. Freeze one sample for
            // the entire civil minute so boundary text cannot oscillate.
            const bool round_up = ((now ^ (now >> 7)) & 1) != 0;
            const auto text = fuzzy_clock(civil.minute_of_day / 60, civil.minute_of_day % 60, true, round_up);
            if (!was_valid || text.relative != clock_text_.relative || text.precise != clock_text_.precise) {
                ++desired_.clock;
            }
            clock_text_ = text;
        }
        const auto location = location_.read();
        if (location.set) {
            sun_ = sun_times(civil.year, civil.month, civil.day, location.latitude,
                             location.longitude, offset);
        } else {
            sun_ = SunTimes{};  // unset or cleared: hide sunrise/sunset (LOC-02)
        }
        background_ = day_period(sun_, minute, kPanelTwilightMinutes);
    } else if (last_clock_validity_ != TimeValidity::Unconfirmed) {
        ++desired_.clock;
        clock_text_ = fuzzy_clock(0, 0, false);
        civil_ = {};
    }
    const auto sky = panel_sky(valid, civil_.minute_of_day, sun_);
    if (sky != sky_) {
        ++desired_.background;
        sky_ = sky;
    }
    last_clock_validity_ = valid ? TimeValidity::Valid : TimeValidity::Unconfirmed;

    const auto selection = tracker_select(now);
    if (!same_scene(selection, scene_content_)) {
        ++desired_.scene;
    }
    scene_content_ = selection;
    return desired_;
}

std::optional<DeviceCore::BirdRotation> DeviceCore::due_bird_rotation() const {
    if (!clock_text_.valid) return std::nullopt;
    constexpr int kNightRotation = 4 * 60;
    constexpr int kDayRotation = 13 * 60;
    constexpr int kRotationWindow = 15;
    const int minute = civil_.minute_of_day;
    const bool day = sky_ == PanelSky::Day && minute >= kDayRotation && minute < kDayRotation + kRotationWindow;
    const bool night = sky_ == PanelSky::Night && minute >= kNightRotation && minute < kNightRotation + kRotationWindow;
    if (!day && !night) return std::nullopt;
    const std::size_t slot = day ? 1 : 0;
    const auto local_day = from_civil(civil_.year, civil_.month, civil_.day, 0, 0);
    if (last_bird_rotation_day_[slot] == local_day) return std::nullopt;
    std::array<std::size_t, kBirdGridCapacity.size()> occupied{};
    for (std::size_t i = 0; i < displayed_selection_.count; ++i) {
        const auto size = static_cast<std::size_t>(displayed_selection_.birds[i].size);
        if (++occupied[size] == kBirdGridCapacity[size]) return BirdRotation{slot, local_day};
    }
    return std::nullopt;
}

std::optional<RefreshRequest> DeviceCore::tick(MonotonicMs now) {
    if (!booted_) return std::nullopt;
    time_.advance_to(now);
    if (hit_log_) {
        if (recognition_state() == RecognitionState::Running) hit_log_->close_due_block(now);
        else hit_log_->seal();
    }
    compute_desired(now);
    const auto rotation = due_bird_rotation();
    const auto request = refresh_.next(now, desired_, rotation.has_value());
    if (request) {
        pending_bird_rotation_ = (request->reasons & BirdRotationDue) ? rotation : std::nullopt;
        pending_selection_ = scene_content_;
        in_flight_is_scene_ = request->purpose == RefreshPurpose::Scene;
    }
    return request;
}

bool DeviceCore::refresh_complete(MonotonicMs now, bool success, const Selection* shown) {
    if (!refresh_.complete(now, success)) return false;
    if (success && (shown || in_flight_is_scene_)) displayed_selection_ = shown ? *shown : pending_selection_;
    if (success && pending_bird_rotation_) {
        last_bird_rotation_day_[pending_bird_rotation_->slot] = pending_bird_rotation_->local_day;
    }
    pending_bird_rotation_.reset();
    in_flight_is_scene_ = false;
    return true;
}

void DeviceCore::clear_recent_detections() noexcept { tracker_ = {}; }
}  // namespace chirp
