#include "chirp/binding.hpp"

#include <cstring>
#if defined(_WIN32)
#include <random>
#else
#include <fstream>
#endif

namespace chirp {
namespace {
constexpr std::uint8_t kVersion = 1;
// payload: version u8 | bound u8 | owner 16 B.
constexpr std::size_t kPayloadBytes = 18;

bool is_valid_owner(const OwnerId& owner) noexcept {
    std::uint8_t aggregate = 0;
    for (const auto byte : owner) aggregate |= byte;
    return aggregate != 0;  // all-zero identity is never acceptable
}
}  // namespace

std::optional<FrameIdentity> BindingService::load_frame_identity() {
    FrameIdentity identity{};
    std::array<std::uint8_t, kMaxRecordBytes> record{};
    std::size_t size = 0;
    const auto status = store_.read_record(kRecFrameIdentity, record.data(), record.size(), size);
    if (status == ConfigReadStatus::Found) {
        std::size_t decoded_size = 0;
        if (!decode_record(record.data(), size, identity.data(), identity.size(), decoded_size) ||
            decoded_size != identity.size() || identity == FrameIdentity{}) return std::nullopt;
        return identity;
    }
    // Only an absent record permits creation. Never rotate an unreadable identity.
    if (status != ConfigReadStatus::Missing) return std::nullopt;
#if defined(_WIN32)
    try {
        std::random_device entropy;
        for (auto& byte : identity) byte = static_cast<std::uint8_t>(entropy());
    } catch (...) {
        return std::nullopt;
    }
#else
    std::ifstream entropy("/dev/urandom", std::ios::binary);
    if (!entropy.read(reinterpret_cast<char*>(identity.data()), identity.size())) return std::nullopt;
#endif
    if (identity == FrameIdentity{}) return std::nullopt;
    size = encode_record(identity.data(), identity.size(), record.data(), record.size());
    if (!size || !store_.write(kRecFrameIdentity, record.data(), size)) return std::nullopt;
    return identity;
}

std::optional<BindingService::Stored> BindingService::read() const {
    Stored value;
    std::uint8_t raw[kMaxRecordBytes];
    std::size_t total = 0;
    const auto status = store_.read_record(kRecBinding, raw, sizeof(raw), total);
    if (status == ConfigReadStatus::Missing) return value;
    if (status != ConfigReadStatus::Found) return std::nullopt;
    std::uint8_t decoded[kMaxRecordBytes];
    std::size_t size = 0;
    if (!decode_record(raw, total, decoded, sizeof(decoded), size) || size != kPayloadBytes ||
        decoded[0] != kVersion || decoded[1] > 1) {
        return std::nullopt;  // A storage error must never open pairing.
    }
    value.bound = decoded[1] != 0;
    std::memcpy(value.id.data(), decoded + 2, kOwnerBytes);
    if (value.bound && !is_valid_owner(value.id)) return std::nullopt;
    return value;
}

bool BindingService::write(const Stored& value) {
    std::uint8_t payload[kPayloadBytes] = {kVersion, value.bound ? std::uint8_t{1} : std::uint8_t{0}};
    std::memcpy(payload + 2, value.id.data(), kOwnerBytes);
    std::uint8_t raw[kMaxRecordBytes];
    const std::size_t total = encode_record(payload, kPayloadBytes, raw, sizeof(raw));
    return total != 0 && store_.write(kRecBinding, raw, total);
}

BindResult BindingService::bind(const OwnerId& owner) {
    if (!is_valid_owner(owner)) return BindResult::InvalidOwner;
    const auto current = read();
    if (!current) return BindResult::PersistenceFailed;
    if (current->bound) {
        return current->id == owner ? BindResult::Ok : BindResult::AlreadyBound;
    }
    Stored fresh;
    fresh.bound = true;
    fresh.id = owner;
    return write(fresh) ? BindResult::Ok : BindResult::PersistenceFailed;
}

AuthResult BindingService::authorize(const OwnerId& owner) const {
    const auto current = read();
    if (!current) return AuthResult::StorageUnavailable;
    if (!current->bound) return AuthResult::Unbound;
    return current->id == owner ? AuthResult::OwnerOk : AuthResult::NotOwner;
}

bool BindingService::clear_for_factory_reset() {
    Stored blank;
    return write(blank);
}
}  // namespace chirp
