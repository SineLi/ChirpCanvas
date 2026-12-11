#pragma once
#include <cstdint>

namespace chirp {
enum class DayPeriod : std::uint8_t { Night = 0, Dawn = 1, Day = 2, Dusk = 3 };
enum class PanelSky : std::uint8_t { Night, Dawn, Sunrise, Day, Sunset, Dusk };
constexpr int kPanelTwilightMinutes = 90;

// Sunrise/sunset for one civil date, local minutes of day. `available` is
// false for polar day/night and for missing input; consumers then hide the
// times (DISP-01) instead of inventing them. The polar flags distinguish
// "no position configured" (both false: fall back to the default basis)
// from a computed polar state.
struct SunTimes {
    bool available = false;
    bool polar_day = false;   // sun never sets: hold the Day bucket
    bool polar_night = false; // sun never rises: hold the Night bucket
    int sunrise_minute = 0;   // [0, 1440), local civil
    int sunset_minute = 0;    // [0, 1440), local civil
};

// Configurable test default; the final dawn/dusk length is a pending product
// decision (待确认). Kept here so every consumer shares one value.
constexpr int kDefaultDawnDuskMinutes = 60;
// LOC-02 default basis when no position is set (local 07:00 / 18:00).
constexpr int kDefaultSunriseMinute = 7 * 60;
constexpr int kDefaultSunsetMinute = 18 * 60;

PanelSky panel_sky(bool valid_time, int minute, const SunTimes& sun);

// Pure NOAA-style calculation; no library, no I/O, host-deterministic.
SunTimes sun_times(int year, int month, int day, double latitude, double longitude,
                   std::int32_t tz_offset_seconds);

// Day-period background bucket. Dawn is [rise, rise+window), Day up to
// set-window, Dusk until set, Night elsewhere. With `times.available=false`
// the 07:00/18:00 default basis drives the same windows (LOC-02); polar day
// collapses to Day and polar night to Night.
DayPeriod day_period(const SunTimes& times, int minute_of_day,
                     int dawn_dusk_minutes = kDefaultDawnDuskMinutes);

// Same transition rules as day_period() but derived from the fixed default
// basis; used when no position is configured.
DayPeriod default_day_period(int minute_of_day,
                             int dawn_dusk_minutes = kDefaultDawnDuskMinutes);

// Splits a UTC timestamp into a civil local date/time with an offset.
struct CivilTime {
    int year = 0;
    int month = 0;
    int day = 0;
    int minute_of_day = 0;
};
CivilTime to_civil(std::int64_t utc_seconds, std::int32_t tz_offset_seconds);
std::int64_t from_civil(int year, int month, int day, int minute_of_day,
                        std::int32_t tz_offset_seconds);
}  // namespace chirp
