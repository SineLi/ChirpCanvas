#include "chirp/asset_pack.hpp"
#include "chirp/config_store.hpp"
#include "chirp/device_core.hpp"

#include <array>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <string>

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

std::filesystem::path write_mini_pack(const std::filesystem::path& dir) {
    std::filesystem::create_directories(dir);
    std::string manifest;
    for (int i = 0; i < 256; ++i) {
        const char* size_class = i % 3 == 0 ? "l" : (i % 3 == 1 ? "m" : "s");
        const std::string content = "png:" + std::to_string(i);
        const std::string name = "bird_" + std::to_string(i) + ".png";
        std::ofstream file(dir / name, std::ios::binary);
        file << content;
        manifest += std::to_string(i) + "," + size_class + "," +
                    std::to_string(content.size()) + "," + name + "\n";
    }
    const auto path = dir / "manifest.csv";
    std::ofstream(path) << manifest;
    return path;
}

void asset_pack_module() {
    const auto dir = std::filesystem::temp_directory_path() / "chirp_pack_test";
    std::filesystem::remove_all(dir);
    const auto manifest = write_mini_pack(dir);
    chirp::AssetPack pack;
    CHECK(pack.load_manifest(manifest.string().c_str()));
    CHECK(pack.complete() && pack.resolved() == 256);
    CHECK(pack.entry(0).available && pack.entry(0).size == chirp::SizeClass::Large);
    CHECK(pack.entry(1).size == chirp::SizeClass::Medium);
    CHECK(pack.verify_files_with_paths(manifest.string().c_str(), dir.string().c_str()));
    // Corrupt one file: the size check must fail.
    std::ofstream(dir / "bird_5.png", std::ios::binary) << "tampered";
    CHECK(!pack.verify_files_with_paths(manifest.string().c_str(), dir.string().c_str()));
    std::ofstream(dir / "bird_5.png", std::ios::binary) << "png:5";

    // Reopening the manifest for verification must account for every loaded ID.
    const auto incomplete_verification = dir / "incomplete.csv";
    std::ofstream(incomplete_verification) << "0,l,5,bird_0.png\n";
    CHECK(!pack.verify_files_with_paths(incomplete_verification.string().c_str(), dir.string().c_str()));
    std::ofstream(incomplete_verification, std::ios::trunc).close();
    CHECK(!pack.verify_files_with_paths(incomplete_verification.string().c_str(), dir.string().c_str()));

    // Malformed manifests are rejected wholesale.
    std::ofstream(manifest, std::ios::trunc) << "0,l,6,bird_0.png\n0,m,6,bird_1.png\n";
    chirp::AssetPack duplicate;
    CHECK(!duplicate.load_manifest(manifest.string().c_str()));
    std::string missing_last;
    for (int i = 0; i < 255; ++i) {
        missing_last += std::to_string(i) + ",s,8,x.png\n";
    }
    std::ofstream(manifest, std::ios::trunc) << missing_last;
    chirp::AssetPack incomplete;
    CHECK(!incomplete.load_manifest(manifest.string().c_str()));
    std::filesystem::remove_all(dir);

    // The real production pack, when it has been built on this host.
    const auto real_manifest = std::filesystem::path("build/asset_pack/manifest.csv");
    if (std::filesystem::is_regular_file(real_manifest)) {
        chirp::AssetPack production;
        CHECK(production.load_manifest(real_manifest.string().c_str()));
        CHECK(production.complete());
        CHECK(production.verify_files_with_paths(real_manifest.string().c_str(), "build/asset_pack"));
        std::cout << "production asset pack verified: 256 entries\n";
    } else {
        std::cout << "production asset pack absent; synthetic pack only\n";
    }
}

