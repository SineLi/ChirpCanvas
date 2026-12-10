#include "board_capture.hpp"

#include <algorithm>
#include <cerrno>
#include <chrono>
#include <climits>
#include <cstdio>
#include <cstring>
#include <fcntl.h>
#include <poll.h>
#include <sound/asound.h>
#include <sys/ioctl.h>
#include <sys/resource.h>
#include <time.h>
#include <unistd.h>

namespace chirp {
namespace {
constexpr unsigned kChannels = 2;
constexpr unsigned kPreferredPeriods = 20;  // 200 ms with 10 ms periods.
constexpr unsigned kMinimumPeriods = 6;  // Fits the stock 16 KiB DMA preallocation.

constexpr std::int32_t s24_word_to_q23(std::uint32_t word) {
    // ALSA S24_LE places the signed sample in the low 24 bits of a 32-bit slot.
    const auto sample = static_cast<std::int32_t>(word & 0x00ffffffU);
    return sample >= 0x00800000 ? sample - 0x01000000 : sample;
}

static_assert(s24_word_to_q23(0xab000001U) == 1);
static_assert(s24_word_to_q23(0x017fffffU) == 8388607);
static_assert(s24_word_to_q23(0x00800000U) == -8388608);
static_assert(s24_word_to_q23(0xffffffffU) == -1);

void set_mask(snd_pcm_hw_params& params, unsigned key, unsigned value) {
    auto& mask = params.masks[key - SNDRV_PCM_HW_PARAM_FIRST_MASK];
    std::memset(&mask, 0, sizeof(mask));
    mask.bits[value / 32] = 1U << (value % 32);
}

void set_interval(snd_pcm_hw_params& params, unsigned key, unsigned value) {
    auto& interval = params.intervals[key - SNDRV_PCM_HW_PARAM_FIRST_INTERVAL];
    interval.min = interval.max = value;
    interval.integer = 1;
}

BoardCapture::Result read_error() {
    if (errno == EPIPE) return BoardCapture::Result::Overrun;
    if (errno == EINTR || errno == EAGAIN) return BoardCapture::Result::Waiting;
    return BoardCapture::Result::Error;
}
}  // namespace

MonotonicMs monotonic_ms() {
    timespec now{};
    clock_gettime(CLOCK_MONOTONIC, &now);
    return static_cast<MonotonicMs>(now.tv_sec) * 1000 + static_cast<MonotonicMs>(now.tv_nsec) / 1000000;
}

BoardCapture::~BoardCapture() {
    if (fd_ >= 0) close(fd_);
}

bool BoardCapture::open(const char* device, bool start) {
    if (fd_ >= 0) return false;
    fd_ = ::open(device, O_RDWR | O_CLOEXEC | O_NONBLOCK);
    if (fd_ < 0) return false;

    snd_pcm_hw_params hardware{};
    std::memset(hardware.masks, 0xff, sizeof(hardware.masks));
    for (auto& interval : hardware.intervals) interval.max = UINT_MAX;
    hardware.rmask = ~0U;
    set_mask(hardware, SNDRV_PCM_HW_PARAM_ACCESS, SNDRV_PCM_ACCESS_RW_INTERLEAVED);
    set_mask(hardware, SNDRV_PCM_HW_PARAM_FORMAT, SNDRV_PCM_FORMAT_S24_LE);
    set_mask(hardware, SNDRV_PCM_HW_PARAM_SUBFORMAT, SNDRV_PCM_SUBFORMAT_STD);
    set_interval(hardware, SNDRV_PCM_HW_PARAM_CHANNELS, kChannels);
    set_interval(hardware, SNDRV_PCM_HW_PARAM_RATE, kAudioSampleRate);
    set_interval(hardware, SNDRV_PCM_HW_PARAM_PERIOD_SIZE, kPeriodFrames);
    unsigned preferred_periods = kPreferredPeriods;
    auto limits = hardware;
    if (ioctl(fd_, SNDRV_PCM_IOCTL_HW_REFINE, &limits) == 0) {
        const auto& size = limits.intervals[
            SNDRV_PCM_HW_PARAM_BUFFER_SIZE - SNDRV_PCM_HW_PARAM_FIRST_INTERVAL];
        std::printf("CAPTURE buffer_limits=%u..%u target_frames=%zu\n",
                    size.min, size.max, kPeriodFrames * kPreferredPeriods);
        preferred_periods = std::min(preferred_periods, size.max / static_cast<unsigned>(kPeriodFrames));
    }
    for (unsigned periods = preferred_periods; periods >= kMinimumPeriods; --periods) {
        auto candidate = hardware;
        const auto frames = static_cast<unsigned>(kPeriodFrames) * periods;
        set_interval(candidate, SNDRV_PCM_HW_PARAM_BUFFER_SIZE, frames);
        if (ioctl(fd_, SNDRV_PCM_IOCTL_HW_PARAMS, &candidate) == 0) {
            buffer_frames_ = frames;
            break;
        }
        const auto error = errno;
        std::fprintf(stderr, "CAPTURE buffer_frames=%u rejected errno=%d\n", frames, error);
        if (error != EINVAL && error != ENOMEM) return false;
    }
    if (buffer_frames_ == 0) return false;

    snd_pcm_sw_params software{};
    software.avail_min = kPeriodFrames;
    software.start_threshold = 1;
    software.stop_threshold = buffer_frames_;
    software.xfer_align = 1;
    software.boundary = buffer_frames_;
    while (software.boundary <= LONG_MAX / 2 - buffer_frames_) software.boundary *= 2;
    return ioctl(fd_, SNDRV_PCM_IOCTL_SW_PARAMS, &software) == 0 && (!start || restart());
}

bool BoardCapture::restart() {
    return ioctl(fd_, SNDRV_PCM_IOCTL_PREPARE) == 0 && ioctl(fd_, SNDRV_PCM_IOCTL_START) == 0;
}

BoardCapture::Result BoardCapture::read(Period& period) {
    pollfd descriptor{fd_, POLLIN, 0};
    const int ready = ::poll(&descriptor, 1, 100);
    if (ready < 0) return read_error();
    if (ready == 0) return Result::Waiting;
    if (descriptor.revents & (POLLNVAL | POLLHUP)) return Result::Error;

    std::array<std::uint32_t, kPeriodFrames * kChannels> pcm{};
    snd_xferi request{};
    request.buf = pcm.data();
    request.frames = kPeriodFrames;
    if (ioctl(fd_, SNDRV_PCM_IOCTL_READI_FRAMES, &request) < 0) return read_error();
    if (request.result < 0) {
        errno = static_cast<int>(-request.result);
        return read_error();
    }
    if (request.result == 0) return Result::Waiting;
    if (static_cast<std::size_t>(request.result) > kPeriodFrames) return Result::Error;

    snd_pcm_status status{};
    int status_result;
    do {
        status_result = ioctl(fd_, SNDRV_PCM_IOCTL_STATUS, &status);
    } while (status_result < 0 && errno == EINTR);
    // READI has already consumed these samples, so a failed STATUS cannot
    // be treated as a harmless wait.
    if (status_result < 0) return errno == EPIPE ? Result::Overrun : Result::Error;
    if (status.state == SNDRV_PCM_STATE_XRUN) return Result::Overrun;
    if (status.state != SNDRV_PCM_STATE_RUNNING || status.avail > buffer_frames_) return Result::Error;

    // The kernel may have more unread samples after the period just read.
    // Subtract that backlog to estimate when this captured period ended.
    const auto queued_ms = static_cast<MonotonicMs>(status.avail) / kAudioSamplesPerMs;
    const auto now = monotonic_ms();
    period.end_ms = now >= queued_ms ? now - queued_ms : 0;
    period.frames = static_cast<std::size_t>(request.result);
    for (std::size_t i = 0; i < period.frames; ++i) {
        period.pcm[i] = s24_word_to_q23(pcm[i * kChannels]);
    }
    return Result::Data;
}

BoardCapturePump::~BoardCapturePump() {
    stop_ = true;
    if (thread_.joinable()) thread_.join();
}

bool BoardCapturePump::start() {
    if (!device_.restart()) return false;
    thread_ = std::thread(&BoardCapturePump::run, this);
    return true;
}

BoardCapture::Result BoardCapturePump::next(BoardCapture::Period& period, Status& status) {
    std::unique_lock<std::mutex> lock(mutex_);
    changed_.wait_for(lock, std::chrono::milliseconds(10), [&] {
        return count_ != 0 || failed_ || status_.gap;
    });
    status = status_;
    status_.gap = false;
    if (failed_) return BoardCapture::Result::Error;
    if (count_ == 0) return BoardCapture::Result::Waiting;
    period = queue_[next_read_];
    next_read_ = (next_read_ + 1) % queue_.size();
    --count_;
    return BoardCapture::Result::Data;
}

void BoardCapturePump::run() {
    // Under Linux this applies to the calling thread. Inference, BLE and
    // refresh keep their scheduling policy while capture drains the DMA.
    if (setpriority(PRIO_PROCESS, 0, -8) != 0) std::perror("CAPTURE thread priority");
    else std::puts("CAPTURE thread nice=-8");
    auto last = monotonic_ms();
    while (!stop_) {
        BoardCapture::Period period;
        const auto result = device_.read(period);
        if (result == BoardCapture::Result::Waiting) continue;
        if (result == BoardCapture::Result::Data) {
            last = monotonic_ms();
            {
                std::lock_guard<std::mutex> lock(mutex_);
                if (count_ == queue_.size()) {
                    status_.queue_drops += static_cast<unsigned>(count_);
                    status_.gap = true;
                    count_ = 0;
                }
                queue_[(next_read_ + count_) % queue_.size()] = period;
                ++count_;
            }
            changed_.notify_one();
            continue;
        }
        const bool recovered = result == BoardCapture::Result::Overrun && device_.restart();
        unsigned overruns = 0;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            if (result == BoardCapture::Result::Overrun) ++status_.overruns;
            overruns = status_.overruns;
            count_ = 0;
            status_.gap = true;
            failed_ = !recovered;
        }
        changed_.notify_one();
        if (!recovered) return;
        if (debug_ || overruns <= 8 || overruns % 32 == 0) {
            std::printf("CAPTURE overrun count=%u gap_ms=%llu buffer_frames=%u\n", overruns,
                        static_cast<unsigned long long>(monotonic_ms() - last), device_.buffer_frames());
        }
    }
}

}  // namespace chirp
