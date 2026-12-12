#include "chirp/session.hpp"
#include "chirp/sqlite_config_store.hpp"
#include "chirp/sqlite_hit_log.hpp"
#include "chirp/transport.hpp"

#if defined(CHIRP_RV1103_RESIDENT)
#include "board_capture.hpp"
#include "board_panel.hpp"
#include "board_rtc.hpp"
#include "field_rolling.hpp"
#include "species_catalog.hpp"
#endif

#include <algorithm>
#include <array>
#include <cerrno>
#include <chrono>
#include <cctype>
#include <csignal>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <random>
#include <string>
#include <string_view>
#include <utility>

#include <dirent.h>
#include <fcntl.h>
#include <linux/gpio.h>
#include <poll.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <termios.h>
#include <unistd.h>

namespace {
using namespace chirp;
using namespace std::chrono;

constexpr char kUart[] = "/dev/ttyS4";
constexpr unsigned kLinkLine = 2;  // GPIO1_A2, low when E104 connects.
constexpr std::size_t kCodeLength = 6;
constexpr std::uint16_t kFixtureRulesVersion = UINT16_MAX;
#if defined(CHIRP_RV1103_RESIDENT)
#ifndef CHIRP_RESIDENT_VERSION
#define CHIRP_RESIDENT_VERSION "w121201"
#endif
constexpr char kVersion[] = CHIRP_RESIDENT_VERSION;
constexpr unsigned kFieldModelVersion = 2;
constexpr char kFieldModelSha[] =
    "8185333743ef3ea27c3e6d518e35ea40d7e395027c35bfc2fc5ee92f41df9b06";

struct ResidentOptions {
    bool fixture = false;
    std::string panel_assets;
    std::string ble_address;
    std::string nand_log;
    std::string field_log;
    std::string field_overlay;
    std::string update_health{};
};

bool valid_ble_address(std::string_view address) {
    if (address.size() != 17) return false;
    constexpr std::string_view hex = "0123456789abcdefABCDEF";
    for (std::size_t i = 0; i < address.size(); ++i) {
        if (i % 3 == 2 ? address[i] != ':' : hex.find(address[i]) == hex.npos) return false;
    }
    return true;
}

bool read_options(int argc, char** argv, ResidentOptions& options) {
    for (int index = 3; index < argc; ++index) {
        const std::string_view option(argv[index]);
        if (option == "--fixture") {
            options.fixture = true;
            continue;
        }
        if (index + 1 >= argc) return false;
        const auto* value = argv[++index];
        if (option == "--panel-assets") {
            options.panel_assets = value;
        } else if (option == "--ble-address") {
            options.ble_address = value;
        } else if (option == "--nand-log") {
            options.nand_log = value;
        } else if (option == "--field-log") {
            options.field_log = value;
        } else if (option == "--field-overlay") {
            options.field_overlay = value;
        } else if (option == "--update-health") {
            options.update_health = value;
        } else {
            return false;
        }
    }
    if (!options.ble_address.empty()) return valid_ble_address(options.ble_address);
    return options.panel_assets.empty();
}
#else
constexpr char kVersion[] = "ble-d1";
#endif
volatile std::sig_atomic_t stopping = 0;

void stop(int) { stopping = 1; }

struct Fd {
    int value;
    explicit Fd(int descriptor) : value(descriptor) {}
    ~Fd() { if (value >= 0) close(value); }
    Fd(const Fd&) = delete;
    Fd& operator=(const Fd&) = delete;
};

#if defined(CHIRP_RV1103_RESIDENT)
// stdout/stderr already point to this private file from init. Disk sync and
// rotation run outside the capture, BLE and rendering threads.
class NandDebugLog {
public:
    explicit NandDebugLog(std::string path) : path_(std::move(path)) {
        if (!path_.empty()) worker_ = std::thread([this] { run(); });
    }
    ~NandDebugLog() {
        if (!worker_.joinable()) return;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            done_ = true;
        }
        ready_.notify_one();
        worker_.join();
    }

private:
    void run() {
        std::unique_lock<std::mutex> lock(mutex_);
        while (!ready_.wait_for(lock, seconds(30), [this] { return done_; })) {
            lock.unlock();
            maintain();
            lock.lock();
        }
        lock.unlock();
        fdatasync(STDOUT_FILENO);
    }

