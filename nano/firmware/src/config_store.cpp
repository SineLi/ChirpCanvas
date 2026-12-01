#include "chirp/config_store.hpp"
#include "chirp/crc.hpp"

namespace chirp {
ConfigReadStatus MemoryConfigStore::read_record(std::uint8_t id, std::uint8_t* out,
                                                std::size_t capacity, std::size_t& size) {
    if (fail_next_read) {
        fail_next_read = false;
        return ConfigReadStatus::Unavailable;
    }
    const auto it = records_.find(id);
    if (it == records_.end()) return ConfigReadStatus::Missing;
    if (it->second.size() > capacity) return ConfigReadStatus::Unavailable;
    for (std::size_t i = 0; i < it->second.size(); ++i) out[i] = it->second[i];
    size = it->second.size();
    return ConfigReadStatus::Found;
}

bool MemoryConfigStore::write(std::uint8_t id, const std::uint8_t* bytes, std::size_t size) {
    if (fail_next_write) {
        fail_next_write = false;
        return false;
    }
    if (size > kMaxRecordBytes) return false;
    records_[id].assign(bytes, bytes + size);
    return true;
}

bool MemoryConfigStore::remove(std::uint8_t id) { return records_.erase(id) != 0; }

std::size_t encode_record(const std::uint8_t* payload, std::size_t size,
                          std::uint8_t* out, std::size_t capacity) noexcept {
    // kMaxRecordBytes bounds the TOTAL record (payload + trailer), matching
    // the storage port's write cap (review P3-3).
    if (size + kConfigRecordOverhead > kMaxRecordBytes ||
        capacity < size + kConfigRecordOverhead) {
        return 0;
    }
    for (std::size_t i = 0; i < size; ++i) out[i] = payload[i];
    const std::uint16_t crc = crc16_ccitt(payload, size);
    out[size] = static_cast<std::uint8_t>(crc >> 8);
    out[size + 1] = static_cast<std::uint8_t>(crc & 0xFF);
    return size + kConfigRecordOverhead;
}

bool decode_record(const std::uint8_t* bytes, std::size_t total, std::uint8_t* out,
                   std::size_t capacity, std::size_t& size) noexcept {
    if (total < kConfigRecordOverhead) return false;
    size = total - kConfigRecordOverhead;
    if (size > kMaxRecordBytes || size > capacity) return false;
    const std::uint16_t stored =
        static_cast<std::uint16_t>((static_cast<std::uint16_t>(bytes[size]) << 8) | bytes[size + 1]);
    if (crc16_ccitt(bytes, size) != stored) return false;
    for (std::size_t i = 0; i < size; ++i) out[i] = bytes[i];
    return true;
}

void put_u16(std::uint8_t* out, std::uint16_t value) noexcept {
    out[0] = static_cast<std::uint8_t>(value);
    out[1] = static_cast<std::uint8_t>(value >> 8);
}

void put_u32(std::uint8_t* out, std::uint32_t value) noexcept {
    for (int i = 0; i < 4; ++i) out[i] = static_cast<std::uint8_t>(value >> (i * 8));
}

void put_u64(std::uint8_t* out, std::uint64_t value) noexcept {
    for (int i = 0; i < 8; ++i) out[i] = static_cast<std::uint8_t>(value >> (i * 8));
}

std::uint16_t get_u16(const std::uint8_t* in) noexcept {
    return static_cast<std::uint16_t>(in[0]) | (static_cast<std::uint16_t>(in[1]) << 8);
}

std::uint32_t get_u32(const std::uint8_t* in) noexcept {
    std::uint32_t value = 0;
    for (int i = 3; i >= 0; --i) value = (value << 8) | in[i];
    return value;
}

std::uint64_t get_u64(const std::uint8_t* in) noexcept {
    std::uint64_t value = 0;
    for (int i = 7; i >= 0; --i) value = (value << 8) | in[i];
    return value;
}
}  // namespace chirp
