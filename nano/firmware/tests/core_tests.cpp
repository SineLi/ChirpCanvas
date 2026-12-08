#include "chirp/activity.hpp"
#include "chirp/fuzzy_clock.hpp"
#include "chirp/refresh_scheduler.hpp"

#include <array>
#include <cstdlib>
#include <cstring>
#include <iostream>

namespace {
int checks = 0;
void check(bool condition, const char* expression, int line) {
    ++checks;
    if (!condition) {
        std::cerr << "FAIL line " << line << ": " << expression << '\n';
        std::exit(1);
    }
}
#define CHECK(expression) check((expression), #expression, __LINE__)

void activity_validation() {
    chirp::ActivityTracker tracker;
    const chirp::SpeciesId repeated[] = {0, 0, 1};
    CHECK(tracker.observe(1, 0, repeated, 3) == chirp::ObserveStatus::Accepted);
    CHECK(tracker.recent_hits(0, 0) == 1);
    CHECK(tracker.recent_hits(1, 0) == 1);
    CHECK(tracker.observe(1, 1, repeated, 3) == chirp::ObserveStatus::OutOfOrder);
    CHECK(tracker.recent_hits(0, 1) == 1);
    const chirp::SpeciesId invalid[] = {2, 256};
    CHECK(tracker.observe(2, 2, invalid, 2) == chirp::ObserveStatus::InvalidSpecies);
    CHECK(tracker.recent_hits(2, 2) == 0);  // Bad input must not partially mutate statistics.
    CHECK(tracker.observe(2, 3000, nullptr, 0) == chirp::ObserveStatus::Accepted);
    CHECK(tracker.observe(3, 2999, repeated, 3) == chirp::ObserveStatus::TimeRegression);
    CHECK(tracker.observe(3, 6000, nullptr, 1) == chirp::ObserveStatus::InvalidInput);
    CHECK(tracker.observe(3, 6000, repeated, 257) == chirp::ObserveStatus::InvalidInput);
    CHECK(tracker.recent_hits(256, 6000) == 0);
}

void activity_selection() {
    chirp::ActivityTracker tracker;
    std::array<chirp::AssetInfo, chirp::kSpeciesCount> assets{};
    assets[0] = {true, chirp::SizeClass::Small};
    assets[1] = {true, chirp::SizeClass::Small};
    assets[2] = {true, chirp::SizeClass::Medium};
    const chirp::SpeciesId old[] = {0};
    for (std::uint64_t i = 1; i <= 20; ++i) CHECK(tracker.observe(i, i * 3000, old, 1) == chirp::ObserveStatus::Accepted);
    const chirp::SpeciesId recent[] = {1, 2, 3};
    CHECK(tracker.observe(21, 600000, recent, 3) == chirp::ObserveStatus::Accepted);
    auto selection = tracker.select(600000, assets, {1, 1, 1});
    CHECK(selection.count == 2);
    CHECK(selection.birds[0].species == 1);  // Recent tier beats a much more frequent old bird.
    CHECK(selection.contains(2));
    CHECK(!selection.contains(3));  // Missing art does not prevent observation/logging.
    CHECK(tracker.recent_hits(3, 600000) == 1);
    CHECK(tracker.select(2400000, assets).count == 0);  // Expiry works with no new observations.
    CHECK(tracker.recent_hits(1, 2400000) == 0);
    CHECK(tracker.select(599999, assets).count == 0);  // Monotonic time must not roll back.

    chirp::ActivityTracker frequency;
    const chirp::SpeciesId both[] = {0, 1};
    frequency.observe(1, 0, both, 2);
    frequency.observe(2, 3000, old, 1);
    CHECK(frequency.select(3000, assets, {1, 0, 0}).birds[0].species == 0);
    chirp::Selection previous;
    previous.birds[0].species = 1;
    previous.count = 1;
    chirp::ActivityTracker tie;
    tie.observe(1, 0, both, 2);
    CHECK(tie.select(0, assets, {1, 0, 0}, &previous).birds[0].species == 1);
}

void activity_capacity() {
    chirp::ActivityTracker tracker;
    std::array<chirp::AssetInfo, chirp::kSpeciesCount> assets{};
    std::array<chirp::SpeciesId, chirp::kSpeciesCount> all{};
    for (std::size_t i = 0; i < all.size(); ++i) {
        all[i] = static_cast<chirp::SpeciesId>(i);
        assets[i] = {true, static_cast<chirp::SizeClass>(i % 3)};
    }
    tracker.observe(1, 0, all.data(), all.size());
    const auto selection = tracker.select(0, assets, {255, 255, 255});
    CHECK(selection.count == 15);
    std::array<unsigned, 3> groups{};
    for (std::size_t i = 0; i < selection.count; ++i) {
        ++groups[static_cast<std::size_t>(selection.birds[i].size)];
        for (std::size_t j = 0; j < i; ++j) CHECK(selection.birds[i].species != selection.birds[j].species);
    }
    CHECK(groups[0] == 5 && groups[1] == 5 && groups[2] == 5);
    CHECK(tracker.select(0, assets, {0, 0, 0}).count == 0);
    const chirp::SpeciesId first[] = {0};
    tracker.observe(2, 1800000, first, 1);  // Ring slot reused after 30 minutes.
    CHECK(tracker.recent_hits(0, 1800000) == 1);
    CHECK(tracker.recent_hits(1, 1800000) == 0);
    for (std::uint64_t i = 3; i < 70000; ++i) tracker.observe(i, 1800000, first, 1);
    CHECK(tracker.recent_hits(0, 1800000) == 65535);  // A malformed burst cannot wrap to zero.
}

void clock_boundaries() {
    CHECK(std::strcmp(chirp::fuzzy_clock(7, 15).precise.data(), "七点一刻") == 0);
    CHECK(std::strcmp(chirp::fuzzy_clock(7, 30).precise.data(), "七点半") == 0);
    CHECK(std::strcmp(chirp::fuzzy_clock(23, 58).precise.data(), "十二点") == 0);
    CHECK(std::strcmp(chirp::fuzzy_clock(23, 57).relative.data(), "快要到") == 0);
    CHECK(std::strcmp(chirp::fuzzy_clock(23, 57, true, true).relative.data(), "大概") == 0);
    CHECK(std::strcmp(chirp::fuzzy_clock(12, 48).relative.data(), "刚刚过") == 0);
    CHECK(std::strcmp(chirp::fuzzy_clock(12, 48, true, true).relative.data(), "大概") == 0);
    CHECK(std::strcmp(chirp::fuzzy_clock(12, 45).precise.data(), "十二点四十五") == 0);
    CHECK(std::strcmp(chirp::fuzzy_clock(0, 0, false).precise.data(), "时间未同步") == 0);
    CHECK(chirp::fuzzy_clock(0, 0, false).relative[0] == 0);
    CHECK(!chirp::fuzzy_clock(24, 0).valid);
    CHECK(!chirp::fuzzy_clock(0, 60).valid);
    for (unsigned hour = 0; hour < 24; ++hour) {
        for (unsigned minute = 0; minute < 60; ++minute) {
            const auto text = chirp::fuzzy_clock(hour, minute);
            CHECK(text.valid);
            CHECK(std::strlen(text.precise.data()) <= 18);
            CHECK(std::strlen(text.relative.data()) >= 6 && std::strlen(text.relative.data()) <= 9);
        }
    }
}

void refresh_timing() {
    chirp::RefreshScheduler scheduler;
    CHECK(!scheduler.complete(0, true));
    auto plan = scheduler.next(0, {0, 0, 0});
    CHECK(plan && (plan->reasons & chirp::Initial) != 0);
    CHECK(scheduler.busy());
    CHECK(!scheduler.next(0, {1, 1, 0}));
    CHECK(scheduler.complete(0, true));
    CHECK(!scheduler.next(299999, {1, 1, 0}));
    plan = scheduler.next(300000, {1, 1, 0});
    CHECK(plan && plan->purpose == chirp::RefreshPurpose::ClockRegion);
    CHECK(scheduler.complete(300000, true));
    plan = scheduler.next(900000, {3, 2, 0});
    CHECK(plan && plan->purpose == chirp::RefreshPurpose::Scene);
    CHECK((plan->reasons & chirp::ClockChanged) != 0);
    CHECK((plan->reasons & chirp::SceneChanged) != 0);
    CHECK(scheduler.complete(900000, true));
    CHECK(!scheduler.next(1800000, {3, 2, 0}));  // No content change => no needless physical refresh.
    plan = scheduler.next(1800000, {3, 2, 1});
    CHECK(plan && (plan->reasons & chirp::BackgroundChanged) != 0);
}

void refresh_failure_and_busy() {
    chirp::RefreshScheduler scheduler;
    scheduler.next(0, {0, 0, 0});
    CHECK(!scheduler.next(1, {1, 4, 1}));
    CHECK(scheduler.complete(1, false));
    CHECK(!scheduler.next(5000, {1, 4, 1}));
    const auto plan = scheduler.next(5001, {2, 9, 2});
    CHECK(plan && (plan->reasons & chirp::Recovery) != 0);
    CHECK(plan->view.scene == 9);  // Retry uses latest desired state, not the failed frame.
    CHECK(!scheduler.complete(5000, true));
    CHECK(scheduler.busy());
    CHECK(scheduler.complete(5002, true));
    CHECK(!scheduler.next(5001, {2, 9, 2}));
    CHECK(!scheduler.next(5002, {2, 9, 2}));
}
}  // namespace

int main() {
    activity_validation();
    activity_selection();
    activity_capacity();
    clock_boundaries();
    refresh_timing();
    refresh_failure_and_busy();
    std::cout << "Core checks passed: " << checks << "; tracker bytes=" << sizeof(chirp::ActivityTracker) << '\n';
    return 0;
}

