#include "chirp/refresh_scheduler.hpp"

namespace chirp {
std::optional<RefreshRequest> RefreshScheduler::next(MonotonicMs now, ViewRevision desired, bool rotate_birds) noexcept {
    if (now < last_time_ms_) return std::nullopt;
    last_time_ms_ = now;
    if (busy_ || (retry_ && now - failed_ms_ < kRetryDelayMs)) return std::nullopt;
    RefreshRequest request;
    request.view = desired;
    if (!displayed_valid_) request.reasons |= Initial;
    if (retry_) request.reasons |= Recovery;
    if (displayed_valid_) {
        if (desired.clock != displayed_.clock && now - last_clock_ms_ >= kClockPeriodMs) request.reasons |= ClockChanged;
        if (desired.scene != displayed_.scene && now - last_scene_ms_ >= kScenePeriodMs) request.reasons |= SceneChanged;
        if (desired.background != displayed_.background) request.reasons |= BackgroundChanged;
        if (desired.display != displayed_.display) request.reasons |= DisplayChanged;
    }
    if (request.reasons == 0) return std::nullopt;
    if (rotate_birds && displayed_valid_ && desired.clock != displayed_.clock) {
        request.reasons |= BirdRotationDue;
    }
    request.purpose = request.reasons == ClockChanged ? RefreshPurpose::ClockRegion : RefreshPurpose::Scene;
    in_flight_ = request;
    busy_ = true;
    started_ms_ = now;
    return request;
}

bool RefreshScheduler::complete(MonotonicMs now, bool success) noexcept {
    if (!busy_ || now < started_ms_ || now < last_time_ms_) return false;
    last_time_ms_ = now;
    busy_ = false;
    if (!success) {
        failed_ms_ = now;
        retry_ = true;
        return true;
    }
    retry_ = false;
    displayed_.clock = in_flight_.view.clock;
    displayed_.display = in_flight_.view.display;
    last_clock_ms_ = now;
    if (in_flight_.purpose == RefreshPurpose::Scene) {
        displayed_.scene = in_flight_.view.scene;
        displayed_.background = in_flight_.view.background;
        last_scene_ms_ = now;
    }
    displayed_valid_ = true;
    return true;
}
}  // namespace chirp
