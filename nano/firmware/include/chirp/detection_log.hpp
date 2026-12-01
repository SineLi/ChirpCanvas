#pragma once
#include "chirp/config_store.hpp"
#include "chirp/device_time.hpp"

#include <array>
#include <cstddef>
#include <cstdint>
#include <vector>

namespace chirp {
// LOG-01: summaries only; there is no audio field anywhere in the log or the
// sync payload. species_id is the frozen deployment_index (0..255).
struct DetectionEventSummary {
    std::uint64_t event_seq = 0;       // stable within one log generation
    std::uint16_t species_id = 0;
    UtcSeconds started_at_utc = 0;
    UtcSeconds ended_at_utc = 0;
    std::uint16_t hit_count = 0;       // merged valid windows, not individuals
    std::uint32_t revision = 0;        // increments on each extension
    bool time_valid = false;           // false: client must not show a real date
};

// LOG-02: next_seq is an inclusive change sequence, independent of event IDs.
struct LogCursor {
    std::uint64_t generation = 0;
    std::uint64_t next_seq = 1;
};

enum class LogPageStatus : std::uint8_t {
    Ok = 0,
    CursorExpired,        // requested records were evicted before cursor
    GenerationReset,      // cursor belongs to a wiped (factory reset) generation
    TemporarilyUnavailable,
};

struct LogPage {
    LogPageStatus status = LogPageStatus::Ok;
    std::uint64_t generation = 0;
    // Transfer-side scratch, bounded by the configured page size.
    std::vector<DetectionEventSummary> events;
    std::uint64_t next_cursor = 0;  // meaningful when status==Ok
    bool has_more = false;
};

// Event-record storage port. The board maps this onto the NAND record area
// (layout pending BSP; its update() will need a wear-aware read-modify-write).
// Hosts use the bounded in-memory implementation below with injected failures.
// Records are opaque fixed-size blobs, ordered oldest first, addressed by index.
class EventStorage {
public:
    virtual ~EventStorage() = default;
    virtual bool append(const std::uint8_t* bytes, std::size_t size) = 0;
    // Atomic record replacement; keeps ordering and indexes stable.
    // The size may grow when a legacy record is upgraded.
    virtual bool update(std::size_t index, const std::uint8_t* bytes, std::size_t size) = 0;
    virtual bool read(std::size_t index, std::uint8_t* out, std::size_t capacity,
                      std::size_t& size) = 0;
    virtual std::size_t count() const = 0;
    virtual std::size_t bytes() const = 0;
    virtual bool evict_oldest(std::size_t how_many) = 0;
    // True only once the entire recognition record area is durably empty.
    virtual bool clear() = 0;
};

// Host/test storage. Fail knobs model NAND trouble without touching business
// state: fail_next_append / fail_next_read / fail_next_evict.
class MemoryEventStorage final : public EventStorage {
public:
    bool append(const std::uint8_t* bytes, std::size_t size) override;
    bool update(std::size_t index, const std::uint8_t* bytes, std::size_t size) override;
    bool read(std::size_t index, std::uint8_t* out, std::size_t capacity,
              std::size_t& size) override;
    std::size_t count() const override { return records_.size(); }
    std::size_t bytes() const override { return bytes_; }
    bool evict_oldest(std::size_t how_many) override;
    bool clear() override;

    bool fail_next_append = false;
    bool fail_next_read = false;
    bool fail_next_evict = false;
    bool fail_next_clear = false;

private:
    std::vector<std::vector<std::uint8_t>> records_;
    std::size_t bytes_ = 0;
};

// Tunables are configurable test defaults until real measurements set them
// (LOG-04: the 30 days / 16 MiB baseline numbers are estimates only).
struct DetectionLogLimits {
    std::size_t max_events = 4096;
    std::size_t max_bytes = 16u * 1024u * 1024u;
    std::uint32_t merge_window_seconds = 120;  // same-species adjacency; pending field data
    std::size_t page_max = 64;
};

// Bounded per-generation detection log with cursor paging (LOG-01..05).
class DetectionLog {
public:
    DetectionLog(EventStorage& storage, ConfigStore& state_store,
                 const DetectionLogLimits& limits = {});

    // One confirmed detection window (the orchestrator's policy already
    // decided species validity; thresholds live outside this class).
    // False reports a storage error. A checkpoint or eviction failure can
    // occur after the record itself has committed.
    bool add_hit(std::uint16_t species_id, UtcSeconds window_end_utc, bool time_valid,
                 MonotonicMs monotonic_ms);

    LogPage read_page(const LogCursor& cursor, std::size_t max_events) const;
    // Persist seq/generation so a later instance resumes instead of reusing.
    bool checkpoint();

    std::uint64_t generation() const noexcept { return generation_; }
    std::uint64_t last_seq() const noexcept { return last_seq_; }
    std::uint64_t min_seq() const noexcept;  // oldest retained event_seq
    std::size_t retained() const noexcept { return storage_.count(); }
    // Factory reset (RST-01/RST-02): wipe records + state, open a new
    // generation and restart sequence numbers. A failed erase or checkpoint
    // leaves the reset pending so callers can retry before allowing rebind.
    bool reset_generation();

private:
    struct OpenEvent {
        std::size_t index = 0;
        UtcSeconds ended_utc = 0;
        MonotonicMs ended_monotonic = 0;
        bool time_valid = false;
        bool valid = false;
    };

    ConfigReadStatus load_state();
    bool restore_records(bool has_checkpoint);
    bool write_state() const;
    bool evict_until_under_limits();
    bool extend_event(OpenEvent& open, UtcSeconds utc, MonotonicMs now);
    bool append_event(SpeciesId species, UtcSeconds utc, bool trusted, MonotonicMs now);

    EventStorage& storage_;
    ConfigStore& state_store_;
    DetectionLogLimits limits_{};
    std::uint64_t generation_ = 1;
    std::uint64_t first_seq_ = 1;  // event_seq of storage index 0
    std::uint64_t last_seq_ = 0;
    std::uint64_t last_change_seq_ = 0;
    std::uint64_t first_change_seq_ = 1;  // pagination floor after FIFO eviction
    bool storage_ready_ = true;
    std::array<OpenEvent, 256> open_{};  // per-species merge pointer
};
}  // namespace chirp
