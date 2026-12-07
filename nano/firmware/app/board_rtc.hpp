#pragma once

#include "chirp/device_time.hpp"

namespace chirp {

// First-board DS3231 on I2C3. Calendar registers hold UTC.
DeviceNow read_board_rtc();
bool write_board_rtc(UtcSeconds utc);

}  // namespace chirp
