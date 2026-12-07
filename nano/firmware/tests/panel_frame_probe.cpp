#include "panel_frame.hpp"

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
    view.period = DayPeriod::Dusk;
    view.sun = {true, false, false, 390, 1140};
    const PanelFrame base(assets, view, address, &pair);
    if (!base.valid() || !base.full() || !write_rows(assets, base, (directory + "/base.idx").c_str())) return 1;
    view.clock = fuzzy_clock(18, 15);
    view.birds.birds[view.birds.count++].species = 251;
    const PanelFrame update(assets, view, address, &base);
    if (!update.valid() || update.full() ||
        !write_rows(assets, update, (directory + "/update.idx").c_str(), &base)) return 1;
    view.birds.count = 0;
    const PanelFrame removal(assets, view, address, &update);
    return removal.full() ? 0 : 1;
}
