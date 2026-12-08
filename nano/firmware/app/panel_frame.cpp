#include "panel_frame.hpp"

#include <algorithm>
#include <cerrno>
#include <cstdio>
#include <string_view>
#include <utility>

#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

namespace chirp {
namespace {
constexpr int kQrSize = 33;
constexpr int kQrScale = 8;
constexpr int kMaxSpriteHeight = 360;
constexpr int kGlyphSide = 64;
constexpr int kMaxFontPixels = 72;
constexpr auto kFrameBytes = kPanelRows * kPanelWidth;
constexpr std::uint8_t kBlack = 1;
constexpr std::uint8_t kWhite = 11;
constexpr std::uint8_t kTransparent = 0xff;

bool read_at(int fd, std::uint8_t* out, std::size_t size, off_t offset) {
    while (size != 0) {
        const auto count = pread(fd, out, size, offset);
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0) return false;
        offset += count;
        out += count;
        size -= static_cast<std::size_t>(count);
    }
    return true;
}

off_t length(int fd) {
    struct stat info{};
    return fstat(fd, &info) == 0 ? info.st_size : -1;
}

bool load_asset(const std::string& path, void* bytes, std::size_t size) {
    const int fd = open(path.c_str(), O_RDONLY | O_CLOEXEC);
    if (fd < 0) return false;
    const bool ok = length(fd) == static_cast<off_t>(size) &&
                    read_at(fd, static_cast<std::uint8_t*>(bytes), size, 0);
    close(fd);
    return ok;
}

std::uint32_t little(const std::uint8_t* bytes, int count) {
    std::uint32_t value = 0;
    for (int i = 0; i < count; ++i) value |= std::uint32_t(bytes[i]) << (8 * i);
    return value;
}

std::uint8_t gf_multiply(std::uint8_t x, std::uint8_t y) {
    unsigned z = 0;
    for (int bit = 7; bit >= 0; --bit) {
        z = (z << 1) ^ ((z >> 7) * 0x11d);
        z ^= ((y >> bit) & 1U) * x;
    }
    return static_cast<std::uint8_t>(z);
}

// QR version 4-M, byte mode, mask 0. The asset marks function modules and
// data cells. Version 4-M has two blocks of 32 data and 18 parity bytes.
bool pairing_qr(std::array<std::uint8_t, kQrSize * kQrSize>& cells, std::string_view payload) {
    constexpr std::size_t kDataBytes = 64;
    constexpr std::size_t kParityBytes = 18;
    if (payload.size() != 59) return false;
    std::uint8_t data[kDataBytes]{};
    std::size_t bit = 0;
    const auto append = [&](unsigned value, int bits) {
        while (bits-- > 0) {
            data[bit / 8] |= static_cast<std::uint8_t>(((value >> bits) & 1) << (7 - bit % 8));
            ++bit;
        }
    };
    append(4, 4);  // Byte mode.
    append(static_cast<unsigned>(payload.size()), 8);
    for (const unsigned char ch : payload) append(ch, 8);
    append(0, 4);
    for (std::size_t i = bit / 8, pad = 0; i < kDataBytes; ++i, ++pad) data[i] = pad % 2 ? 0x11 : 0xec;

    std::uint8_t divisor[kParityBytes]{};
    divisor[kParityBytes - 1] = 1;
    std::uint8_t root = 1;
    for (std::size_t i = 0; i < kParityBytes; ++i) {
        for (std::size_t j = 0; j < kParityBytes; ++j) {
            divisor[j] = gf_multiply(divisor[j], root);
            if (j + 1 < kParityBytes) divisor[j] ^= divisor[j + 1];
        }
        root = gf_multiply(root, 2);
    }
    std::uint8_t ecc[2][kParityBytes]{};
    for (std::size_t block = 0; block < 2; ++block) {
        auto& rem = ecc[block];
        for (std::size_t i = 0; i < kDataBytes / 2; ++i) {
            const auto factor = static_cast<std::uint8_t>(data[block * kDataBytes / 2 + i] ^ rem[0]);
            std::move(rem + 1, rem + kParityBytes, rem);
            rem[kParityBytes - 1] = 0;
            for (std::size_t j = 0; j < kParityBytes; ++j) {
                rem[j] = static_cast<std::uint8_t>(rem[j] ^ gf_multiply(divisor[j], factor));
            }
        }
    }
    std::uint8_t stream[kDataBytes + 2 * kParityBytes]{};
    for (std::size_t i = 0; i < kDataBytes; ++i) stream[i] = data[(i % 2) * kDataBytes / 2 + i / 2];
    for (std::size_t i = 0; i < 2 * kParityBytes; ++i) stream[kDataBytes + i] = ecc[i % 2][i / 2];

    bit = 0;
    bool upward = true;
    for (int right = kQrSize - 1; right > 0; right -= 2) {
        if (right == 6) --right;  // Skip the vertical timing pattern.
        for (int row = 0; row < kQrSize; ++row) {
            const int y = upward ? kQrSize - 1 - row : row;
            for (int x = right; x >= right - 1; --x) {
                auto& cell = cells[static_cast<std::size_t>(y * kQrSize + x)];
                if (cell != 2) continue;
                const auto raw = bit / 8 < sizeof(stream) ? (stream[bit / 8] >> (7 - bit % 8)) & 1 : 0;
                cell = static_cast<std::uint8_t>(raw ^ ((x + y) % 2 == 0));
                ++bit;
            }
        }
        upward = !upward;
    }
    return bit == sizeof(stream) * 8 + 7;
}

template<std::size_t N>
void decode_text(std::string_view text, std::array<std::uint32_t, N>& output) {
    std::size_t index = 0;
    for (std::size_t i = 0; i < text.size() && index + 1 < N;) {
        const auto start = static_cast<std::uint8_t>(text[i++]);
        if (start < 0x80) {
            output[index++] = start;
        } else if ((start & 0xe0) == 0xc0 && i < text.size()) {
            const auto a = static_cast<std::uint8_t>(text[i++]);
            output[index++] = ((start & 0x1fU) << 6) | (a & 0x3fU);
        } else if ((start & 0xf0) == 0xe0 && i + 1 < text.size()) {
            const auto a = static_cast<std::uint8_t>(text[i++]);
            const auto b = static_cast<std::uint8_t>(text[i++]);
            output[index++] = ((start & 0xfU) << 12) | ((a & 0x3fU) << 6) | (b & 0x3fU);
        }
    }
}

PanelText text_line(const PanelAssets& assets, std::string_view text, int top, int font_size, int tracking_percent) {
    PanelText line;
    line.top = top;
    std::array<std::uint32_t, 26> chars{};
    decode_text(text, chars);
    line.count = static_cast<std::size_t>(std::find(chars.begin(), chars.end(), 0U) - chars.begin());
    if (!line.count) return line;
    line.height = font_size;
    const int tracking = (line.height * tracking_percent + 50) / 100;
    int x = 0, left = kPanelRows, right = 0;
    for (std::size_t i = 0; i < line.count; ++i) {
        auto& glyph = line.glyphs[i];
        glyph.source = assets.glyph(chars[i]);
        glyph.width = (glyph.source.width * line.height + 32) / kGlyphSide;
        const auto advance = (glyph.source.advance * line.height + 32) / kGlyphSide;
        glyph.left = x + (advance - glyph.width) / 2;
        if (glyph.width > 0) {
            left = std::min(left, glyph.left);
            right = std::max(right, glyph.left + glyph.width);
        }
        x += advance + tracking;
    }
    const int shift = std::max(0, (kPanelRows - right + left) / 2) - left;
    for (std::size_t i = 0; i < line.count; ++i) line.glyphs[i].left += shift;
    return line;
}

using TextColumn = std::array<bool, kMaxFontPixels>;
bool text_column(const PanelText& line, int x, TextColumn& column) {
    for (std::size_t i = 0; i < line.count; ++i) {
        const auto& glyph = line.glyphs[i];
        const int dx = x - glyph.left;
        if (dx < 0 || dx >= glyph.width || !glyph.source.bitmap) continue;
        const int sx = dx * glyph.source.width / glyph.width;
        for (int y = 0; y < line.height; ++y) {
            const int sy = y * kGlyphSide / line.height;
            const auto mask = 0x80U >> (sx % 8);
            column[static_cast<std::size_t>(y)] = (glyph.source.bitmap[sy * (kGlyphSide / 8) + sx / 8] & mask) != 0;
        }
        return true;
    }
    return false;
}

enum class Outline { None, Light, Clock };

void draw_text(const PanelText& line, PanelRow& pixels, int x,
               std::uint8_t fill, std::uint8_t ink_rim, Outline outline) {
    TextColumn center{}, left{}, right{};
    bool any = text_column(line, x, center);
    if (outline != Outline::None) {
        any |= text_column(line, x - 1, left);
        any |= text_column(line, x + 1, right);
    }
    if (!any) return;
    const auto get = [&](const TextColumn& col, int y) {
        return y >= 0 && y < line.height && col[static_cast<std::size_t>(y)];
    };
    for (int y = -1; y <= line.height + (outline == Outline::Clock); ++y) {
        const auto pos = static_cast<std::size_t>(kPanelWidth - 1 - line.top - y);
        if (get(center, y)) {
            pixels[pos] = fill;
        } else if (outline != Outline::None &&
                   (get(left, y) || get(right, y) || get(center, y - 1) || get(center, y + 1) ||
                    (outline == Outline::Clock &&
                     (get(left, y - 1) || get(left, y + 1) || get(right, y - 1) ||
                      get(right, y + 1) || get(center, y - 2))))) {
            pixels[pos] = ink_rim;
        }
    }
}

struct Slot {
    int x_percent = 0;
    int drop = 0;
    bool flip = false;
};

using Slots = std::array<Slot, 5>;
constexpr std::array<Slots, 3> kLarge{{
    {{{50, 2, false}}},
    {{{28, 5, false}, {72, 7, true}}},
    {{{42, 2, false}, {16, 4, false}, {79, 8, true}}}
}};
constexpr std::array<Slots, 4> kMedium{{
    {{{50, 5, false}}},
    {{{32, 5, false}, {68, 10, true}}},
    {{{50, 5, false}, {20, 12, false}, {80, 10, true}}},
    {{{35, 5, false}, {65, 11, true}, {13, 14, false}, {87, 9, true}}}
}};
constexpr std::array<Slots, 5> kSmall{{
    {{{50, 2, false}}},
    {{{35, 5, false}, {65, 7, true}}},
    {{{50, 2, false}, {24, 10, false}, {76, 9, true}}},
    {{{38, 4, false}, {62, 8, true}, {15, 12, false}, {85, 12, true}}},
    {{{50, 2, false}, {30, 10, false}, {70, 8, true}, {11, 14, false}, {89, 12, true}}}
}};
}  // namespace