    void maintain() {
        if (fdatasync(STDOUT_FILENO) < 0) std::perror("DEBUG NAND sync");
        struct stat status{};
        constexpr off_t limit = 512 * 1024;
        if (fstat(STDOUT_FILENO, &status) != 0 || status.st_size < limit) return;
        const auto rotated = path_ + ".1";
        const auto temporary = path_ + ".new";
        Fd next(open(temporary.c_str(), O_WRONLY | O_CREAT | O_TRUNC | O_APPEND | O_CLOEXEC, 0600));
        if (next.value < 0) {
            std::perror("DEBUG NAND create");
            return;
        }
        flockfile(stdout);
        flockfile(stderr);
        std::fflush(stdout);
        std::fflush(stderr);
        bool ok = std::rename(path_.c_str(), rotated.c_str()) == 0;
        if (ok && std::rename(temporary.c_str(), path_.c_str()) != 0) {
            std::rename(rotated.c_str(), path_.c_str());
            ok = false;
        }
        if (ok) ok = dup2(next.value, STDOUT_FILENO) >= 0 && dup2(next.value, STDERR_FILENO) >= 0;
        funlockfile(stderr);
        funlockfile(stdout);
        if (ok) std::puts("DEBUG NAND rotated");
        else std::fputs("DEBUG NAND rotation failed\n", stderr);
    }

    const std::string path_;
    std::mutex mutex_;
    std::condition_variable ready_;
    bool done_ = false;
    std::thread worker_;
};
#endif

#if !defined(CHIRP_RV1103_RESIDENT)
MonotonicMs monotonic_ms() {
    return static_cast<MonotonicMs>(duration_cast<milliseconds>(
        steady_clock::now().time_since_epoch()).count());
}
#endif

bool configure_uart(int fd) {
    termios settings{};
    if (tcgetattr(fd, &settings) < 0) return false;
    cfmakeraw(&settings);
    settings.c_cflag &= ~static_cast<tcflag_t>(CRTSCTS | CSTOPB);
    settings.c_cflag |= CLOCAL | CREAD;
    return cfsetspeed(&settings, B115200) == 0 && tcsetattr(fd, TCSANOW, &settings) == 0 &&
           tcflush(fd, TCIOFLUSH) == 0;
}

int open_gpio_bank(const char* label) {
    // Linux numbers the character devices in probe order, which can skip disabled banks.
    DIR* devices = opendir("/dev");
    if (!devices) return -1;
    constexpr char prefix[] = "gpiochip";
    int bank = -1;
    while (const auto* entry = readdir(devices)) {
        if (std::strncmp(entry->d_name, prefix, sizeof(prefix) - 1) != 0) continue;
        const char* index = entry->d_name + sizeof(prefix) - 1;
        if (!*index || index[std::strspn(index, "0123456789")] != '\0') continue;
        const int fd = openat(dirfd(devices), entry->d_name, O_RDONLY | O_CLOEXEC);
        if (fd < 0) continue;
        gpiochip_info info{};
        if (ioctl(fd, GPIO_GET_CHIPINFO_IOCTL, &info) == 0 &&
            std::strncmp(info.label, label, sizeof(info.label)) == 0) {
            bank = fd;
            break;
        }
        close(fd);
    }
    closedir(devices);
    if (bank < 0) errno = ENODEV;
    return bank;
}

int open_gpio_events(const char* label, unsigned line, const char* consumer) {
    Fd bank(open_gpio_bank(label));
    if (bank.value < 0) return -1;
    gpioevent_request request{};
    request.lineoffset = line;
    request.handleflags = GPIOHANDLE_REQUEST_INPUT;
    request.eventflags = GPIOEVENT_REQUEST_BOTH_EDGES;
    std::snprintf(request.consumer_label, sizeof(request.consumer_label), "%s", consumer);
    if (ioctl(bank.value, GPIO_GET_LINEEVENT_IOCTL, &request) < 0) return -1;
    if (fcntl(request.fd, F_SETFL, O_NONBLOCK) < 0) {
        close(request.fd);
        return -1;
    }
    return request.fd;
}

