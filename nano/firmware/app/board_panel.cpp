#include "board_panel.hpp"

#include <algorithm>
#include <cerrno>
#include <chrono>
#include <cstdio>
#include <utility>

#include <fcntl.h>
#include <linux/gpio.h>
#include <linux/spi/spidev.h>
#include <sys/ioctl.h>
#include <unistd.h>

namespace chirp {
namespace {
using namespace std::chrono;
constexpr std::size_t kLutBytes = 799;
using Lut = std::array<std::uint8_t, kLutBytes>;

struct Fd {
    int value;
    explicit Fd(int descriptor = -1) : value(descriptor) {}
    ~Fd() { if (value >= 0) close(value); }
    Fd(const Fd&) = delete;
    Fd& operator=(const Fd&) = delete;
};

class PanelBus {
public:
    bool open_device();
    bool reset();
    bool refresh(const PanelAssets& assets, const PanelFrame& frame, const PanelFrame* previous, bool full);
    void recover();

private:
    bool pins(bool dc, bool reset_high);
    int busy_level() const;
    bool cycle(const char* stage, milliseconds timeout) const;
    bool send(std::uint8_t command, const std::uint8_t* data = nullptr, std::size_t size = 0);
    bool parameter(std::uint8_t command, std::uint8_t data) { return send(command, &data, 1); }
    bool power_on();
    bool power_off();
    bool apply_lut(const PanelAssets& assets, const char* name);
    bool write_plane(const PanelAssets& assets, const PanelFrame* frame, const PanelFrame* previous, bool b);
    bool refresh_phase(const char* name, milliseconds timeout);

