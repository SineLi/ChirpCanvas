#include "chirp/protocol.hpp"

#include <cstring>

namespace chirp {
namespace {
constexpr std::size_t kHeaderBytes = 4;  // request_id u16 | type u8 | status u8

void put(std::vector<std::uint8_t>& out, const void* data, std::size_t size) {
    const auto* bytes = static_cast<const std::uint8_t*>(data);
    out.insert(out.end(), bytes, bytes + size);
}

void put_u8(std::vector<std::uint8_t>& out, std::uint8_t value) { out.push_back(value); }
void put_u16(std::vector<std::uint8_t>& out, std::uint16_t value) {
    out.push_back(static_cast<std::uint8_t>(value));
    out.push_back(static_cast<std::uint8_t>(value >> 8));
}
void put_u32(std::vector<std::uint8_t>& out, std::uint32_t value) {
    for (int i = 0; i < 4; ++i) out.push_back(static_cast<std::uint8_t>(value >> (i * 8)));
}
void put_u64(std::vector<std::uint8_t>& out, std::uint64_t value) {
    for (int i = 0; i < 8; ++i) out.push_back(static_cast<std::uint8_t>(value >> (i * 8)));
}

struct Reader {
    const std::uint8_t* bytes;
    std::size_t size;
    std::size_t offset = 0;
    bool ok = true;