bool read_active_low(int fd, bool& active) {
    gpiohandle_data input{};
    if (ioctl(fd, GPIOHANDLE_GET_LINE_VALUES_IOCTL, &input) < 0) return false;
    active = input.values[0] == 0;
    return true;
}

bool clear_link_events(int fd, bool& disconnected) {
    gpioevent_data event{};
    while (true) {
        const auto count = read(fd, &event, sizeof(event));
        if (count < 0 && errno == EINTR) continue;
        if (count < 0 && errno == EAGAIN) return true;
        if (count != static_cast<ssize_t>(sizeof(event))) return false;
        if (event.id == GPIOEVENT_EVENT_RISING_EDGE) disconnected = true;
    }
}

#if defined(CHIRP_RV1103_RESIDENT)
std::string device_name_for(std::string_view address) {
    std::string name = "ChirpCanvas";
    if (address.empty()) return name;
    name += '-';
    for (const auto c : address.substr(12)) {
        if (c != ':') name += static_cast<char>(std::toupper(static_cast<unsigned char>(c)));
    }
    return name;
}

std::string e104_command(int uart, int link, std::string_view command) {
    bool connected = false;
    if (!read_active_low(link, connected) || connected || tcflush(uart, TCIFLUSH) != 0) return {};
    if (write(uart, command.data(), command.size()) != static_cast<ssize_t>(command.size())) return {};

    // Configuration replies can contain raw bytes and need not end in CRLF.
    const auto deadline = steady_clock::now() + milliseconds(150);
    std::string reply;
    while (steady_clock::now() < deadline && reply.size() < 80) {
        if (!read_active_low(link, connected) || connected) return {};
        pollfd readable{uart, POLLIN, 0};
        const int ready = poll(&readable, 1, reply.empty() ? 20 : 12);
        if (ready == 0 && !reply.empty()) break;
        if (ready < 0 || (ready > 0 && !(readable.revents & POLLIN))) break;
        if (ready == 0) continue;
        std::array<char, 32> data{};
        const auto count = read(uart, data.data(), data.size());
        if (count > 0) reply.append(data.data(), static_cast<std::size_t>(count));
    }
    return reply;
}

bool configure_broadcast_name(int uart, int link, std::string_view address, std::string_view name) {
    const auto mac = e104_command(uart, link, "AT+MAC?");
    const auto payload = mac.find("+OK=");
    if (payload == mac.npos || mac.size() - payload - 4 < 6) return false;
    const auto* bytes = reinterpret_cast<const unsigned char*>(mac.data() + payload + 4);
    // E104 sends the least significant MAC byte first over UART.
    char actual[18]{};
    std::snprintf(actual, sizeof(actual), "%02X:%02X:%02X:%02X:%02X:%02X",
                  unsigned(bytes[5]), unsigned(bytes[4]), unsigned(bytes[3]),
                  unsigned(bytes[2]), unsigned(bytes[1]), unsigned(bytes[0]));
    if (!std::equal(address.begin(), address.end(), actual, [](char a, char b) {
        return std::toupper(static_cast<unsigned char>(a)) == b;
    })) return false;

    const auto matches = [name](std::string_view reply) {
        const auto start = reply.find("+OK=");
        if (start == reply.npos) return false;
        auto value = reply.substr(start + 4);
        const auto end = value.find_first_of("\r\n");
        return value.substr(0, end) == name;
    };
    if (matches(e104_command(uart, link, "AT+NAME?"))) return true;
    const auto result = e104_command(uart, link, "AT+NAME=" + std::string(name));
    return result.find("+OK") != result.npos && matches(e104_command(uart, link, "AT+NAME?"));
}
#endif