PanelSky panel_sky(bool valid_time, int minute, const SunTimes& sun) {
    if (!valid_time || sun.polar_night) return PanelSky::Night;
    if (sun.polar_day) return PanelSky::Day;
    const int rise = sun.available ? sun.sunrise_minute : kDefaultSunriseMinute;
    const int set = sun.available ? sun.sunset_minute : kDefaultSunsetMinute;
    const int span = (set - rise + 1440) % 1440;
    const int relative = (minute - rise + 1440) % 1440;
    if (span == 0) return PanelSky::Night;
    if (relative < span) {
        if (relative < std::min(kDefaultDawnDuskMinutes, (span + 1) / 2)) return PanelSky::Sunrise;
        return span - relative <= kDefaultDawnDuskMinutes ? PanelSky::Sunset : PanelSky::Day;
    }
    const int night_span = 1440 - span;
    if (relative - span < std::min(kDefaultDawnDuskMinutes, (night_span + 1) / 2)) return PanelSky::Dusk;
    return 1440 - relative <= kDefaultDawnDuskMinutes ? PanelSky::Dawn : PanelSky::Night;
}

PanelAssets::PanelAssets(const std::string& directory)
    : path(directory),
      backgrounds(open((path + "/backgrounds.bin").c_str(), O_RDONLY | O_CLOEXEC)),
      birds(open((path + "/birds.bin").c_str(), O_RDONLY | O_CLOEXEC)) {
    const int glyphs = open((path + "/glyphs.bin").c_str(), O_RDONLY | O_CLOEXEC);
    const auto glyph_size = length(glyphs);
    std::array<std::uint8_t, kSpeciesCount * 8> index{};
    const auto sprite_bytes = length(birds);
    const bool loaded = length(backgrounds) == static_cast<off_t>(kPanelSkyCount * kFrameBytes) &&
        load_asset(path + "/qr.bin", qr_template.data(), qr_template.size()) &&
        load_asset(path + "/bird_index.bin", index.data(), index.size()) &&
        load_asset(path + "/bird_light.bin", light_.data(), light_.size()) &&
        load_asset(path + "/ink.bin", ink_.data(), kPanelSkyCount * 3) &&
        glyph_size > 0 && glyph_size % static_cast<off_t>(kGlyphBytes) == 0 &&
        glyph_size <= static_cast<off_t>(glyphs_.size()) &&
        read_at(glyphs, glyphs_.data(), static_cast<std::size_t>(glyph_size), 0);
    if (glyphs >= 0) close(glyphs);
    if (!loaded || sprite_bytes <= 0) return;
    glyph_count_ = static_cast<unsigned>(glyph_size / static_cast<off_t>(kGlyphBytes));
    for (std::size_t i = 0; i < sprites.size(); ++i) {
        const auto* record = index.data() + i * 8;
        auto& sprite = sprites[i];
        sprite = {little(record, 4), static_cast<std::uint16_t>(little(record + 4, 2)),
                  static_cast<std::uint16_t>(little(record + 6, 2))};
        if (sprite.width == 0 || sprite.height == 0 || sprite.height > kMaxSpriteHeight ||
            std::uint64_t(sprite.offset) + std::uint64_t(sprite.width) * sprite.height >
                static_cast<std::uint64_t>(sprite_bytes)) return;
    }
    valid_ = true;
}

