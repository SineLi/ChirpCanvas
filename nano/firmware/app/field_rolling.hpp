#pragma once

#include "chirp/inference_worker.hpp"

#include <algorithm>
#include <array>
#include <cerrno>
#include <cstring>
#include <cstdio>
#include <string>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

namespace chirp {

using FieldMask = std::array<std::uint8_t, kModelOutputs / 8>;

inline void field_mark(FieldMask& mask, SpeciesId id) {
    mask[id / 8] |= static_cast<std::uint8_t>(1u << (id % 8));
}

struct FieldDecision {
    FieldMask confirmed{}, regular{}, weak{}, emitted{};
    bool reset = false;
};

class FieldRolling {
public:
    static constexpr std::uint16_t kRules = 0x9413;
    static constexpr std::uint16_t kCatalog = 2;

    FieldDecision evaluate(const InferenceWindowResult& result) {
        FieldDecision decision;
        const auto step = result.submitted_ms - end_;
        if (!sequence_ || sequence_ + 1 != result.sequence || epoch_ != result.audio_epoch || step < 800 || step > 1200) {
            eligible_.fill(0);
            confirmations_.fill(0);
            votes_.fill(0);
            leaders_.fill(0);
            decision.reset = true;
        }
        end_ = result.submitted_ms;
        sequence_ = result.sequence;
        epoch_ = result.audio_epoch;

        auto scores = result.logits;
        scores[191] = std::max(scores[191], scores[205]);
        int top = -129, other_thrush = -129;
        unsigned top_count = 0;
        for (SpeciesId id = 0; id < kModelOutputs; ++id) {
            if (id == 205) continue;
            const int q = scores[id];
            if (q > top) { top = q; top_count = 1; }
            else if (q == top) { ++top_count; }
            if (id != 246 && id != 247) other_thrush = std::max(other_thrush, q);
        }

        for (SpeciesId id = 0; id < kModelOutputs; ++id) {
            if (id == 205) continue;
            const int q = scores[id];
            const bool eligible = q >= floor(id);
            const bool confirmed = eligible && (q >= 100 || (eligible_[id] & 3u));
            const unsigned prior = confirmations_[id];
            const bool regular = confirmed && (count_at_least(prior & 7u, 2) || (prior & 0x1fcu));
            eligible_[id] = static_cast<std::uint8_t>((eligible_[id] << 1) | eligible);
            confirmations_[id] = static_cast<std::uint16_t>((prior << 1) | confirmed);
            if (confirmed) field_mark(decision.confirmed, id);
            if (regular) {
                field_mark(decision.regular, id);
                field_mark(decision.emitted, id == 10 ? 11 : id);
            }
        }

        for (std::size_t i = 0; i < weak_ids_.size(); ++i) {
            const SpeciesId id = weak_ids_[i];
            const int q = scores[id];
            const bool unique = q == top && top_count == 1;
            const bool leads = id == 247 ? q > other_thrush && q >= scores[246] : unique;
            const bool passed = q >= weak_floors_[i];
            const bool qualified = passed && ((id != 246 && id != 247) || leads);
            votes_[i] = static_cast<std::uint16_t>(((votes_[i] << 1) | qualified) & 0x3ffu);
            leaders_[i] = static_cast<std::uint16_t>(((leaders_[i] << 1) | (passed && leads)) & 0x3ffu);
            if (qualified && (votes_[i] & 0x3f8u) && count_at_least(votes_[i], 3) && leaders_[i]) {
                field_mark(decision.weak, id);
                field_mark(decision.emitted, id);
            }
        }
        return decision;
    }

private:
    static constexpr int floor(SpeciesId id) {
        switch (id) {
            case 9: case 84: case 85: case 89: case 119: case 129: case 157: case 189: case 245: return 100;
            case 10: return 101;
            default: return 70;
        }
    }

    static bool count_at_least(unsigned bits, unsigned count) {
        for (unsigned n = 0; n < count; ++n) {
            if (!bits) return false;
            bits &= bits - 1;
        }
        return true;
    }

