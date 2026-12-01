#pragma once

#include "chirp/activity.hpp"

#include <array>
#include <cstdint>
#include <mutex>
#include <optional>
#include <vector>

namespace chirp {

constexpr std::size_t kHitLogBlockBytes = 768;
constexpr std::size_t kHitLogHeaderBytes = 26;
constexpr MonotonicMs kHitLogBlockDurationMs = 60000;

struct HitLogFormat {
    std::uint16_t window_ms = 3000;
    std::uint16_t hop_ms = 3000;
    std::uint16_t model_version = 1;
    std::uint16_t catalog_version = 1;
    std::uint16_t rules_version = 1;
};

struct HitLogStamp {
    MonotonicMs monotonic_ms;
    std::optional<std::uint64_t> utc_ms;
    std::uint32_t clock_anchor;  // Change on every accepted time sync, even a forward sync.
};

struct HitLogBlock {
    std::array<std::uint8_t, kHitLogBlockBytes> bytes{};
    std::size_t size = 0;
    std::optional<std::uint64_t> utc_end_ms;
};

struct HitLogBounds {
    std::uint64_t generation = 0;
    std::uint32_t oldest = 0;
    std::uint32_t newest = 0;
};

struct HitLogRequest {
    std::uint64_t generation = 0;
    std::uint32_t from = 0;
    std::uint32_t to = 0;
    bool descending = false;
};

enum class HitLogReadStatus { Ok, Expired, Reset, Unavailable };

struct HitLogPage {
    HitLogReadStatus status = HitLogReadStatus::Unavailable;
    HitLogBounds bounds{};
    std::uint32_t next = 0;
    std::vector<std::vector<std::uint8_t>> blocks;
};

class HitLogStore {
public:
    virtual ~HitLogStore() = default;
    virtual bool append(const HitLogBlock& block) = 0;
    virtual bool bounds(HitLogBounds& result) = 0;
    // The byte budget includes each Protobuf tag and length, but excludes bounds and cursors.
    virtual HitLogPage read(const HitLogRequest& request, std::size_t block_wire_budget) = 0;
    virtual bool reset_generation() = 0;
    virtual bool prune(std::optional<std::uint64_t>) { return true; }
};

// The capture loop only assembles bounded blocks and enqueues them. The I/O
// worker calls write_one() while pending() is true, independently of capture.
class HitLogRecorder {
public:
    explicit HitLogRecorder(HitLogStore& store) : store_(store) {}

    bool capture(const SpeciesId* ids, std::size_t count, HitLogStamp stamp, HitLogFormat format = {});
    bool close_due_block(MonotonicMs now);
    bool seal();
    bool pending() const;
    bool idle() const;
    bool write_one();
    bool prune_if_idle(std::uint64_t now_utc_ms);

    HitLogStore& store() { return store_; }
    void set_reset_pending(bool pending);
    bool reset_generation();

private:
    bool seal_locked();
    void start_block(HitLogStamp stamp, HitLogFormat format);

    HitLogStore& store_;
    mutable std::mutex queue_lock_;
    std::mutex writer_lock_;
    HitLogBlock current_{};
    HitLogStamp first_{};
    HitLogFormat format_{};
    std::optional<MonotonicMs> last_;
    std::uint16_t windows_ = 0;
    std::array<HitLogBlock, 4> queue_{};
    std::size_t front_ = 0;
    std::size_t queued_ = 0;
    bool reset_pending_ = false;
};

}  // namespace chirp
