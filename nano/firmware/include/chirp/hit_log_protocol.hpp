#pragma once

#include "chirp/hit_log.hpp"
#include "chirp/protocol.hpp"

namespace chirp {

constexpr std::uint32_t kCapabilityHitWindows = 1u << 2;

Message handle_hit_log_request(const Message& request, HitLogStore& store);

}  // namespace chirp
