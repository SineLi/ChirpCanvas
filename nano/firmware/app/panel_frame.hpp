#pragma once

#include "chirp/device_core.hpp"

#include <string>

namespace chirp {
constexpr int kPanelWidth = 720;
constexpr int kPanelRows = 480;
constexpr std::uint8_t kPanelHold = 29;
using PanelRow = std::array<std::uint8_t, kPanelWidth>;
using PairingCode = std::array<char, 7>;

struct PanelSnapshot {
    bool bound = false;
    PairingCode code{};
    DayPeriod period = DayPeriod::Night;
    ClockText clock{};
    SunTimes sun{};
    Selection birds{};
};

class PanelAssets {
public:
    explicit PanelAssets(const std::string& path);
    ~PanelAssets();
    PanelAssets(const PanelAssets&) = delete;
    PanelAssets& operator=(const PanelAssets&) = delete;
    bool valid() const { return valid_; }
    std::string path;
    int backgrounds = -1;
    int birds = -1;
    std::array<std::uint8_t, 33 * 33> qr_template{};
    bool glyph(std::uint32_t codepoint, unsigned x, unsigned y) const;

private:
    // Four-byte codepoint and 32 rows of four bitmap bytes.
    static constexpr std::size_t kGlyphBytes = 132;
    std::array<std::uint8_t, 64 * kGlyphBytes> glyphs_{};
    unsigned glyph_count_ = 0;
    bool valid_ = false;
};

class PanelFrame {
public:
    // Builds the composite in panel scan order without a full-screen buffer.
    PanelFrame(const PanelAssets& assets, const PanelSnapshot& view, const std::string& address,
               const PanelFrame* previous);
    bool full() const { return full_; }
    bool valid() const { return valid_; }
    bool row(const PanelAssets& assets, int scan_row, PanelRow& pixels) const;

private:
    PanelSnapshot view_;
    std::array<int, 9> slots_{};
    std::array<std::uint8_t, 33 * 33> qr_{};
    std::array<std::uint32_t, 24> clock_{};
    std::array<std::uint32_t, 24> sun_{};
    bool full_ = true;
    bool valid_ = true;
};
}  // namespace chirp
