#include "panel_frame.hpp"
#include "panel_calendar.hpp"

#include <algorithm>
#include <fstream>
#include <string_view>

using namespace chirp;

namespace {
bool write_rows(const PanelAssets& assets, const PanelFrame& frame, const char* path,
                const PanelFrame* previous = nullptr) {
    PanelRow row{}, old{};
    std::ofstream out(path, std::ios::binary);
    for (int y = 0; y < kPanelRows; ++y) {
        if (!frame.row(assets, y, row)) return false;
        if (previous) {
            if (!previous->row(assets, y, old)) return false;
            for (std::size_t x = 0; x < row.size(); ++x) {
                if (row[x] == old[x]) row[x] = kPanelHold;
            }
        }
        out.write(reinterpret_cast<const char*>(row.data()), static_cast<std::streamsize>(row.size()));
    }
    return out.good();
}

bool same_rows(const PanelAssets& assets, const PanelFrame& a, const PanelFrame& b) {
    PanelRow a_row{}, b_row{};
    for (int y = 0; y < kPanelRows; ++y) {
        if (!a.row(assets, y, a_row) || !b.row(assets, y, b_row) || a_row != b_row) return false;
    }
    return true;
}

bool check_bird_grid(const PanelAssets& assets, PanelSnapshot view, const std::string& address,
                     const std::string& directory, const PanelFrame& base) {
    constexpr std::array<SceneBird, 12> birds{{
        {40, SizeClass::Large}, {178, SizeClass::Large}, {102, SizeClass::Large},
        {224, SizeClass::Medium}, {93, SizeClass::Medium}, {247, SizeClass::Medium}, {2, SizeClass::Medium},
        {14, SizeClass::Small}, {187, SizeClass::Small}, {10, SizeClass::Small},
        {212, SizeClass::Small}, {167, SizeClass::Small},
    }};
    auto previous = base;
    for (const auto& bird : birds) {
        // A newer bird leads the selection but must not evict a retained bird from its slot.
        const auto end = view.birds.birds.begin() + static_cast<std::ptrdiff_t>(view.birds.count);
        std::move_backward(view.birds.birds.begin(), end, end + 1);
        view.birds.birds.front() = bird;
        view.birds.birds.front().last_seen_ms = 1000 + view.birds.count++;
        const PanelFrame added(assets, view, address, &previous);
        const auto name = directory + "/grid-" + std::to_string(view.birds.count) + ".idx";
        if (!added.valid() || added.full() || !write_rows(assets, added, name.c_str())) return false;
        previous = added;
    }

    const auto end = view.birds.birds.begin() + static_cast<std::ptrdiff_t>(view.birds.count);
    std::reverse(view.birds.birds.begin(), end);
    ++view.birds.birds.front().last_seen_ms;
    const PanelFrame reordered(assets, view, address, &previous);
    if (reordered.full() || !same_rows(assets, previous, reordered)) return false;

    view.birds = {};
    const PanelFrame aged_out(assets, view, address, &reordered);
    if (aged_out.full() || aged_out.birds().count != birds.size() || !same_rows(assets, previous, aged_out)) return false;

    // Any scheduled full refresh can rotate the full tiers. The time request
    // can still carry a fresh selection for this frame.
    view.allow_bird_additions = false;
    view.birds.birds[view.birds.count++] = {12, SizeClass::Large};
    view.birds.birds[view.birds.count++] = {38, SizeClass::Large};
    view.birds.birds[view.birds.count++] = {80, SizeClass::Large};
    view.birds.birds[view.birds.count++] = {93, SizeClass::Medium};
    view.birds.birds[view.birds.count++] = {14, SizeClass::Small};
    const PanelFrame clock_only(assets, view, address, &aged_out);
    if (clock_only.full() || !same_rows(assets, aged_out, clock_only)) return false;

    view.rotate_full_bird_grids = true;
    const PanelFrame same_sky_rotation(assets, view, address, &clock_only, false, 73);
    if (!same_sky_rotation.full() || same_sky_rotation.birds().count != view.birds.count ||
        same_sky_rotation.birds().contains(40)) return false;
    view.rotate_full_bird_grids = false;

    view.sky = PanelSky::Sunset;
    const PanelFrame rolled(assets, view, address, &clock_only, false, 73);
    if (!rolled.full() || rolled.birds().count != view.birds.count || rolled.birds().contains(40)) return false;
    for (std::size_t i = 0; i < view.birds.count; ++i) {
        if (!rolled.birds().contains(view.birds.birds[i].species)) return false;
    }
    bool order_varies = false;
    for (std::uint32_t seed : {10000U, 20000U, 30000U, 40000U, 8675309U}) {
        const PanelFrame shuffled(assets, view, address, &clock_only, false, seed);
        for (std::size_t i = 0; i < 3; ++i) {
            order_varies |= rolled.birds().birds[i].species != shuffled.birds().birds[i].species;
        }
    }
    if (!order_varies) return false;

    // An underfilled tier is carried over even on full refresh, including its
    // original slot and orientation, while a different full tier can rotate.
    view.birds = {};
    view.birds.birds[view.birds.count++] = {40, SizeClass::Large};
    const PanelFrame recovered(assets, view, address, &rolled, true, 19);
    if (!recovered.full() || recovered.birds().count != 3 || !recovered.birds().contains(40) ||
        !recovered.birds().contains(93) || !recovered.birds().contains(14)) return false;

    view.birds.birds[view.birds.count++] = {178, SizeClass::Large};
    const PanelFrame held(assets, view, address, &recovered);
    if (held.full() || held.birds().count != 3 || !same_rows(assets, held, recovered)) return false;
    view.allow_bird_additions = true;
    const PanelFrame filled(assets, view, address, &held);
    return !filled.full() && filled.birds().count == 4 && filled.birds().contains(178);
}

bool check_field_birds(const PanelAssets& assets, PanelSnapshot view, const std::string& address,
                      const std::string& directory, const PanelFrame& base) {
    constexpr std::array<SceneBird, 5> birds{{
        {52, SizeClass::Medium}, {54, SizeClass::Small}, {186, SizeClass::Medium},
        {191, SizeClass::Small}, {221, SizeClass::Small},
    }};
    std::array<AssetInfo, kSpeciesCount> catalog{};
    catalog.fill({true, SizeClass::Large});
    const bool matching_pack = assets.field_bird_catalog();
    apply_field_bird_assets(catalog, matching_pack);
    if (catalog[205].available || !catalog[40].available || catalog[40].size != SizeClass::Large) return false;
    for (const auto& bird : birds) {
        const auto& asset = catalog[bird.species];
        if (asset.available != matching_pack || asset.size != bird.size) return false;
        if (asset.available) view.birds.birds[view.birds.count++] = bird;
    }
    // Even a direct render request cannot allocate a blank slot for the alias.
    if (matching_pack) view.birds.birds[view.birds.count++] = {205, SizeClass::Small};
    const PanelFrame frame(assets, view, address, &base);
    if (!frame.valid() || frame.full() || frame.birds().count != (matching_pack ? birds.size() : 0) ||
        frame.birds().contains(205) || same_rows(assets, base, frame) == matching_pack) return false;
    return write_rows(assets, frame, (directory + "/field-grid.idx").c_str());
}
}  // namespace

