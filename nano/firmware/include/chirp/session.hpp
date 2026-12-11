#pragma once
#include "chirp/binding.hpp"
#include "chirp/device_core.hpp"
#include "chirp/factory_reset.hpp"
#include "chirp/protocol.hpp"

namespace chirp {
// Session layer: maps logical requests onto device services with the
// authorization checks of §2/§6. The owner identity travels in the session
// (the transport adapter provides it); protected operations require the
// stored owner. Disconnects never change binding state (BIND-01).
//
// The wire format stays a draft; only this handler layer is intended to
// survive the nanopb migration unchanged.
class DeviceSession {
public:
    DeviceSession(BindingService& binding, DeviceCore& core, FactoryResetService& reset,
                  const char* device_name, const char* firmware_version);

    // Handles one decoded request and returns the response message with the
    // same request_id. Never throws; every failure maps to a MsgStatus.
    Message handle(const Message& request);

    // Session/owner context set by the transport adapter on link events.
    void set_owner(const OwnerId& owner) { session_owner_ = owner; has_owner_ = true; }
    void clear_owner() { has_owner_ = false; }
    bool bound() const { return binding_.bound(); }
    const char* device_name() const { return device_name_; }

private:
    Message reply(const Message& request, MsgStatus status, const std::vector<uint8_t>& body = {}) const;
    bool authorized() const;

    BindingService& binding_;
    DeviceCore& core_;
    FactoryResetService& reset_;
    OwnerId session_owner_{};
    bool has_owner_ = false;
    const char* device_name_;
    const char* firmware_version_;
};
}  // namespace chirp
