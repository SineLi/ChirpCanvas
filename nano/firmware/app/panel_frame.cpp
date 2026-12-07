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
constexpr int kSpriteWidth = 128;
constexpr int kSpriteHeight = 136;
constexpr auto kFrameBytes = kPanelRows * kPanelWidth;
constexpr auto kSpriteBytes = kSpriteWidth * kSpriteHeight;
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
        } else if ((start & 0xf0) == 0xe0 && i + 1 < text.size()) {
            const auto a = static_cast<std::uint8_t>(text[i++]);
            const auto b = static_cast<std::uint8_t>(text[i++]);
            output[index++] = ((start & 0xfU) << 12) | ((a & 0x3fU) << 6) | (b & 0x3fU);
        }
    }
}

template<std::size_t N>
void draw_text(const PanelAssets& assets, PanelRow& row, int x, int top,
               const std::array<std::uint32_t, N>& text, int cell, std::uint8_t color) {
    const auto size = static_cast<int>(std::find(text.begin(), text.end(), 0U) - text.begin());
    const int local_x = x - (kPanelRows - size * cell) / 2;
    if (local_x < 0 || local_x >= size * cell) return;
    const auto ch = text[static_cast<std::size_t>(local_x / cell)];
    const auto gx = static_cast<unsigned>(local_x % cell * 32 / cell);
    for (int y = 0; y < cell; ++y) {
        if (assets.glyph(ch, gx, static_cast<unsigned>(y * 32 / cell))) {
            row[static_cast<std::size_t>(kPanelWidth - 1 - top - y)] = color;
        }
    }
}
}  // namespace

PanelAssets::PanelAssets(const std::string& directory)
    : path(directory),
      backgrounds(open((path + "/backgrounds.bin").c_str(), O_RDONLY | O_CLOEXEC)),
      birds(open((path + "/birds.bin").c_str(), O_RDONLY | O_CLOEXEC)) {
    const int qr = open((path + "/qr.bin").c_str(), O_RDONLY | O_CLOEXEC);
    const int glyphs = open((path + "/glyphs.bin").c_str(), O_RDONLY | O_CLOEXEC);
    const auto glyph_size = length(glyphs);
    valid_ = length(backgrounds) == 4 * kFrameBytes &&
             length(birds) == static_cast<off_t>(kSpeciesCount * kSpriteBytes) &&
             length(qr) == static_cast<off_t>(qr_template.size()) &&
             read_at(qr, qr_template.data(), qr_template.size(), 0) &&
             glyph_size > 0 && glyph_size % kGlyphBytes == 0 &&
             glyph_size <= static_cast<off_t>(glyphs_.size()) &&
             read_at(glyphs, glyphs_.data(), static_cast<std::size_t>(glyph_size), 0);
    if (valid_) glyph_count_ = static_cast<unsigned>(glyph_size / kGlyphBytes);
    if (qr >= 0) close(qr);
    if (glyphs >= 0) close(glyphs);
}

PanelAssets::~PanelAssets() {
    if (backgrounds >= 0) close(backgrounds);
    if (birds >= 0) close(birds);
}

bool PanelAssets::glyph(std::uint32_t codepoint, unsigned x, unsigned y) const {
    for (unsigned i = 0; i < glyph_count_; ++i) {
        const auto* entry = glyphs_.data() + i * kGlyphBytes;
        const auto value = std::uint32_t(entry[0]) | (std::uint32_t(entry[1]) << 8)
                         | (std::uint32_t(entry[2]) << 16) | (std::uint32_t(entry[3]) << 24);
        if (value == codepoint) return (entry[4 + y * 4 + x / 8] & (0x80U >> (x % 8))) != 0;
        if (value > codepoint) break;
    }
    return false;
}

PanelFrame::PanelFrame(const PanelAssets& assets, const PanelSnapshot& view, const std::string& address,
                       const PanelFrame* previous) : view_(view) {
    slots_.fill(-1);
    full_ = !previous || previous->view_.bound != view_.bound ||
            (view_.bound && previous->view_.period != view_.period);
    if (!view_.bound) {
        if (address.size() != 17 || view_.code.back() != 0) {
            valid_ = false;
            return;
        }
        qr_ = assets.qr_template;
        valid_ = pairing_qr(qr_, "chirpcanvas://pair/v1?address=" + address + "&code=" + view_.code.data());
        decode_text("CHIRPCANVAS " + address.substr(address.size() - 2), clock_);
        decode_text(view_.code.data(), sun_);
        return;
    }
    decode_text(view_.clock.utf8.data(), clock_);
    if (view_.clock.valid && view_.sun.available) {
        char line[80]{};
        const auto rise = view_.sun.sunrise_minute;
        const auto set = view_.sun.sunset_minute;
        std::snprintf(line, sizeof(line), "日出 %02d:%02d  日落 %02d:%02d", rise / 60, rise % 60, set / 60, set % 60);
        decode_text(line, sun_);
    }
    if (!full_) {
        slots_ = previous->slots_;
        full_ = std::any_of(slots_.begin(), slots_.end(), [&](int id) {
            return id >= 0 && !view_.birds.contains(static_cast<SpeciesId>(id));
        });
        if (full_) slots_.fill(-1);
    }
    for (std::size_t i = 0; i < view_.birds.count; ++i) {
        const auto id = view_.birds.birds[i].species;
        if (std::find(slots_.begin(), slots_.end(), id) != slots_.end()) continue;
        const auto available = std::find(slots_.begin(), slots_.end(), -1);
        if (available == slots_.end()) break;
        *available = id;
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
        draw_text(assets, pixels, scan_row, 449, clock_, 24, kBlack);
        draw_text(assets, pixels, scan_row, 502, sun_, 64, kBlack);
        return true;
    }
    const auto offset = static_cast<off_t>(view_.period) * kFrameBytes + scan_row * kPanelWidth;
    if (!read_at(assets.backgrounds, pixels.data(), pixels.size(), offset)) return false;
    const auto ink = (view_.period == DayPeriod::Day || view_.period == DayPeriod::Dawn) ? kBlack : kWhite;
    const auto count = static_cast<int>(std::find(clock_.begin(), clock_.end(), 0U) - clock_.begin());
    draw_text(assets, pixels, scan_row, 130, clock_, 352 / std::max(5, count), ink);
    draw_text(assets, pixels, scan_row, 223, sun_, 18, ink);

    for (std::size_t i = 0; i < slots_.size(); ++i) {
        if (slots_[i] < 0) continue;
        const int local_x = scan_row - (24 + static_cast<int>(i % 3) * 152);
        if (local_x < 0 || local_x >= kSpriteWidth) continue;
        const int top = 276 + static_cast<int>(i / 3) * 147;
        std::array<std::uint8_t, kSpriteHeight> sprite{};
        const auto address = static_cast<off_t>(slots_[i]) * kSpriteBytes + local_x * kSpriteHeight;
        if (!read_at(assets.birds, sprite.data(), sprite.size(), address)) return false;
        for (int y = 0; y < kSpriteHeight; ++y) {
            const auto recipe = sprite[static_cast<std::size_t>(y)];
            if (recipe != kTransparent) pixels[static_cast<std::size_t>(kPanelWidth - 1 - top - y)] = recipe;
        }
    }
    return true;
}
}  // namespace chirp
