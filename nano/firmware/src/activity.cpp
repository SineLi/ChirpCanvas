#include "chirp/activity.hpp"

#include <algorithm>
#include <limits>

namespace chirp {
bool Selection::contains(SpeciesId id) const noexcept {
    for (std::size_t i = 0; i < count; ++i) {
        if (birds[i].species == id) return true;
    }
    return false;
}

ObserveStatus ActivityTracker::observe(std::uint64_t sequence, MonotonicMs time_ms,
                                      const SpeciesId* confirmed, std::size_t count) noexcept {
    if (count > kSpeciesCount || (count != 0 && confirmed == nullptr)) return ObserveStatus::InvalidInput;
    for (std::size_t i = 0; i < count; ++i) {
        if (confirmed[i] >= kSpeciesCount) return ObserveStatus::InvalidSpecies;
    }
    if (started_ && sequence <= last_sequence_) return ObserveStatus::OutOfOrder;
    if (started_ && time_ms < last_time_) return ObserveStatus::TimeRegression;

    const auto minute = time_ms / 60000;
    const auto slot = static_cast<std::size_t>(minute % kMinutes);
    if (!bucket_valid_[slot] || bucket_minutes_[slot] != minute) {
        for (auto& species : counts_) species[slot] = 0;
        bucket_minutes_[slot] = minute;
        bucket_valid_[slot] = true;
    }
    std::array<bool, kSpeciesCount> this_window{};
    for (std::size_t i = 0; i < count; ++i) {
        const auto id = confirmed[i];
        if (this_window[id]) continue;
        this_window[id] = true;
        if (counts_[id][slot] != std::numeric_limits<std::uint16_t>::max()) ++counts_[id][slot];
        seen_[id] = true;
        last_seen_[id] = time_ms;
    }
    started_ = true;
    last_sequence_ = sequence;
    last_time_ = time_ms;
    return ObserveStatus::Accepted;
}

std::uint16_t ActivityTracker::recent_hits(SpeciesId id, MonotonicMs now) const noexcept {
    if (id >= kSpeciesCount || !started_ || now < last_time_) return 0;
    const auto minute = now / 60000;
    std::uint32_t total = 0;
    for (std::size_t i = 0; i < kMinutes; ++i) {
        if (bucket_valid_[i] && bucket_minutes_[i] <= minute && minute - bucket_minutes_[i] < kMinutes) {
            total += counts_[id][i];
        }
    }
    return static_cast<std::uint16_t>(std::min<std::uint32_t>(total, 65535));
}

Selection ActivityTracker::select(MonotonicMs now,
                                 const std::array<AssetInfo, kSpeciesCount>& assets,
                                 std::array<std::uint8_t, 3> limits,
                                 const Selection* previous) const noexcept {
    Selection result;
    if (!started_ || now < last_time_) return result;
    for (std::size_t group = 0; group < 3; ++group) {
        std::array<SceneBird, kMaxPerSize> best{};
        std::size_t count = 0;
        const auto limit = std::min<std::size_t>(limits[group], kMaxPerSize);
        if (limit == 0) continue;
        const auto better = [previous](const SceneBird& a, const SceneBird& b) {
            if (a.recency_tier != b.recency_tier) return a.recency_tier < b.recency_tier;
            if (a.hits_30min != b.hits_30min) return a.hits_30min > b.hits_30min;
            const bool a_kept = previous != nullptr && previous->contains(a.species);
            const bool b_kept = previous != nullptr && previous->contains(b.species);
            if (a_kept != b_kept) return a_kept;
            if (a.last_seen_ms != b.last_seen_ms) return a.last_seen_ms > b.last_seen_ms;
            return a.species < b.species;
        };
        for (std::size_t id = 0; id < kSpeciesCount; ++id) {
            if (!assets[id].available || static_cast<std::size_t>(assets[id].size) != group || !seen_[id]) continue;
            const auto age = now - last_seen_[id];
            if (age >= 1800000) continue;
            const auto tier = static_cast<std::uint8_t>(age < 300000 ? 0 : (age < 900000 ? 1 : 2));
            const SceneBird candidate{static_cast<SpeciesId>(id), assets[id].size,
                                      recent_hits(static_cast<SpeciesId>(id), now), tier, last_seen_[id]};
            std::size_t position = 0;
            while (position < count && !better(candidate, best[position])) ++position;
            if (position >= limit) continue;
            const auto new_count = std::min(count + 1, limit);
            for (std::size_t i = new_count - 1; i > position; --i) best[i] = best[i - 1];
            best[position] = candidate;
            count = new_count;
        }
        for (std::size_t i = 0; i < count; ++i) result.birds[result.count++] = best[i];
    }
    return result;
}
}  // namespace chirp