void device_core_orchestration() {
    chirp::MemoryConfigStore store;
    chirp::MemoryEventStorage events;
    chirp::DeviceCore core(store, events);
    std::array<chirp::AssetInfo, chirp::kSpeciesCount> assets{};
    assets[10] = {true, chirp::SizeClass::Small};
    assets[20] = {true, chirp::SizeClass::Medium};
    core.boot(0, assets);
    core.set_inference_ready(true);

    // No trusted time: plan cannot be evaluated -> paused, clock degraded.
    CHECK(core.recognition_state() == chirp::RecognitionState::Paused);
    CHECK(std::strcmp(core.clock_text().precise.data(), "时间未同步") == 0);
    const chirp::SpeciesId one_hit[] = {10};
    CHECK(!core.on_window_confirmed(one_hit, 1, 1000, 1000, false));  // gated, nothing logged
    CHECK(core.log().retained() == 0);

    // TIME-01: an authorized session syncs; plan (empty pause list) -> running.
    const auto wall_1000 = chirp::from_civil(2026, 12, 1, 10 * 60, 8 * 3600);  // 10:00 local
    CHECK(core.sync_time(wall_1000));
    CHECK(core.recognition_state() == chirp::RecognitionState::Running);
    const auto first_request = core.tick(1000);
    CHECK(first_request.has_value());
    CHECK((first_request->reasons & chirp::Initial) != 0);
    CHECK(core.refresh_complete(1000, true));

    // No position: sun hidden, default 07:00/18:00 background (Day at 10:00).
    CHECK(!core.today_sun().available);
    CHECK(core.background_period() == chirp::DayPeriod::Day);

    // A confirmed hit is logged and selectable.
    CHECK(core.on_window_confirmed(one_hit, 1, 2000, wall_1000, true));
    CHECK(core.log().retained() == 1);
    CHECK(core.displayed_scene().count == 0);  // scene shows only after a refresh

    // 5-minute cadence: clock-only region refresh (wall clock moved to 10:05).
    const auto clock_request = core.tick(305000);
    CHECK(core.time().now().utc == wall_1000 + 304);  // synced at monotonic 1000 ms
    CHECK(clock_request.has_value());
    CHECK(clock_request->purpose == chirp::RefreshPurpose::ClockRegion);
    CHECK((clock_request->reasons & chirp::ClockChanged) != 0);
    CHECK((clock_request->reasons & chirp::SceneChanged) == 0);
    // BUSY until completion: further ticks return nothing, main loop survives.
    CHECK(!core.tick(305001).has_value());
    CHECK(core.refresh_complete(305001, true));  // not earlier than the last tick

    // 15-minute cadence with content change merges clock + scene.
    CHECK(core.on_window_confirmed(one_hit, 1, 400000, wall_1000, true));
    const auto scene_request = core.tick(1005000);
    CHECK(scene_request.has_value());
    CHECK(scene_request->purpose == chirp::RefreshPurpose::Scene);
    CHECK((scene_request->reasons & chirp::SceneChanged) != 0);
    CHECK((scene_request->reasons & chirp::ClockChanged) != 0);  // merged, not lost
    CHECK(core.refresh_complete(1005000, true));
    CHECK(core.displayed_scene().count == 1);
    CHECK(core.displayed_scene().birds[0].species == 10);

    // Location write: at 07:30 the computed Beijing morning (rise 07:18,
    // within the dawn window) replaces the default Day bucket immediately.
    CHECK(core.location().set(39.9042, 116.4074));
    CHECK(core.sync_time(chirp::from_civil(2026, 12, 2, 7 * 60 + 30, 8 * 3600)));
    const auto background_request = core.tick(1015000);
    CHECK(background_request.has_value());
    CHECK((background_request->reasons & chirp::BackgroundChanged) != 0);
    CHECK(core.refresh_complete(1015000, true));
    CHECK(core.today_sun().available);  // sunrise/sunset now computable offline
    CHECK(core.background_period() == chirp::DayPeriod::Dawn);

    // Master switch off stops new events even while the rest keeps working.
    CHECK(core.plan().set_enabled(false));
    CHECK(core.recognition_state() == chirp::RecognitionState::Stopped);
    CHECK(!core.on_window_confirmed(one_hit, 1, 1020000, wall_1000, true));
    store.fail_next_read = true;
    CHECK(core.recognition_state() == chirp::RecognitionState::Unavailable);
    store.fail_next_read = true;
    CHECK(!core.on_window_confirmed(one_hit, 1, 1020500, wall_1000, true));
    CHECK(core.recognition_state() == chirp::RecognitionState::Stopped);
    CHECK(core.plan().set_enabled(true));
    CHECK(core.recognition_state() == chirp::RecognitionState::Running);
    CHECK(core.on_window_confirmed(one_hit, 1, 1021000, wall_1000, true));

    // Storage faults degrade logging, not the main loop. Species 20 takes the
    // append path (species 10 would only extend its open event in place).
    events.fail_next_append = true;
    const chirp::SpeciesId fresh_hit[] = {20};
    CHECK(!core.on_window_confirmed(fresh_hit, 1, 1022000, wall_1000, true));
    CHECK(core.recognition_state() == chirp::RecognitionState::Running);
    CHECK(core.sync_time(chirp::from_civil(2026, 12, 2, 7 * 60 + 15, 8 * 3600)));
    // Allow the clock region's five-minute refresh interval to elapse.
    const auto after_fault = core.tick(1325000);
    CHECK(after_fault.has_value());  // main flow continues on log trouble
    CHECK(core.refresh_complete(1325000, true));

    // Inference not ready -> Unavailable overrides everything.
    chirp::DeviceCore fresh(store, events);
    fresh.boot(0, assets);
    fresh.set_inference_ready(false);
    CHECK(fresh.recognition_state() == chirp::RecognitionState::Unavailable);
}
void scheduled_bird_rotation(int hour, bool full_grid) {
    chirp::MemoryConfigStore store;
    chirp::MemoryEventStorage events;
    chirp::DeviceCore core(store, events);
    const auto six_minutes_before = chirp::from_civil(2026, 12, 1, hour * 60 - 6, 8 * 3600);
    core.boot(0, {}, {six_minutes_before, chirp::TimeValidity::Valid});
    CHECK(core.tick(0).has_value());
    chirp::Selection shown;
    shown.count = full_grid ? 3 : 2;
    for (std::size_t i = 0; i < shown.count; ++i) {
        shown.birds[i] = {static_cast<chirp::SpeciesId>(i), chirp::SizeClass::Large};
    }
    CHECK(core.refresh_complete(0, true, &shown));
    CHECK(!core.tick(240000).has_value());
    const auto update = core.tick(360000);
    CHECK(update && (update->reasons & chirp::ClockChanged));
    CHECK(!(update->reasons & chirp::BackgroundChanged));
    const bool scheduled = full_grid && (hour == 4 || hour == 13);
    CHECK(bool(update->reasons & chirp::BirdRotationDue) == scheduled);
    if (!scheduled) {
        CHECK(update->purpose == chirp::RefreshPurpose::ClockRegion);
        CHECK(core.refresh_complete(360000, true, &shown));
        return;
    }
    CHECK(update->purpose == chirp::RefreshPurpose::Scene);
    CHECK(core.refresh_complete(360000, false));
    const auto retry = core.tick(365000);
    CHECK(retry && (retry->reasons & chirp::Recovery) && (retry->reasons & chirp::BirdRotationDue));
    CHECK(core.refresh_complete(365000, true, &shown));
    const auto next_text = core.tick(720000);
    CHECK(next_text && next_text->purpose == chirp::RefreshPurpose::ClockRegion);
}

