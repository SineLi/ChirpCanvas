#pragma once
#include "chirp/inference_worker.hpp"

#include <cstring>

namespace chirp {
// Host-testable subset of the frozen RKNN I/O layout contract, mirrored from
// the archived board_runner.cpp (offset_nchw / offset_nhwc / scatter). The
// real adapter reuses these functions so the only board-only code left is the
// thin rknn_api call sequence.
struct TensorAttrView {
    std::int32_t fmt_id = 0;  // 1 = NHWC, 3 = UNDEFINED; NCHW uses the board enum value 0
    std::uint32_t dims[4] = {1, 0, 0, 0};
    std::uint32_t n_dims = 0;
    std::uint32_t w_stride = 0;
    std::int32_t zp = 0;
    std::uint32_t size = 0;
    std::uint32_t size_with_stride = 0;
    std::uint32_t n_elems = 0;
};

// Board rknn_tensor_fmt values used here.
constexpr std::int32_t kFmtNchw = 0;
constexpr std::int32_t kFmtNhwc = 1;

// Validates an input attr against the frozen window contract. Returns false
// with `reason` filled when the attr cannot carry a packed NCHW INT8 window.
bool validate_input_attr(const TensorAttrView& attr, std::uint32_t c, std::uint32_t h,
                         std::uint32_t w, const char** reason) noexcept;

// Validates an output attr against the 256-logit contract.
bool validate_output_attr(const TensorAttrView& attr, const char** reason) noexcept;

// Byte offset of (n, c, h, w) in the native buffer; mirrors board_runner.cpp.
std::size_t native_offset(const TensorAttrView& attr, std::uint32_t n, std::uint32_t c,
                          std::uint32_t h, std::uint32_t w) noexcept;

// Scatters one packed NCHW INT8 window into the native buffer. The caller
// must have pre-filled the buffer with the input zero point so stride padding
// stays at zp, and must DMA-sync after this call on the board.
void scatter_window(const std::int8_t* window_nchw, std::uint8_t* native,
                    const TensorAttrView& attr) noexcept;

// Dequantizes `count` INT8 codes with the frozen output scale/zero point.
void dequantize_logits(const std::int8_t* codes, std::size_t count, float* scores) noexcept;

inline constexpr std::uint32_t kWindowC = 3;
inline constexpr std::uint32_t kWindowH = 224;
inline constexpr std::uint32_t kWindowW = 281;
}  // namespace chirp

// ---------------- inline implementations ----------------
namespace chirp {
inline std::size_t native_offset(const TensorAttrView& attr, std::uint32_t n, std::uint32_t c,
                                 std::uint32_t h, std::uint32_t w) noexcept {
    if (attr.fmt_id == kFmtNhwc) {
        // The NHWC stride counts width steps of C bytes each; without a
        // declared stride the packed row distance is W*C.
        const std::uint32_t W = attr.dims[attr.n_dims - 2];
        const std::uint32_t stride = attr.w_stride != 0 ? attr.w_stride : W;
        const std::uint32_t H = attr.dims[attr.n_dims - 3];
        const std::uint32_t C = attr.dims[attr.n_dims - 1];
        return (static_cast<std::size_t>(n) * H + h) * stride * C +
               static_cast<std::size_t>(w) * C + c;
    }
    const std::uint32_t W = attr.dims[attr.n_dims - 1];
    const std::uint32_t stride = attr.w_stride != 0 ? attr.w_stride : W;
    const std::uint32_t H = attr.dims[attr.n_dims - 2];
    const std::uint32_t C = attr.dims[attr.n_dims - 3];
    return ((static_cast<std::size_t>(n) * C + c) * H + h) * stride + w;
}

inline bool validate_input_attr(const TensorAttrView& attr, std::uint32_t c, std::uint32_t h,
                                std::uint32_t w, const char** reason) noexcept {
    if (reason == nullptr) return false;
    if (attr.n_dims != 4 || attr.dims[0] != 1) {
        *reason = "input must have four dimensions with batch size one";
        return false;
    }
    if (attr.fmt_id != kFmtNhwc && attr.fmt_id != kFmtNchw) {
        *reason = "unsupported input tensor format";
        return false;
    }
    std::uint32_t ac, ah, aw;
    if (attr.fmt_id == kFmtNhwc) {
        ac = attr.dims[3];
        ah = attr.dims[1];
        aw = attr.dims[2];
    } else {
        ac = attr.dims[1];
        ah = attr.dims[2];
        aw = attr.dims[3];
    }
    if (ac != c || ah != h || aw != w) {
        *reason = "input (C,H,W) deviates from the frozen window contract";
        return false;
    }
    const std::uint32_t stride = attr.w_stride != 0 ? attr.w_stride : aw;
    if (stride < aw) {
        *reason = "input width stride is smaller than the logical width";
        return false;
    }
    const auto expect = static_cast<std::uint64_t>(h) * c * stride;
    if (attr.size_with_stride != expect) {
        *reason = "input size_with_stride deviates from stride math";
        return false;
    }
    if (attr.size != kFrontendWindowBytes) {
        *reason = "input packed size != 188832";
        return false;
    }
    if (attr.zp != kInputZeroPoint) {
        *reason = "input zero point deviates from frozen -52";
        return false;
    }
    *reason = "";
    return true;
}

inline bool validate_output_attr(const TensorAttrView& attr, const char** reason) noexcept {
    if (reason == nullptr) return false;
    if (attr.n_elems != kModelOutputs || attr.size != kModelOutputs) {
        *reason = "output does not carry 256 INT8 logits";
        return false;
    }
    if (attr.zp != kOutputZeroPoint) {
        *reason = "output zero point deviates from frozen 87";
        return false;
    }
    *reason = "";
    return true;
}

inline void scatter_window(const std::int8_t* window_nchw, std::uint8_t* native,
                           const TensorAttrView& attr) noexcept {
    // Fast path mirrors board_runner.cpp: NCHW without stride is already the
    // native layout. Otherwise scatter element by element.
    if (attr.fmt_id == kFmtNchw && attr.w_stride == 0) {
        std::memcpy(native, window_nchw, kFrontendWindowBytes);
        return;
    }
    for (std::uint32_t c = 0; c < kWindowC; ++c) {
        for (std::uint32_t h = 0; h < kWindowH; ++h) {
            for (std::uint32_t w = 0; w < kWindowW; ++w) {
                const std::size_t src = (static_cast<std::size_t>(c) * kWindowH + h) * kWindowW + w;
                native[native_offset(attr, 0, c, h, w)] =
                    static_cast<std::uint8_t>(window_nchw[src]);
            }
        }
    }
}

inline void dequantize_logits(const std::int8_t* codes, std::size_t count, float* scores) noexcept {
    for (std::size_t i = 0; i < count; ++i) {
        scores[i] = static_cast<float>(codes[i] - kOutputZeroPoint) * kOutputScale;
    }
}
}  // namespace chirp
