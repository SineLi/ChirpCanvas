#include "chirp/detection_log.hpp"

#include <algorithm>
#include <limits>

namespace chirp {
namespace {
constexpr std::uint8_t kStateVersion = 2;
constexpr std::size_t kLegacyRecordBytes = 44;
constexpr std::size_t kRecordBytes = 60;
constexpr MonotonicMs kUnknownMonotonic = std::numeric_limits<MonotonicMs>::max();

// Event IDs follow creation order. Each persisted revision has its own change
// sequence. Keep the creation sequence too, so FIFO eviction yields a cursor
// floor that is no newer than any remaining event's most recent revision.
struct StoredEvent {
    DetectionEventSummary event;
    std::uint64_t generation = 0;
    std::uint64_t created_change_seq = 0;
    std::uint64_t change_seq = 0;
};

void encode_event(const StoredEvent& record, std::uint8_t* out) {
    const auto& event = record.event;
    put_u64(out, event.event_seq);
    put_u64(out + 8, static_cast<std::uint64_t>(event.started_at_utc));
    put_u64(out + 16, static_cast<std::uint64_t>(event.ended_at_utc));
    put_u16(out + 24, event.species_id);
    put_u16(out + 26, event.hit_count);
    put_u32(out + 28, event.revision);
    out[32] = event.time_valid ? 1 : 0;
    out[33] = out[34] = out[35] = 0;
    put_u64(out + 36, record.generation);
    put_u64(out + 44, record.created_change_seq);
    put_u64(out + 52, record.change_seq);
}

bool load_event(EventStorage& storage, std::size_t index, StoredEvent& record) {
    std::uint8_t raw[kRecordBytes];
    std::size_t size = 0;
    if (!storage.read(index, raw, sizeof(raw), size)) return false;
    if (size != kRecordBytes && size != kLegacyRecordBytes) return false;

    auto& event = record.event;
    event.event_seq = get_u64(raw);
    event.started_at_utc = static_cast<UtcSeconds>(get_u64(raw + 8));
    event.ended_at_utc = static_cast<UtcSeconds>(get_u64(raw + 16));
    event.species_id = get_u16(raw + 24);
    event.hit_count = get_u16(raw + 26);
    event.revision = get_u32(raw + 28);
    event.time_valid = (raw[32] & 1) != 0;
    record.generation = get_u64(raw + 36);
    // Legacy cursors were event IDs, so map pre-existing records to that order.
    record.created_change_seq = size == kLegacyRecordBytes ? event.event_seq : get_u64(raw + 44);
    record.change_seq = size == kLegacyRecordBytes ? event.event_seq : get_u64(raw + 52);
    return event.event_seq != 0 && event.species_id < kSpeciesCount &&
           record.generation != 0 && record.created_change_seq != 0 &&
           record.change_seq >= record.created_change_seq;
}

bool within_merge_window(MonotonicMs now, MonotonicMs previous, std::uint32_t seconds) {
    return now >= previous && now - previous <= static_cast<MonotonicMs>(seconds) * 1000;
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
    if (index >= records_.size()) return false;
    auto& record = records_[index];
    const std::size_t previous_size = record.size();
    record.assign(bytes, bytes + size);
    bytes_ = bytes_ - previous_size + size;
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
    std::copy(records_[index].begin(), records_[index].end(), out);
    return true;
}

bool MemoryEventStorage::evict_oldest(std::size_t how_many) {
    if (fail_next_evict) {
        fail_next_evict = false;
        return false;
    }
    if (how_many > records_.size()) return false;
    const auto end = records_.begin() + static_cast<std::ptrdiff_t>(how_many);
    for (auto it = records_.begin(); it != end; ++it) bytes_ -= it->size();
    records_.erase(records_.begin(), end);
    return true;
}

bool MemoryEventStorage::clear() {
    if (fail_next_clear) {
        fail_next_clear = false;
        return false;
    }
    records_.clear();
    bytes_ = 0;
    return true;
}

DetectionLog::DetectionLog(EventStorage& storage, ConfigStore& state_store,
                           const DetectionLogLimits& limits)
    : storage_(storage), state_store_(state_store), limits_(limits) {
    const auto status = load_state();
    // A failed read might hide an existing generation. Leave the checkpoint
    // untouched until storage can be reopened or an explicit reset succeeds.
    storage_ready_ = status != ConfigReadStatus::Unavailable &&
        restore_records(status == ConfigReadStatus::Found);
}

ConfigReadStatus DetectionLog::load_state() {
    std::uint8_t raw[kMaxRecordBytes];
    std::size_t total = 0;
    const auto status = state_store_.read_record(kRecLogState, raw, sizeof(raw), total);
    if (status != ConfigReadStatus::Found) return status;
    std::uint8_t payload[kMaxRecordBytes];
    std::size_t size = 0;
    // A damaged checkpoint can be rebuilt from retained, readable events.
    const auto damaged = storage_.count() == 0 ? ConfigReadStatus::Unavailable : ConfigReadStatus::Missing;
    if (!decode_record(raw, total, payload, sizeof(payload), size)) return damaged;
    const bool legacy = size == 25 && payload[0] == 1;
    if (!legacy && (size != 41 || payload[0] != kStateVersion)) return damaged;

    const auto generation = get_u64(payload + 1);
    const auto first = get_u64(payload + 9);
    const auto last = get_u64(payload + 17);
    const auto last_change = legacy ? last : get_u64(payload + 25);
    const auto first_change = legacy ? first : get_u64(payload + 33);
    if (generation == 0 || first == 0 || first - 1 > last || first_change == 0 ||
        first_change - 1 > last_change || last > last_change) return damaged;
    generation_ = generation;
    first_seq_ = first;
    last_seq_ = last;
    first_change_seq_ = first_change;
    last_change_seq_ = last_change;
    return ConfigReadStatus::Found;
}

bool DetectionLog::restore_records(bool has_checkpoint) {
    std::uint64_t first_id = 0, last_id = 0, first_creation = 0, previous_creation = 0;
    std::uint64_t max_generation = generation_;
    std::uint64_t max_change = 0;
    const auto count = storage_.count();
    for (std::size_t index = 0; index < count; ++index) {
        StoredEvent record;
        if (!load_event(storage_, index, record)) return false;
        const auto& event = record.event;
        if (index == 0) {
            first_id = event.event_seq;
            first_creation = record.created_change_seq;
        }
        if (index != 0 && (event.event_seq != last_id + 1 ||
                           record.created_change_seq <= previous_creation)) return false;
        last_id = event.event_seq;
        previous_creation = record.created_change_seq;
        max_change = std::max(max_change, record.change_seq);
        max_generation = std::max(max_generation, record.generation);
        open_[event.species_id] = {index, event.ended_at_utc, kUnknownMonotonic, event.time_valid, true};
    }

    // A revision commits in the record alone. Restore its change sequence even
    // if the metadata still describes the previous revision.
    const bool matches_checkpoint = has_checkpoint && max_generation == generation_ &&
        (count != 0 ? first_id == first_seq_ && last_id == last_seq_ : first_seq_ - 1 == last_seq_);
    if (matches_checkpoint) {
        last_change_seq_ = std::max(last_change_seq_, max_change);
        return true;
    }
    if (!has_checkpoint && count == 0) return true;

    // If the record area disagrees with the checkpoint, recover what is still
    // readable under a new generation. Persist it before serving any cursor.
    generation_ = max_generation + 1;
    first_seq_ = count == 0 ? 1 : first_id;
    last_seq_ = last_id;
    first_change_seq_ = first_id > 1 ? first_creation : 1;
    last_change_seq_ = max_change;
    return write_state();
}

bool DetectionLog::write_state() const {
    std::uint8_t payload[41] = {kStateVersion};
    put_u64(payload + 1, generation_);
    put_u64(payload + 9, first_seq_);
    put_u64(payload + 17, last_seq_);
    put_u64(payload + 25, last_change_seq_);
    put_u64(payload + 33, first_change_seq_);
    std::uint8_t raw[sizeof(payload) + kConfigRecordOverhead];
    const auto total = encode_record(payload, sizeof(payload), raw, sizeof(raw));
    return total != 0 && state_store_.write(kRecLogState, raw, total);
}

bool DetectionLog::evict_until_under_limits() {
    while (storage_.count() > limits_.max_events || storage_.bytes() > limits_.max_bytes) {
        StoredEvent discarded;
        if (!load_event(storage_, 0, discarded) || !storage_.evict_oldest(1)) return false;
        ++first_seq_;
        first_change_seq_ = discarded.created_change_seq + 1;
        for (auto& open : open_) {
            if (!open.valid) continue;
            if (open.index == 0) open.valid = false;
            else --open.index;
        }
    }
    return true;
}

bool DetectionLog::add_hit(std::uint16_t species, UtcSeconds utc, bool trusted, MonotonicMs now) {
    if (!storage_ready_ || species >= kSpeciesCount) return false;
    // Retry a previously failed FIFO eviction before accepting another hit.
    if (!evict_until_under_limits()) return false;

    auto& open = open_[species];
    if (!open.valid || open.time_valid != trusted) return append_event(species, utc, trusted, now);

    const auto seconds = limits_.merge_window_seconds;
    const bool known_mono = open.ended_monotonic != kUnknownMonotonic;
    const bool near_mono = known_mono && within_merge_window(now, open.ended_monotonic, seconds);
    if (!trusted && near_mono) return extend_event(open, utc, now);

    // Trusted events can merge across a reboot using UTC. During one boot
    // also use monotonic time, so a frozen or adjusted wall clock cannot
    // glue detections together across a long gap.
    const bool near_utc = utc >= open.ended_utc &&
        static_cast<std::uint64_t>(utc) - static_cast<std::uint64_t>(open.ended_utc) <= seconds;
    if (trusted && near_utc && (!known_mono || near_mono)) return extend_event(open, utc, now);
    return append_event(species, utc, trusted, now);
}

bool DetectionLog::extend_event(OpenEvent& open, UtcSeconds utc, MonotonicMs now) {
    StoredEvent record;
    if (!load_event(storage_, open.index, record)) return false;
    auto& event = record.event;
    event.ended_at_utc = utc;
    if (event.hit_count < std::numeric_limits<std::uint16_t>::max()) ++event.hit_count;
    ++event.revision;
    record.generation = generation_;
    record.change_seq = last_change_seq_ + 1;
    std::uint8_t raw[kRecordBytes];
    encode_event(record, raw);
    if (!storage_.update(open.index, raw, sizeof(raw))) return false;

    last_change_seq_ = record.change_seq;
    open.ended_utc = utc;
    open.ended_monotonic = now;
    // An upgraded legacy record can grow. Respect the byte cap after replacing it.
    return evict_until_under_limits();
}

bool DetectionLog::append_event(SpeciesId species, UtcSeconds utc, bool trusted, MonotonicMs now) {
    StoredEvent record;
    record.event = {last_seq_ + 1, species, utc, utc, 1, 0, trusted};
    record.generation = generation_;
    record.created_change_seq = last_change_seq_ + 1;
    record.change_seq = record.created_change_seq;
    std::uint8_t raw[kRecordBytes];
    encode_event(record, raw);
    if (!storage_.append(raw, sizeof(raw))) return false;

    last_seq_ = record.event.event_seq;
    last_change_seq_ = record.change_seq;
    open_[species] = {storage_.count() - 1, utc, now, trusted, true};
    return evict_until_under_limits() && write_state();
}

std::uint64_t DetectionLog::min_seq() const noexcept {
    return first_seq_;
}

LogPage DetectionLog::read_page(const LogCursor& cursor, std::size_t max_events) const {
    LogPage page;
    page.generation = generation_;
    page.next_cursor = cursor.next_seq;
    if (!storage_ready_) {
        page.status = LogPageStatus::TemporarilyUnavailable;
        return page;
    }
    if (cursor.generation != generation_) {
        page.status = LogPageStatus::GenerationReset;
        page.next_cursor = first_change_seq_;
        return page;
    }
    if (cursor.next_seq < first_change_seq_) {
        page.status = LogPageStatus::CursorExpired;
        page.next_cursor = first_change_seq_;
        return page;
    }
    if (cursor.next_seq > last_change_seq_) return page;

    const auto limit = max_events == 0 ? limits_.page_max : std::min(max_events, limits_.page_max);
    if (limit == 0) return page;

    // Records stay in creation order on disk. Keep only the earliest changes
    // for this page in memory, since an old event can be the newest revision.
    std::vector<StoredEvent> changes;
    changes.reserve(std::min(limit, storage_.count()));
    for (std::size_t index = 0; index < storage_.count(); ++index) {
        StoredEvent record;
        if (!load_event(storage_, index, record)) {
            page.status = LogPageStatus::TemporarilyUnavailable;
            page.has_more = false;
            return page;
        }
        if (record.change_seq < cursor.next_seq) continue;
        if (changes.size() == limit) {
            page.has_more = true;
            if (record.change_seq >= changes.back().change_seq) continue;
            changes.pop_back();
        }
        const auto place = std::lower_bound(changes.begin(), changes.end(), record.change_seq,
            [](const StoredEvent& item, std::uint64_t seq) { return item.change_seq < seq; });
        changes.insert(place, record);
    }

    page.events.reserve(changes.size());
    for (const auto& record : changes) page.events.push_back(record.event);
    page.next_cursor = page.has_more ? changes.back().change_seq + 1 : last_change_seq_ + 1;
    return page;
}

bool DetectionLog::checkpoint() { return storage_ready_ && write_state(); }

bool DetectionLog::reset_generation() {
    if (!storage_.clear()) return false;
    ++generation_;
    first_seq_ = first_change_seq_ = 1;
    last_seq_ = last_change_seq_ = 0;
    open_ = {};
    // A failed checkpoint keeps the reset pending. Retrying the idempotent
    // erase is safe, and clients cannot enter the new generation beforehand.
    storage_ready_ = write_state();
    return storage_ready_;
}
}  // namespace chirp
