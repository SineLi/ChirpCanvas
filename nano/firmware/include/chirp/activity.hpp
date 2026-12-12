#pragma once

#include <array>
#include <cstddef>
#include <cstdint>

namespace chirp {
constexpr std::size_t kSpeciesCount = 256;
constexpr std::size_t kMinutes = 30;
constexpr std::size_t kMaxPerSize = 5;
constexpr std::size_t kMaxSceneBirds = 3 * kMaxPerSize;
using SpeciesId = std::uint16_t;
using MonotonicMs = std::uint64_t;
enum class SizeClass : std::uint8_t { Small, Medium, Large };
constexpr std::array<std::uint8_t, 3> kBirdGridCapacity{5, 4, 3};

struct AssetInfo {
    bool available = false;
    SizeClass size = SizeClass::Small;
};

struct SceneBird {
    SpeciesId species = 0;
    SizeClass size = SizeClass::Small;
    std::uint16_t hits_30min = 0;
    std::uint8_t recency_tier = 0;
    MonotonicMs last_seen_ms = 0;
};

struct Selection {
    std::array<SceneBird, kMaxSceneBirds> birds{};
    std::size_t count = 0;
    bool contains(SpeciesId id) const noexcept;
};

enum class ObserveStatus { Accepted, InvalidSpecies, InvalidInput, OutOfOrder, TimeRegression };

// Accepts already-confirmed species, NOT raw model logits or an unvalidated top-1.
// No dynamic allocation. Frequency is valid detection windows, not bird individuals.
class ActivityTracker {
public:
    ObserveStatus observe(std::uint64_t window_sequence, MonotonicMs time_ms,
                          const SpeciesId* confirmed, std::size_t count) noexcept;
    Selection select(MonotonicMs now,
                     const std::array<AssetInfo, kSpeciesCount>& assets,
                     std::array<std::uint8_t, 3> limits = {3, 3, 3},
                     const Selection* previous = nullptr) const noexcept;
    std::uint16_t recent_hits(SpeciesId id, MonotonicMs now) const noexcept;

private:
    std::array<std::array<std::uint16_t, kMinutes>, kSpeciesCount> counts_{};
    std::array<std::uint64_t, kMinutes> bucket_minutes_{};
    std::array<bool, kMinutes> bucket_valid_{};
    std::array<MonotonicMs, kSpeciesCount> last_seen_{};
    std::array<bool, kSpeciesCount> seen_{};
    std::uint64_t last_sequence_ = 0;
    MonotonicMs last_time_ = 0;
    bool started_ = false;
};
static_assert(sizeof(ActivityTracker) < 24 * 1024, "Activity statistics exceeded their RAM budget");
}  // namespace chirp

