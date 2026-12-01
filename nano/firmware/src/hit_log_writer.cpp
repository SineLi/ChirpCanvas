#include "chirp/hit_log_writer.hpp"

#include <chrono>
#include <utility>

namespace chirp {
namespace {
constexpr MonotonicMs kPruneIntervalMs = 60000;
constexpr auto kWriteRetryDelay = std::chrono::milliseconds(250);
constexpr unsigned kShutdownAttempts = 3;
}  // namespace

HitLogWriter::HitLogWriter(HitLogRecorder& recorder)
    : recorder_(recorder), worker_(&HitLogWriter::run, this) {}

HitLogWriter::~HitLogWriter() { drain_and_stop(); }

void HitLogWriter::service(MonotonicMs now, std::optional<std::uint64_t> utc_ms) {
    std::lock_guard<std::mutex> lock(mutex_);
    if (stopping_) return;
    if (recorder_.pending()) write_requested_ = true;
    if (!utc_ms) prune_utc_ms_.reset();
    if (utc_ms && now >= last_prune_ms_ && now - last_prune_ms_ >= kPruneIntervalMs &&
        recorder_.idle()) {
        prune_utc_ms_ = utc_ms;
        last_prune_ms_ = now;
    }
    if (write_requested_ || prune_utc_ms_) wake_.notify_one();
}

void HitLogWriter::invalidate_prune(MonotonicMs now) {
    std::lock_guard<std::mutex> lock(mutex_);
    prune_utc_ms_.reset();
    last_prune_ms_ = now;
}

void HitLogWriter::cancel_prune() {
    std::lock_guard<std::mutex> lock(mutex_);
    prune_utc_ms_.reset();
}

HitLogWriterStats HitLogWriter::stats() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return stats_;
}

bool HitLogWriter::drain_and_stop() {
    if (!worker_.joinable()) return drained_;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        stopping_ = true;
    }
    wake_.notify_one();
    worker_.join();
    return drained_;
}

bool HitLogWriter::write_pending() {
    while (recorder_.pending()) {
        if (recorder_.write_one()) continue;
        std::lock_guard<std::mutex> lock(mutex_);
        ++stats_.write_failures;
        return false;
    }
    return true;
}

void HitLogWriter::run() {
    std::unique_lock<std::mutex> lock(mutex_);
    while (true) {
        wake_.wait(lock, [this] { return stopping_ || write_requested_ || prune_utc_ms_; });
        const bool stopping = stopping_;
        write_requested_ = false;
        lock.unlock();
        if (stopping) {
            for (unsigned attempt = 0; attempt < kShutdownAttempts; ++attempt) {
                if (write_pending() && recorder_.seal() && write_pending()) {
                    drained_ = true;
                    break;
                }
                if (attempt + 1 < kShutdownAttempts) std::this_thread::sleep_for(kWriteRetryDelay);
            }
            return;
        }
        const bool written = write_pending();
        lock.lock();
        if (!written) {
            wake_.wait_for(lock, kWriteRetryDelay, [this] { return stopping_; });
            write_requested_ = true;
            continue;
        }
        if (stopping_) continue;
        // Claim under the same lock that cancels pending work before a time
        // change. A claimed operation belongs to the previous clock epoch.
        const auto prune = std::exchange(prune_utc_ms_, std::nullopt);
        lock.unlock();
        const bool pruned = !prune || recorder_.prune_if_idle(*prune);
        lock.lock();
        if (!pruned) ++stats_.prune_failures;
    }
}

}  // namespace chirp
