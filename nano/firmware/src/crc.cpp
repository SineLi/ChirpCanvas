#include "chirp/crc.hpp"

namespace chirp {
std::uint16_t crc16_ccitt(const std::uint8_t* bytes, std::size_t length,
                          std::uint16_t init) noexcept {
    std::uint16_t crc = init;
    for (std::size_t i = 0; i < length; ++i) {
        crc ^= static_cast<std::uint16_t>(bytes[i]) << 8;
        for (int bit = 0; bit < 8; ++bit) {
            crc = (crc & 0x8000) ? static_cast<std::uint16_t>((crc << 1) ^ 0x1021)
                                 : static_cast<std::uint16_t>(crc << 1);
        }
    }
    return crc;
}
}  // namespace chirp