PanelAssets::~PanelAssets() {
    if (backgrounds >= 0) close(backgrounds);
    if (birds >= 0) close(birds);
}

PanelGlyph PanelAssets::glyph(std::uint32_t codepoint) const {
    for (unsigned i = 0; i < glyph_count_; ++i) {
        const auto* entry = glyphs_.data() + i * kGlyphBytes;
        const auto value = little(entry, 4);
        if (value == codepoint && entry[4] <= kGlyphSide && entry[5] <= kGlyphSide) {
            return {entry + 6, entry[4], entry[5]};
        }
        if (value > codepoint) break;
    }
    return {};
}

const std::array<std::uint8_t, 3>& PanelAssets::ink(PanelSky sky) const {
    return ink_[static_cast<std::size_t>(sky)];
}

std::uint8_t PanelAssets::light(PanelSky sky, SizeClass size, std::uint8_t recipe) const {
    if (recipe >= 64) return kTransparent;
    const auto band = static_cast<std::size_t>(sky) * 2 + (size == SizeClass::Large ? 1U : 0U);
    return light_[band * 64 + recipe];
}

bool PanelFrame::SpritePlacement::operator==(const SpritePlacement& other) const {
    return species == other.species && size == other.size && left == other.left && top == other.top &&
           width == other.width && height == other.height && flip == other.flip;
}

