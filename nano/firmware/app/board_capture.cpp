#include "board_capture.hpp"

#include <cerrno>
#include <climits>
#include <cstring>
#include <fcntl.h>
#include <poll.h>
#include <sound/asound.h>
#include <sys/ioctl.h>
#include <time.h>
#include <unistd.h>

namespace chirp {
namespace {
constexpr unsigned kChannels = 2;
constexpr unsigned kPreferredPeriods = 32;  // 320 ms on the first board.
constexpr unsigned kMinimumPeriods = 8;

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

bool BoardCapture::open(const char* device) {
    if (fd_ >= 0) return false;
    fd_ = ::open(device, O_RDWR | O_CLOEXEC | O_NONBLOCK);
    if (fd_ < 0) return false;

    snd_pcm_hw_params hardware{};
    std::memset(hardware.masks, 0xff, sizeof(hardware.masks));
    for (auto& interval : hardware.intervals) interval.max = UINT_MAX;
    hardware.rmask = ~0U;
    set_mask(hardware, SNDRV_PCM_HW_PARAM_ACCESS, SNDRV_PCM_ACCESS_RW_INTERLEAVED);
    set_mask(hardware, SNDRV_PCM_HW_PARAM_FORMAT, SNDRV_PCM_FORMAT_S16_LE);
    set_mask(hardware, SNDRV_PCM_HW_PARAM_SUBFORMAT, SNDRV_PCM_SUBFORMAT_STD);
    set_interval(hardware, SNDRV_PCM_HW_PARAM_CHANNELS, kChannels);
    set_interval(hardware, SNDRV_PCM_HW_PARAM_RATE, kAudioSampleRate);
    set_interval(hardware, SNDRV_PCM_HW_PARAM_PERIOD_SIZE, kPeriodFrames);
    for (unsigned periods = kPreferredPeriods; periods >= kMinimumPeriods; periods /= 2) {
        auto candidate = hardware;
        const auto frames = static_cast<unsigned>(kPeriodFrames) * periods;
        set_interval(candidate, SNDRV_PCM_HW_PARAM_BUFFER_SIZE, frames);
        if (ioctl(fd_, SNDRV_PCM_IOCTL_HW_PARAMS, &candidate) == 0) {
            buffer_frames_ = frames;
            break;
        }
        if (errno != EINVAL && errno != ENOMEM) return false;
    }
    if (buffer_frames_ == 0) return false;

    snd_pcm_sw_params software{};
    software.avail_min = kPeriodFrames;
    software.start_threshold = 1;
    software.stop_threshold = buffer_frames_;
    software.xfer_align = 1;
    software.boundary = buffer_frames_;
    while (software.boundary <= LONG_MAX / 2 - buffer_frames_) software.boundary *= 2;
    return ioctl(fd_, SNDRV_PCM_IOCTL_SW_PARAMS, &software) == 0 && restart();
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

    std::array<std::int16_t, kPeriodFrames * kChannels> pcm{};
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
        period.pcm[i] = static_cast<std::int32_t>(pcm[i * kChannels]) * 256;
    }
    return Result::Data;
}

}  // namespace chirp
