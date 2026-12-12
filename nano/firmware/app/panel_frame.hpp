#pragma once

#include "chirp/device_core.hpp"

#include <string>
#include <string_view>

namespace chirp {
constexpr int kPanelWidth = 720;
constexpr int kPanelRows = 480;
constexpr std::uint8_t kPanelHold = 29;
using PanelRow = std::array<std::uint8_t, kPanelWidth>;
using PairingCode = std::array<char, 7>;

constexpr std::size_t kPanelSkyCount = 6;

struct PanelSnapshot {
    bool bound = false;
    bool show_power_prompt = false;
    std::string_view device_name = "ChirpCanvas";
    PairingCode code{};
    PanelSky sky = PanelSky::Night;
    ClockText clock{};
    CivilTime civil{};
    SunTimes sun{};
    Selection birds{};  // Latest candidates, including on clock-only requests.
    bool allow_bird_additions = true;
    bool rotate_full_bird_grids = false;
    std::uint8_t bird_outline_px = 0;
    bool bird_low_contrast = false;
};

struct PanelGlyph {
    const std::uint8_t* bitmap = nullptr;
    int width = 0;
    int advance = 0;
};

struct PanelText {
    struct Glyph {
        PanelGlyph source{};
        int left = 0;
        int width = 0;
    };
    std::array<Glyph, 26> glyphs{};
    std::size_t count = 0;
    int height = 0;
    int top = 0;
};

struct PanelSprite {
    std::uint32_t offset = 0;
    std::uint16_t width = 0;
    std::uint16_t height = 0;
};

// Apply the current model's replacements to the original panel catalog.
void apply_field_bird_assets(std::array<AssetInfo, kSpeciesCount>& catalog, bool matching_pack);

class PanelAssets {
public:
    explicit PanelAssets(const std::string& path);
    ~PanelAssets();
    PanelAssets(const PanelAssets&) = delete;
    PanelAssets& operator=(const PanelAssets&) = delete;
    bool valid() const { return valid_; }
    bool field_bird_catalog() const { return field_bird_catalog_; }
    std::string path;
    int backgrounds = -1;
    int power_prompt = -1;
    int birds = -1;
    std::array<std::uint8_t, 33 * 33> qr_template{};
    std::array<PanelSprite, kSpeciesCount> sprites{};
    PanelGlyph glyph(std::uint32_t codepoint) const;
    const std::array<std::uint8_t, 3>& ink(PanelSky sky) const;
    std::uint8_t light(PanelSky sky, SizeClass size, std::uint8_t recipe) const;

private:
    // Codepoint, ink width, advance, then 64 rows of eight bitmap bytes.
    static constexpr std::size_t kGlyphBytes = 6 + 64 * 8;
    std::array<std::uint8_t, 112 * kGlyphBytes> glyphs_{};
    std::array<std::array<std::uint8_t, 3>, kPanelSkyCount> ink_{};
    std::array<std::uint8_t, kPanelSkyCount * 2 * 64> light_{};
    unsigned glyph_count_ = 0;
    bool valid_ = false;
    bool field_bird_catalog_ = false;
};

class PanelFrame {
public:
    // Builds the composite in panel scan order without a full-screen buffer.
    PanelFrame(const PanelAssets& assets, const PanelSnapshot& view, const std::string& address,
               const PanelFrame* previous, bool force_full = false, std::uint32_t shuffle_seed = 1);
    bool full() const { return full_; }
    bool valid() const { return valid_; }
    const Selection& birds() const { return view_.birds; }
    bool row(const PanelAssets& assets, int scan_row, PanelRow& pixels) const;

private:
    struct SpritePlacement {
        int species = -1;
        SizeClass size{};
        int left = 0;
        int top = 0;
        int width = 0;
        int height = 0;
        bool flip = false;
    };
    void place_birds(const PanelAssets& assets, const PanelSnapshot& view, const PanelFrame* previous,
                     std::uint32_t shuffle_seed);
    bool draw_birds(const PanelAssets& assets, int scan_row, PanelRow& pixels) const;

    PanelSnapshot view_;
    std::array<SpritePlacement, 12> slots_{};
    std::array<std::uint8_t, 33 * 33> qr_{};
    PanelText clock_;
    PanelText relative_;
    PanelText date_;
    PanelText sun_;
    bool full_ = true;
    bool valid_ = true;
};
}  // namespace chirp
