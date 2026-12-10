#include "board_rtc.hpp"
#include "chirp/sun_times.hpp"

#include <array>
#include <fcntl.h>
#include <linux/i2c-dev.h>
#include <linux/i2c.h>
#include <sys/ioctl.h>
#include <unistd.h>

namespace chirp {
namespace {
constexpr unsigned kAddress = 0x68;
constexpr std::uint8_t kStatus = 0x0f;
constexpr std::uint8_t kOscillatorStopped = 0x80;

class RtcBus {
public:
    ~RtcBus() { if (fd_ >= 0) close(fd_); }

    bool read(std::uint8_t reg, std::uint8_t* data, std::uint16_t size) const {
        i2c_msg messages[]{{kAddress, 0, 1, &reg}, {kAddress, I2C_M_RD, size, data}};
        i2c_rdwr_ioctl_data transfer{messages, 2};
        return ioctl(fd_, I2C_RDWR, &transfer) == 2;
    }

    bool write(std::uint8_t* data, std::uint16_t size) const {
        i2c_msg message{kAddress, 0, size, data};
        i2c_rdwr_ioctl_data transfer{&message, 1};
        return ioctl(fd_, I2C_RDWR, &transfer) == 1;
    }

private:
    const int fd_ = open("/dev/i2c-3", O_RDWR | O_CLOEXEC);
};

int from_bcd(std::uint8_t value) {
    return (value & 0x0f) <= 9 && (value >> 4) <= 9 ? 10 * (value >> 4) + (value & 0x0f) : -1;
}

std::uint8_t bcd(int value) {
    return static_cast<std::uint8_t>(((value / 10) << 4) | (value % 10));
}
}  // namespace

DeviceNow read_board_rtc() {
    RtcBus bus;
    std::uint8_t status{};
    std::array<std::uint8_t, 7> time{};
    if (!bus.read(0, time.data(), time.size()) || !bus.read(kStatus, &status, 1) ||
        (status & kOscillatorStopped) || (time[2] & 0x40) || (time[5] & 0x80)) return {};

    const int second = from_bcd(time[0]);
    const int minute = from_bcd(time[1]);
    const int hour = from_bcd(time[2]);
    const int day = from_bcd(time[4]);
    const int month = from_bcd(time[5]);
    const int year = from_bcd(time[6]);
    if (second < 0 || second > 59 || minute < 0 || minute > 59 || hour < 0 || hour > 23 ||
        day < 1 || day > 31 || month < 1 || month > 12 || year < 0) return {};

    const auto utc = from_civil(2000 + year, month, day, hour * 60 + minute, 0) + second;
    const auto decoded = to_civil(utc, 0);
    if (decoded.day != day || decoded.month != month || decoded.year != 2000 + year) return {};
    return {utc, TimeValidity::Valid};
}

bool write_board_rtc(UtcSeconds utc) {
    const auto time = to_civil(utc, 0);
    if (time.year < 2000 || time.year > 2099) return false;
    const auto weekday = static_cast<int>((utc / 86400 + 4) % 7) + 1;
    std::uint8_t date[]{0, bcd(static_cast<int>(utc % 60)), bcd(time.minute_of_day % 60),
                        bcd(time.minute_of_day / 60), bcd(weekday), bcd(time.day),
                        bcd(time.month), bcd(time.year - 2000)};
    RtcBus bus;
    std::uint8_t status{};
    if (!bus.write(date, sizeof(date)) || !bus.read(kStatus, &status, 1)) return false;
    // A one preserves each alarm flag, including an alarm raised after the read.
    std::uint8_t clear[]{kStatus, static_cast<std::uint8_t>((status & ~kOscillatorStopped) | 0x03)};
    if ((status & kOscillatorStopped) && !bus.write(clear, sizeof(clear))) return false;
    const auto verified = read_board_rtc();
    return verified.validity == TimeValidity::Valid && verified.utc >= utc && verified.utc - utc <= 1;
}

}  // namespace chirp
