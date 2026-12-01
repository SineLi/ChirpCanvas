#include "chirp/hit_log_protocol.hpp"

#include "hit_log.pb.h"

#include <pb_decode.h>
#include <pb_encode.h>

#include <utility>

namespace chirp {
namespace {

constexpr std::size_t kHeaderBytes = 4;
constexpr auto kBodyLimit = kMaxMessageBytes - kHeaderBytes;
// Nine bytes for the fixed64 generation and up to six for each of the three
// uint32 fields. The remaining budget includes each repeated bytes envelope.
constexpr std::size_t kMaxPageMetadata = 9 + 3 * 6;

template <typename Body>
bool encode(const Body& value, const pb_msgdesc_t* fields, std::vector<std::uint8_t>& body) {
    body.resize(kBodyLimit);
    auto stream = pb_ostream_from_buffer(body.data(), body.size());
    if (!pb_encode(&stream, fields, &value)) {
        body.clear();
        return false;
    }
    body.resize(stream.bytes_written);
    return true;
}

bool decode_request(const std::vector<std::uint8_t>& body, HitLogRequest& request) {
    if (body.empty() || body.size() > kBodyLimit) return false;
    HitLogRequestWire value = HitLogRequestWire_init_zero;
    auto stream = pb_istream_from_buffer(body.data(), body.size());
    if (!pb_decode(&stream, HitLogRequestWire_fields, &value) || !value.generation ||
        !value.from_seq || !value.to_seq || value.direction > 1) return false;
    request = {value.generation, value.from_seq, value.to_seq, value.direction == 1};
    return request.descending ? request.from >= request.to : request.from <= request.to;
}

bool encode_blocks(pb_ostream_t* stream, const pb_field_t* field, void* const* arg) {
    const auto& page = *static_cast<const HitLogPage*>(*arg);
    for (const auto& block : page.blocks) {
        if (!pb_encode_tag_for_field(stream, field) ||
            !pb_encode_string(stream, block.data(), block.size())) return false;
    }
    return true;
}

MsgStatus status_for(HitLogReadStatus status) {
    switch (status) {
        case HitLogReadStatus::Ok: return MsgStatus::Ok;
        case HitLogReadStatus::Expired: return MsgStatus::LogExpired;
        case HitLogReadStatus::Reset: return MsgStatus::LogReset;
        case HitLogReadStatus::Unavailable: return MsgStatus::LogUnavailable;
    }
    return MsgStatus::LogUnavailable;
}

}  // namespace

Message handle_hit_log_request(const Message& request, HitLogStore& store) {
    Message response{request.request_id, request.type, MsgStatus::BadRequest, {}};
    if (request.status != MsgStatus::Ok || request.body.size() > kBodyLimit) return response;
    if (request.type == MsgType::GetHitLogBounds) {
        if (!request.body.empty()) return response;
        HitLogBounds bounds;
        if (store.bounds(bounds)) {
            const HitLogBoundsWire wire{bounds.generation, bounds.oldest, bounds.newest};
            if (encode(wire, HitLogBoundsWire_fields, response.body)) {
                response.status = MsgStatus::Ok;
                return response;
            }
        }
        response.status = MsgStatus::LogUnavailable;
        return response;
    }
    HitLogRequest decoded;
    if (request.type != MsgType::ReadHitLogPage || !decode_request(request.body, decoded)) return response;
    auto page = store.read(decoded, kBodyLimit - kMaxPageMetadata);
    response.status = status_for(page.status);
    if (response.status == MsgStatus::LogUnavailable) return response;

    HitLogPageWire wire = HitLogPageWire_init_zero;
    wire.generation = page.bounds.generation;
    wire.oldest_seq = page.bounds.oldest;
    wire.newest_seq = page.bounds.newest;
    wire.next_seq = page.next;
    wire.blocks.funcs.encode = encode_blocks;
    wire.blocks.arg = &page;
    if (!encode(wire, HitLogPageWire_fields, response.body)) response.status = MsgStatus::LogUnavailable;
    return response;
}

}  // namespace chirp
