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
    constexpr const char* suffix[] = {"点左右", "点零五分左右", "点十分左右", "点一刻左右",
        "点二十分左右", "点二十五分左右", "点半左右", "点三十五分左右",
        "点四十分左右", "点三刻左右", "点五十分左右", "点五十五分左右"};
    const auto rounded = ((hour * 60 + minute + 2) / 5 * 5) % 1440;
    const auto h = (rounded / 60) % 12;
    const auto m = (rounded % 60) / 5;
    std::snprintf(text.utf8.data(), text.utf8.size(), "%s%s", hours[h], suffix[m]);
    text.valid = true;
    return text;
}
}  // namespace chirp

