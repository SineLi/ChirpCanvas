#pragma once
#include "chirp/activity.hpp"

#include <array>
#include <cstddef>
#include <cstdint>
#include <memory>
#include <string>

namespace chirp {
// ---------------------------------------------------------------------------
// Frozen B0-p100 inference contract (config/inference_baseline.json and the
// board attrs evidence r19m_local_verify1_attrs.json). Adapters must enforce
// these numbers; they are not renegotiable at runtime.
//   audio:   32000 Hz mono Q23 int32 (PCM16 * 256), 96000 samples per 3 s
//            window. The runtime owns the stride and window buffers.
//   input:   INT8 NHWC [1,224,281,3], pass_through=1, zp=-52,
//            scale~=0.03920870647, w_stride=288, size_with_stride=193536,
//            zero-point padding plus explicit DMA cache sync before/after run.
//   output:  INT8 [1,256] logits, zp=87, scale~=0.06035025418. The 256 slots
//            follow the frozen target_bird_output_idx deployment order.
// ---------------------------------------------------------------------------
constexpr std::size_t kPcmWindowSamples = 96000;
constexpr std::size_t kFrontendWindowBytes = 188832;  // packed INT8 NCHW window
constexpr std::size_t kModelOutputs = 256;
constexpr std::int32_t kQ23Min = -8388608;
constexpr std::int32_t kQ23Max = 8388607;
constexpr float kInputScale = 0.03920870647f;
constexpr float kOutputScale = 0.06035025418f;
constexpr std::int32_t kInputZeroPoint = -52;
constexpr std::int32_t kOutputZeroPoint = 87;

enum class InferenceError {
    Ok = 0,
    NotInitialized,
    AlreadyInitialized,
    InvalidArgument,
    ArtifactsMissing,
    ArtifactsHashMismatch,
    PcmOutOfRange,
    RuntimeInitFailed,
    RuntimeFailed,
};

const char* inference_error_text(InferenceError error) noexcept;

// Local artifact paths. Binaries never live in Git; hosts without them keep
// using the mock adapter. Boot-time validation reads size, optionally hash.
struct InferenceArtifacts {
    std::string field_overlay_path;        // Optional verified field-trial pages.
    std::string model_path;                 // empty = skip file checks (host tests)
    std::uint64_t model_bytes = 33010756;   // frozen model size
    bool verify_model_hash = false;         // boot-time SHA-256 over the file
    std::array<char, 65> model_sha256{};    // lowercase hex without 0x prefix
};

// Returns Ok and fills nothing when the artifacts pass their configured checks.
InferenceError validate_artifacts(const InferenceArtifacts& artifacts) noexcept;

struct InferenceWindowResult {
    std::uint64_t sequence = 0;
    std::uint64_t audio_epoch = 0;  // Assigned by DeviceRuntime before policy evaluation.
    MonotonicMs submitted_ms = 0;    // caller-supplied monotonic stamp
    std::uint32_t duration_ms = 0;   // adapter-measured execution time
    std::array<std::int8_t, kModelOutputs> logits{};   // raw INT8 codes
    std::array<float, kModelOutputs> scores{};         // dequantized (logit-zp)*scale
    std::uint16_t ready_outputs = 0;  // number of valid entries above (may equal 256)
};

// Lifecycle contract shared by the host mock and the RKNN adapter:
//   init() -> ready() -> submit()* -> shutdown(); submit after shutdown or a
// failed init returns NotInitialized; init on a live worker returns
// AlreadyInitialized. submit() processes one window synchronously. Callers
// needing concurrent capture run it on their own worker thread.
class InferenceWorker {
public:
    virtual ~InferenceWorker() = default;
    virtual InferenceError init(const InferenceArtifacts& artifacts) = 0;
    virtual bool ready() const noexcept = 0;
    virtual InferenceError submit(std::uint64_t sequence, MonotonicMs now,
                                  const std::int32_t* pcm_q23,
                                  InferenceWindowResult& out) = 0;
    virtual void shutdown() noexcept = 0;
};

// Deterministic host adapter. No model file, SDK or hardware. The same PCM
// always yields the same logits on every host, so tests can pin behaviour.
// A forced-logits hook lets higher-level tests drive specific species without
// pretending the mock is a model accuracy claim.
class HostMockInferenceWorker final : public InferenceWorker {
public:
    InferenceError init(const InferenceArtifacts& artifacts) override;
    bool ready() const noexcept override { return ready_; }
    InferenceError submit(std::uint64_t sequence, MonotonicMs now,
                          const std::int32_t* pcm_q23,
                          InferenceWindowResult& out) override;
    void shutdown() noexcept override;

    // Test hook: pin the next window's logits exactly (and clear the pin).
    void force_next_logits(const std::array<std::int8_t, kModelOutputs>& logits) noexcept;

private:
    InferenceError produce(std::uint64_t sequence, MonotonicMs now,
                           const std::int32_t* pcm_q23,
                           InferenceWindowResult& out) noexcept;
    InferenceArtifacts artifacts_{};
    bool ready_ = false;
    bool pinned_ = false;
    std::array<std::int8_t, kModelOutputs> pinned_logits_{};
};

// Real adapter entry point; only available when the build links the local
// RKNN SDK artifacts (CMake option CHIRP_ENABLE_RKNN). Board-verified only.
#if defined(CHIRP_HAS_RKNN)
std::unique_ptr<InferenceWorker> create_rknn_worker();
#endif
}  // namespace chirp
