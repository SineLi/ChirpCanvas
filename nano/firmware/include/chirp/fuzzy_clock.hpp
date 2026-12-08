#pragma once
#include <array>

namespace chirp {
struct ClockText {
    std::array<char, 16> relative{};
    std::array<char, 24> precise{};
    bool valid = false;
};
// Input is an already-converted local civil time, never a monotonic timer.
// The caller samples the rounding bit once per civil minute.
ClockText fuzzy_clock(unsigned hour, unsigned minute, bool time_valid = true,
                      bool round_boundary_up = false) noexcept;
}  // namespace chirp