void PanelFrame::place_birds(const PanelAssets& assets, const Selection& birds) {
    std::size_t placed = 0;
    const auto add_group = [&](SizeClass size, const auto& layouts, int multi_width, int multi_height,
                               int solo_width, int solo_height) {
        std::array<SpeciesId, 5> ids{};
        std::size_t count = 0;
        for (std::size_t i = 0; i < birds.count && count < layouts.size(); ++i) {
            if (birds.birds[i].size == size && birds.birds[i].species < assets.sprites.size()) {
                ids[count++] = birds.birds[i].species;
            }
        }
        if (count == 0) return;
        const bool solo = birds.count == 1;
        for (std::size_t i = 0; i < count; ++i) {
            const auto id = ids[i];
            const auto& sprite = assets.sprites[id];
            const Slot slot = solo ? Slot{50, 0, false} : layouts[count - 1][i];
            const int max_width = solo ? solo_width : std::min(multi_width, int(sprite.width));
            const int max_height = solo ? solo_height : std::min(multi_height, int(sprite.height));
            const int width = std::max(1, std::min(max_width, max_height * sprite.width / sprite.height));
            const int height = std::max(1, width * sprite.height / sprite.width);
            slots_[placed++] = {id, size, slot.x_percent * kPanelRows / 100 - width / 2,
                                kPanelWidth + slot.drop - height, width, height, slot.flip};
        }
    };
    add_group(SizeClass::Large, kLarge, 163, 283, 202, 298);
    add_group(SizeClass::Medium, kMedium, 118, 146, 182, 221);
    add_group(SizeClass::Small, kSmall, 84, 74, 154, 154);
}

