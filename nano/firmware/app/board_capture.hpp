#pragma once

#include "chirp/device_runtime.hpp"

#include <atomic>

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

    bool open(const char* device, bool start = true);
    bool restart();
    Result read(Period& period);
    unsigned buffer_frames() const { return buffer_frames_; }

private:
    int fd_ = -1;
    unsigned buffer_frames_ = 0;
};

class BoardCapturePump {
public:
    struct Status {
        unsigned overruns = 0;
        unsigned queue_drops = 0;
        bool gap = false;
    };

    explicit BoardCapturePump(BoardCapture& device, bool debug = false) : device_(device), debug_(debug) {}
    ~BoardCapturePump();
    bool start();
    BoardCapture::Result next(BoardCapture::Period& period, Status& status);

private:
    static constexpr std::size_t kQueuePeriods = 24;
    void run();
    BoardCapture& device_;
    const bool debug_;
    std::array<BoardCapture::Period, kQueuePeriods> queue_{};
    std::size_t next_read_ = 0;
    std::size_t count_ = 0;
    Status status_{};
    bool failed_ = false;
    std::atomic<bool> stop_{false};
    std::mutex mutex_;
    std::condition_variable changed_;
    std::thread thread_;
};

MonotonicMs monotonic_ms();

}  // namespace chirp
