#include "chirp/config_store.hpp"
#include "chirp/crc.hpp"
#include "chirp/device_time.hpp"
#include "chirp/location.hpp"
#include "chirp/recognition_plan.hpp"
#include "chirp/sun_times.hpp"

#include <array>
#include <cstring>
#include <iostream>

namespace {
int checks = 0;
void check(bool condition, const char* expression, int line) {
    ++checks;
    if (!condition) {
        std::cerr << "FAIL line " << line << ": " << expression << '\n';
        std::exit(1);
    }
}
#define CHECK(expression) check((expression), #expression, __LINE__)

// ----------------------------------------------------------- CRC + records
void crc_and_records() {
    CHECK(chirp::crc16_ccitt(reinterpret_cast<const std::uint8_t*>("123456789"), 9) == 0x29B1);
    std::uint8_t buffer[64];
    const std::size_t total = chirp::encode_record(
        reinterpret_cast<const std::uint8_t*>("payload"), 7, buffer, sizeof(buffer));
    CHECK(total == 7 + 2);
    std::uint8_t decoded[64];
    std::size_t size = 0;
    CHECK(chirp::decode_record(buffer, total, decoded, sizeof(decoded), size));
    CHECK(size == 7 && std::memcmp(decoded, "payload", 7) == 0);
    buffer[2] ^= 0x40;  // one flipped bit must invalidate the record
    CHECK(!chirp::decode_record(buffer, total, decoded, sizeof(decoded), size));

    chirp::MemoryConfigStore store;
    std::uint8_t out[chirp::kMaxRecordBytes];
    std::size_t read_size = 0;
    CHECK(!store.read(chirp::kRecLocation, out, sizeof(out), read_size));  // absent
    CHECK(store.write(chirp::kRecLocation, buffer, 16));
    CHECK(store.read(chirp::kRecLocation, out, sizeof(out), read_size) && read_size == 16);
    store.fail_next_write = true;
    CHECK(!store.write(chirp::kRecLocation, buffer, 16));
    CHECK(store.read(chirp::kRecLocation, out, sizeof(out), read_size) && read_size == 16);
    CHECK(store.remove(chirp::kRecLocation));
    CHECK(!store.read(chirp::kRecLocation, out, sizeof(out), read_size));
}

// ------------------------------------------------------------- device time
void device_time_service() {
    chirp::TimeService service;
    CHECK(service.now().validity == chirp::TimeValidity::Unconfirmed);
    CHECK(!service.apply_sync(0));   // non-UTC garbage rejected, state intact
    CHECK(!service.apply_sync(-100));
    CHECK(service.now().validity == chirp::TimeValidity::Unconfirmed);
    CHECK(service.apply_sync(1777777777));
    CHECK(service.now().utc == 1777777777 && service.now().validity == chirp::TimeValidity::Valid);
    CHECK(!service.wall_regression());
    CHECK(service.sync_count() == 1);
    CHECK(service.apply_sync(1777777000));  // backward jump applies...
    CHECK(service.now().utc == 1777777000 && service.wall_regression());
    service.restore(1000, false);  // untrusted RTC reading keeps the flag clear
    CHECK(service.now().utc == 1000 && service.now().validity == chirp::TimeValidity::Unconfirmed);
    CHECK(!service.wall_regression() && service.sync_count() == 0);
    service.restore(2000, true);
    CHECK(service.now().validity == chirp::TimeValidity::Valid);
}

// ---------------------------------------------------------------- location
void location_service() {
    chirp::MemoryConfigStore store;
    chirp::LocationService service(store);
    CHECK(!service.read().set);   // first skip == unset
    CHECK(!service.read_timezone().set);

    CHECK(!service.set(91.0, 0.0));    // range guards
    CHECK(!service.set(0.0, -180.5));
    CHECK(service.set(39.9042, 116.4074));
    const auto reading = service.read();
    CHECK(reading.set);
    CHECK(reading.latitude > 39.9041 && reading.latitude < 39.9043);
    CHECK(reading.longitude > 116.4073 && reading.longitude < 116.4075);

    CHECK(service.clear());
    CHECK(!service.read().set);  // cleared: never returns stale coordinates

    CHECK(service.set_timezone(8 * 3600));
    CHECK(service.read_timezone().set && service.read_timezone().offset_seconds == 8 * 3600);
    CHECK(service.clear());  // clearing the sun position keeps local time
    CHECK(service.read_timezone().set);
    CHECK(!service.set_timezone(14 * 3600 + 1));
    CHECK(service.set_timezone(-12 * 3600));
    CHECK(!service.read().set);
    CHECK(service.read_timezone().offset_seconds == -12 * 3600);

    // Persistence failure keeps the previous valid state (no half-written).
    CHECK(service.set(31.2304, 121.4737));
    store.fail_next_write = true;
    CHECK(!service.clear());
    CHECK(service.read().set && service.read().latitude > 31.23);
    store.fail_next_write = true;
    CHECK(!service.set(10.0, 10.0));
    CHECK(service.read().latitude > 31.23);  // old position survives
}

// ---------------------------------------------------------------- sun times
void sun_and_periods() {
    // Mid-latitudes, east-positive longitude, seconds-based offset.
    const auto beijing = chirp::sun_times(2026, 3, 20, 39.9042, 116.4074, 8 * 3600);
    CHECK(beijing.available);
    CHECK(beijing.sunrise_minute >= 5 * 60 + 55 && beijing.sunrise_minute <= 6 * 60 + 35);
    CHECK(beijing.sunset_minute >= 18 * 60 + 5 && beijing.sunset_minute <= 18 * 60 + 45);
    const int day_minutes = beijing.sunset_minute - beijing.sunrise_minute;
    CHECK(day_minutes > 11 * 60 && day_minutes < 13 * 60);  // equinox is ~12h

    const auto london = chirp::sun_times(2026, 6, 21, 51.5074, -0.1278, 0);
    CHECK(london.available);
    CHECK(london.sunrise_minute >= 3 * 60 + 30 && london.sunrise_minute <= 4 * 60 + 0);
    CHECK(london.sunset_minute >= 20 * 60 + 5 && london.sunset_minute <= 20 * 60 + 40);

    // Polar day / night: no times available, background holds a fixed bucket.
    const auto tromso_june = chirp::sun_times(2026, 6, 21, 69.6492, 18.9553, 3600);
    const auto tromso_dec = chirp::sun_times(2026, 12, 21, 69.6492, 18.9553, 3600);
    CHECK(!tromso_june.available && !tromso_dec.available);
    CHECK(tromso_june.polar_day && tromso_dec.polar_night);
    CHECK(chirp::day_period(tromso_june, 0) == chirp::DayPeriod::Day);
    CHECK(chirp::day_period(tromso_dec, 720) == chirp::DayPeriod::Night);

    // LOC-02 default basis: 07:00 / 18:00 when no position is set.
    CHECK(chirp::default_day_period(6 * 60 + 59) == chirp::DayPeriod::Night);
    CHECK(chirp::default_day_period(7 * 60) == chirp::DayPeriod::Dawn);
    CHECK(chirp::default_day_period(8 * 60 + 1) == chirp::DayPeriod::Day);
    CHECK(chirp::default_day_period(17 * 60) == chirp::DayPeriod::Dusk);
    CHECK(chirp::default_day_period(18 * 60 + 30) == chirp::DayPeriod::Night);
    // Neither computed nor polar: no position at all falls back to the basis.
    CHECK(chirp::day_period(chirp::SunTimes{}, 7 * 60) == chirp::DayPeriod::Dawn);

    // Civil conversion round trips across offsets and midnight.
    const std::int64_t utc = chirp::from_civil(2026, 3, 20, 6 * 60, 8 * 3600);
    const auto civil = chirp::to_civil(utc, 8 * 3600);
    CHECK(civil.year == 2026 && civil.month == 3 && civil.day == 20);
    CHECK(civil.minute_of_day == 6 * 60);
    const auto shifted = chirp::to_civil(utc - 9 * 3600, -5 * 3600);  // 13:00Z -> 08:00 local
    CHECK(shifted.day == 19 && shifted.minute_of_day == 8 * 60);
}

// -------------------------------------------------------- recognition plan
void recognition_plan_module() {
    chirp::RecognitionPlan plan;
    CHECK(chirp::validate_plan(plan) == chirp::PlanValidation::Ok);  // empty pause plan
    CHECK(chirp::recognition_active(plan, 0));     // default: empty pause list runs all day
    CHECK(chirp::recognition_active(plan, 1439));

    chirp::RecognitionPlan recognize;
    recognize.mode = chirp::PlanMode::RecognizeWithin;
    CHECK(!chirp::recognition_active(recognize, 500));  // empty list: paused all day
    recognize.segments[0] = {480, 720};  // 08:00..12:00
    recognize.segment_count = 1;
    CHECK(chirp::validate_plan(recognize) == chirp::PlanValidation::Ok);
    CHECK(!chirp::recognition_active(recognize, 479));   // start inclusive
    CHECK(chirp::recognition_active(recognize, 480));
    CHECK(chirp::recognition_active(recognize, 719));
    CHECK(!chirp::recognition_active(recognize, 720));   // end exclusive

    // Cross-midnight: end < start ends on the next day.
    chirp::RecognitionPlan night;
    night.mode = chirp::PlanMode::RecognizeWithin;
    night.segments[0] = {1380, 360};
    night.segment_count = 1;
    CHECK(chirp::recognition_active(night, 1380));
    CHECK(chirp::recognition_active(night, 23 * 60 + 59));
    CHECK(chirp::recognition_active(night, 0));
    CHECK(chirp::recognition_active(night, 359));
    CHECK(!chirp::recognition_active(night, 360));

    // PauseWithin inverts the union.
    night.mode = chirp::PlanMode::PauseWithin;
    CHECK(!chirp::recognition_active(night, 100));
    CHECK(chirp::recognition_active(night, 1000));
    night.enabled = false;
    CHECK(!chirp::recognition_active(night, 1000));  // master switch wins

    // Overlaps unite; full duplicates and bad ranges are rejected.
    chirp::RecognitionPlan overlap;
    overlap.mode = chirp::PlanMode::RecognizeWithin;
    overlap.segments[0] = {60, 120};
    overlap.segments[1] = {100, 180};  // overlapping union
    overlap.segment_count = 2;
    CHECK(chirp::validate_plan(overlap) == chirp::PlanValidation::Ok);
    CHECK(chirp::recognition_active(overlap, 110));
    overlap.segments[2] = {60, 120};
    overlap.segment_count = 3;
    CHECK(chirp::validate_plan(overlap) == chirp::PlanValidation::SegmentRepeat);
    overlap.segments[2] = {700, 700};
    CHECK(chirp::validate_plan(overlap) == chirp::PlanValidation::SegmentRange);
    overlap.segments[2] = {700, 1440};
    CHECK(chirp::validate_plan(overlap) == chirp::PlanValidation::SegmentRange);
    overlap.segment_count = chirp::kMaxPlanSegments + 1;
    CHECK(chirp::validate_plan(overlap) == chirp::PlanValidation::TooManySegments);

    // Service: defaults, atomic replace, invalid keeps previous, reboot keeps.
    chirp::MemoryConfigStore store;
    chirp::PlanService service(store);
    const auto default_plan = service.read();
    CHECK(default_plan && default_plan->enabled && default_plan->mode == chirp::PlanMode::PauseWithin &&
          default_plan->segment_count == 0);
    chirp::RecognitionPlan custom;
    custom.mode = chirp::PlanMode::RecognizeWithin;
    custom.segments[0] = {420, 1080};
    custom.segments[1] = {1320, 300};
    custom.segment_count = 2;
    CHECK(service.replace(custom));
    auto bad = custom;
    bad.segments[2] = {0, 0};
    bad.segment_count = 3;
    CHECK(!service.replace(bad));  // invalid config rejected as a whole
    const auto retained = service.read();
    CHECK(retained && retained->segment_count == 2);
    chirp::PlanService rebooted(store);
    const auto restored = rebooted.read();
    CHECK(restored && restored->segment_count == 2 && restored->segments[1].start_minute == 1320);
    CHECK(rebooted.set_enabled(false));
    const auto stopped = rebooted.read();
    CHECK(stopped && !chirp::recognition_active(*stopped, 500));

    store.fail_next_read = true;
    CHECK(!rebooted.set_enabled(true));  // Cannot replace the saved schedule with defaults.
    const auto still_stopped = rebooted.read();
    CHECK(still_stopped && !still_stopped->enabled && still_stopped->segment_count == 2);
    CHECK(rebooted.set_enabled(true));
    const auto running = rebooted.read();
    CHECK(running && chirp::recognition_active(*running, 500));

    const std::uint8_t truncated[] = {1};
    std::uint8_t record[chirp::kMaxRecordBytes];
    const auto size = chirp::encode_record(truncated, sizeof(truncated), record, sizeof(record));
    CHECK(size && store.write(chirp::kRecPlan, record, size));
    CHECK(!rebooted.read());  // A CRC-valid record can still have an incomplete header.
}
}  // namespace

int main() {
    crc_and_records();
    device_time_service();
    location_service();
    sun_and_periods();
    recognition_plan_module();
    std::cout << "Config checks passed: " << checks << '\n';
    return 0;
}
