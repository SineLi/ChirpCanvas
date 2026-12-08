#pragma once
#include <array>

namespace chirp {
struct ClockText {
    std::array<char, 96> utf8{};
    bool valid = false;
};
// Input is an already-converted local civil time, never a monotonic timer.
// Uses the display preview's five-minute phrases and next-hour rollover.
ClockText fuzzy_clock(unsigned hour, unsigned minute, bool time_valid = true) noexcept;
}  // namespace chirp

