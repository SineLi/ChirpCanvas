#include "panel_frame.hpp"
#include "panel_calendar.hpp"

#include <algorithm>
#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <random>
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
constexpr SpeciesId kParrotbillAlias = 205;
constexpr std::array<std::uint8_t, 8> kFieldSpriteHeader{'C', 'H', 'I', 'R', 'P', 'B', 2, 0};

// Perceived brightness of the first-board calibrated palette (BT.709 weights).
// Unused recipe IDs are zero. Recipe 9 supplies a muted blue-gray highlight.
constexpr std::uint8_t kBirdHighlight = 9;
constexpr std::array<int, 64> kRecipeBrightness{
    0, 0, 0, 0, 1, 0, 35, 72,
    123, 173, 214, 255, 255, 0, 255, 255,
    30, 57, 73, 80, 101, 0, 145, 175,
    0, 0, 0, 0, 0, 0, 0, 0,
    36, 41, 42, 43, 61, 0, 85, 108,
    9, 49, 47, 54, 68, 0, 118, 148,
    82, 120, 130, 139, 155, 0, 181, 197,
    80, 183, 215, 236, 237, 0, 238, 237,
};

// First-board palette remap for reflective viewing. Lift shadow recipes
// while keeping the bright recipes and the hue of the dominant shadows.
constexpr std::array<std::uint8_t, 64> kSoftBirdRecipe{
     6,  6,  6,  6,  6,  5, 41,  7,
     8,  9, 10, 11, 12, 13, 14, 15,
    17, 18, 19, 20, 20, 21, 22, 23,
    24, 25, 26, 27, 28, 29, 30, 31,
    36, 36, 36, 36, 38, 37, 38, 39,
    42, 44, 44, 44, 56, 45, 46, 47,
    48, 49, 51, 51, 52, 53, 54, 55,
    56, 57, 58, 59, 60, 61, 62, 63,
};

constexpr int kMaxBirdOutline = 4;
constexpr std::array<std::array<int, 2>, 40> kBirdEdgeNeighbors{{
    {{0, -1}}, {{0, 1}}, {{-1, 0}}, {{1, 0}},
    {{-1, -1}}, {{1, -1}}, {{-1, 1}}, {{1, 1}},
    {{0, -2}}, {{0, 2}}, {{-2, 0}}, {{2, 0}},
    {{0, -3}}, {{0, 3}}, {{-3, 0}}, {{3, 0}},
    {{-1, -2}}, {{1, -2}}, {{-1, 2}}, {{1, 2}},
    {{-2, -1}}, {{2, -1}}, {{-2, 1}}, {{2, 1}},
    {{0, -4}}, {{0, 4}}, {{-4, 0}}, {{4, 0}},
    {{-1, -3}}, {{1, -3}}, {{-1, 3}}, {{1, 3}},
    {{-2, -2}}, {{2, -2}}, {{-2, 2}}, {{2, 2}},
    {{-3, -1}}, {{3, -1}}, {{-3, 1}}, {{3, 1}},
}};

std::uint8_t bird_edge_color(std::uint8_t front, std::uint8_t back,
                             std::uint8_t shadow, std::uint8_t highlight) {
    const auto valid = [](std::uint8_t id) { return id < kRecipeBrightness.size(); };
    if (!valid(front) || !valid(back) || !valid(shadow) || !valid(highlight)) return back;
    const auto contrast = [&](std::uint8_t ink) {
        const auto luma = kRecipeBrightness[ink];
        return std::min(std::abs(luma - kRecipeBrightness[front]), std::abs(luma - kRecipeBrightness[back]));
    };
    return contrast(highlight) > contrast(shadow) ? highlight : shadow;
}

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
    int x_percent;
    int drop;
};

// Slots are ordered by fill priority and keep the same coordinates at any bird count.
constexpr std::array<Slot, kBirdGridCapacity[static_cast<unsigned>(SizeClass::Large)]> kLarge{{{50, 2}, {16, 4}, {79, 8}}};
constexpr std::array<Slot, kBirdGridCapacity[static_cast<unsigned>(SizeClass::Medium)]> kMedium{{{35, 5}, {65, 11}, {13, 14}, {87, 9}}};
constexpr std::array<Slot, kBirdGridCapacity[static_cast<unsigned>(SizeClass::Small)]> kSmall{{{50, 2}, {30, 10}, {70, 8}, {11, 14}, {89, 12}}};
}  // namespace