    std::uint8_t u8() {
        if (!ok || offset + 1 > size) { ok = false; return 0; }
        return bytes[offset++];
    }
    std::uint16_t u16() {
        if (!ok || offset + 2 > size) { ok = false; return 0; }
        const std::uint16_t v = static_cast<std::uint16_t>(bytes[offset]) |
                                static_cast<std::uint16_t>(bytes[offset + 1] << 8);
        offset += 2;
        return v;
    }
    std::uint32_t u32() {
        if (!ok || offset + 4 > size) { ok = false; return 0; }
        std::uint32_t v = 0;
        for (int i = 3; i >= 0; --i) v = (v << 8) | bytes[offset + i];
        offset += 4;
        return v;
    }
    std::uint64_t u64() {
        if (!ok || offset + 8 > size) { ok = false; return 0; }
        std::uint64_t v = 0;
        for (int i = 7; i >= 0; --i) v = (v << 8) | bytes[offset + i];
        offset += 8;
        return v;
    }
    void blob(void* out, std::size_t count) {
        if (!ok || offset + count > size) { ok = false; return; }
        std::memcpy(out, bytes + offset, count);
        offset += count;
    }
    bool done() const { return ok && offset == size; }
};
}  // namespace

bool encode_message(const Message& message, std::vector<std::uint8_t>& out) {
    if (message.body.size() + kHeaderBytes > kMaxMessageBytes) return false;
    out.clear();
    put_u16(out, message.request_id);
    put_u8(out, static_cast<std::uint8_t>(message.type));
    put_u8(out, static_cast<std::uint8_t>(message.status));
    put(out, message.body.data(), message.body.size());
    return true;
}

bool decode_message(const std::uint8_t* bytes, std::size_t size, Message& out) {
    if (bytes == nullptr || size < kHeaderBytes || size > kMaxMessageBytes) return false;
    Reader reader{bytes, size};
    out.request_id = reader.u16();
    const auto type = reader.u8();
    const auto status = reader.u8();
    if (!reader.ok) return false;
    out.type = static_cast<MsgType>(type);
    out.status = static_cast<MsgStatus>(status);
    out.body.assign(bytes + reader.offset, bytes + size);
    return true;
}

bool encode_device_info(const DeviceInfoBody& info, std::vector<std::uint8_t>& body) {
    body.clear();
    put(body, info.device_name, kDeviceNameBytes);
    put(body, info.firmware_version, kFirmwareVersionBytes);
    put_u16(body, info.protocol_version);
    put_u16(body, info.catalog_version);
    put_u32(body, info.capabilities);
    return body.size() + kHeaderBytes <= kMaxMessageBytes;
}

bool decode_device_info(const std::uint8_t* body, std::size_t size, DeviceInfoBody& info) {
    if (size != kDeviceNameBytes + kFirmwareVersionBytes + 8) return false;
    Reader reader{body, size};
    reader.blob(info.device_name, kDeviceNameBytes);
    info.device_name[kDeviceNameBytes] = '\0';
    reader.blob(info.firmware_version, kFirmwareVersionBytes);
    info.protocol_version = reader.u16();
    info.catalog_version = reader.u16();
    info.capabilities = reader.u32();
    return reader.done();
}

bool encode_status(const StatusBody& status, std::vector<std::uint8_t>& body) {
    body.clear();
    put_u8(body, status.recognition_state);
    put_u8(body, status.time_valid);
    put_u8(body, status.location_set);
    put_u8(body, status.bound);
    put_u64(body, status.log_generation);
    return true;
}

bool decode_status(const std::uint8_t* body, std::size_t size, StatusBody& status) {
    Reader reader{body, size};
    status.recognition_state = reader.u8();
    status.time_valid = reader.u8();
    status.location_set = reader.u8();
    status.bound = reader.u8();
    status.log_generation = reader.u64();
    return reader.done();
}

bool encode_location(const LocationBody& location, std::vector<std::uint8_t>& body) {
    body.clear();
    put_u8(body, location.location_set);
    put_u32(body, static_cast<std::uint32_t>(location.latitude_e7));
    put_u32(body, static_cast<std::uint32_t>(location.longitude_e7));
    put_u8(body, location.timezone_set);
    put_u32(body, static_cast<std::uint32_t>(location.timezone_offset_seconds));
    return true;
}

bool decode_location(const std::uint8_t* body, std::size_t size, LocationBody& location) {
    Reader reader{body, size};
    location.location_set = reader.u8();
    location.latitude_e7 = static_cast<std::int32_t>(reader.u32());
    location.longitude_e7 = static_cast<std::int32_t>(reader.u32());
    location.timezone_set = reader.u8();
    location.timezone_offset_seconds = static_cast<std::int32_t>(reader.u32());
    return reader.done();
}

bool encode_plan(const RecognitionPlan& plan, std::vector<std::uint8_t>& body) {
    if (plan.segment_count > kMaxPlanSegments) return false;
    body.clear();
    put_u8(body, plan.enabled ? 1 : 0);
    put_u8(body, static_cast<std::uint8_t>(plan.mode));
    put_u8(body, plan.segment_count);
    for (std::size_t i = 0; i < plan.segment_count; ++i) {
        put_u16(body, plan.segments[i].start_minute);
        put_u16(body, plan.segments[i].end_minute);
    }
    return true;
}

bool decode_plan(const std::uint8_t* body, std::size_t size, RecognitionPlan& plan) {
    Reader reader{body, size};
    plan = RecognitionPlan{};
    plan.enabled = reader.u8() != 0;
    const auto mode = reader.u8();
    const auto count = reader.u8();
    if (!reader.ok || mode > 1 || count > kMaxPlanSegments) return false;  // no silent semantics
    plan.mode = static_cast<PlanMode>(mode);
    plan.segment_count = count;
    for (std::size_t i = 0; i < count; ++i) {
        const auto start = reader.u16();
        const auto end = reader.u16();
        plan.segments[i] = {start, end};
    }
    return reader.done();
}

bool encode_log_page_request(const LogPageRequestBody& request, std::vector<std::uint8_t>& body) {
    body.clear();
    put_u64(body, request.generation);
    put_u64(body, request.next_seq);
    put_u8(body, request.max_events);
    return true;
}

bool decode_log_page_request(const std::uint8_t* body, std::size_t size, LogPageRequestBody& out) {
    Reader reader{body, size};
    out.generation = reader.u64();
    out.next_seq = reader.u64();
    out.max_events = reader.u8();
    return reader.done();
}

bool encode_log_page_response(const LogPageResponseBody& page, std::vector<std::uint8_t>& body) {
    if (page.events.size() > kMaxPageEventsOnWire) return false;
    body.clear();
    put_u8(body, static_cast<std::uint8_t>(page.status));
    put_u64(body, page.generation);
    put_u64(body, page.next_cursor);
    put_u8(body, page.has_more);
    put_u8(body, static_cast<std::uint8_t>(page.events.size()));
    for (const auto& event : page.events) {
        put_u64(body, event.event_seq);
        put_u16(body, event.species_id);
        put_u64(body, static_cast<std::uint64_t>(event.started_at_utc));
        put_u64(body, static_cast<std::uint64_t>(event.ended_at_utc));
        put_u16(body, event.hit_count);
        put_u32(body, event.revision);
        put_u8(body, event.time_valid ? 1 : 0);
    }
    return body.size() + kHeaderBytes <= kMaxMessageBytes;
}

bool decode_log_page_response(const std::uint8_t* body, std::size_t size, LogPageResponseBody& out) {
    Reader reader{body, size};
    out.status = static_cast<MsgStatus>(reader.u8());
    out.generation = reader.u64();
    out.next_cursor = reader.u64();
    out.has_more = reader.u8();
    const auto count = reader.u8();
    if (!reader.ok || count > kMaxPageEventsOnWire) return false;
    out.events.clear();
    for (std::size_t i = 0; i < count; ++i) {
        DetectionEventSummary event;
        event.event_seq = reader.u64();
        event.species_id = reader.u16();
        event.started_at_utc = static_cast<UtcSeconds>(reader.u64());
        event.ended_at_utc = static_cast<UtcSeconds>(reader.u64());
        event.hit_count = reader.u16();
        event.revision = reader.u32();
        event.time_valid = reader.u8() != 0;
        if (!reader.ok) return false;
        out.events.push_back(event);
    }
    return reader.done();
}
}  // namespace chirp