void offline_clock_crosses_midnight() {
    chirp::MemoryConfigStore store;
    chirp::MemoryEventStorage events;
    chirp::DeviceCore core(store, events);
    const auto rtc_2359 = chirp::from_civil(2026, 12, 1, 1439, 8 * 3600);
    core.boot(7000, {}, {rtc_2359, chirp::TimeValidity::Valid});
    const auto first = core.tick(7000);
    CHECK(first && (first->reasons & chirp::Initial));
    CHECK(core.refresh_complete(7000, true));
    core.set_inference_ready(true);
    chirp::RecognitionPlan plan;
    plan.segment_count = 1;
    plan.segments[0] = {0, 60};
    CHECK(core.plan().replace(plan));
    CHECK(core.recognition_state() == chirp::RecognitionState::Running);
    core.tick(68000);
    CHECK(core.time().now().utc == rtc_2359 + 61);
    CHECK(core.recognition_state() == chirp::RecognitionState::Paused);
    core.tick(67500);  // a late callback cannot move the clock backwards
    CHECK(core.time().now().utc == rtc_2359 + 61);
}
}  // namespace

int main() {
    asset_pack_module();
    device_core_orchestration();
    scheduled_bird_rotation(4, true);
    scheduled_bird_rotation(13, true);
    scheduled_bird_rotation(13, false);
    scheduled_bird_rotation(14, true);
    offline_clock_crosses_midnight();
    std::cout << "Integration checks passed: " << checks << '\n';
    return 0;
}
