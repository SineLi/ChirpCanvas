#pragma once
#include "chirp/device_core.hpp"
#include "chirp/detection_log.hpp"

#include <cstdint>
#include <vector>

namespace chirp {
// DRAFT logical protocol (requirement §6 table). Field layout here is a
// testable placeholder; the schema freezes onto nanopb with the whole-base
// Protobuf direction once the App/RV1103/BLE-module contract is settled.
// Never ship this layout as a product constant.
//
// Message = request_id u16 | type u8 | status u8 (0 in requests) | body...
// Responses reuse the same request_id; status carries the result code.
constexpr std::size_t kMaxMessageBytes = 1024;   // bounded buffers (§6)
constexpr std::size_t kMaxPageEventsOnWire = 16;
constexpr std::size_t kDeviceNameBytes = 16;
constexpr std::size_t kFirmwareVersionBytes = 8;

enum class MsgType : std::uint8_t {
    Bind = 1,             // body: owner 16 B (draft credential)
    GetDeviceInfo = 2,
    GetStatus = 3,
    SyncTime = 4,         // body: utc i64
    GetLocation = 5,
    SetLocation = 6,      // body: lat_e7 i32, lon_e7 i32
    ClearLocation = 7,
    SetTimezone = 8,      // body: offset i32
    GetPlan = 9,
    SetPlan = 10,         // body: enabled u8, mode u8, count u8, segments 4*count
    ReadLogPage = 11,     // V1 summary body: generation u64, next_seq u64, max u8
    GetHitLogBounds = 12, // V2: empty request, Protobuf bounds response
    ReadHitLogPage = 13,  // V2: Protobuf request and response
    GetFrameIdentity = 14, // empty request, opaque board identity (16 bytes)
};

enum class MsgStatus : std::uint8_t {
    Ok = 0,
    BadRequest = 1,        // malformed body
    Unauthorized = 2,      // authorization failure (distinct from transport errors)
    FrameBound = 3,        // another client owns the frame (BIND)
    InvalidValue = 4,      // validation failed (location range, plan limits)
    PersistenceFailed = 5,
    ResetPending = 6,      // factory reset not finished yet
    LogExpired = 7,
    LogReset = 8,
    LogUnavailable = 9,
};

struct DeviceInfoBody {
    char device_name[kDeviceNameBytes + 1]{};  // 16 wire bytes plus a local terminator
    char firmware_version[kFirmwareVersionBytes]{};
    std::uint16_t protocol_version = 1;    // draft schema version
    std::uint16_t catalog_version = 1;
    std::uint32_t capabilities = 0;        // bit0: summaries, bit1: timezone, bit2: hit windows
};

struct StatusBody {
    std::uint8_t recognition_state = 0;    // RecognitionState as u8
    std::uint8_t time_valid = 0;
    std::uint8_t location_set = 0;
    std::uint8_t bound = 0;
    std::uint64_t log_generation = 0;
};

struct LocationBody {
    std::uint8_t location_set = 0;
    std::int32_t latitude_e7 = 0;
    std::int32_t longitude_e7 = 0;
    std::uint8_t timezone_set = 0;
    std::int32_t timezone_offset_seconds = 0;
};

struct LogPageRequestBody {
    std::uint64_t generation = 0;
    std::uint64_t next_seq = 1;  // inclusive change cursor, not event_seq
    std::uint8_t max_events = 16;
};

struct LogPageResponseBody {
    MsgStatus status = MsgStatus::Ok;
    std::uint64_t generation = 0;
    std::uint64_t next_cursor = 0;
    std::uint8_t has_more = 0;
    std::vector<DetectionEventSummary> events;
};

// Message container: exact wire bytes for one request or response body.
struct Message {
    std::uint16_t request_id = 0;
    MsgType type = MsgType::GetDeviceInfo;
    MsgStatus status = MsgStatus::Ok;
    std::vector<std::uint8_t> body;
};

// Encoders return false when the result would exceed kMaxMessageBytes.
bool encode_message(const Message& message, std::vector<std::uint8_t>& out);
// Decodes and validates the header; body bounds are checked per type by the
// session handlers. Returns false on truncation or oversize.
bool decode_message(const std::uint8_t* bytes, std::size_t size, Message& out);

// Body codecs (validated, fixed-width fields).
bool encode_device_info(const DeviceInfoBody& info, std::vector<std::uint8_t>& body);
bool decode_device_info(const std::uint8_t* body, std::size_t size, DeviceInfoBody& info);
bool encode_status(const StatusBody& status, std::vector<std::uint8_t>& body);
bool decode_status(const std::uint8_t* body, std::size_t size, StatusBody& status);
bool encode_location(const LocationBody& location, std::vector<std::uint8_t>& body);
bool decode_location(const std::uint8_t* body, std::size_t size, LocationBody& location);
bool encode_plan(const RecognitionPlan& plan, std::vector<std::uint8_t>& body);
bool decode_plan(const std::uint8_t* body, std::size_t size, RecognitionPlan& plan);
bool encode_log_page_request(const LogPageRequestBody& request, std::vector<std::uint8_t>& body);
bool decode_log_page_request(const std::uint8_t* body, std::size_t size, LogPageRequestBody& out);
bool encode_log_page_response(const LogPageResponseBody& page, std::vector<std::uint8_t>& body);
bool decode_log_page_response(const std::uint8_t* body, std::size_t size, LogPageResponseBody& out);
}  // namespace chirp