    static constexpr std::array<SpeciesId, 9> weak_ids_{112, 42, 82, 173, 147, 26, 227, 247, 246};
    static constexpr std::array<int, 9> weak_floors_{20, 30, 30, 30, 50, 50, 50, 30, 50};
    std::array<std::uint8_t, kModelOutputs> eligible_{};
    std::array<std::uint16_t, kModelOutputs> confirmations_{};
    std::array<std::uint16_t, weak_ids_.size()> votes_{}, leaders_{};
    std::uint64_t sequence_ = 0, epoch_ = 0;
    MonotonicMs end_ = 0;
};

class FieldLog {
public:
    static constexpr std::size_t kRecord = 432;
    static constexpr std::size_t kLimit = 384 * 1024;
    static constexpr int kFiles = 6;

    explicit FieldLog(const std::string& path) : path_(path) { open_file(); }
    ~FieldLog() { close_file(); }
    bool ready() const { return fd_ >= 0; }
    unsigned errors() const { return errors_; }

    void write_window(const InferenceWindowResult& row, const FieldDecision& decision,
                      MonotonicMs now, std::uint64_t utc) {
        if (written_ + kRecord > kLimit && !rotate()) { ++errors_; return; }
        if (!ready() && !open_file()) { ++errors_; return; }
        std::array<std::uint8_t, kRecord> bytes{};
        std::uint8_t* p = bytes.data();
        auto put = [&p](std::uint64_t value, unsigned count) {
            for (unsigned i = 0; i < count; ++i) { *p++ = static_cast<std::uint8_t>(value); value >>= 8; }
        };
        auto copy = [&p](const auto& values) { std::memcpy(p, values.data(), values.size()); p += values.size(); };
        copy(std::array<char, 4>{'C', 'R', '2', 'W'});
        put(kRecord, 2);
        put(decision.reset, 2);
        put(row.sequence, 8);
        put(row.audio_epoch, 8);
        put(row.submitted_ms, 8);
        put(utc, 8);
        put(row.duration_ms, 4);
        put(now >= row.submitted_ms ? now - row.submitted_ms : 0, 4);
        copy(row.logits);
        copy(decision.confirmed);
        copy(decision.regular);
        copy(decision.weak);
        copy(decision.emitted);
        const auto count = ::write(fd_, bytes.data(), bytes.size());
        if (count != static_cast<ssize_t>(bytes.size())) {
            ++errors_;
            if (count > 0 && ftruncate(fd_, written_) != 0) {
                close_file();
                rotate();
            }
            return;
        }
        written_ += bytes.size();
        if (++since_sync_ == 10) { sync_file(); }
    }

private:
    void sync_file() {
        if (fd_ >= 0 && fdatasync(fd_) != 0) ++errors_;
        since_sync_ = 0;
    }
    void close_file() {
        if (fd_ < 0) return;
        sync_file();
        close(fd_);
        fd_ = -1;
    }
    bool open_file() {
        fd_ = open(path_.c_str(), O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0600);
        if (fd_ < 0) return false;
        struct stat info{};
        if (fstat(fd_, &info) == 0) {
            written_ = static_cast<std::size_t>(info.st_size) / kRecord * kRecord;
            if (written_ != static_cast<std::size_t>(info.st_size) && ftruncate(fd_, written_) != 0) {
                close_file();
                return false;
            }
        }
        return true;
    }
    bool rotate() {
        close_file();
        for (int i = kFiles - 1; i >= 1; --i) {
            const auto from = i == 1 ? path_ : path_ + "." + std::to_string(i - 1);
            const auto to = path_ + "." + std::to_string(i);
            if (std::rename(from.c_str(), to.c_str()) != 0 && errno != ENOENT) return false;
        }
        written_ = 0;
        return open_file();
    }

    const std::string path_;
    std::size_t written_ = 0;
    unsigned since_sync_ = 0, errors_ = 0;
    int fd_ = -1;
};

}  // namespace chirp
