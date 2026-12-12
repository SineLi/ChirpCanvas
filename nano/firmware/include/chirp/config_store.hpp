#pragma once
#include <array>
#include <cstddef>
#include <cstdint>
#include <map>
#include <vector>

namespace chirp {
// Bounded config-record storage port. The board maps this onto its NAND
// partition (layout pending BSP); hosts use MemoryConfigStore with injected
// failures. Records are small (< kMaxRecordBytes) key/value blobs.
constexpr std::size_t kMaxRecordBytes = 512;
constexpr std::size_t kConfigRecordOverhead = 2;  // big-endian CRC16 trailer

// Config record ids. This list defines the persistence boundary relied on by
// factory reset (RST-01): kBinding + kLogState are *cleared*; everything else
// is preserved. Keep ids stable once the protocol freezes.
enum ConfigRecord : std::uint8_t {
    kRecLocation = 1,
    kRecTimezone = 2,
    kRecPlan = 3,
    kRecBinding = 4,
    kRecLogState = 5,  // log generation + last event_seq checkpoint
    kRecResetState = 6,
    kRecFrameIdentity = 7,
};

enum class ConfigReadStatus { Found, Missing, Unavailable };

class ConfigStore {
public:
    virtual ~ConfigStore() = default;
    // Missing means the record is known to be absent. Report I/O failure or
    // an undersized buffer as Unavailable so callers can fail closed.
    virtual ConfigReadStatus read_record(std::uint8_t id, std::uint8_t* out, std::size_t capacity,
                                         std::size_t& size) = 0;
    bool read(std::uint8_t id, std::uint8_t* out, std::size_t capacity, std::size_t& size) {
        return read_record(id, out, capacity, size) == ConfigReadStatus::Found;
    }
    // Return true after a durable, atomic commit. A definite failure leaves
    // the previous value intact. If durability is uncertain, report reads as
    // Unavailable until the backing store can recover its state.
    virtual bool write(std::uint8_t id, const std::uint8_t* bytes, std::size_t size) = 0;
    virtual bool remove(std::uint8_t id) = 0;
};

// Host/test implementation. `fail_next_write` simulates a power loss right at
// the write: write() returns false and leaves the previous value intact, so
// services can prove they keep the last valid state.
class MemoryConfigStore final : public ConfigStore {
public:
    ConfigReadStatus read_record(std::uint8_t id, std::uint8_t* out, std::size_t capacity,
                                 std::size_t& size) override;
    bool write(std::uint8_t id, const std::uint8_t* bytes, std::size_t size) override;
    bool remove(std::uint8_t id) override;

    bool fail_next_read = false;
    bool fail_next_write = false;

private:
    std::map<std::uint8_t, std::vector<std::uint8_t>> records_;
};

// Frame layout: payload bytes followed by a big-endian CRC16 over the payload.
// Returns total bytes written to out (payload + CRC16), or 0 when they would
// exceed capacity.
std::size_t encode_record(const std::uint8_t* payload, std::size_t size,
                          std::uint8_t* out, std::size_t capacity) noexcept;
// Validates CRC and strips the trailer; false on any mismatch. `size` receives
// the payload length.
bool decode_record(const std::uint8_t* bytes, std::size_t total, std::uint8_t* out,
                   std::size_t capacity, std::size_t& size) noexcept;

// Fixed-width little-endian field codecs (portable across host and armhf).
void put_u16(std::uint8_t* out, std::uint16_t value) noexcept;
void put_u32(std::uint8_t* out, std::uint32_t value) noexcept;
void put_u64(std::uint8_t* out, std::uint64_t value) noexcept;
std::uint16_t get_u16(const std::uint8_t* in) noexcept;
std::uint32_t get_u32(const std::uint8_t* in) noexcept;
std::uint64_t get_u64(const std::uint8_t* in) noexcept;
}  // namespace chirp
