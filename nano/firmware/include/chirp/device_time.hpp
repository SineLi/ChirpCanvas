#pragma once
#include "chirp/activity.hpp"

#include <cstdint>
#include <optional>

namespace chirp {
// Wall-clock UTC in seconds (int64; year 2038-safe). Monotonic timing stays
// MonotonicMs and is never derived from the wall clock (TIME-02).
using UtcSeconds = std::int64_t;

enum class TimeValidity : std::uint8_t {
    Unconfirmed = 0,  // no trusted time yet: events must not invent dates
    Valid = 1,
};

struct DeviceNow {
    UtcSeconds utc = 0;
    TimeValidity validity = TimeValidity::Unconfirmed;
};

// TIME-01/TIME-02 service. The caller (orchestrator) owns the monotonic
// timeline, which advances the last trusted UTC anchor without the phone.
//
//   restore()  -> after boot, from the RTC (trustworthiness is the caller's
//                 verdict; an untrusted RTC reading still fills utc but keeps
//                 validity Unconfirmed so displays and logs degrade safely).
//   apply_sync() -> an authorized session's time. Accepted once, then the RTC
//                 keeps time when the phone leaves. A *later* session may
//                 re-sync; a backward jump is applied but flagged as a wall
//                 regression so downstream logic can avoid treating it as a
//                 new sequence (log event_seq is independent of wall time).
class TimeService {
public:
    // Returns true when the sync was accepted and applied. Rejections leave
    // all state untouched; the caller decides diagnostics.
    bool apply_sync(UtcSeconds utc) noexcept;
    // Boot-time state. `rtc_trusted` reflects DS3231 VBAT-backed confidence.
    void restore(UtcSeconds rtc_utc, bool rtc_trusted) noexcept;
    // Ignore stale timestamps without discarding elapsed subsecond time.
    void advance_to(MonotonicMs now) noexcept;
    DeviceNow now() const noexcept;
    // Resolve a captured window's monotonic end using the current trusted anchor.
    // A stamp from before that anchor belongs to a previous clock epoch.
    std::optional<std::uint64_t> utc_ms_at(MonotonicMs stamp) const noexcept;
    TimeValidity validity() const noexcept { return now().validity; }

    // True after apply_sync moved the wall clock backwards relative to the
    // previously trusted reading. Diagnostics only for now: event_seq is
    // independent of wall time by construction, so no consumer is required
    // (review P3-5); the flag exists for logging and future policy hooks.
    bool wall_regression() const noexcept { return regression_; }
    // Number of accepted syncs in this boot (diagnostics only).
    std::uint32_t sync_count() const noexcept { return syncs_; }

private:
    UtcSeconds anchor_utc_ = 0;
    MonotonicMs anchor_ms_ = 0;
    MonotonicMs current_ms_ = 0;
    TimeValidity validity_ = TimeValidity::Unconfirmed;
    bool regression_ = false;
    std::uint32_t syncs_ = 0;
};
}  // namespace chirp
