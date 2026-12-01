#pragma once

#include "chirp/hit_log.hpp"

#include <condition_variable>
#include <thread>

namespace chirp {

struct HitLogWriterStats {
    std::uint32_t write_failures = 0;
    std::uint32_t prune_failures = 0;
};

// The control loop requests work without holding a lock across storage I/O.
// Failed writes remain at the head of the recorder queue for timed retry.
class HitLogWriter {
public:
    explicit HitLogWriter(HitLogRecorder& recorder);
    ~HitLogWriter();

    void service(MonotonicMs now, std::optional<std::uint64_t> utc_ms);
    void cancel_prune();
    void invalidate_prune(MonotonicMs now);
    HitLogWriterStats stats() const;

    // The producer must be quiescent. Flush the final partial block even if
    // the queue was full. False means the caller cannot confirm a full flush.
    bool drain_and_stop();

private:
    void run();
    bool write_pending();

    HitLogRecorder& recorder_;
    mutable std::mutex mutex_;
    std::condition_variable wake_;
    std::optional<std::uint64_t> prune_utc_ms_;
    MonotonicMs last_prune_ms_ = 0;
    bool write_requested_ = false;
    bool stopping_ = false;
    bool drained_ = false;
    HitLogWriterStats stats_{};
    std::thread worker_;
};

}  // namespace chirp
