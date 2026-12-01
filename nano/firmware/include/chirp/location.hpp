#pragma once
#include "chirp/config_store.hpp"

namespace chirp {
// LOC-01: WGS84 coordinates with explicit set/unset semantics. First-time
// skip and clear both read back as unset; after clear the old coordinates are
// never returned. Persistence failures keep the previous valid state.
struct LocationReading {
    bool set = false;
    double latitude = 0.0;   // WGS84 degrees, [-90, 90]
    double longitude = 0.0;  // WGS84 degrees, [-180, 180]
};

// The timezone record is deliberately independent of the location record so a
// cleared sun position can keep the device local time (requirement suggestion
// accepted). Draft representation: fixed UTC offset. A date-varying rule
// (DST/IANA) stays open until the protocol freezes; the wire field must stay
// versioned so a richer rule can replace this without breaking hosts.
struct TimezoneReading {
    bool set = false;
    std::int32_t offset_seconds = 0;  // [-14h, +14h]
};

constexpr std::int32_t kMaxTzOffsetSeconds = 14 * 3600;
constexpr std::int32_t kLatitudeE7Max = 900000000;    // ±90 deg in 1e-7 deg
constexpr std::int32_t kLongitudeE7Max = 1800000000;  // ±180 deg in 1e-7 deg

class LocationService {
public:
    explicit LocationService(ConfigStore& store) : store_(store) {}

    bool set(double latitude, double longitude);
    bool clear();
    LocationReading read() const;

    bool set_timezone(std::int32_t offset_seconds);
    bool clear_timezone();
    TimezoneReading read_timezone() const;

private:
    ConfigStore& store_;
};
}  // namespace chirp
