#include "chirp/fuzzy_clock.hpp"
#include <cstdio>

namespace chirp {
ClockText fuzzy_clock(unsigned hour, unsigned minute, bool time_valid, bool round_boundary_up) noexcept {
    ClockText text;
    if (!time_valid || hour >= 24 || minute >= 60) {
        std::snprintf(text.precise.data(), text.precise.size(), "%s", "时间未同步");
        return text;
    }
    constexpr const char* hours[] = {"十二", "一", "二", "三", "四", "五", "六", "七", "八", "九", "十", "十一"};
    constexpr const char* suffix[] = {"", "一刻", "半", "四十五"};
    const auto local_minute = static_cast<int>(hour * 60 + minute);
    const auto mark = ((local_minute + 7) / 15) * 15;
    const auto delta = local_minute - mark;
    const int tolerance = round_boundary_up ? 3 : 2;
    const char* relative = delta < -tolerance ? "快要到" : delta > tolerance ? "刚刚过" : "大概";
    std::snprintf(text.relative.data(), text.relative.size(), "%s", relative);
    std::snprintf(text.precise.data(), text.precise.size(), "%s点%s",
                  hours[(mark / 60) % 12], suffix[(mark % 60) / 15]);
    text.valid = true;
    return text;
}
}  // namespace chirp