bool send_frame(int uart, std::uint16_t sequence, const Message& message) {
    std::vector<std::uint8_t> bytes;
    std::vector<std::uint8_t> frame;
    if (!encode_message(message, bytes) ||
        !FrameParser::write_frame(sequence, bytes.data(), bytes.size(), frame)) return false;

    for (std::size_t offset = 0; offset < frame.size();) {
        const auto written = write(uart, frame.data() + offset, frame.size() - offset);
        if (written > 0) {
            offset += static_cast<std::size_t>(written);
        } else if (written < 0 && errno == EINTR && !stopping) {
            continue;
        } else if (written < 0 && errno == EAGAIN) {
            pollfd writable{uart, POLLOUT, 0};
            if (poll(&writable, 1, 1000) <= 0 || !(writable.revents & POLLOUT)) return false;
        } else {
            return false;
        }
    }
    return true;
}

std::string generate_code() {
    std::random_device entropy;
    std::uniform_int_distribution<unsigned> digits(0, 999999);
    char code[kCodeLength + 1]{};
    std::snprintf(code, sizeof(code), "%06u", digits(entropy));
    return code;
}

struct BoardService {
    DeviceCore& core;
    DeviceSession& session;
#if defined(CHIRP_RV1103_RESIDENT)
    DeviceRuntime& runtime;
    BoardCapturePump& capture;
    int reset_fd;
    BoardPanel* panel;
    std::string_view ble_address;
    MonotonicMs last_pcm = monotonic_ms();
    MonotonicMs next_stats = last_pcm + 30000;
    bool last_pressed = false;
    std::optional<RefreshRequest> refresh_request{};
    std::string update_health{};
    unsigned trial_periods = 0;

    void refresh(bool bound, std::string_view code) {
        if (!panel) return;
        if (!refresh_request) return;
        PanelSnapshot view;
        view.bound = bound;
        view.show_power_prompt = runtime.reset_display_active();
        view.device_name = session.device_name();
        std::copy_n(code.begin(), kCodeLength, view.code.begin());
        view.sky = core.background_sky();
        view.clock = core.clock_text();
        view.civil = core.local_civil_time();
        view.sun = core.today_sun();
        view.birds = core.pending_scene();
        view.allow_bird_additions = refresh_request->purpose == RefreshPurpose::Scene;
        view.rotate_full_bird_grids = (refresh_request->reasons & BirdRotationDue) != 0;
        view.bird_outline_px = 4;
        view.bird_low_contrast = true;
        panel->submit(view, (refresh_request->reasons & Recovery) != 0);
        refresh_request.reset();
    }
#endif

    Message handle(MonotonicMs now, const Message& request) {
#if defined(CHIRP_RV1103_RESIDENT)
        const bool was_bound = session.bound();
        const auto validity = core.time().validity();
        auto reply = runtime.handle(now, request);
        if (panel && reply.status == MsgStatus::Ok &&
            (was_bound != session.bound() || validity != core.time().validity() ||
             request.type == MsgType::SetLocation || request.type == MsgType::ClearLocation ||
             request.type == MsgType::SetTimezone)) {
            core.request_display_update();
        }
        return reply;
#else
        core.tick(now);
        return session.handle(request);
#endif
    }

