#include "chirp/fuzzy_clock.hpp"
#include <cstdio>

namespace chirp {
ClockText fuzzy_clock(unsigned hour, unsigned minute, bool time_valid) noexcept {
    ClockText text;
    if (!time_valid || hour >= 24 || minute >= 60) {
        std::snprintf(text.utf8.data(), text.utf8.size(), "%s", "时间未同步");
        return text;
    }
    constexpr const char* hours[] = {"十二", "一", "二", "三", "四", "五", "六", "七", "八", "九", "十", "十一"};
    constexpr const char* suffix[] = {"", "", "十分", "一刻", "二十", "半", "半",
        "半", "四十", "三刻", "五十"};
    constexpr const char* prefix[] = {"", "刚过", "", "", "", "快", "", "刚过", "", "", ""};
    const auto interval = (minute + 2) / 5;
    if (interval >= 11) {
        std::snprintf(text.utf8.data(), text.utf8.size(), "快%s点了", hours[(hour + 1) % 12]);
    } else {
        std::snprintf(text.utf8.data(), text.utf8.size(), "%s%s点%s",
                      prefix[interval], hours[hour % 12], suffix[interval]);
    }
    text.valid = true;
    return text;
}
}  // namespace chirp