PanelFrame::PanelFrame(const PanelAssets& assets, const PanelSnapshot& view, const std::string& address,
                       const PanelFrame* previous) : view_(view) {
    full_ = !previous || previous->view_.bound != view_.bound ||
            (view_.bound && previous->view_.sky != view_.sky);
    if (!view_.bound) {
        if (address.size() != 17 || view_.code.back() != 0) {
            valid_ = false;
            return;
        }
        qr_ = assets.qr_template;
        valid_ = pairing_qr(qr_, "chirpcanvas://pair/v1?address=" + address + "&code=" + view_.code.data());
        date_ = text_line(assets, "设备 " + address.substr(12, 2) + address.substr(15, 2), 425, 29, 5);
        clock_ = text_line(assets, view_.code.data(), 475, 60, 9);
        sun_ = text_line(assets, "用APP扫码，或输入配对码", 548, 24, 5);
        return;
    }
    place_birds(assets, view_.birds);
    int blank_bottom = kPanelWidth;
    for (const auto& slot : slots_) {
        if (slot.species >= 0) blank_bottom = std::min(blank_bottom, slot.top);
    }
    constexpr int date_font = 34, date_height = 40, date_gap = 12;
    constexpr int clock_font = 66, clock_height = 69, relative_gap = 1;
    constexpr int sun_font = 32, sun_height = 38, sun_gap = 11;
    const bool show_date = view_.clock.valid;
    const bool show_sun = show_date && view_.sun.available;
    const int date_block = show_date ? date_height + date_gap : 0;
    const int block_height = date_block + 2 * clock_height + relative_gap +
                             (show_sun ? sun_gap + sun_height : 0);
    // Match the preview's 0.64 bias and one date-line lift in the sky above the birds.
    const int top = std::max(1, (blank_bottom - block_height) * 64 / 100 - (show_date ? date_height : 0));
    const int relative_top = top + date_block;
    const int clock_top = relative_top + clock_height + relative_gap;
    relative_ = text_line(assets, view_.clock.relative.data(), relative_top, clock_font, 5);
    clock_ = text_line(assets, view_.clock.precise.data(), clock_top, clock_font, 5);
    if (view_.clock.valid) {
        char date[64]{};
        std::snprintf(date, sizeof(date), "%d年%d月%d日", view_.civil.year, view_.civil.month, view_.civil.day);
        date_ = text_line(assets, date, top, date_font, 8);
    }
    if (show_sun) {
        char line[80]{};
        const auto rise = view_.sun.sunrise_minute;
        const auto set = view_.sun.sunset_minute;
        std::snprintf(line, sizeof(line), "日出 %02d:%02d · 日落 %02d:%02d", rise / 60, rise % 60, set / 60, set % 60);
        sun_ = text_line(assets, line, clock_top + clock_height + sun_gap, sun_font, 5);
    }
    if (!full_) {
        full_ = std::any_of(previous->slots_.begin(), previous->slots_.end(), [&](const auto& old) {
            return old.species >= 0 && std::find(slots_.begin(), slots_.end(), old) == slots_.end();
        });
    }
}

bool PanelFrame::row(const PanelAssets& assets, int scan_row, PanelRow& pixels) const {
    if (!view_.bound) {
        pixels.fill(kWhite);
        constexpr int top = 152;
        constexpr int left = (kPanelRows - kQrSize * kQrScale) / 2;
        if (scan_row >= left && scan_row < left + kQrSize * kQrScale) {
            const int qx = (scan_row - left) / kQrScale;
            for (int y = 0; y < kQrSize * kQrScale; ++y) {
                if (qr_[static_cast<std::size_t>(y / kQrScale * kQrSize + qx)] == 1) {
                    pixels[static_cast<std::size_t>(kPanelWidth - 1 - top - y)] = kBlack;
                }
            }
        }
        draw_text(date_, pixels, scan_row, kBlack, kBlack, Outline::None);
        draw_text(clock_, pixels, scan_row, kBlack, kBlack, Outline::None);
        draw_text(sun_, pixels, scan_row, kBlack, kBlack, Outline::None);
        return true;
    }
    const auto offset = static_cast<off_t>(view_.sky) * kFrameBytes + scan_row * kPanelWidth;
    if (!read_at(assets.backgrounds, pixels.data(), pixels.size(), offset)) return false;
    for (const auto& slot : slots_) {
        if (slot.species < 0) break;
        const int local_x = scan_row - slot.left;
        if (local_x < 0 || local_x >= slot.width) continue;
        const auto& source = assets.sprites[static_cast<std::size_t>(slot.species)];
        int sprite_x = local_x * source.width / slot.width;
        if (slot.flip) sprite_x = source.width - 1 - sprite_x;
        std::array<std::uint8_t, kMaxSpriteHeight> sprite{};
        const auto address = static_cast<off_t>(source.offset) + sprite_x * source.height;
        if (!read_at(assets.birds, sprite.data(), source.height, address)) return false;
        const int end = std::min(slot.height, kPanelWidth - slot.top);
        for (int y = 0; y < end; ++y) {
            const auto sy = static_cast<std::size_t>(y * source.height / slot.height);
            const auto recipe = assets.light(view_.sky, slot.size, sprite[sy]);
            if (recipe != kTransparent) pixels[static_cast<std::size_t>(kPanelWidth - 1 - slot.top - y)] = recipe;
        }
    }
    const auto& ink = assets.ink(view_.sky);
    draw_text(date_, pixels, scan_row, ink[1], ink[2], Outline::Light);
    draw_text(relative_, pixels, scan_row, ink[0], ink[2], Outline::Clock);
    draw_text(clock_, pixels, scan_row, ink[0], ink[2], Outline::Clock);
    draw_text(sun_, pixels, scan_row, ink[1], ink[2], Outline::Light);
    return true;
}
}  // namespace chirp
