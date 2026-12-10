#include "chirp/session.hpp"
#include "chirp/sqlite_config_store.hpp"
#include "chirp/sqlite_hit_log.hpp"
#include "chirp/transport.hpp"

#if defined(CHIRP_RV1103_RESIDENT)
#include "board_capture.hpp"
#include "board_panel.hpp"
#include "board_rtc.hpp"
#include "species_catalog.hpp"
#endif

#include <algorithm>
#include <array>
#include <cerrno>
#include <chrono>
#include <cmath>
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
constexpr char kVersion[] = "panel-d7";
constexpr std::uint16_t kResidentRulesVersion = 1;

struct ResidentOptions {
    bool fixture = false;
    std::string panel_assets;
    std::string ble_address;
    std::string nand_log;
    double threshold_logit = 0;
    int threshold_q = kOutputZeroPoint;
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
        } else if (option == "--threshold-logit") {
            char* end = nullptr;
            options.threshold_logit = std::strtod(value, &end);
            const auto q = kOutputZeroPoint + std::ceil(options.threshold_logit / kOutputScale);
            if (end == value || *end || !std::isfinite(q) || q < INT8_MIN || q > INT8_MAX) return false;
            options.threshold_q = static_cast<int>(q);
        } else {
            return false;
        }
    }
    return options.panel_assets.empty() ? options.ble_address.empty() : valid_ble_address(options.ble_address);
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
    MonotonicMs last_pcm = monotonic_ms();
    MonotonicMs next_stats = last_pcm + 30000;
    bool last_pressed = false;
    std::optional<RefreshRequest> refresh_request{};
    std::optional<PanelSky> requested_sky{};

    void refresh(bool bound, std::string_view code) {
        if (!panel) return;
        const auto clock = core.clock_text();
        const auto civil = core.local_civil_time();
        const auto sun = core.today_sun();
        const auto sky = panel_sky(clock.valid, civil.minute_of_day, sun);
        if (requested_sky && *requested_sky != sky && !refresh_request) core.request_display_update();
        requested_sky = sky;
        if (!refresh_request) return;
        PanelSnapshot view;
        view.bound = bound;
        std::copy_n(code.begin(), kCodeLength, view.code.begin());
        view.sky = sky;
        view.clock = clock;
        view.civil = civil;
        view.sun = sun;
        view.birds = refresh_request->purpose == RefreshPurpose::Scene ? core.pending_scene() : core.displayed_scene();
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
        if (panel) {
            if (const auto done = panel->collect()) runtime.refresh_complete(now, *done);
            refresh_request = runtime.poll(now);
        } else if (runtime.poll(now)) {
            runtime.refresh_complete(now, true);
        }
        bool pressed = false;
        bool ignored = false;
        if (!clear_link_events(reset_fd, ignored) || !read_active_low(reset_fd, pressed)) return false;
        if (pressed != last_pressed) {
            std::printf("SW2 %s\n", pressed ? "pressed" : "released");
            last_pressed = pressed;
        }
        runtime.feed_reset_button(now, pressed);
        if (capture_status.gap) runtime.audio_gap();
        if (result == BoardCapture::Result::Data) {
            runtime.push_audio(period.pcm.data(), period.frames, period.end_ms);
            last_pcm = now;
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
    bool was_bound = binding.bound();
    std::printf("READY %s UART4 115200 8N1 link=%s bound=%d\n",
                kVersion, connected ? "connected" : "advertising", was_bound);

    while (!stopping) {
#if defined(CHIRP_RV1103_RESIDENT)
        if (!service.tick()) return false;
        if (was_bound && !binding.bound()) {
            code = generate_code();
            if (!write_pairing_code(dir, code)) return false;
            was_bound = false;
            service.core.request_display_update();
            std::puts("FACTORY_RESET complete, device unbound");
        }
        service.refresh(binding.bound(), code);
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
            if (response.type == MsgType::Bind && response.status == MsgStatus::Ok) was_bound = true;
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
    ResidentOptions options;
    if (argc < 3 || !read_options(argc, argv, options)) {
        std::fputs("Usage: chirpcanvas_rv1103_resident PRIVATE_STATE_DIR MODEL [--fixture] "
                   "[--threshold-logit VALUE] [--panel-assets DIR --ble-address ADDRESS] [--nand-log PATH]\n", stderr);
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
    const auto status = inference->init(artifacts);
    if (status != InferenceError::Ok) {
        std::fprintf(stderr, "RKNN: %s\n", inference_error_text(status));
        return 1;
    }
    Fd reset_button(open_gpio_events("gpio3", 1, "chirp-reset-button"));
    if (reset_button.value < 0) {
        std::perror("SW2 GPIO3_A1");
        return 1;
    }
    const auto rules = options.threshold_q == kOutputZeroPoint ? kResidentRulesVersion :
        static_cast<std::uint16_t>(256 + options.threshold_q - INT8_MIN);
    const HitLogFormat format{3000, 3000, 1, 1, rules};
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
    FactoryResetService reset(config, core, binding);
    DeviceSession session(binding, core, reset, "ChirpCanvas", kVersion);
#if defined(CHIRP_RV1103_RESIDENT)
    std::array<AssetInfo, kSpeciesCount> assets{};
    for (const auto& species : kSpeciesCatalog) assets[species.id] = species.asset;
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
        [threshold = options.threshold_q](const auto& result, auto& ids) {
            std::size_t count = 0;
            for (std::size_t index = 0; index < result.logits.size(); ++index) {
                if (result.logits[index] >= threshold) ids[count++] = static_cast<SpeciesId>(index);
            }
            return count;
        }, panel != nullptr);
    const auto rtc = read_board_rtc();
    std::printf("BOOT RTC valid=%d utc=%lld threshold_q=%d threshold_logit=%.3f hop_ms=%u rules=%u\n",
                rtc.validity == TimeValidity::Valid, static_cast<long long>(rtc.utc),
                options.threshold_q, options.threshold_logit, static_cast<unsigned>(format.hop_ms),
                static_cast<unsigned>(format.rules_version));
    auto pump = std::make_unique<BoardCapturePump>(capture, !options.nand_log.empty());
    if (!runtime->start(monotonic_ms(), assets, rtc) || !pump->start()) {
        std::perror("Could not start resident capture");
        return 1;
    }
    std::printf("CAPTURE ready format=S24_LE period_frames=%zu buffer_frames=%u queue_periods=%zu\n",
                BoardCapture::kPeriodFrames, capture.buffer_frames(), BoardCapturePump::kQueuePeriods);
    BoardService service{core, session, *runtime, *pump, reset_button.value, panel.get()};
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
