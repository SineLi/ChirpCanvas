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
    const PanelFrame pair(assets, view, address, nullptr);
    if (!pair.valid() || !pair.full() || !write_rows(assets, pair, (directory + "/pair.idx").c_str())) return 1;
    view.bound = true;
    view.clock = fuzzy_clock(18, 0);
    view.civil = {2026, 12, 8, 1080};
    view.sky = PanelSky::Day;
    view.sun = {true, false, false, 390, 1140};
    if (panel_sky(false, 390, view.sun) != PanelSky::Night ||
        panel_sky(true, 329, view.sun) != PanelSky::Night ||
        panel_sky(true, 330, view.sun) != PanelSky::Dawn ||
        panel_sky(true, 390, view.sun) != PanelSky::Sunrise ||
        panel_sky(true, 450, view.sun) != PanelSky::Day ||
        panel_sky(true, 1080, view.sun) != PanelSky::Sunset ||
        panel_sky(true, 1140, view.sun) != PanelSky::Dusk ||
        panel_sky(true, 1200, view.sun) != PanelSky::Night) return 1;
    const PanelFrame base(assets, view, address, &pair);
    if (!base.valid() || !base.full() || !write_rows(assets, base, (directory + "/base.idx").c_str())) return 1;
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
    const PanelFrame removal(assets, view, address, &update);
    if (!removal.full()) return 1;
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
