#include "chirp/session.hpp"

#ifdef CHIRP_HAS_HIT_LOG_SQLITE
#include "chirp/hit_log_protocol.hpp"
#endif

#include <algorithm>
#include <cstring>

namespace chirp {
namespace {
constexpr std::uint16_t kProtocolVersionDraft = 1;
constexpr std::uint16_t kCatalogVersion = 1;
constexpr std::uint32_t kCapabilityLogPaging = 1u << 0;
constexpr std::uint32_t kCapabilityTimezoneDraft = 1u << 1;
}  // namespace

DeviceSession::DeviceSession(BindingService& binding, DeviceCore& core, FactoryResetService& reset,
                             const char* device_name, const char* firmware_version)
    : binding_(binding), core_(core), reset_(reset), device_name_(device_name),
      firmware_version_(firmware_version) {}

Message DeviceSession::reply(const Message& request, MsgStatus status,
                             const std::vector<std::uint8_t>& body) const {
    Message response;
    response.request_id = request.request_id;
    response.type = request.type;
    response.status = status;
    response.body = body;
    return response;
}

bool DeviceSession::authorized() const {
    if (!has_owner_ || reset_.reset_pending()) return false;
    return binding_.authorize(session_owner_) == AuthResult::OwnerOk;
}

Message DeviceSession::handle(const Message& request) {
    std::vector<std::uint8_t> body;
    switch (request.type) {
        case MsgType::Bind: {
            if (request.body.size() != kOwnerBytes) return reply(request, MsgStatus::BadRequest);
            if (!reset_.accepts_new_bindings()) return reply(request, MsgStatus::ResetPending);
            OwnerId owner{};
            std::memcpy(owner.data(), request.body.data(), kOwnerBytes);
            switch (binding_.bind(owner)) {
                case BindResult::Ok:
                    set_owner(owner);
                    return reply(request, MsgStatus::Ok);
                case BindResult::AlreadyBound:
                    return reply(request, MsgStatus::FrameBound);
                case BindResult::InvalidOwner:
                    return reply(request, MsgStatus::InvalidValue);
                case BindResult::PersistenceFailed:
                    return reply(request, MsgStatus::PersistenceFailed);
            }
            return reply(request, MsgStatus::BadRequest);
        }
        case MsgType::GetDeviceInfo: {
            DeviceInfoBody info{};
            std::strncpy(info.device_name, device_name_, kDeviceNameBytes - 1);
            std::strncpy(info.firmware_version, firmware_version_, kFirmwareVersionBytes - 1);
            info.protocol_version = kProtocolVersionDraft;
            info.catalog_version = kCatalogVersion;
            info.capabilities = kCapabilityLogPaging | kCapabilityTimezoneDraft;
#ifdef CHIRP_HAS_HIT_LOG_SQLITE
            if (core_.hit_log()) {
                info.protocol_version = 2;
                info.capabilities |= kCapabilityHitWindows;
            }
#endif
            if (!encode_device_info(info, body)) return reply(request, MsgStatus::BadRequest);
            return reply(request, MsgStatus::Ok, body);
        }
        case MsgType::GetFrameIdentity: {
            if (!request.body.empty()) return reply(request, MsgStatus::BadRequest);
            const auto identity = binding_.load_frame_identity();
            if (!identity) return reply(request, MsgStatus::PersistenceFailed);
            body.assign(identity->begin(), identity->end());
            return reply(request, MsgStatus::Ok, body);
        }
        case MsgType::GetStatus: {
            StatusBody status;
            const auto recognition = reset_.reset_pending() ? RecognitionState::Unavailable
                                                            : core_.recognition_state();
            status.recognition_state = static_cast<std::uint8_t>(recognition);
            status.time_valid = core_.time().validity() == TimeValidity::Valid ? 1 : 0;
            status.location_set = core_.location().read().set ? 1 : 0;
            status.bound = binding_.bound() ? 1 : 0;
            status.log_generation = core_.log().generation();
            if (!encode_status(status, body)) return reply(request, MsgStatus::BadRequest);
            return reply(request, MsgStatus::Ok, body);
        }
        case MsgType::SyncTime: {
            if (!authorized()) return reply(request, MsgStatus::Unauthorized);
            if (request.body.size() != 8) return reply(request, MsgStatus::BadRequest);
            const auto encoded = get_u64(request.body.data());
            if (encoded > static_cast<std::uint64_t>(INT64_MAX)) {
                return reply(request, MsgStatus::InvalidValue);
            }
            const auto utc = static_cast<UtcSeconds>(encoded);
            // TIME-01: acceptance is reported explicitly; the caller decides
            // diagnostics when the client sent a rejected value.
            return reply(request, core_.sync_time(utc) ? MsgStatus::Ok : MsgStatus::InvalidValue);
        }
        case MsgType::GetLocation: {
            // Protected data (§2.1): the stored position is home GPS, so only
            // the bound owner reads it; device info/status stay pre-pairing
            // for discovery (review P1).
            if (!authorized()) return reply(request, MsgStatus::Unauthorized);
            LocationBody body_out;
            const auto location = core_.location().read();
            body_out.location_set = location.set ? 1 : 0;
            body_out.latitude_e7 = static_cast<std::int32_t>(location.latitude * 1e7);
            body_out.longitude_e7 = static_cast<std::int32_t>(location.longitude * 1e7);
            const auto tz = core_.location().read_timezone();
            body_out.timezone_set = tz.set ? 1 : 0;
            body_out.timezone_offset_seconds = tz.offset_seconds;
            if (!encode_location(body_out, body)) return reply(request, MsgStatus::BadRequest);
            return reply(request, MsgStatus::Ok, body);
        }
        case MsgType::SetLocation: {
            if (!authorized()) return reply(request, MsgStatus::Unauthorized);
            if (request.body.size() != 8) return reply(request, MsgStatus::BadRequest);
            const auto lat = static_cast<std::int32_t>(get_u32(request.body.data()));
            const auto lon = static_cast<std::int32_t>(get_u32(request.body.data() + 4));
            // Validate first so a bad value returns InvalidValue and only a
            // storage failure returns PersistenceFailed (review P2).
            if (lat < -kLatitudeE7Max || lat > kLatitudeE7Max || lon < -kLongitudeE7Max ||
                lon > kLongitudeE7Max) {
                return reply(request, MsgStatus::InvalidValue);
            }
            if (!core_.location().set(lat / 1e7, lon / 1e7)) {
                return reply(request, MsgStatus::PersistenceFailed);
            }
            return reply(request, MsgStatus::Ok);
        }
        case MsgType::ClearLocation: {
            if (!authorized()) return reply(request, MsgStatus::Unauthorized);
            if (!core_.location().clear()) return reply(request, MsgStatus::PersistenceFailed);
            return reply(request, MsgStatus::Ok);
        }
        case MsgType::SetTimezone: {
            if (!authorized()) return reply(request, MsgStatus::Unauthorized);
            if (request.body.size() != 4) return reply(request, MsgStatus::BadRequest);
            const auto offset = static_cast<std::int32_t>(get_u32(request.body.data()));
            if (offset < -kMaxTzOffsetSeconds || offset > kMaxTzOffsetSeconds) {
                return reply(request, MsgStatus::InvalidValue);
            }
            if (!core_.location().set_timezone(offset)) {
                return reply(request, MsgStatus::PersistenceFailed);
            }
            return reply(request, MsgStatus::Ok);
        }
        case MsgType::GetPlan: {
            // The plan shapes the device's daily behaviour; protect it like
            // location (review P1).
            if (!authorized()) return reply(request, MsgStatus::Unauthorized);
            const auto plan = core_.plan().read();
            if (!plan) return reply(request, MsgStatus::PersistenceFailed);
            if (!encode_plan(*plan, body)) return reply(request, MsgStatus::BadRequest);
            return reply(request, MsgStatus::Ok, body);
        }
        case MsgType::SetPlan: {
            if (!authorized()) return reply(request, MsgStatus::Unauthorized);
            RecognitionPlan plan;
            if (!decode_plan(request.body.data(), request.body.size(), plan)) {
                return reply(request, MsgStatus::BadRequest);
            }
            if (validate_plan(plan) != PlanValidation::Ok) {
                return reply(request, MsgStatus::InvalidValue);
            }
            if (!core_.plan().replace(plan)) return reply(request, MsgStatus::PersistenceFailed);
            return reply(request, MsgStatus::Ok);
        }
        case MsgType::GetHitLogBounds:
        case MsgType::ReadHitLogPage: {
#ifdef CHIRP_HAS_HIT_LOG_SQLITE
            if (reset_.reset_pending()) return reply(request, MsgStatus::ResetPending);
            if (!authorized()) return reply(request, MsgStatus::Unauthorized);
            auto* recorder = core_.hit_log();
            if (recorder) return handle_hit_log_request(request, recorder->store());
#endif
            return reply(request, MsgStatus::BadRequest);
        }
        case MsgType::ReadLogPage: {
            if (!authorized()) return reply(request, MsgStatus::Unauthorized);
            LogPageRequestBody page_request;
            if (!decode_log_page_request(request.body.data(), request.body.size(), page_request)) {
                return reply(request, MsgStatus::BadRequest);
            }
            // Clamp to the on-wire page capacity so any syntactically valid
            // request truncates instead of failing encode (review P2).
            const std::size_t requested = page_request.max_events == 0 ? kMaxPageEventsOnWire
                                                                       : page_request.max_events;
            const std::size_t page_limit = std::min(requested, kMaxPageEventsOnWire);
            const LogCursor cursor{page_request.generation, page_request.next_seq};
            auto page = core_.log().read_page(cursor, page_limit);
            LogPageResponseBody response;
            response.generation = page.generation;
            response.next_cursor = page.next_cursor;
            response.has_more = page.has_more ? 1 : 0;
            response.events = std::move(page.events);
            switch (page.status) {
                case LogPageStatus::Ok:
                    response.status = MsgStatus::Ok;
                    break;
                case LogPageStatus::CursorExpired:
                    response.status = MsgStatus::LogExpired;
                    break;
                case LogPageStatus::GenerationReset:
                    response.status = MsgStatus::LogReset;
                    break;
                case LogPageStatus::TemporarilyUnavailable:
                    response.status = MsgStatus::LogUnavailable;
                    break;
            }
            if (!encode_log_page_response(response, body)) return reply(request, MsgStatus::BadRequest);
            return reply(request, MsgStatus::Ok, body);
        }
    }
    return reply(request, MsgStatus::BadRequest);
}

}  // namespace chirp