    Fd spi_;
    Fd output_;
    Fd busy_;
    bool may_be_powered_ = false;
};

bool PanelBus::open_device() {
    spi_.value = open("/dev/spidev0.0", O_RDWR | O_CLOEXEC);
    std::uint8_t mode = SPI_MODE_0, bits = 8, lsb = 0;
    std::uint32_t speed_hz = 2000000;
    if (spi_.value < 0 || ioctl(spi_.value, SPI_IOC_WR_MODE, &mode) < 0 ||
        ioctl(spi_.value, SPI_IOC_WR_LSB_FIRST, &lsb) < 0 ||
        ioctl(spi_.value, SPI_IOC_WR_BITS_PER_WORD, &bits) < 0 ||
        ioctl(spi_.value, SPI_IOC_WR_MAX_SPEED_HZ, &speed_hz) < 0) return false;
    Fd chip(open("/dev/gpiochip1", O_RDONLY | O_CLOEXEC));
    if (chip.value < 0) return false;
    gpiohandle_request outputs{};
    outputs.lines = 2;
    outputs.lineoffsets[0] = 22;
    outputs.lineoffsets[1] = 23;
    outputs.flags = GPIOHANDLE_REQUEST_OUTPUT;
    outputs.default_values[1] = 1;
    std::snprintf(outputs.consumer_label, sizeof(outputs.consumer_label), "chirp-panel");
    if (ioctl(chip.value, GPIO_GET_LINEHANDLE_IOCTL, &outputs) < 0) return false;
    output_.value = outputs.fd;
    gpiohandle_request input{};
    input.lines = 1;
    input.lineoffsets[0] = 25;
    input.flags = GPIOHANDLE_REQUEST_INPUT;
    std::snprintf(input.consumer_label, sizeof(input.consumer_label), "chirp-panel-busy");
    if (ioctl(chip.value, GPIO_GET_LINEHANDLE_IOCTL, &input) < 0) return false;
    busy_.value = input.fd;
    return true;
}

bool PanelBus::pins(bool dc, bool reset_high) {
    gpiohandle_data values{};
    values.values[0] = dc;
    values.values[1] = reset_high;
    return ioctl(output_.value, GPIOHANDLE_SET_LINE_VALUES_IOCTL, &values) == 0;
}

int PanelBus::busy_level() const {
    gpiohandle_data values{};
    return ioctl(busy_.value, GPIOHANDLE_GET_LINE_VALUES_IOCTL, &values) == 0 ? values.values[0] : -1;
}

bool PanelBus::cycle(const char* stage, milliseconds timeout) const {
    const auto start = steady_clock::now();
    long long low_at = -1;
    do {
        const auto level = busy_level();
        const auto elapsed = duration_cast<milliseconds>(steady_clock::now() - start).count();
        if (level < 0) break;
        if (level == 0 && low_at < 0) low_at = elapsed;
        if (level == 1 && low_at >= 0) {
            std::printf("PANEL %s busy_low_ms=%lld ready_ms=%lld\n", stage, low_at,
                        static_cast<long long>(elapsed));
            return true;
        }
        std::this_thread::sleep_for(microseconds(500));
    } while (steady_clock::now() - start < timeout);
    std::fprintf(stderr, "PANEL %s BUSY failed level=%d low_ms=%lld\n", stage, busy_level(), low_at);
    return false;
}

bool PanelBus::reset() {
    const auto start = steady_clock::now();
    for (int pulse = 0; pulse < 2; ++pulse) {
        if (!pins(false, false)) return false;
        std::this_thread::sleep_for(milliseconds(20));
        if (!pins(false, true)) return false;
        std::this_thread::sleep_for(milliseconds(10));
    }
    do {
        const auto value = busy_level();
        if (value < 0) return false;
        if (value == 1) {
            std::printf("PANEL RESET ready_ms=%lld\n",
                        static_cast<long long>(duration_cast<milliseconds>(steady_clock::now() - start).count()));
            return true;
        }
        std::this_thread::sleep_for(microseconds(500));
    } while (steady_clock::now() - start < seconds(1));
    return false;
}

bool PanelBus::send(std::uint8_t command, const std::uint8_t* data, std::size_t size) {
    if (!pins(false, true) || write(spi_.value, &command, 1) != 1) return false;
    return size == 0 || (pins(true, true) && write(spi_.value, data, size) == static_cast<ssize_t>(size));
}

bool PanelBus::power_on() {
    may_be_powered_ = true;
    if (!send(0x04) || !cycle("PON", seconds(5))) return false;
    std::this_thread::sleep_for(milliseconds(10));
    return true;
}

bool PanelBus::power_off() {
    if (!parameter(0x02, 0) || !cycle("POF", seconds(5))) return false;
    may_be_powered_ = false;
    return true;
}

bool PanelBus::apply_lut(const PanelAssets& assets, const char* name) {
    const std::string path = assets.path + "/" + name + ".bin";
    Fd file(open(path.c_str(), O_RDONLY | O_CLOEXEC));
    Lut lut{};
    if (file.value < 0 || read(file.value, lut.data(), lut.size()) != static_cast<ssize_t>(lut.size())) {
        std::fprintf(stderr, "PANEL unable to load %s\n", name);
        return false;
    }
    constexpr std::uint8_t preamble[]{0x0f, 0xa9};
    return send(0x00, preamble, sizeof(preamble)) && send(0x20, lut.data(), lut.size());
}

bool PanelBus::write_plane(const PanelAssets& assets, const PanelFrame* frame, const PanelFrame* previous, bool b) {
    if (!send(0x10)) return false;
    std::this_thread::sleep_for(milliseconds(20));
    if (!pins(true, true)) return false;
    PanelRow row{}, old{};
    std::array<std::uint8_t, kPanelWidth / 2> packed{};
    for (int y = 0; y < kPanelRows; ++y) {
        if (frame && !frame->row(assets, y, row)) return false;
        if (previous && !previous->row(assets, y, old)) return false;
        const auto code = [&](std::size_t x) {
            const auto recipe = previous && row[x] == old[x] ? kPanelHold : row[x];
            return b ? recipe & 7 : recipe >> 3;
        };
        for (std::size_t x = 0; x < packed.size(); ++x) {
            packed[x] = static_cast<std::uint8_t>((code(2 * x) << 4) | code(2 * x + 1));
        }
        if (write(spi_.value, packed.data(), packed.size()) != static_cast<ssize_t>(packed.size())) return false;
    }
    return true;
}

bool PanelBus::refresh_phase(const char* name, milliseconds timeout) {
    if (!parameter(0x12, 0) || !cycle(name, timeout)) return false;
    std::this_thread::sleep_for(milliseconds(10));
    return true;
}

bool PanelBus::refresh(const PanelAssets& assets, const PanelFrame& frame, const PanelFrame* previous, bool full) {
    if (!reset() || !parameter(0xe9, 0x01)) return false;
    std::this_thread::sleep_for(milliseconds(10));
    if (!parameter(0x30, 0x04) || !parameter(0x41, 0x00) ||
        !parameter(0xe0, 0x02) || !parameter(0xe6, 0x19)) return false;
    if (full && (!apply_lut(assets, "full_clear") || !write_plane(assets, nullptr, nullptr, false) ||
                 !power_on() || !refresh_phase("CLEAR", seconds(15)) || !power_off() ||
                 !apply_lut(assets, "qual_phase1") || !write_plane(assets, &frame, nullptr, false) ||
                 !power_on() || !refresh_phase("QUAL1", seconds(15)) ||
                 !apply_lut(assets, "qual_phase2") || !refresh_phase("QUAL2", seconds(20)) ||
                 !apply_lut(assets, "qual_phase3") || !write_plane(assets, &frame, nullptr, true) ||
                 !refresh_phase("QUAL3", seconds(5)) || !power_off())) return false;
    const auto* mask = full ? nullptr : previous;
    return apply_lut(assets, "hold_phase1") && write_plane(assets, &frame, mask, false) &&
           power_on() && refresh_phase("HOLD1", seconds(15)) &&
           apply_lut(assets, "hold_phase2") && refresh_phase("HOLD2", seconds(20)) &&
           apply_lut(assets, "hold_phase3") && write_plane(assets, &frame, mask, true) &&
           refresh_phase("HOLD3", seconds(5)) && power_off();
}

void PanelBus::recover() {
    if (!may_be_powered_) return;
    if (busy_level() == 1 && power_off()) return;
    const bool reset_low = pins(false, false);
    std::fprintf(stderr, "PANEL fallback reset_low=%d\n", reset_low);
    std::this_thread::sleep_for(milliseconds(20));
}

// A minute-sensitive revision can round to the same text. Compare the composed
// rows to avoid a waveform when there is no pixel change.
bool compare(const PanelAssets& assets, const PanelFrame& frame, const PanelFrame& previous, bool& changed) {
    PanelRow a{}, b{};
    changed = false;
    for (int row = 0; row < kPanelRows; ++row) {
        if (!frame.row(assets, row, a) || !previous.row(assets, row, b)) return false;
        if (a != b) {
            changed = true;
            break;
        }
    }
    return true;
}
}  // namespace

BoardPanel::BoardPanel(const std::string& assets, std::string address)
    : assets_(assets), address_(std::move(address)) {
    if (assets_.valid()) worker_ = std::thread(&BoardPanel::run, this);
}

BoardPanel::~BoardPanel() {
    {
        std::lock_guard<std::mutex> lock(mutex_);
        stopping_ = true;
    }
    available_.notify_one();
    if (worker_.joinable()) worker_.join();
}

void BoardPanel::submit(const PanelSnapshot& view, bool recovery) {
    {
        std::lock_guard<std::mutex> lock(mutex_);
        pending_ = view;
        recovery_ = recovery;
    }
    available_.notify_one();
}

std::optional<bool> BoardPanel::collect(Selection* birds) {
    std::lock_guard<std::mutex> lock(mutex_);
    if (birds && result_.value_or(false)) *birds = displayed_birds_;
    return std::exchange(result_, std::nullopt);
}

void BoardPanel::run() {
    std::optional<PanelFrame> displayed;
    bool needs_recovery = false;
    while (true) {
        PanelSnapshot view;
        bool recovery = false;
        {
            std::unique_lock<std::mutex> lock(mutex_);
            available_.wait(lock, [&] { return stopping_ || pending_.has_value(); });
            if (stopping_) return;
            view = *pending_;
            pending_.reset();
            recovery = recovery_;
        }
        const auto start = steady_clock::now();
        const auto seed = static_cast<std::uint32_t>(start.time_since_epoch().count());
        PanelFrame frame(assets_, view, address_, displayed ? &*displayed : nullptr, recovery || needs_recovery, seed);
        const bool full = frame.full();
        bool changed = true;
        bool ok = frame.valid() && (full || compare(assets_, frame, *displayed, changed));
        if (ok && changed) {
            std::printf("PANEL start %s bound=%d valid_time=%d sky=%u birds=%zu power_prompt=%d\n",
                        full ? "full" : "partial", view.bound, view.clock.valid,
                        static_cast<unsigned>(view.sky), frame.birds().count, view.show_power_prompt);
            PanelBus bus;
            ok = bus.open_device() && bus.refresh(assets_, frame, displayed ? &*displayed : nullptr, full);
            if (!ok) bus.recover();
        }
        std::printf("PANEL done %s success=%d elapsed_ms=%lld\n",
                    changed ? (full ? "full" : "partial") : "unchanged", ok,
                    static_cast<long long>(duration_cast<milliseconds>(steady_clock::now() - start).count()));
        if (ok) displayed = frame;
        needs_recovery = !ok;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            if (ok) displayed_birds_ = frame.birds();
            result_ = ok;
        }
    }
}
}  // namespace chirp
