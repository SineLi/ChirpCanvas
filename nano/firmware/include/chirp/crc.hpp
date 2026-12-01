#pragma once
#include <cstddef>
#include <cstdint>

namespace chirp {
// CRC-16/CCITT-FALSE (poly 0x1021, init 0xFFFF, no reflection). Used both for
// persisted records and the UART transport framing; one primitive everywhere.
std::uint16_t crc16_ccitt(const std::uint8_t* bytes, std::size_t length,
                          std::uint16_t init = 0xFFFF) noexcept;
}  // namespace chirp
