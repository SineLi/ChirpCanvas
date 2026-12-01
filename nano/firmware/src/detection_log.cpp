#include "chirp/detection_log.hpp"

#include <cstring>

namespace chirp {
namespace {
constexpr std::uint8_t kStateVersion = 1;
// Sentinel monotonic stamp for merge pointers restored from storage: real
// monotonic time never reaches this, so unknown timestamps never merge.
constexpr MonotonicMs kMonotonicUnknown = ~static_cast<MonotonicMs>(0);
// Record layout (44 B, fixed): seq u64 | started u64 | ended u64 | species
// u16 | hits u16 | revision u32 | flags u8 | reserved u8*3 | generation u64.
// The generation rides in every record so a lost checkpoint can be rebuilt
// by scanning instead of wiping history (review P2-1).
constexpr std::size_t kRecordBytes = 44;

void encode_record(const DetectionEventSummary& e, std::uint64_t generation, std::uint8_t* out) noexcept {
    put_u64(out, e.event_seq);
    put_u64(out + 8, static_cast<std::uint64_t>(e.started_at_utc));
    put_u64(out + 16, static_cast<std::uint64_t>(e.ended_at_utc));
    put_u16(out + 24, e.species_id);
    put_u16(out + 26, e.hit_count);
    put_u32(out + 28, e.revision);
    out[32] = e.time_valid ? 1 : 0;
    out[33] = out[34] = out[35] = 0;
    put_u64(out + 36, generation);
}

bool decode_record(const std::uint8_t* in, std::size_t size, DetectionEventSummary& e,
                   std::uint64_t& generation) noexcept {
    if (size != kRecordBytes) return false;
    e.event_seq = get_u64(in);
    if (e.event_seq == 0) return false;  // sequence numbers start at 1 (review P3)
    e.started_at_utc = static_cast<UtcSeconds>(get_u64(in + 8));
    e.ended_at_utc = static_cast<UtcSeconds>(get_u64(in + 16));
    e.species_id = get_u16(in + 24);
    e.hit_count = get_u16(in + 26);
    e.revision = get_u32(in + 28);
    e.time_valid = (in[32] & 1) != 0;
    generation = get_u64(in + 36);
    return true;
}
}  // namespace

bool MemoryEventStorage::append(const std::uint8_t* bytes, std::size_t size) {
    if (fail_next_append) {
        fail_next_append = false;
        return false;
    }
    records_.emplace_back(bytes, bytes + size);
    bytes_ += size;
    return true;
}

bool MemoryEventStorage::update(std::size_t index, const std::uint8_t* bytes, std::size_t size) {
    if (index >= records_.size() || records_[index].size() != size) return false;
    for (std::size_t i = 0; i < size; ++i) records_[index][i] = bytes[i];
    return true;
}

bool MemoryEventStorage::read(std::size_t index, std::uint8_t* out, std::size_t capacity,
                              std::size_t& size) {
    if (fail_next_read) {
        fail_next_read = false;
        return false;
    }
    if (index >= records_.size() || records_[index].size() > capacity) return false;
    size = records_[index].size();
    for (std::size_t i = 0; i < size; ++i) out[i] = records_[index][i];
    return true;
}

bool MemoryEventStorage::evict_oldest(std::size_t how_many) {
    if (fail_next_evict) {
        fail_next_evict = false;
        return false;
    }
    if (how_many > records_.size()) return false;
    for (std::size_t i = 0; i < how_many; ++i) {
        bytes_ -= records_.front().size();
        records_.erase(records_.begin());
    }
    return true;
}

void MemoryEventStorage::clear() {
    records_.clear();
    bytes_ = 0;
}

DetectionLog::DetectionLog(EventStorage& storage, ConfigStore& state_store,
                           const DetectionLogLimits& limits)
    : storage_(storage), state_store_(state_store), limits_(limits) {
    for (std::uint16_t species = 0; species < 256; ++species) open_[species].species = species;
    if (!load_state()) {
        // Checkpoint lost or torn (e.g. the state write failed before a
        // restart). The records themselves are self-describing, so rebuild
        // first/last from the retained area and OPEN A NEW GENERATION: old
        // cursors then get an explicit GenerationReset instead of silently
        // aliasing reused sequence numbers (review P2-1). Empty areas start
        // at generation 1.
        if (storage_.count() == 0) {
            generation_ = 1;
            first_seq_ = 1;
            last_seq_ = 0;
        } else {
            rebuild_from_records();
        }
        return;
    }
    restore_open_events();
}

void DetectionLog::rebuild_from_records() {
    std::uint8_t raw[kRecordBytes];
    DetectionEventSummary summary;
    std::uint64_t record_generation = 0;
    std::size_t size = 0;
    first_seq_ = 0;
    last_seq_ = 0;
    generation_ = 0;
    for (std::size_t index = 0; index < storage_.count(); ++index) {
        if (!storage_.read(index, raw, sizeof(raw), size)) continue;
        // One corrupt record breaks the seq<->index mapping, so the rebuild
        // aborts to a fresh area; per-record CRC protects this on real
        // storage and this branch is the last-resort fallback.
        if (!decode_record(raw, size, summary, record_generation)) {
            generation_ = 1;
            first_seq_ = 1;
            last_seq_ = 0;
            storage_.clear();
            return;
        }
        if (first_seq_ == 0) first_seq_ = summary.event_seq;
        last_seq_ = summary.event_seq;
        if (record_generation > generation_) generation_ = record_generation;
    }
    if (generation_ == 0) generation_ = 1;  // records without a generation field
    generation_ += 1;  // stale cursors must see an explicit generation reset
}

void DetectionLog::restore_open_events() {
    // Rebuild per-species merge pointers from the retained records. Monotonic
    // stamps do not survive a reboot (kMonotonicUnknown), so restored events
    // merge only through trusted wall-clock adjacency.
    std::uint8_t raw[kRecordBytes];
    for (std::size_t index = 0; index < storage_.count(); ++index) {
        std::size_t size = 0;
        if (!storage_.read(index, raw, sizeof(raw), size)) continue;
        DetectionEventSummary summary;
        std::uint64_t record_generation = 0;
        if (!decode_record(raw, size, summary, record_generation)) continue;
        auto& open = open_[summary.species_id];
        open.index = index;
        open.species = summary.species_id;
        open.ended_utc = summary.ended_at_utc;
        open.ended_monotonic = kMonotonicUnknown;
        open.time_valid = summary.time_valid;
        open.valid = true;
    }
}

bool DetectionLog::load_state() {
    std::uint8_t raw[kMaxRecordBytes];
    std::size_t total = 0;
    if (!state_store_.read(kRecLogState, raw, sizeof(raw), total)) return false;
    std::uint8_t decoded[kMaxRecordBytes];
    std::size_t size = 0;
    if (!decode_record(raw, total, decoded, sizeof(decoded), size) || size != 25 ||
        decoded[0] != kStateVersion) {
        return false;
    }
    const std::uint64_t generation = get_u64(decoded + 1);
    const std::uint64_t first_seq = get_u64(decoded + 9);
    const std::uint64_t last_seq = get_u64(decoded + 17);
    if (generation == 0 || first_seq == 0 || last_seq + 1 < first_seq) return false;
    // The checkpoint must agree with the record area; disagreement (torn
    // state after power loss) falls back to the record-driven rebuild.
    const std::size_t kept = storage_.count();
    if (kept != static_cast<std::size_t>(last_seq - first_seq + 1)) return false;
    generation_ = generation;
    first_seq_ = first_seq;
    last_seq_ = last_seq;
    return true;
}

bool DetectionLog::write_state() const {
    std::uint8_t payload[25] = {kStateVersion};
    put_u64(payload + 1, generation_);
    put_u64(payload + 9, first_seq_);
    put_u64(payload + 17, last_seq_);
    std::uint8_t raw[kMaxRecordBytes];
    const std::size_t total = encode_record(payload, sizeof(payload), raw, sizeof(raw));
    return total != 0 && state_store_.write(kRecLogState, raw, total);
}

bool DetectionLog::evict_until_under_limits() {
    while (storage_.count() > limits_.max_events || storage_.bytes() > limits_.max_bytes) {
        if (storage_.count() == 0 || !storage_.evict_oldest(1)) return false;
        ++first_seq_;
        // Evicted events cannot be merged into anymore.
        for (auto& open : open_) {
            if (!open.valid) continue;
            if (open.index == 0) open.valid = false;
            else --open.index;
        }
    }
    return true;
}

bool DetectionLog::add_hit(std::uint16_t species_id, UtcSeconds window_end_utc,
                           bool time_valid, MonotonicMs monotonic_ms) {
    if (species_id >= 256) return false;
    auto& open = open_[species_id];
    if (open.valid) {
        // Same-species adjacency (LOG-01). Only merge windows whose trust
        // matches: mixing a trusted window into an unconfirmed event would
        // falsify one side's timestamps. Trusted-time merges additionally
        // require real-time adjacency on the monotonic timeline, so a stale
        // or frozen wall clock cannot glue distant windows together; the
        // unknown-stamp sentinel keeps post-reboot wall merging working.
        const bool mono_known = open.ended_monotonic != kMonotonicUnknown;
        const bool mono_adjacent =
            !mono_known ||
            (monotonic_ms >= open.ended_monotonic &&
             monotonic_ms - open.ended_monotonic <=
                 static_cast<MonotonicMs>(limits_.merge_window_seconds) * 1000);
        const bool wall_mergeable =
            time_valid && open.time_valid && mono_adjacent && window_end_utc >= open.ended_utc &&
            window_end_utc - open.ended_utc <= static_cast<UtcSeconds>(limits_.merge_window_seconds);
        const bool mono_mergeable = !time_valid && !open.time_valid &&
                                    monotonic_ms >= open.ended_monotonic &&
                                    monotonic_ms - open.ended_monotonic <=
                                        static_cast<MonotonicMs>(limits_.merge_window_seconds) * 1000;
        if (wall_mergeable || mono_mergeable) {
            std::uint8_t raw[kRecordBytes];
            std::size_t size = 0;
            if (!storage_.read(open.index, raw, sizeof(raw), size)) return false;
            DetectionEventSummary summary;
            std::uint64_t record_generation = 0;
            if (!decode_record(raw, size, summary, record_generation)) return false;
            summary.ended_at_utc = window_end_utc;
            summary.hit_count = summary.hit_count < 65535 ? summary.hit_count + 1 : 65535;
            summary.revision += 1;
            encode_record(summary, generation_, raw);
            // Same event_seq survives; only the tail, hits and revision move.
            if (!storage_.update(open.index, raw, kRecordBytes)) return false;
            open.ended_utc = summary.ended_at_utc;
            open.ended_monotonic = monotonic_ms;
            return true;
        }
    }
    DetectionEventSummary fresh;
    fresh.event_seq = last_seq_ + 1;
    fresh.species_id = species_id;
    fresh.started_at_utc = window_end_utc;
    fresh.ended_at_utc = window_end_utc;
    fresh.hit_count = 1;
    fresh.revision = 0;
    fresh.time_valid = time_valid;
    std::uint8_t raw[kRecordBytes];
    encode_record(fresh, generation_, raw);
    if (!storage_.append(raw, kRecordBytes)) return false;
    ++last_seq_;
    open.index = storage_.count() - 1;
    open.species = species_id;
    open.ended_utc = window_end_utc;
    open.ended_monotonic = monotonic_ms;
    open.time_valid = time_valid;
    open.valid = true;
    if (!evict_until_under_limits()) return false;
    return write_state();
}

std::uint64_t DetectionLog::min_seq() const noexcept {
    if (storage_.count() == 0) return last_seq_ + 1;
    return first_seq_;
}

LogPage DetectionLog::read_page(const LogCursor& cursor, std::size_t max_events) const {
    LogPage page;
    page.generation = generation_;
    if (max_events == 0 || max_events > limits_.page_max) max_events = limits_.page_max;
    if (cursor.generation != generation_) {
        // The device has recovered; the old cursor cannot address this space.
        page.status = LogPageStatus::GenerationReset;
        page.next_cursor = 1;
        return page;
    }
    const std::uint64_t oldest = min_seq();
    if (cursor.next_seq < oldest) {
        page.status = LogPageStatus::CursorExpired;
        page.next_cursor = oldest;
        return page;
    }
    page.status = LogPageStatus::Ok;
    if (storage_.count() == 0 || cursor.next_seq > last_seq_) {
        page.next_cursor = cursor.next_seq;
        page.has_more = false;
        return page;
    }
    std::size_t index = static_cast<std::size_t>(cursor.next_seq - first_seq_);
    std::uint8_t raw[kRecordBytes];
    while (index < storage_.count() && page.events.size() < max_events) {
        std::size_t size = 0;
        if (!storage_.read(index, raw, sizeof(raw), size)) {
            page.status = LogPageStatus::TemporarilyUnavailable;
            page.events.clear();
            page.next_cursor = cursor.next_seq;
            return page;
        }
        DetectionEventSummary summary;
        std::uint64_t record_generation = 0;
        if (!decode_record(raw, size, summary, record_generation)) {
            page.status = LogPageStatus::TemporarilyUnavailable;
            page.events.clear();
            page.next_cursor = cursor.next_seq;
            return page;
        }
        page.events.push_back(summary);
        ++index;
    }
    page.next_cursor = page.events.empty() ? cursor.next_seq : page.events.back().event_seq + 1;
    page.has_more = index < storage_.count();
    return page;
}

bool DetectionLog::checkpoint() { return write_state(); }

bool DetectionLog::reset_generation() {
    storage_.clear();
    generation_ += 1;
    first_seq_ = 1;
    last_seq_ = 0;
    for (auto& open : open_) open.valid = false;
    // The checkpoint MUST land: a lost one after a wipe would let the next
    // boot rebuild an empty area as generation 1 and silently reuse the old
    // space (review P3). Callers retry on false; extra generations are
    // harmless, silent reuse is not.
    return write_state();
}
}  // namespace chirp