    bool tick() {
#if defined(CHIRP_RV1103_RESIDENT)
        BoardCapture::Period period;
        BoardCapturePump::Status capture_status;
        const auto result = capture.next(period, capture_status);
        const auto now = monotonic_ms();
        bool pressed = false;
        bool ignored = false;
        if (!clear_link_events(reset_fd, ignored) || !read_active_low(reset_fd, pressed)) return false;
        if (pressed != last_pressed) {
            std::printf("SW2 %s\n", pressed ? "pressed" : "released");
            last_pressed = pressed;
        }
        runtime.feed_reset_button(now, pressed);
        if (panel) {
            Selection shown;
            if (const auto done = panel->collect(&shown)) runtime.refresh_complete(now, *done, &shown);
            refresh_request = runtime.poll(now);
        } else if (runtime.poll(now)) {
            runtime.refresh_complete(now, true);
        }
        if (capture_status.gap) {
            runtime.audio_gap();
            trial_periods = 0;
        }
        if (result == BoardCapture::Result::Data) {
            runtime.push_audio(period.pcm.data(), period.frames, period.end_ms);
            last_pcm = now;
            // The NPU self-test ran before capture. Verify a second of real PCM
            // here, even if the saved recognition schedule is currently paused.
            if (!update_health.empty() && ++trial_periods == 100) {
                std::ofstream marker(update_health);
                marker << "npu=ok live_pcm_periods=" << trial_periods << '\n';
                marker.close();
                if (!marker) return false;
                update_health.clear();
            }
        } else if (result == BoardCapture::Result::Error || now - last_pcm >= 1000) {
            return false;
        }
        if (now >= next_stats) {
            const auto stats = runtime.stats();
            const auto io = runtime.log_stats();
            std::printf("CAPTURE submitted=%llu processed=%llu busy=%llu discarded=%llu errors=%llu "
                        "hits=%llu rejected=%llu overruns=%u queue_drops=%u write_errors=%llu max_ms=%llu uptime_ms=%llu\n",
                        static_cast<unsigned long long>(stats.submitted),
                        static_cast<unsigned long long>(stats.processed),
                        static_cast<unsigned long long>(stats.skipped_busy),
                        static_cast<unsigned long long>(stats.discarded),
                        static_cast<unsigned long long>(stats.inference_errors),
                        static_cast<unsigned long long>(stats.accepted_hits),
                        static_cast<unsigned long long>(stats.rejected_hits), capture_status.overruns,
                        capture_status.queue_drops,
                        static_cast<unsigned long long>(io.write_failures),
                        static_cast<unsigned long long>(stats.max_window_latency_ms),
                        static_cast<unsigned long long>(now));
            next_stats = now + 30000;
        }
#endif
        return true;
    }
};

Message handle_request(MonotonicMs now, Message request, BoardService& service, BindingService& binding,
                       std::string_view code) {
    if (request.type != MsgType::Bind) return service.handle(now, request);

    const auto size = request.body.size();
    if (size != kOwnerBytes && size != kOwnerBytes + kCodeLength) {
        return {request.request_id, request.type, MsgStatus::BadRequest, {}};
    }
    if (!binding.bound() && (size == kOwnerBytes ||
        !std::equal(code.begin(), code.end(), request.body.begin() + kOwnerBytes))) {
        return {request.request_id, request.type, MsgStatus::Unauthorized, {}};
    }
    request.body.resize(kOwnerBytes);
    return service.handle(now, request);
}

bool seed_fixture(HitLogRecorder& recorder, DeviceCore& core, MonotonicMs now) {
    HitLogBounds bounds;
    if (!recorder.store().bounds(bounds)) return false;
    if (bounds.newest != 0) return true;
    const std::array<SpeciesId, 2> birds{37, 43};
    const auto utc_ms = core.time().utc_ms_at(now);
    const HitLogFormat format{3000, 3000, 1, 1, kFixtureRulesVersion};
    if (!utc_ms || !recorder.capture(birds.data(), birds.size(),
        {now, utc_ms, core.time().sync_count()}, format) || !recorder.seal() || !recorder.write_one()) {
        return false;
    }
    std::puts("FIXTURE created one synthetic hit-log block");
    return true;
}

bool write_pairing_code(const std::string& dir, const std::string& code) {
    return static_cast<bool>(std::ofstream(dir + "/pairing-code") << code << '\n');
}

