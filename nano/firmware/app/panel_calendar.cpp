#include "panel_calendar.hpp"

#include <array>
#include <cstdio>

namespace chirp {
namespace {
constexpr int kFirstYear = 2000;
constexpr int kLastYear = 2099;
constexpr int kLeapMonth = 16;
constexpr int kMonthMask = 31;
constexpr int kMonthBits = 5;

struct CalendarYear {
    std::uint8_t january_month;
    std::uint8_t january_day;
    std::array<std::uint16_t, 13> month_starts;
    std::array<std::uint8_t, 24> term_days;
};

constexpr CalendarYear kCalendar[] = {
#include "panel_calendar_data.inc"
};
static_assert(std::size(kCalendar) == kLastYear - kFirstYear + 1);

constexpr const char* kMonths[] = {
    "正月", "二月", "三月", "四月", "五月", "六月",
    "七月", "八月", "九月", "十月", "冬月", "腊月",
};
constexpr const char* kDays[] = {
    "初一", "初二", "初三", "初四", "初五", "初六", "初七", "初八", "初九", "初十",
    "十一", "十二", "十三", "十四", "十五", "十六", "十七", "十八", "十九", "二十",
    "廿一", "廿二", "廿三", "廿四", "廿五", "廿六", "廿七", "廿八", "廿九", "三十",
};
constexpr const char* kSolarTerms[] = {
    "小寒", "大寒", "立春", "雨水", "惊蛰", "春分", "清明", "谷雨",
    "立夏", "小满", "芒种", "夏至", "小暑", "大暑", "立秋", "处暑",
    "白露", "秋分", "寒露", "霜降", "立冬", "小雪", "大雪", "冬至",
};
}  // namespace

std::string panel_date_text(const CivilTime& civil, bool include_lunar) {
    if (civil.month < 1 || civil.month > 12 || civil.day < 1 || civil.day > 31) return {};
    const auto local_day = from_civil(civil.year, civil.month, civil.day, 0, 0);
    if (to_civil(local_day, 0).day != civil.day) return {};

    char gregorian[16]{};
    std::snprintf(gregorian, sizeof(gregorian), "%d月%d日", civil.month, civil.day);
    std::string text(gregorian);
    if (!include_lunar || civil.year < kFirstYear || civil.year > kLastYear) return text;

    const auto january_first = from_civil(civil.year, 1, 1, 0, 0);
    const auto ordinal = static_cast<int>((local_day - january_first) / 86400) + 1;
    const auto& calendar = kCalendar[civil.year - kFirstYear];
    int month = calendar.january_month;
    int day = calendar.january_day + ordinal - 1;
    for (const auto start : calendar.month_starts) {
        const int start_day = start >> kMonthBits;
        if (start_day == 0 || start_day > ordinal) break;
        month = start & kMonthMask;
        day = ordinal - start_day + 1;
    }

    text += "·";
    if (month & kLeapMonth) text += "闰";
    text += kMonths[(month & (kLeapMonth - 1)) - 1];
    text += kDays[day - 1];
    const auto first_term = static_cast<std::size_t>((civil.month - 1) * 2);
    for (auto term = first_term; term < first_term + 2; ++term) {
        if (civil.day == calendar.term_days[term]) {
            text += ' ';
            text += kSolarTerms[term];
        }
    }
    return text;
}
}  // namespace chirp
