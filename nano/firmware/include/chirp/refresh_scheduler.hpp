#pragma once
#include "chirp/activity.hpp"
#include <cstdint>
#include <optional>

namespace chirp {
enum class RefreshPurpose { ClockRegion, Scene };
enum RefreshReason : std::uint8_t {
    Initial = 1, ClockChanged = 2, SceneChanged = 4, BackgroundChanged = 8, Recovery = 16, DisplayChanged = 32,
    BirdRotationDue = 64
};
struct ViewRevision {
    std::uint64_t clock = 0;
    std::uint64_t scene = 0;
    std::uint64_t background = 0;
    std::uint64_t display = 0;
};
struct RefreshRequest {
    RefreshPurpose purpose = RefreshPurpose::Scene;
    std::uint8_t reasons = 0;
    ViewRevision view{};
};

// This plans desired content, NOT panel commands or verified partial-refresh support.
// Physical execution requires a separately validated panel capability policy.
class RefreshScheduler {
public:
    static constexpr MonotonicMs kClockPeriodMs = 300000;
    static constexpr MonotonicMs kScenePeriodMs = 900000;
    static constexpr MonotonicMs kRetryDelayMs = 5000;
    std::optional<RefreshRequest> next(MonotonicMs now, ViewRevision desired, bool rotate_birds = false) noexcept;
    bool complete(MonotonicMs now, bool success) noexcept;
    bool busy() const noexcept { return busy_; }

private:
    ViewRevision displayed_{};
    RefreshRequest in_flight_{};
    MonotonicMs last_clock_ms_ = 0;
    MonotonicMs last_scene_ms_ = 0;
    MonotonicMs last_time_ms_ = 0;
    MonotonicMs started_ms_ = 0;
    MonotonicMs failed_ms_ = 0;
    bool displayed_valid_ = false;
    bool busy_ = false;
    bool retry_ = false;
};
}  // namespace chirp