bool serve(int uart, int link, BoardService& service, BindingService& binding,
           HitLogRecorder& recorder, const std::string& dir, bool with_fixture) {
    auto code = generate_code();
    if (!write_pairing_code(dir, code)) return false;
    pollfd ports[]{{link, POLLIN, 0}, {uart, POLLIN, 0}};
    FrameParser parser;
    bool connected = false;
    if (!read_active_low(link, connected)) return false;
#if defined(CHIRP_RV1103_RESIDENT)
    bool name_ready = service.ble_address.empty();
    auto next_name_check = monotonic_ms();
#endif
    std::printf("READY %s UART4 115200 8N1 link=%s bound=%d\n",
                kVersion, connected ? "connected" : "advertising", binding.bound());

    while (!stopping) {
#if defined(CHIRP_RV1103_RESIDENT)
        if (!service.tick()) return false;
        service.refresh(binding.bound(), code);
        const auto name_check_time = monotonic_ms();
        if (!connected && !name_ready && name_check_time >= next_name_check) {
            name_ready = configure_broadcast_name(uart, link, service.ble_address, service.session.device_name());
            next_name_check = name_check_time + 5000;
            std::printf("BLE broadcast name %s: %s\n", name_ready ? "verified" : "not verified",
                        service.session.device_name());
        }
        const auto ready = poll(ports, 2, 0);
#else
        const auto ready = poll(ports, 2, 500);
#endif
        if (ready < 0 && errno == EINTR) continue;
        if (ready < 0 || ((ports[0].revents | ports[1].revents) & (POLLERR | POLLHUP | POLLNVAL))) {
            return false;
        }
        if (ports[0].revents & POLLIN) {
            bool disconnected = false;
            if (!clear_link_events(link, disconnected) || !read_active_low(link, connected)) return false;
            service.session.clear_owner();
            parser = {};
            if (disconnected && tcflush(uart, TCIOFLUSH) < 0) return false;
            std::printf("LINK %s\n", connected ? "connected" : "disconnected");
        }
        if (!(ports[1].revents & POLLIN)) continue;
        std::array<std::uint8_t, 256> buffer{};
        const auto bytes_read = read(uart, buffer.data(), buffer.size());
        if (bytes_read < 0 && (errno == EAGAIN || errno == EINTR)) continue;
        if (bytes_read < 0) return false;
        if (!connected || bytes_read == 0) continue;

        const auto size = static_cast<std::size_t>(bytes_read);
        std::size_t offset = 0;
        do {
            const auto event = parser.feed(offset < size ? buffer.data() + offset : nullptr, size - offset);
            offset += event.consumed_bytes;
            if (event.kind == FrameEventKind::None) {
                if (offset == size || event.consumed_bytes == 0) break;
                continue;
            }
            if (event.kind != FrameEventKind::FrameReceived) {
                std::printf("RX frame error=%u\n", static_cast<unsigned>(event.kind));
                continue;
            }
            Message request;
            if (!decode_message(event.frame.payload.data(), event.frame.payload.size(), request)) {
                std::puts("RX invalid message header");
                continue;
            }
            const auto now = monotonic_ms();
            const auto response = handle_request(now, std::move(request), service, binding, code);
            if (response.type == MsgType::SyncTime && response.status == MsgStatus::Ok) {
                std::printf("UTC synced count=%u\n", service.core.time().sync_count());
#if defined(CHIRP_RV1103_RESIDENT)
                const auto utc = service.core.time().now().utc;
                std::printf("RTC %s utc=%lld\n", write_board_rtc(utc) ? "verified" : "write failed",
                            static_cast<long long>(utc));
#endif
                if (with_fixture && !seed_fixture(recorder, service.core, now)) {
                    std::fputs("FIXTURE append failed\n", stderr);
                }
            }
            std::printf("MSG seq=%u request=%u type=%u status=%u response_body=%zu\n",
                        static_cast<unsigned>(event.frame.seq), static_cast<unsigned>(response.request_id),
                        static_cast<unsigned>(response.type), static_cast<unsigned>(response.status),
                        response.body.size());
            if (!send_frame(uart, event.frame.seq, response)) return false;
        } while (offset < size || parser.pending_bytes() != 0);
    }
    return true;
}
}  // namespace

