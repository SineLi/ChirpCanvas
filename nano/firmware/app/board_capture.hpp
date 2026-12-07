#pragma once

#include "chirp/device_runtime.hpp"

namespace chirp {

// Development-board ALSA kernel ABI. The final microphone/codec may use a
// different device, channel and sample format.
class BoardCapture {
public:
    static constexpr std::size_t kPeriodFrames = 320;

    struct Period {
        std::array<std::int32_t, kPeriodFrames> pcm{};
        std::size_t frames = 0;
        MonotonicMs end_ms = 0;
    };
    enum class Result { Data, Waiting, Overrun, Error };

    BoardCapture() = default;
    ~BoardCapture();
    BoardCapture(const BoardCapture&) = delete;
    BoardCapture& operator=(const BoardCapture&) = delete;

    bool open(const char* device);
    bool restart();
    Result read(Period& period);
    unsigned buffer_frames() const { return buffer_frames_; }

private:
    int fd_ = -1;
    unsigned buffer_frames_ = 0;
};

MonotonicMs monotonic_ms();

}  // namespace chirp
