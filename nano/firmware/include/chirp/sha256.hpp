#pragma once
#include <array>
#include <cstddef>
#include <cstdint>

namespace chirp {
// Compact FIPS 180-4 SHA-256 for boot-time artifact validation (model, driver,
// asset manifest). Incremental so large files stream through a fixed buffer.
class Sha256 {
public:
    Sha256() noexcept { reset(); }
    void reset() noexcept;
    void update(const void* data, std::size_t bytes) noexcept;
    void finish(std::array<std::uint8_t, 32>& digest) noexcept;

private:
    void compress(const std::uint8_t block[64]) noexcept;
    std::array<std::uint32_t, 8> state_{};
    std::array<std::uint8_t, 64> block_{};
    std::uint64_t total_bits_ = 0;
    std::size_t buffered_ = 0;
};

// Streams a file and compares size + digest against a 64-char lowercase hex string.
// Returns false when the file cannot be opened, the size differs, or the hash differs.
bool file_sha256_matches(const char* path, std::uint64_t expected_bytes,
                         const char* expected_hex) noexcept;
// Size-only check for hosts that skip the slow hash pass.
bool file_size_matches(const char* path, std::uint64_t expected_bytes) noexcept;
// Renders 32 bytes as 64 lowercase hex characters plus NUL into a 65-byte buffer.
void hex_digest(const std::array<std::uint8_t, 32>& digest, char out[65]) noexcept;
}  // namespace chirp
