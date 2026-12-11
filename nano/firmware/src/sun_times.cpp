#include "chirp/sun_times.hpp"

#include <algorithm>
#include <cmath>
#include <cstdint>

namespace chirp {
namespace {
constexpr double kPi = 3.14159265358979323846;
constexpr double kDeg = kPi / 180.0;

double wrap_deg(double degrees) noexcept {
    double value = std::fmod(degrees, 360.0);
    if (value < 0) value += 360.0;
    return value;
}

// Proleptic Gregorian day number (days since 1970-01-01), no loops.
std::int64_t days_from_civil(std::int64_t y, unsigned m, unsigned d) noexcept {
    y -= m <= 2;
    const std::int64_t era = (y >= 0 ? y : y - 399) / 400;
    const unsigned yoe = static_cast<unsigned>(y - era * 400);
    const unsigned doy = (153u * (m + (m > 2 ? -3 : 9)) + 2u) / 5u + d - 1u;
    const unsigned doe = yoe * 365u + yoe / 4u - yoe / 100u + doy;
    return era * 146097 + static_cast<std::int64_t>(doe) - 719468;
}

void civil_from_days(std::int64_t z, int& y, int& m, int& d) noexcept {
    z += 719468;
    const std::int64_t era = (z >= 0 ? z : z - 146096) / 146097;
    const std::int64_t doe = z - era * 146097;
    const std::int64_t yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    const std::int64_t yy = yoe + era * 400;
    const std::int64_t doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    const std::int64_t mp = (5 * doy + 2) / 153;
    d = static_cast<int>(doy - (153 * mp + 2) / 5 + 1);
    m = static_cast<int>(mp + (mp < 10 ? 3 : -9));
    y = static_cast<int>(yy + (m <= 2));
}
}  // namespace

SunTimes sun_times(int year, int month, int day, double latitude, double longitude,
                   std::int32_t tz_offset_seconds) {
    SunTimes times;
    if (year < 1900 || year > 2200 || month < 1 || month > 12 || day < 1 || day > 31 ||
        !(latitude >= -90.0 && latitude <= 90.0) ||
        !(longitude >= -180.0 && longitude <= 180.0)) {
        return times;
    }
    const std::int64_t julian_day =
        days_from_civil(year, static_cast<unsigned>(month), static_cast<unsigned>(day)) +
        2440588;  // Unix epoch day number -> Julian day number
    const double t = (static_cast<double>(julian_day) - 2451545.0) / 36525.0;

    const double l0 = wrap_deg(280.46646 + t * (36000.76983 + t * 0.0003032));
    const double m = 357.52911 + t * (35999.05029 - 0.0001537 * t);
    const double e = 0.016708634 - t * (0.000042037 + 0.0000001267 * t);
    const double center =
        std::sin(kDeg * m) * (1.914602 - t * (0.004817 + 0.000014 * t)) +
        std::sin(kDeg * 2 * m) * (0.019993 - 0.000101 * t) +
        std::sin(kDeg * 3 * m) * 0.000289;
    const double true_long = l0 + center;
    const double omega_star = 125.04 - 1934.136 * t;
    const double apparent_long = true_long - 0.00569 - 0.00478 * std::sin(kDeg * omega_star);
    const double mean_obliq =
        23.0 + (26.0 + (21.448 - t * (46.815 + t * (0.00059 - t * 0.001813))) / 60.0) / 60.0;
    const double obliq = mean_obliq + 0.00256 * std::cos(kDeg * omega_star);
    const double declination =
        std::asin(std::sin(kDeg * obliq) * std::sin(kDeg * apparent_long)) / kDeg;

    const double tan_half = std::tan(kDeg * (obliq / 2.0));
    const double var_y = tan_half * tan_half;
    // NOAA equation of time: the bracket is in radians, multiply by 4/deg→minutes.
    const double eq_time =
        4.0 * (var_y * std::sin(kDeg * 2 * l0) - 2 * e * std::sin(kDeg * m) +
               4 * e * var_y * std::sin(kDeg * m) * std::cos(kDeg * 2 * l0) -
               0.5 * var_y * var_y * std::sin(kDeg * 4 * l0) -
               1.25 * e * e * std::sin(kDeg * 2 * m)) /
        kDeg;

    // cos(zenith 90.833 deg incl. refraction) with lat/lon in degrees, lon east positive.
    const double cos_omega =
        std::cos(kDeg * 90.833) / (std::cos(kDeg * latitude) * std::cos(kDeg * declination)) -
        std::tan(kDeg * latitude) * std::tan(kDeg * declination);
    if (cos_omega < -1.0 || cos_omega > 1.0) {
        // Polar day or night: mark which, so backgrounds hold a fixed bucket
        // while the display hides the (nonexistent) sun times. cos H < -1
        // means the day length would exceed 24 h (midnight sun); > 1 means
        // the sun never rises.
        times.polar_day = cos_omega < -1.0;
        times.polar_night = cos_omega > 1.0;
        return times;
    }
    const double hour_angle_deg = std::acos(cos_omega) / kDeg;
    // Solar noon in local minutes: 720 - 4*lon(east positive) - eq_time + tz.
    const double solar_noon =
        720.0 - 4.0 * longitude - eq_time + static_cast<double>(tz_offset_seconds) / 60.0;
    const double sunrise = solar_noon - 4.0 * hour_angle_deg;
    const double sunset = solar_noon + 4.0 * hour_angle_deg;
    // Cross-midnight shifts are clamped into the day; backgrounds use the
    // period bucket which handles wrap-around.
    times.available = true;
    times.sunrise_minute = static_cast<int>(std::lround(sunrise));
    times.sunset_minute = static_cast<int>(std::lround(sunset));
    // Full modulo wrap keeps the documented [0, 1440) contract even for
    // extreme timezone/longitude combinations (review P3-2); the period
    // bucket normalizes by rise anyway.
    times.sunrise_minute = ((times.sunrise_minute % 1440) + 1440) % 1440;
    times.sunset_minute = ((times.sunset_minute % 1440) + 1440) % 1440;
    return times;
}

namespace {
DayPeriod bucket(int minute, int rise, int set, int window) noexcept {
    if (window <= 0) window = 1;
    if (window > 360) window = 360;
    // Normalize minute relative to rise to handle dates where rise/set wrap.
    const int rel = ((minute - rise) % 1440 + 1440) % 1440;
    const int span = ((set - rise) % 1440 + 1440) % 1440;
    if (span <= 0) return DayPeriod::Night;  // degenerate, never mid-latitude
    if (rel >= span) return DayPeriod::Night;
    if (rel < window) return DayPeriod::Dawn;
    if (rel >= span - window) return DayPeriod::Dusk;
    return DayPeriod::Day;
}
}  // namespace

DayPeriod day_period(const SunTimes& times, int minute_of_day, int dawn_dusk_minutes) {
    if (times.available) {
        return bucket(minute_of_day, times.sunrise_minute, times.sunset_minute, dawn_dusk_minutes);
    }
    if (times.polar_day) return DayPeriod::Day;
    if (times.polar_night) return DayPeriod::Night;
    // Neither computed nor polar: no position was configured. Use the
    // LOC-02 default basis.
    return default_day_period(minute_of_day, dawn_dusk_minutes);
}

DayPeriod default_day_period(int minute_of_day, int dawn_dusk_minutes) {
    return bucket(minute_of_day % 1440, kDefaultSunriseMinute, kDefaultSunsetMinute,
                  dawn_dusk_minutes);
}

PanelSky panel_sky(bool valid_time, int minute, const SunTimes& sun) {
    if (!valid_time || sun.polar_night) return PanelSky::Night;
    if (sun.polar_day) return PanelSky::Day;
    const int rise = sun.available ? sun.sunrise_minute : kDefaultSunriseMinute;
    const int set = sun.available ? sun.sunset_minute : kDefaultSunsetMinute;
    const int span = (set - rise + 1440) % 1440;
    const int relative = (minute - rise + 1440) % 1440;
    if (span == 0) return PanelSky::Night;
    if (relative < span) {
        if (relative < std::min(kPanelTwilightMinutes, (span + 1) / 2)) return PanelSky::Sunrise;
        return span - relative <= kPanelTwilightMinutes ? PanelSky::Sunset : PanelSky::Day;
    }
    const int night_span = 1440 - span;
    if (relative - span < std::min(kPanelTwilightMinutes, (night_span + 1) / 2)) return PanelSky::Dusk;
    return 1440 - relative <= kPanelTwilightMinutes ? PanelSky::Dawn : PanelSky::Night;
}

CivilTime to_civil(std::int64_t utc_seconds, std::int32_t tz_offset_seconds) {
    const std::int64_t local = utc_seconds + tz_offset_seconds;
    const std::int64_t days = local >= 0 ? local / 86400 : (local - 86399) / 86400;
    const std::int64_t rem = local - days * 86400;
    CivilTime civil;
    civil_from_days(days, civil.year, civil.month, civil.day);
    civil.minute_of_day = static_cast<int>(rem / 60);
    return civil;
}

std::int64_t from_civil(int year, int month, int day, int minute_of_day,
                        std::int32_t tz_offset_seconds) {
    const std::int64_t days = days_from_civil(year, static_cast<unsigned>(month),
                                              static_cast<unsigned>(day));
    return days * 86400 + static_cast<std::int64_t>(minute_of_day) * 60 -
           static_cast<std::int64_t>(tz_offset_seconds);
}
}  // namespace chirp
