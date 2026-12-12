#pragma once
#include "chirp/config_store.hpp"

#include <array>
#include <cstddef>
#include <cstdint>
#include <optional>

namespace chirp {
// BIND-01..03: the frame holds exactly one owner. Ordinary disconnects,
// link timeouts and reboots never clear it; only factory reset does. The
// owner identity is the draft pairing credential — its final wire format
// (QR fields, module-side keys) stays tentative until the E104-BT5005A
// arrives and the protocol freezes.
constexpr std::size_t kOwnerBytes = 16;

using OwnerId = std::array<std::uint8_t, kOwnerBytes>;
using FrameIdentity = std::array<std::uint8_t, 16>;

enum class BindResult : std::uint8_t {
    Ok = 0,             // bound now (or idempotent re-bind by the same owner)
    AlreadyBound,       // another client owns the frame; nothing changed
    InvalidOwner,       // all-zero or otherwise rejected identity
    PersistenceFailed,  // binding storage could not be read or written
};

enum class AuthResult : std::uint8_t {
    OwnerOk = 0,   // authorized session
    NotOwner,      // distinct, diagnosable authorization failure
    Unbound,       // frame has no owner yet (pre-pairing)
    StorageUnavailable,
};

class BindingService {
public:
    explicit BindingService(ConfigStore& store) : store_(store) {}

    // Public discovery identifier. Survives owner resets and cannot authorize a session.
    std::optional<FrameIdentity> load_frame_identity();

    // First bind persists the owner; repeated requests from the same owner
    // are idempotent successes; any other client is refused without touching
    // the stored binding (BIND-02/03: competing pairs resolve to one winner).
    BindResult bind(const OwnerId& owner);
    // Distinct results so the app can show 连接异常 vs 未配对.
    AuthResult authorize(const OwnerId& owner) const;
    // Draft hook for module-side credentials; the real E104 module keeps its
    // own pairing key which factory reset must also clear (confirmed on HW).
    bool bound() const { return read().value_or(Stored{}).bound; }
    OwnerId owner() const { return read().value_or(Stored{}).id; }
    // Only the factory-reset path may clear the record.
    bool clear_for_factory_reset();

private:
    struct Stored {
        bool bound = false;
        OwnerId id{};
    };
    std::optional<Stored> read() const;
    bool write(const Stored& value);

    ConfigStore& store_;
};
}  // namespace chirp
