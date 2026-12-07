#include "chirp/session.hpp"
#include "chirp/sqlite_config_store.hpp"
#include "chirp/sqlite_hit_log.hpp"
#include "chirp/transport.hpp"

#include <algorithm>
#include <array>
#include <cerrno>
#include <chrono>
#include <csignal>
#include <cstdio>
#include <fstream>
#include <random>
#include <string>
#include <string_view>
#include <utility>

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
volatile std::sig_atomic_t stopping = 0;

void stop(int) { stopping = 1; }

struct Fd {
    int value;
    explicit Fd(int descriptor) : value(descriptor) {}
    ~Fd() { if (value >= 0) close(value); }
    Fd(const Fd&) = delete;
    Fd& operator=(const Fd&) = delete;
};

MonotonicMs monotonic_ms() {
    return static_cast<MonotonicMs>(duration_cast<milliseconds>(
        steady_clock::now().time_since_epoch()).count());
}

bool configure_uart(int fd) {
    termios settings{};
    if (tcgetattr(fd, &settings) < 0) return false;
    cfmakeraw(&settings);
    settings.c_cflag &= ~static_cast<tcflag_t>(CRTSCTS | CSTOPB);
    settings.c_cflag |= CLOCAL | CREAD;
    return cfsetspeed(&settings, B115200) == 0 && tcsetattr(fd, TCSANOW, &settings) == 0 &&
           tcflush(fd, TCIOFLUSH) == 0;
}

int open_link() {
    Fd bank(open("/dev/gpiochip1", O_RDONLY | O_CLOEXEC));
    if (bank.value < 0) return -1;
    gpioevent_request request{};
    request.lineoffset = kLinkLine;
    request.handleflags = GPIOHANDLE_REQUEST_INPUT;
    request.eventflags = GPIOEVENT_REQUEST_BOTH_EDGES;
    std::snprintf(request.consumer_label, sizeof(request.consumer_label), "chirp-ble-link");
    if (ioctl(bank.value, GPIO_GET_LINEEVENT_IOCTL, &request) < 0) return -1;
    if (fcntl(request.fd, F_SETFL, O_NONBLOCK) < 0) {
        close(request.fd);
        return -1;
    }
    return request.fd;
}

bool read_link(int fd, bool& connected) {
    gpiohandle_data input{};
    if (ioctl(fd, GPIOHANDLE_GET_LINE_VALUES_IOCTL, &input) < 0) return false;
    connected = input.values[0] == 0;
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

Message handle_request(Message request, DeviceSession& session, BindingService& binding,
                       std::string_view code) {
    if (request.type != MsgType::Bind) return session.handle(request);

    const auto size = request.body.size();
    if (size != kOwnerBytes && size != kOwnerBytes + kCodeLength) {
        return {request.request_id, request.type, MsgStatus::BadRequest, {}};
    }
    if (!binding.bound() && (size == kOwnerBytes ||
        !std::equal(code.begin(), code.end(), request.body.begin() + kOwnerBytes))) {
        return {request.request_id, request.type, MsgStatus::Unauthorized, {}};
    }
    request.body.resize(kOwnerBytes);
    return session.handle(request);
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

bool serve(int uart, int link, DeviceCore& core, DeviceSession& session, BindingService& binding,
           HitLogRecorder& recorder, std::string_view code, bool with_fixture) {
    pollfd ports[]{{link, POLLIN, 0}, {uart, POLLIN, 0}};
    FrameParser parser;
    bool connected = false;
    if (!read_link(link, connected)) return false;
    std::printf("READY UART4 115200 8N1 link=%s bound=%d\n",
                connected ? "connected" : "advertising", binding.bound());

    while (!stopping) {
        const auto ready = poll(ports, 2, 500);
        if (ready < 0 && errno == EINTR) continue;
        if (ready < 0 || ((ports[0].revents | ports[1].revents) & (POLLERR | POLLHUP | POLLNVAL))) {
            return false;
        }
        if (ports[0].revents & POLLIN) {
            bool disconnected = false;
            if (!clear_link_events(link, disconnected) || !read_link(link, connected)) return false;
            session.clear_owner();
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
            core.tick(now);
            const auto response = handle_request(std::move(request), session, binding, code);
            if (response.type == MsgType::SyncTime && response.status == MsgStatus::Ok) {
                std::printf("UTC synced count=%u\n", core.time().sync_count());
                if (with_fixture && !seed_fixture(recorder, core, now)) return false;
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
    const bool with_fixture = argc == 3 && std::string_view(argv[2]) == "--fixture";
    if (argc != 2 && !with_fixture) {
        std::fputs("Usage: chirpcanvas_rv1103_ble_diag PRIVATE_STATE_DIR [--fixture]\n", stderr);
        return 2;
    }
    umask(0077);
    std::setvbuf(stdout, nullptr, _IOLBF, 0);
    std::signal(SIGINT, stop);
    std::signal(SIGTERM, stop);

    Fd uart(open(kUart, O_RDWR | O_NOCTTY | O_NONBLOCK | O_CLOEXEC));
    if (uart.value < 0 || !configure_uart(uart.value)) {
        std::perror(kUart);
        return 1;
    }
    Fd link(open_link());
    if (link.value < 0) {
        std::perror("E104 LINK GPIO1_A2");
        return 1;
    }

    const std::string dir(argv[1]);
    SqliteConfigStore config;
    SqliteHitLogStore hits({0, 1024 * 1024});
    if (!config.open((dir + "/config.db").c_str()) || !hits.open((dir + "/fixture-hits.db").c_str())) {
        std::fputs("Could not open diagnostic databases\n", stderr);
        return 1;
    }
    auto code = generate_code();
    if (!(std::ofstream(dir + "/pairing-code") << code << '\n')) {
        std::fputs("Could not write private debug pairing code\n", stderr);
        return 1;
    }

    HitLogRecorder recorder(hits);
    MemoryEventStorage summaries;
    DeviceCore core(config, summaries, {}, {}, &recorder);
    BindingService binding(config);
    FactoryResetService reset(config, core, binding);
    DeviceSession session(binding, core, reset, "ChirpCanvas", "ble-d1");
    const auto now = monotonic_ms();
    core.boot(now, {});
    if (!reset.run_pending_reset(now) ||
        !serve(uart.value, link.value, core, session, binding, recorder, code, with_fixture)) {
        std::fputs("BLE diagnostic stopped with an error\n", stderr);
        return 1;
    }
    return 0;
}
