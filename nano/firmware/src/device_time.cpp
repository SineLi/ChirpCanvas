#include "chirp/device_time.hpp"

namespace chirp {
namespace {
// Bound untrusted timestamps before the civil-date calculations consume them.
constexpr UtcSeconds kLastSupportedUtc = 253402300799;  // 9999-12-31 23:59:59 UTC
}  // namespace

void TimeService::advance_to(MonotonicMs now) noexcept {
    if (now > current_ms_) current_ms_ = now;
}

DeviceNow TimeService::now() const noexcept {
    if (validity_ != TimeValidity::Valid) return {anchor_utc_, validity_};
    const auto elapsed = static_cast<UtcSeconds>((current_ms_ - anchor_ms_) / 1000);
    if (elapsed > kLastSupportedUtc - anchor_utc_) return {0, TimeValidity::Unconfirmed};
    return {anchor_utc_ + elapsed, validity_};
}

std::optional<std::uint64_t> TimeService::utc_ms_at(MonotonicMs stamp) const noexcept {
    if (validity_ != TimeValidity::Valid || stamp < anchor_ms_ || stamp > current_ms_) {
        return std::nullopt;
    }
    const auto elapsed = stamp - anchor_ms_;
    const auto remaining_ms = static_cast<std::uint64_t>(kLastSupportedUtc - anchor_utc_) * 1000;
    if (elapsed > remaining_ms + 999) return std::nullopt;
    return static_cast<std::uint64_t>(anchor_utc_) * 1000 + elapsed;
}

bool TimeService::apply_sync(UtcSeconds utc) noexcept {
    // Zero/negative UTC is a client bug, not a time; reject without changing
    // state so diagnostics can distinguish "rejected" from "applied".
    if (utc <= 0 || utc > kLastSupportedUtc) return false;
    const auto previous = now();
    if (previous.validity == TimeValidity::Valid && utc < previous.utc) regression_ = true;
    anchor_utc_ = utc;
    anchor_ms_ = current_ms_;
    validity_ = TimeValidity::Valid;
    ++syncs_;
    return true;
}

void TimeService::restore(UtcSeconds rtc_utc, bool rtc_trusted) noexcept {
    anchor_utc_ = rtc_utc;
    anchor_ms_ = current_ms_;
    const bool plausible = rtc_utc > 0 && rtc_utc <= kLastSupportedUtc;
    validity_ = rtc_trusted && plausible ? TimeValidity::Valid : TimeValidity::Unconfirmed;
    regression_ = false;
    syncs_ = 0;
}
}  // namespace chirp
