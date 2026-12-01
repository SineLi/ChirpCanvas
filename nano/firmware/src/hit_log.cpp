#include "chirp/hit_log.hpp"

#include "chirp/config_store.hpp"

#include <algorithm>
#include <bitset>

namespace chirp {
namespace {

bool valid(const HitLogFormat& format) {
    return format.window_ms && format.hop_ms && format.model_version &&
           format.catalog_version && format.rules_version;
}

bool same_format(const HitLogFormat& a, const HitLogFormat& b) {
    return a.window_ms == b.window_ms && a.hop_ms == b.hop_ms &&
           a.model_version == b.model_version && a.catalog_version == b.catalog_version &&
           a.rules_version == b.rules_version;
}

std::size_t write_varint(std::uint8_t* dest, std::uint32_t value) {
    std::size_t n = 0;
    do {
        dest[n++] = static_cast<std::uint8_t>((value & 0x7fu) | (value >= 128 ? 0x80u : 0));
        value >>= 7;
    } while (value);
    return n;
}

}  // namespace

void HitLogRecorder::start_block(HitLogStamp stamp, HitLogFormat format) {
    first_ = stamp;
    format_ = format;
    current_.size = kHitLogHeaderBytes;
    current_.bytes[0] = 1;
    current_.bytes[1] = stamp.utc_ms ? 1 : 0;
    put_u32(current_.bytes.data() + 2, 0);  // Allocated in the storage transaction.
    put_u64(current_.bytes.data() + 6, stamp.utc_ms.value_or(0));
    put_u16(current_.bytes.data() + 14, format.window_ms);
    put_u16(current_.bytes.data() + 16, format.hop_ms);
    put_u16(current_.bytes.data() + 18, format.model_version);
    put_u16(current_.bytes.data() + 20, format.catalog_version);
    put_u16(current_.bytes.data() + 22, format.rules_version);
}

bool HitLogRecorder::capture(const SpeciesId* ids, std::size_t count,
                             HitLogStamp stamp, HitLogFormat format) {
    if (count == 0) return true;
    if (!ids || count > kSpeciesCount || !valid(format) ||
        (stamp.utc_ms && *stamp.utc_ms > static_cast<std::uint64_t>(INT64_MAX))) return false;
    std::bitset<kSpeciesCount> unique;
    for (std::size_t i = 0; i < count; ++i) {
        if (ids[i] >= kSpeciesCount) return false;
        unique.set(ids[i]);
    }

    std::lock_guard<std::mutex> lock(queue_lock_);
    if (reset_pending_ || (last_ && stamp.monotonic_ms <= *last_)) return false;
    if (windows_ && (stamp.monotonic_ms - first_.monotonic_ms >= kHitLogBlockDurationMs ||
                     stamp.clock_anchor != first_.clock_anchor ||
                     stamp.utc_ms.has_value() != first_.utc_ms.has_value() ||
                     !same_format(format_, format))) {
        if (!seal_locked()) return false;
    }
    // V1 takes its trusted UTC base from the first window and uses monotonic offsets.
    auto offset = windows_ ? static_cast<std::uint32_t>(stamp.monotonic_ms - first_.monotonic_ms) : 0;
    const auto base = windows_ ? first_.utc_ms : stamp.utc_ms;
    if (base && *base > static_cast<std::uint64_t>(INT64_MAX) - offset) return false;

    std::uint8_t header[7];
    auto header_size = write_varint(header, offset);
    const auto species_count = static_cast<std::uint32_t>(unique.count());
    header_size += write_varint(header + header_size, species_count);
    if (windows_ && current_.size + header_size + species_count > current_.bytes.size()) {
        if (!seal_locked()) return false;
        offset = 0;
        header_size = write_varint(header, 0);
        header_size += write_varint(header + header_size, species_count);
    }
    if (!windows_) start_block(stamp, format);

    auto* out = current_.bytes.data() + current_.size;
    out = std::copy_n(header, header_size, out);
    for (std::size_t id = 0; id < unique.size(); ++id) {
        if (unique.test(id)) *out++ = static_cast<std::uint8_t>(id);
    }
    current_.size = static_cast<std::size_t>(out - current_.bytes.data());
    ++windows_;
    last_ = stamp.monotonic_ms;
    current_.utc_end_ms = first_.utc_ms ? std::optional<std::uint64_t>(*first_.utc_ms + offset)
                                        : std::nullopt;
    return true;
}

bool HitLogRecorder::seal_locked() {
    if (!windows_) return true;
    if (queued_ == queue_.size()) return false;
    put_u16(current_.bytes.data() + 24, windows_);
    queue_[(front_ + queued_) % queue_.size()] = current_;
    ++queued_;
    windows_ = 0;
    return true;
}

bool HitLogRecorder::close_due_block(MonotonicMs now) {
    std::lock_guard<std::mutex> lock(queue_lock_);
    return !windows_ || now < first_.monotonic_ms ||
           now - first_.monotonic_ms < kHitLogBlockDurationMs || seal_locked();
}

bool HitLogRecorder::seal() {
    std::lock_guard<std::mutex> lock(queue_lock_);
    return seal_locked();
}

bool HitLogRecorder::pending() const {
    std::lock_guard<std::mutex> lock(queue_lock_);
    return queued_ != 0;
}

bool HitLogRecorder::idle() const {
    std::lock_guard<std::mutex> lock(queue_lock_);
    return !queued_ && !windows_ && !reset_pending_;
}

bool HitLogRecorder::write_one() {
    std::lock_guard<std::mutex> worker(writer_lock_);
    HitLogBlock block;
    {
        std::lock_guard<std::mutex> lock(queue_lock_);
        if (!queued_ || reset_pending_) return true;
        block = queue_[front_];
    }
    // Never hold the capture-side lock during a filesystem operation.
    if (!store_.append(block)) return false;
    std::lock_guard<std::mutex> lock(queue_lock_);
    front_ = (front_ + 1) % queue_.size();
    --queued_;
    return true;
}

void HitLogRecorder::set_reset_pending(bool pending) {
    std::lock_guard<std::mutex> worker(writer_lock_);
    std::lock_guard<std::mutex> lock(queue_lock_);
    reset_pending_ = pending;
    if (!pending) return;
    windows_ = 0;
    queued_ = 0;
    last_.reset();
}

bool HitLogRecorder::reset_generation() {
    std::lock_guard<std::mutex> worker(writer_lock_);
    return store_.reset_generation();
}

bool HitLogRecorder::prune_if_idle(std::uint64_t now_utc_ms) {
    std::lock_guard<std::mutex> worker(writer_lock_);
    // Keep the writer/reset order, but release the capture lock before I/O.
    return !idle() || store_.prune(now_utc_ms);
}

}  // namespace chirp
