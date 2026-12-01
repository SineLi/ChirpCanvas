#include "chirp/location.hpp"

#include <cmath>
#include <cstring>

namespace chirp {
namespace {
// Record payload: version u8 | present u8 | lat_e7 i32 | lon_e7 i32.
constexpr std::size_t kLocationPayload = 10;
// Record payload: version u8 | set u8 | offset i32.
constexpr std::size_t kTimezonePayload = 6;
constexpr std::uint8_t kVersion = 1;

bool load(ConfigStore& store, std::uint8_t id, std::uint8_t* payload, std::size_t expect) {
    std::uint8_t raw[kMaxRecordBytes];
    std::size_t total = 0;
    if (!store.read(id, raw, sizeof(raw), total)) return false;
    std::uint8_t decoded[kMaxRecordBytes];
    std::size_t size = 0;
    if (!decode_record(raw, total, decoded, sizeof(decoded), size)) return false;
    if (size != expect || decoded[0] != kVersion) return false;
    std::memcpy(payload, decoded, expect);
    return true;
}

bool save(ConfigStore& store, std::uint8_t id, const std::uint8_t* payload, std::size_t size) {
    std::uint8_t raw[kMaxRecordBytes];
    const std::size_t total = encode_record(payload, size, raw, sizeof(raw));
    if (total == 0) return false;
    return store.write(id, raw, total);
}
}  // namespace

bool LocationService::set(double latitude, double longitude) {
    if (!(latitude >= -90.0 && latitude <= 90.0) || !(longitude >= -180.0 && longitude <= 180.0)) {
        return false;
    }
    const auto lat_e7 = static_cast<std::int32_t>(std::llround(latitude * 1e7));
    const auto lon_e7 = static_cast<std::int32_t>(std::llround(longitude * 1e7));
    if (lat_e7 < -kLatitudeE7Max || lat_e7 > kLatitudeE7Max ||
        lon_e7 < -kLongitudeE7Max || lon_e7 > kLongitudeE7Max) {
        return false;
    }
    std::uint8_t payload[kLocationPayload] = {kVersion, 1, 0, 0, 0, 0, 0, 0, 0, 0};
    put_u32(payload + 2, static_cast<std::uint32_t>(lat_e7));
    put_u32(payload + 6, static_cast<std::uint32_t>(lon_e7));
    return save(store_, kRecLocation, payload, kLocationPayload);
}

bool LocationService::clear() {
    std::uint8_t payload[kLocationPayload] = {kVersion, 0, 0, 0, 0, 0, 0, 0, 0, 0};
    return save(store_, kRecLocation, payload, kLocationPayload);
}

LocationReading LocationService::read() const {
    LocationReading reading;
    std::uint8_t payload[kLocationPayload];
    if (!load(store_, kRecLocation, payload, kLocationPayload) || payload[1] == 0) {
        return reading;  // unset: never return stale coordinates
    }
    reading.set = true;
    reading.latitude =
        static_cast<double>(static_cast<std::int32_t>(get_u32(payload + 2))) / 1e7;
    reading.longitude =
        static_cast<double>(static_cast<std::int32_t>(get_u32(payload + 6))) / 1e7;
    return reading;
}

bool LocationService::set_timezone(std::int32_t offset_seconds) {
    if (offset_seconds < -kMaxTzOffsetSeconds || offset_seconds > kMaxTzOffsetSeconds) {
        return false;
    }
    std::uint8_t payload[kTimezonePayload] = {kVersion, 1, 0, 0, 0, 0};
    put_u32(payload + 2, static_cast<std::uint32_t>(offset_seconds));
    return save(store_, kRecTimezone, payload, kTimezonePayload);
}

bool LocationService::clear_timezone() {
    std::uint8_t payload[kTimezonePayload] = {kVersion, 0, 0, 0, 0, 0};
    return save(store_, kRecTimezone, payload, kTimezonePayload);
}

TimezoneReading LocationService::read_timezone() const {
    TimezoneReading reading;
    std::uint8_t payload[kTimezonePayload];
    if (!load(store_, kRecTimezone, payload, kTimezonePayload) || payload[1] == 0) {
        return reading;
    }
    reading.set = true;
    reading.offset_seconds = static_cast<std::int32_t>(get_u32(payload + 2));
    return reading;
}
}  // namespace chirp
