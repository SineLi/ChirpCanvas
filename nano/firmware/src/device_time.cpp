#include "chirp/device_time.hpp"

namespace chirp {
bool TimeService::apply_sync(UtcSeconds utc) noexcept {
    // Zero/negative UTC is a client bug, not a time; reject without changing
    // state so diagnostics can distinguish "rejected" from "applied".
    if (utc <= 0) return false;
    if (validity_ == TimeValidity::Valid && utc < utc_) regression_ = true;
    utc_ = utc;
    validity_ = TimeValidity::Valid;
    ++syncs_;
    return true;
}

void TimeService::restore(UtcSeconds rtc_utc, bool rtc_trusted) noexcept {
    utc_ = rtc_utc;
    validity_ = rtc_trusted ? TimeValidity::Valid : TimeValidity::Unconfirmed;
    regression_ = false;
    syncs_ = 0;
}
}  // namespace chirp
