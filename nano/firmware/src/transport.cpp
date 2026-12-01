#include "chirp/transport.hpp"
#include "chirp/crc.hpp"

#include <algorithm>
#include <cstring>

namespace chirp {
namespace {
constexpr std::uint8_t kSof0 = 0x7E;
constexpr std::uint8_t kSof1 = 0x7E;
}  // namespace

bool FrameParser::write_frame(std::uint16_t seq, const std::uint8_t* payload, std::size_t size,
                              std::vector<std::uint8_t>& out) {
    if (size > kMaxFramePayload || (size != 0 && !payload)) return false;
    out.clear();
    out.push_back(kSof0);
    out.push_back(kSof1);
    out.push_back(static_cast<std::uint8_t>(size & 0xFF));
    out.push_back(static_cast<std::uint8_t>((size >> 8) & 0xFF));
    out.push_back(static_cast<std::uint8_t>(seq & 0xFF));
    out.push_back(static_cast<std::uint8_t>((seq >> 8) & 0xFF));
    if (size != 0) out.insert(out.end(), payload, payload + size);
    // CRC over len+seq+payload (everything after the SOF pair).
    const std::uint16_t crc = crc16_ccitt(out.data() + 2, out.size() - 2);
    out.push_back(static_cast<std::uint8_t>(crc & 0xFF));
    out.push_back(static_cast<std::uint8_t>((crc >> 8) & 0xFF));
    return out.size() <= kMaxFrameBytes;
}

bool FrameParser::take_sof() {
    // Move the buffer forward to the next SOF pair (pair stays at the front);
    // when no pair exists, keep a trailing 0x7E that may pair with the next
    // feed and drop everything else.
    for (std::size_t i = 0; i + 1 < buffered_; ++i) {
        if (buffer_[i] == kSof0 && buffer_[i + 1] == kSof1) {
            if (i > 0) {
                const std::size_t remaining = buffered_ - i;
                std::memmove(buffer_.data(), buffer_.data() + i, remaining);
                buffered_ = remaining;
            }
            return true;
        }
    }
    if (buffered_ > 0 && buffer_[buffered_ - 1] == kSof0) {
        buffer_[0] = kSof0;
        buffered_ = 1;
    } else {
        buffered_ = 0;
    }
    return false;
}

void FrameParser::resync() { take_sof(); }

// After a frame-level failure the current SOF pair belongs to the bad frame;
// skip it and scan for the next one so the parser cannot loop on itself.
void FrameParser::skip_failed_frame() {
    if (buffered_ >= 2 && buffer_[0] == kSof0 && buffer_[1] == kSof1) {
        const std::size_t remaining = buffered_ - 2;
        std::memmove(buffer_.data(), buffer_.data() + 2, remaining);
        buffered_ = remaining;
    }
    resync();
}

FrameEvent FrameParser::feed(const std::uint8_t* bytes, std::size_t size) {
    FrameEvent event;
    if (bytes == nullptr && size != 0) return event;
    const std::size_t capacity_left = kMaxFrameBytes - buffered_;
    const std::size_t take = std::min(size, capacity_left);
    if (take > 0) {  // memcpy(dst, nullptr, 0) is undefined; callers drain with null
        std::memcpy(buffer_.data() + buffered_, bytes, take);
    }
    buffered_ += take;
    event.consumed_bytes = take;

    // Resync to a leading SOF pair; one attempt per feed keeps the parser
    // O(n) and gives the caller a single diagnosable event at a time.
    if (buffered_ < 2 || buffer_[0] != kSof0 || buffer_[1] != kSof1) {
        resync();
        if (buffered_ < 2 || buffer_[0] != kSof0 || buffer_[1] != kSof1) return event;
    }
    if (buffered_ < kFrameOverhead) return event;  // header not complete yet

    const std::size_t declared = static_cast<std::size_t>(buffer_[2]) |
                                 (static_cast<std::size_t>(buffer_[3]) << 8);
    if (declared > kMaxFramePayload) {
        event.kind = FrameEventKind::FrameOversize;
        skip_failed_frame();
        return event;
    }
    const std::size_t need = kFrameOverhead + declared;
    if (buffered_ < need) return event;  // wait for the rest of the frame

    const std::uint16_t stored_crc = static_cast<std::uint16_t>(buffer_[need - 2]) |
                                     static_cast<std::uint16_t>(buffer_[need - 1] << 8);
    const std::uint16_t actual = crc16_ccitt(buffer_.data() + 2, need - 4);
    if (stored_crc != actual) {
        event.kind = FrameEventKind::FrameCorrupted;
        skip_failed_frame();
        return event;
    }
    event.kind = FrameEventKind::FrameReceived;
    event.frame.seq = static_cast<std::uint16_t>(buffer_[4]) |
                      static_cast<std::uint16_t>(buffer_[5] << 8);
    event.frame.payload.assign(buffer_.data() + 6, buffer_.data() + 6 + declared);
    // Consume the frame; keep any pipelined bytes for the next feed.
    const std::size_t remaining = buffered_ - need;
    std::memmove(buffer_.data(), buffer_.data() + need, remaining);
    buffered_ = remaining;
    return event;
}
}  // namespace chirp