int main(int argc, char** argv) {
#if defined(CHIRP_RV1103_RESIDENT)
    if (argc == 2 && std::string_view(argv[1]) == "--release-info") {
        std::printf("%s %u %u %u %s\n", kVersion, kFieldModelVersion,
                    static_cast<unsigned>(FieldRolling::kCatalog), static_cast<unsigned>(FieldRolling::kRules),
                    kFieldModelSha);
        return 0;
    }
    ResidentOptions options;
    if (argc < 3 || !read_options(argc, argv, options)) {
        std::fputs("Usage: chirpcanvas_rv1103_resident PRIVATE_STATE_DIR MODEL [--fixture] "
                   "[--panel-assets DIR --ble-address ADDRESS] [--nand-log PATH] "
                   "[--field-overlay PATH] [--update-health PATH] [--field-log PATH]\n", stderr);
        return 2;
    }
    const bool with_fixture = options.fixture;
#else
    const bool with_fixture = argc == 3 && std::string_view(argv[2]) == "--fixture";
    if (argc != 2 && !with_fixture) {
        std::fputs("Usage: chirpcanvas_rv1103_ble_diag PRIVATE_STATE_DIR [--fixture]\n", stderr);
        return 2;
    }
#endif
    umask(0077);
    std::setvbuf(stdout, nullptr, _IOLBF, 0);
    std::signal(SIGINT, stop);
    std::signal(SIGTERM, stop);
#if defined(CHIRP_RV1103_RESIDENT)
    NandDebugLog nand_log(options.nand_log);
    if (!options.nand_log.empty()) std::puts("DEBUG NAND enabled sync_seconds=30 rotate_kib=512");
#endif

    Fd uart(open(kUart, O_RDWR | O_NOCTTY | O_NONBLOCK | O_CLOEXEC));
    if (uart.value < 0 || !configure_uart(uart.value)) {
        std::perror(kUart);
        return 1;
    }
    Fd link(open_gpio_events("gpio1", kLinkLine, "chirp-ble-link"));
    if (link.value < 0) {
        std::perror("E104 LINK GPIO1_A2");
        return 1;
    }

    const std::string dir(argv[1]);
#if defined(CHIRP_RV1103_RESIDENT)
    // Reserve the ALSA DMA buffer before the model takes most of CMA. Start
    // sampling only when the consumer is ready to drain the capture device.
    BoardCapture capture;
    if (!capture.open("/dev/snd/pcmC0D0c", false)) {
        std::perror("Could not configure resident capture");
        return 1;
    }
    auto inference = create_rknn_worker();
    InferenceArtifacts artifacts;
    artifacts.model_path = argv[2];
    artifacts.verify_model_hash = true;
    artifacts.field_overlay_path = options.field_overlay;
    constexpr char kFrozenBaseSha[] = "6eee826456560c5fa6e6fdfb48123b396382634aaf7d9839053eacf6bc90c79e";
    const char* base_sha = options.field_overlay.empty() ? kFieldModelSha : kFrozenBaseSha;
    std::copy_n(base_sha, artifacts.model_sha256.size(), artifacts.model_sha256.begin());
    const auto status = inference->init(artifacts);
    if (status != InferenceError::Ok) {
        std::fprintf(stderr, "RKNN: %s\n", inference_error_text(status));
        return 1;
    }
    if (!options.update_health.empty()) {
        const auto silence = std::make_unique<std::int32_t[]>(kPcmWindowSamples);
        InferenceWindowResult result;
        if (inference->submit(1, monotonic_ms(), silence.get(), result) != InferenceError::Ok ||
            result.ready_outputs != kModelOutputs) {
            std::fputs("UPDATE NPU self-test failed\n", stderr);
            return 1;
        }
        std::printf("UPDATE NPU self-test outputs=%u duration_ms=%u\n",
                    static_cast<unsigned>(result.ready_outputs), result.duration_ms);
    }
    Fd reset_button(open_gpio_events("gpio3", 1, "chirp-reset-button"));
    if (reset_button.value < 0) {
        std::perror("SW2 GPIO3_A1");
        return 1;
    }
    FieldRolling policy;
    std::unique_ptr<FieldLog> field_log;
    if (!options.field_log.empty()) {
        field_log = std::make_unique<FieldLog>(options.field_log);
        if (!field_log->ready()) {
            std::fputs("FIELD LOG open failed\n", stderr);
            return 1;
        }
    }
    const HitLogFormat format{3000, 1000, kFieldModelVersion, FieldRolling::kCatalog, FieldRolling::kRules};
    std::printf("MODEL ready model_sha256=%s catalog=2 rules=%u field_log=%s\n",
                kFieldModelSha, FieldRolling::kRules, field_log ? "enabled" : "disabled");
    constexpr char kHitDatabase[] = "/hits.db";
#else
    constexpr HitLogFormat format{};
    constexpr char kHitDatabase[] = "/fixture-hits.db";
#endif
    SqliteConfigStore config;
    SqliteHitLogStore hits({0, 1024 * 1024});
    if (!config.open((dir + "/config.db").c_str()) || !hits.open((dir + kHitDatabase).c_str())) {
        std::fputs("Could not open diagnostic databases\n", stderr);
        return 1;
    }
    HitLogRecorder recorder(hits);
    MemoryEventStorage summaries;
    DeviceCore core(config, summaries, {}, {}, &recorder, format);
    BindingService binding(config);
    std::string boot_id;
#if defined(CHIRP_RV1103_RESIDENT)
    if (!(std::ifstream("/proc/sys/kernel/random/boot_id") >> boot_id) || boot_id.size() != 36) {
        std::fputs("Could not read system boot ID\n", stderr);
        return 1;
    }
#endif
    FactoryResetService reset(config, core, binding, {}, boot_id);
    std::string device_name = "ChirpCanvas";
#if defined(CHIRP_RV1103_RESIDENT)
    device_name = device_name_for(options.ble_address);
#endif
    DeviceSession session(binding, core, reset, device_name.c_str(), kVersion);
#if defined(CHIRP_RV1103_RESIDENT)
    std::array<AssetInfo, kSpeciesCount> assets{};
    for (const auto& species : kSpeciesCatalog) assets[species.id] = species.asset;
    // The field run uses the existing panel asset pack. A reused ID must never select old artwork.
    for (const auto id : {52, 54, 186, 191, 205, 221}) assets[id].available = false;
    static_assert(kModelOutputs == kSpeciesCount);
    std::unique_ptr<BoardPanel> panel;
    if (!options.panel_assets.empty()) {
        panel = std::make_unique<BoardPanel>(options.panel_assets, options.ble_address);
        if (!panel->ready()) {
            std::fputs("Could not open panel assets\n", stderr);
            return 1;
        }
    }
    auto runtime = std::make_unique<DeviceRuntime>(core, reset, session, *inference,
        [&](const auto& result, auto& ids) {
            const auto decision = policy.evaluate(result);
            if (field_log) {
                const auto utc = core.time().utc_ms_at(result.submitted_ms);
                field_log->write_window(result, decision, monotonic_ms(), utc.value_or(0));
            }
            std::size_t count = 0;
            for (SpeciesId id = 0; id < kModelOutputs; ++id) {
                if (decision.emitted[id / 8] & (1u << (id % 8))) ids[count++] = id;
            }
            if (result.sequence % 30 == 0 || count != 0) {
                std::printf("FIELD seq=%llu audio_epoch=%llu alerts=%zu log_errors=%u\n",
                            static_cast<unsigned long long>(result.sequence),
                            static_cast<unsigned long long>(result.audio_epoch), count, field_log ? field_log->errors() : 0);
            }
            return count;
        }, panel != nullptr);
    const auto rtc = read_board_rtc();
    std::printf("BOOT RTC valid=%d utc=%lld field_base_q=70 high_q=100 hop_ms=%u rules=%u\n",
                rtc.validity == TimeValidity::Valid, static_cast<long long>(rtc.utc),
                static_cast<unsigned>(format.hop_ms), static_cast<unsigned>(format.rules_version));
    auto pump = std::make_unique<BoardCapturePump>(capture, !options.nand_log.empty());
    if (!runtime->start(monotonic_ms(), assets, rtc) || !pump->start()) {
        std::perror("Could not start resident capture");
        return 1;
    }
    std::printf("CAPTURE ready format=S24_LE period_frames=%zu buffer_frames=%u queue_periods=%zu\n",
                BoardCapture::kPeriodFrames, capture.buffer_frames(), BoardCapturePump::kQueuePeriods);
    BoardService service{core, session, *runtime, *pump, reset_button.value, panel.get(), options.ble_address};
    service.update_health = options.update_health;
#else
    core.boot(monotonic_ms(), {});
    if (!reset.run_pending_reset(monotonic_ms())) return 1;
    BoardService service{core, session};
#endif
    const bool served = serve(uart.value, link.value, service, binding, recorder, dir, with_fixture);
#if defined(CHIRP_RV1103_RESIDENT)
    if (!runtime->stop()) return 1;
#endif
    if (!served) {
        std::fputs("BLE diagnostic stopped with an error\n", stderr);
        return 1;
    }
    return 0;
}