void apply_field_bird_assets(std::array<AssetInfo, kSpeciesCount>& catalog, bool matching_pack) {
    catalog[52] = {matching_pack, SizeClass::Medium};
    catalog[54] = {matching_pack, SizeClass::Small};
    catalog[186] = {matching_pack, SizeClass::Medium};
    catalog[191] = {matching_pack, SizeClass::Small};
    catalog[kParrotbillAlias] = {};
    catalog[221] = {matching_pack, SizeClass::Small};
}

PanelAssets::PanelAssets(const std::string& directory)
    : path(directory),
      backgrounds(open((path + "/backgrounds.bin").c_str(), O_RDONLY | O_CLOEXEC)),
      power_prompt(open((path + "/zero.bin").c_str(), O_RDONLY | O_CLOEXEC)),
      birds(open((path + "/birds.bin").c_str(), O_RDONLY | O_CLOEXEC)) {
    const int glyphs = open((path + "/glyphs.bin").c_str(), O_RDONLY | O_CLOEXEC);
    const auto glyph_size = length(glyphs);
    std::array<std::uint8_t, kSpeciesCount * 8> index{};
    const auto sprite_bytes = length(birds);
    const bool loaded = length(backgrounds) == static_cast<off_t>(kPanelSkyCount * kFrameBytes) &&
        length(power_prompt) == kFrameBytes / 2 &&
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
    std::array<std::uint8_t, kFieldSpriteHeader.size()> header{};
    field_bird_catalog_ = sprites.front().offset == header.size() &&
        read_at(birds, header.data(), header.size(), 0) && header == kFieldSpriteHeader;
    valid_ = true;
}

