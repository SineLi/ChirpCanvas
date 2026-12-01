#pragma once
#include <array>
#include <cstddef>
#include <cstdint>
#include <vector>

namespace chirp {
// UART framing between RV1103 and the BLE module (requirement §6): bounded
// frames with SOF, explicit length, sequence, CRC16 and forward resync.
// Layout: 7E 7E | len u16 (payload) | seq u16 | payload | crc16 u16
// CRC covers len+seq+payload. The receiver scans for the SOF pair, applies
// the declared length, verifies the CRC and reports exactly what failed so
// the session layer can retry without ever growing unbounded.
constexpr std::uint16_t kFrameSof = 0x7E7E;
constexpr std::size_t kMaxFramePayload = 1024;         // == kMaxMessageBytes
constexpr std::size_t kFrameOverhead = 2 + 2 + 2 + 2;  // SOF + len + seq + crc
constexpr std::size_t kMaxFrameBytes = kFrameOverhead + kMaxFramePayload;

struct Frame {
    std::uint16_t seq = 0;
    std::vector<std::uint8_t> payload;
};

enum class FrameEventKind : std::uint8_t {
    None = 0,
    FrameReceived,   // CRC ok; `frame` is valid
    FrameCorrupted,  // CRC mismatch at a declared length; resync happened
    FrameOversize,   // declared length exceeded the cap; resync happened
};

struct FrameEvent {
    FrameEventKind kind = FrameEventKind::None;
    Frame frame;
    std::size_t consumed_bytes = 0;  // bytes accepted from this call
};

class FrameParser {
public:
    // Feeds raw UART bytes; may emit at most one event per call (frames are
    // handled one at a time; the remaining bytes stay buffered for the next
    // call, bounded by the parser's fixed capacity).
    // Feed again with any suffix beyond consumed_bytes. Parsing can return
    // an event before consuming the entire UART read. Use feed(nullptr, 0)
    // to drain additional events already buffered.
    FrameEvent feed(const std::uint8_t* bytes, std::size_t size);
    std::size_t pending_bytes() const { return buffered_; }
    // Serializes a payload into a ready-to-send frame.
    static bool write_frame(std::uint16_t seq, const std::uint8_t* payload, std::size_t size,
                            std::vector<std::uint8_t>& out);

private:
    bool take_sof();
    void resync();
    void skip_failed_frame();

    std::array<std::uint8_t, kMaxFrameBytes> buffer_{};
    std::size_t buffered_ = 0;
};
}  // namespace chirp