int main(int argc, char** argv) {
    if (argc != 4 || std::string_view(argv[3]).size() != 6) return 2;
    if (panel_date_text({2000, 1, 1}) != "1月1日·冬月廿五" ||
        panel_date_text({2026, 12, 7}) != "12月7日·十月廿九 大雪" ||
        panel_date_text({2026, 12, 22}) != "12月22日·冬月十四 冬至" ||
        panel_date_text({2034, 1, 5}) != "1月5日·闰冬月十五 小寒" ||
        panel_date_text({2100, 1, 1}) != "1月1日" ||
        !panel_date_text({2026, 2, 29}).empty()) return 1;
    const PanelAssets assets(argv[1]);
    if (!assets.valid()) return 2;
    const std::string address("AA:BB:CC:DD:EE:FF");
    const std::string directory(argv[2]);
    PanelSnapshot view;
    std::copy_n(argv[3], 6, view.code.begin());
    view.device_name = "ChirpCanvas-EEFF";
    const auto pair_view = view;
    const PanelFrame pair(assets, pair_view, address, nullptr);
    if (!pair.valid() || !pair.full() || !write_rows(assets, pair, (directory + "/pair.idx").c_str())) return 1;
    view.bound = true;
    view.clock = fuzzy_clock(18, 0);
    view.civil = {2026, 12, 8, 1080};
    view.sky = PanelSky::Day;
    view.sun = {true, false, false, 390, 1140};
    if (panel_sky(false, 390, view.sun) != PanelSky::Night ||
        panel_sky(true, 299, view.sun) != PanelSky::Night ||
        panel_sky(true, 300, view.sun) != PanelSky::Dawn ||
        panel_sky(true, 390, view.sun) != PanelSky::Sunrise ||
        panel_sky(true, 480, view.sun) != PanelSky::Day ||
        panel_sky(true, 1050, view.sun) != PanelSky::Sunset ||
        panel_sky(true, 1140, view.sun) != PanelSky::Dusk ||
        panel_sky(true, 1230, view.sun) != PanelSky::Night) return 1;
    const PanelFrame base(assets, view, address, &pair);
    if (!base.valid() || !base.full() || !write_rows(assets, base, (directory + "/base.idx").c_str())) return 1;
    auto reset_view = view;
    reset_view.show_power_prompt = true;
    const PanelFrame zero(assets, reset_view, address, &base);
    reset_view.bound = false;
    reset_view.sky = PanelSky::Night;
    const PanelFrame latched(assets, reset_view, address, &zero);
    const PanelFrame next_boot(assets, pair_view, address, nullptr);
    if (!zero.full() || zero.birds().count != 0 || latched.full() || !same_rows(assets, zero, latched) ||
        !next_boot.full() || !same_rows(assets, pair, next_boot) ||
        !write_rows(assets, zero, (directory + "/power-prompt.idx").c_str())) return 1;
    if (!check_bird_grid(assets, view, address, directory, base) ||
        !check_field_birds(assets, view, address, directory, base)) return 1;
    view.birds.birds[view.birds.count++] = {0, SizeClass::Large};
    const PanelFrame only_bird(assets, view, address, &base);
    if (only_bird.full() || !write_rows(assets, only_bird, (directory + "/only-bird.idx").c_str(), &base)) return 1;
    view.birds.count = 0;
    view.clock = fuzzy_clock(23, 48);
    const PanelFrame wide(assets, view, address, &base);
    if (wide.full() || !write_rows(assets, wide, (directory + "/wide.idx").c_str(), &base)) return 1;
    view.clock = fuzzy_clock(18, 15);
    view.birds.birds[view.birds.count++] = {251, SizeClass::Medium};
    const PanelFrame update(assets, view, address, &base);
    if (!update.valid() || update.full() ||
        !write_rows(assets, update, (directory + "/update.idx").c_str(), &base)) return 1;
    view.birds.count = 0;
    const PanelFrame held(assets, view, address, &update);
    if (held.full() || !same_rows(assets, held, update)) return 1;
    view.clock = fuzzy_clock(18, 0);
    view.civil.day = 9;
    const PanelFrame tomorrow(assets, view, address, &base);
    if (tomorrow.full() || !write_rows(assets, tomorrow, (directory + "/date-update.idx").c_str(), &base)) return 1;
    view.civil = {2026, 12, 22, 1080};
    const PanelFrame solstice(assets, view, address, &base);
    if (!write_rows(assets, solstice, (directory + "/date-solstice.idx").c_str(), &base)) return 1;
    view.civil = {2090, 10, 8, 1080};
    const PanelFrame leap(assets, view, address, &base);
    if (!write_rows(assets, leap, (directory + "/date-leap.idx").c_str(), &base)) return 1;
    view.clock = fuzzy_clock(18, 0, false);
    const PanelFrame untrusted(assets, view, address, &base);
    return write_rows(assets, untrusted, (directory + "/untrusted.idx").c_str()) ? 0 : 1;
}
