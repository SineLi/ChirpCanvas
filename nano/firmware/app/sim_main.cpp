#include "chirp/activity.hpp"
#include "chirp/fuzzy_clock.hpp"
#include "chirp/refresh_scheduler.hpp"
#include "species_catalog.hpp"
#include <array>
#include <iostream>

int main() {
    std::cout << "HOST BUSINESS SIMULATION: synthetic confirmed detections; no microphone, NPU, screen or BLE\n";
    std::array<chirp::AssetInfo, chirp::kSpeciesCount> assets{};
    std::array<chirp::SpeciesId, 3> fixture{};
    std::array<bool, 3> found{};
    for (const auto& item : chirp::kSpeciesCatalog) {
        assets[item.id] = item.asset;
        const auto group = static_cast<std::size_t>(item.asset.size);
        if (item.asset.available && !found[group]) {
            fixture[group] = item.id;
            found[group] = true;
        }
    }
    for (const auto present : found) if (!present) return 1;
    chirp::ActivityTracker tracker;
    tracker.observe(1, 0, fixture.data(), fixture.size());
    tracker.observe(2, 3000, fixture.data(), 1);
    const auto birds = tracker.select(3000, assets);
    const auto clock = chirp::fuzzy_clock(7, 15);
    std::cout << "clock=" << clock.utf8.data() << "\nselected=" << birds.count
              << "; tracker_bytes=" << sizeof(tracker) << '\n';
    for (std::size_t i = 0; i < birds.count; ++i) {
        const auto& bird = birds.birds[i];
        std::cout << "  id=" << bird.species << " name=" << chirp::kSpeciesCatalog[bird.species].scientific_name
                  << " hits=" << bird.hits_30min << '\n';
    }
    chirp::RefreshScheduler scheduler;
    scheduler.next(0, {0, 0, 0});
    scheduler.complete(0, true);  // Host adapter acknowledges; this does not claim a panel refresh.
    const auto clock_request = scheduler.next(300000, {1, 0, 0});
    std::cout << "5min_clock_request=" << (clock_request.has_value() ? "yes" : "no")
              << "; panel_partial_refresh=UNVERIFIED\n";
    return 0;
}