PanelAssets::~PanelAssets() {
    if (backgrounds >= 0) close(backgrounds);
    if (power_prompt >= 0) close(power_prompt);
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

void PanelFrame::place_birds(const PanelAssets& assets, const PanelSnapshot& view,
                             const PanelFrame* previous, std::uint32_t shuffle_seed) {
    auto first = slots_.begin();
    const auto candidates_end = view.birds.birds.begin() + static_cast<std::ptrdiff_t>(view.birds.count);
    std::minstd_rand shuffle(shuffle_seed);

    const auto add_group = [&](SizeClass size, const auto& grid, int max_width, int max_height) {
        const auto end = first + static_cast<std::ptrdiff_t>(grid.size());
        bool rotate = false;
        if (previous) {
            const auto old_first = previous->slots_.begin() + (first - slots_.begin());
            const auto old_end = old_first + (end - first);
            rotate = full_ && std::all_of(old_first, old_end, [](const auto& slot) { return slot.species >= 0; });
            if (!rotate) std::copy(old_first, old_end, first);
        }

        if (view.allow_bird_additions || full_) {
            std::array<const SceneBird*, kMaxPerSize> newest{};
            auto newest_end = newest.begin();
            for (auto bird = view.birds.birds.begin(); bird != candidates_end; ++bird) {
                if (bird->size != size || bird->species >= assets.sprites.size() ||
                    (assets.field_bird_catalog() && bird->species == kParrotbillAlias) ||
                    std::any_of(first, end, [&](const auto& slot) { return slot.species == bird->species; }) ||
                    std::any_of(newest.begin(), newest_end, [&](const auto* chosen) {
                        return chosen->species == bird->species;
                    })) continue;
                *newest_end++ = &*bird;
                if (newest_end - newest.begin() == end - first) break;
            }
            if (rotate) std::shuffle(newest.begin(), newest_end, shuffle);

            auto next = newest.begin();
            for (auto free = first; free != end && next != newest_end; ++free) {
                if (free->species >= 0) continue;
                const auto& bird = **next;
                ++next;
                const auto& slot = grid[static_cast<std::size_t>(free - first)];
                const auto& sprite = assets.sprites[bird.species];
                const int width = std::max(1, std::min({max_width, int(sprite.width),
                                                       max_height * sprite.width / sprite.height}));
                const int height = std::max(1, width * sprite.height / sprite.width);
                const auto seed = static_cast<std::uint32_t>(bird.last_seen_ms) ^ bird.species ^
                                  (rotate ? shuffle_seed : 0U);
                std::minstd_rand direction(seed);
                const bool flip = slot.x_percent > 50 || (slot.x_percent == 50 && (direction() & 1U) != 0);
                *free = {bird.species, size, slot.x_percent * kPanelRows / 100 - width / 2,
                         kPanelWidth + slot.drop - height, width, height, flip};
            }
        }
        first = end;
    };
    add_group(SizeClass::Large, kLarge, 163, 283);
    add_group(SizeClass::Medium, kMedium, 118, 146);
    add_group(SizeClass::Small, kSmall, 84, 74);

    // Report the physical selection in slot order, including birds that aged out of the latest candidates.
    for (const auto& slot : slots_) {
        if (slot.species < 0) continue;
        const auto matches = [&](const SceneBird& bird) {
            return bird.species == slot.species && bird.size == slot.size;
        };
        const auto latest = std::find_if(view.birds.birds.begin(), candidates_end, matches);
        if (latest != candidates_end) {
            view_.birds.birds[view_.birds.count++] = *latest;
        } else if (previous) {
            const auto old_end = previous->view_.birds.birds.begin() +
                                 static_cast<std::ptrdiff_t>(previous->view_.birds.count);
            const auto old = std::find_if(previous->view_.birds.birds.begin(), old_end, matches);
            if (old != old_end) view_.birds.birds[view_.birds.count++] = *old;
        }
    }
}

PanelFrame::PanelFrame(const PanelAssets& assets, const PanelSnapshot& view, const std::string& address,
                       const PanelFrame* previous, bool force_full, std::uint32_t shuffle_seed) : view_(view) {
    const bool normal_view = view_.bound && !view_.show_power_prompt;
    full_ = force_full || !previous || previous->view_.show_power_prompt != view_.show_power_prompt ||
            (!view_.show_power_prompt && previous->view_.bound != view_.bound) ||
            (normal_view && (view_.rotate_full_bird_grids || previous->view_.sky != view_.sky));
    view_.birds = {};
    if (view_.show_power_prompt) return;
    if (!view_.bound) {
        if (address.size() != 17 || view_.code.back() != 0) {
            valid_ = false;
            return;
        }
        qr_ = assets.qr_template;
        valid_ = pairing_qr(qr_, "chirpcanvas://pair/v1?address=" + address + "&code=" + view_.code.data());
        date_ = text_line(assets, view_.device_name, 425, 34, 3);
        clock_ = text_line(assets, view_.code.data(), 475, 60, 9);
        sun_ = text_line(assets, "用APP扫码，或输入配对码", 548, 24, 5);
        return;
    }
    place_birds(assets, view, previous, shuffle_seed);
    constexpr int date_font = 34, date_height = 40, date_gap = 12, date_tracking = 5;
    constexpr int clock_font = 66, clock_height = 69, relative_gap = 1;
    constexpr int sun_font = 32, sun_gap = 11;
    // Fixed rows keep a bird-only update out of the entire text region.
    constexpr int top = kPanelWidth * 14 / 100;
    constexpr int relative_top = top + date_height + date_gap;
    constexpr int clock_top = relative_top + clock_height + relative_gap;
    relative_ = text_line(assets, view_.clock.relative.data(), relative_top, clock_font, 5);
    clock_ = text_line(assets, view_.clock.precise.data(), clock_top, clock_font, 5);
    if (view_.clock.valid) {
        date_ = text_line(assets, panel_date_text(view_.civil), top, date_font, date_tracking);
        if (std::any_of(date_.glyphs.begin(), date_.glyphs.begin() + date_.count,
                        [](const auto& glyph) { return !glyph.source.bitmap; })) {
            date_ = text_line(assets, panel_date_text(view_.civil, false), top, date_font, date_tracking);
        }
    }
    if (view_.clock.valid && view_.sun.available) {
        char line[80]{};
        const auto rise = view_.sun.sunrise_minute;
        const auto set = view_.sun.sunset_minute;
        std::snprintf(line, sizeof(line), "日出 %02d:%02d · 日落 %02d:%02d", rise / 60, rise % 60, set / 60, set % 60);
        sun_ = text_line(assets, line, clock_top + clock_height + sun_gap, sun_font, 5);
    }
}

bool PanelFrame::draw_birds(const PanelAssets& assets, int scan_row, PanelRow& pixels) const {
    using SpriteColumn = std::array<std::uint8_t, kMaxSpriteHeight>;
    const int width = std::min(kMaxBirdOutline, int(view_.bird_outline_px));
    PanelRow depth;
    if (width > 0) depth.fill(kTransparent);
    const auto shadow = assets.ink(view_.sky)[2];

    for (const auto& slot : slots_) {
        if (slot.species < 0 || slot.top >= kPanelWidth) continue;
        const auto layer = static_cast<std::uint8_t>(slot.size);
        const int local_x = scan_row - slot.left;
        const int bottom = std::min(kPanelWidth, slot.top + slot.height);
        int radius = slot.size == SizeClass::Large ? 0 : width;
        if (local_x < -radius || local_x >= slot.width + radius) continue;
        const auto has_rear_bird = [&](std::uint8_t behind) {
            return behind != kTransparent && behind > layer;
        };
        if (radius > 0) {
            const int first = std::max(0, slot.top - radius);
            const int last = std::min(kPanelWidth, bottom + radius);
            if (std::none_of(depth.begin() + kPanelWidth - last,
                             depth.begin() + kPanelWidth - first, has_rear_bird)) {
                radius = 0;
            }
        }
        if (radius == 0 && (local_x < 0 || local_x >= slot.width)) continue;

        const auto& sprite = assets.sprites[static_cast<std::size_t>(slot.species)];
        const auto load_column = [&](int x, SpriteColumn& column) {
            if (x < 0 || x >= slot.width || slot.left + x < 0 || slot.left + x >= kPanelRows) {
                column.fill(kTransparent);
                return true;
            }
            int sx = x * sprite.width / slot.width;
            if (slot.flip) sx = sprite.width - 1 - sx;
            const auto offset = static_cast<off_t>(sprite.offset) + sx * sprite.height;
            return read_at(assets.birds, column.data(), sprite.height, offset);
        };

        std::array<SpriteColumn, 2 * kMaxBirdOutline + 1> columns;
        for (int dx = -radius; dx <= radius; ++dx) {
            if (!load_column(local_x + dx, columns[static_cast<std::size_t>(dx + kMaxBirdOutline)])) return false;
        }
        const auto sample = [&](int dx, int y) {
            if (y < slot.top || y >= bottom) return kTransparent;
            const auto sy = static_cast<std::size_t>((y - slot.top) * sprite.height / slot.height);
            const auto recipe = assets.light(view_.sky, slot.size,
                columns[static_cast<std::size_t>(dx + kMaxBirdOutline)][sy]);
            return view_.bird_low_contrast && recipe < kSoftBirdRecipe.size() ? kSoftBirdRecipe[recipe] : recipe;
        };

        const auto highlight = assets.light(view_.sky, slot.size, kBirdHighlight);
        const auto edge_count = static_cast<std::size_t>(2 * radius * (radius + 1));
        for (int y = std::max(0, slot.top - radius); y < std::min(kPanelWidth, bottom + radius); ++y) {
            const auto pos = static_cast<std::size_t>(kPanelWidth - 1 - y);
            const auto front = sample(0, y);
            if (front != kTransparent) {
                pixels[pos] = front;
                if (width > 0) depth[pos] = layer;
            } else if (radius > 0 && has_rear_bird(depth[pos])) {
                // The nearest foreground pixel determines the outline color.
                for (std::size_t i = 0; i < edge_count; ++i) {
                    const auto& offset = kBirdEdgeNeighbors[i];
                    const auto near = sample(offset[0], y + offset[1]);
                    if (near != kTransparent) {
                        pixels[pos] = bird_edge_color(near, pixels[pos], shadow, highlight);
                        break;
                    }
                }
            }
        }
    }
    return true;
}

bool PanelFrame::row(const PanelAssets& assets, int scan_row, PanelRow& pixels) const {
    if (view_.show_power_prompt) {
        // The approved artwork uses the panel's native 4-bit black/white codes.
        std::array<std::uint8_t, kPanelWidth / 2> packed{};
        if (!read_at(assets.power_prompt, packed.data(), packed.size(), scan_row * kPanelWidth / 2)) return false;
        for (std::size_t x = 0; x < packed.size(); ++x) {
            pixels[2 * x] = packed[x] >> 4 ? kWhite : kBlack;
            pixels[2 * x + 1] = packed[x] & 0x0f ? kWhite : kBlack;
        }
        return true;
    }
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
    if (!draw_birds(assets, scan_row, pixels)) return false;
    const auto& ink = assets.ink(view_.sky);
    draw_text(date_, pixels, scan_row, ink[1], ink[2], Outline::Light);
    draw_text(relative_, pixels, scan_row, ink[0], ink[2], Outline::Clock);
    draw_text(clock_, pixels, scan_row, ink[0], ink[2], Outline::Clock);
    draw_text(sun_, pixels, scan_row, ink[1], ink[2], Outline::Light);
    return true;
}
}  // namespace chirp
