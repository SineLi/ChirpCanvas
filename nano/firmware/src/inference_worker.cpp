#include "chirp/inference_worker.hpp"
#include "chirp/sha256.hpp"

#include <cstring>

namespace chirp {
const char* inference_error_text(InferenceError error) noexcept {
    switch (error) {
        case InferenceError::Ok: return "ok";
        case InferenceError::NotInitialized: return "worker not initialized";
        case InferenceError::AlreadyInitialized: return "worker already initialized";
        case InferenceError::InvalidArgument: return "invalid argument";
        case InferenceError::ArtifactsMissing: return "artifact missing or wrong size";
        case InferenceError::ArtifactsHashMismatch: return "artifact hash mismatch";
        case InferenceError::PcmOutOfRange: return "pcm outside Q23 range";
        case InferenceError::RuntimeInitFailed: return "runtime initialization failed";
        case InferenceError::RuntimeFailed: return "runtime execution failed";
    }
    return "unknown";
}

InferenceError validate_artifacts(const InferenceArtifacts& artifacts) noexcept {
    if (artifacts.model_path.empty()) return InferenceError::Ok;  // host-test mode
    if (!file_size_matches(artifacts.model_path.c_str(), artifacts.model_bytes)) {
        return InferenceError::ArtifactsMissing;
    }
    if (artifacts.verify_model_hash &&
        !file_sha256_matches(artifacts.model_path.c_str(), artifacts.model_bytes,
                             artifacts.model_sha256.data())) {
        return InferenceError::ArtifactsHashMismatch;
    }
    return InferenceError::Ok;
}

// Deterministic 64-bit mix (splitmix64): identical on every host, no UB.
std::uint64_t mock_mix(std::uint64_t value) noexcept {
    value += 0x9e3779b97f4a7c15;
    value = (value ^ (value >> 30)) * 0xbf58476d1ce4e5b9;
    value = (value ^ (value >> 27)) * 0x94d049bb133111eb;
    return value ^ (value >> 31);
}

InferenceError HostMockInferenceWorker::produce(std::uint64_t sequence, MonotonicMs now,
                                                const std::int32_t* pcm_q23,
                                                InferenceWindowResult& out) noexcept {
    if (pcm_q23 == nullptr) return InferenceError::InvalidArgument;
    for (std::size_t i = 0; i < kPcmWindowSamples; ++i) {
        if (pcm_q23[i] < kQ23Min || pcm_q23[i] > kQ23Max) return InferenceError::PcmOutOfRange;
    }
    std::uint64_t seed = mock_mix(sequence);
    for (std::size_t i = 0; i < kPcmWindowSamples; i += 97) {
        // Two's-complement bit pattern (modulo 2^32 cast is well defined).
        const auto bits = static_cast<std::uint64_t>(static_cast<std::uint32_t>(pcm_q23[i]));
        seed = mock_mix(seed ^ (bits << 32));
    }
    out.sequence = sequence;
    out.submitted_ms = now;
    out.duration_ms = 0;
    out.ready_outputs = kModelOutputs;
    for (std::size_t i = 0; i < kModelOutputs; ++i) {
        seed = mock_mix(seed + i);
        const auto code = static_cast<std::int8_t>(static_cast<std::uint8_t>(seed >> 56));
        out.logits[i] = code;
        out.scores[i] = static_cast<float>(code - kOutputZeroPoint) * kOutputScale;
    }
    return InferenceError::Ok;
}

InferenceError HostMockInferenceWorker::init(const InferenceArtifacts& artifacts) {
    if (ready_) return InferenceError::AlreadyInitialized;
    const InferenceError status = validate_artifacts(artifacts);
    if (status != InferenceError::Ok) return status;
    artifacts_ = artifacts;
    ready_ = true;
    return InferenceError::Ok;
}

InferenceError HostMockInferenceWorker::submit(std::uint64_t sequence, MonotonicMs now,
                                               const std::int32_t* pcm_q23,
                                               InferenceWindowResult& out) {
    if (!ready_) return InferenceError::NotInitialized;
    if (pinned_) {
        pinned_ = false;
        out.sequence = sequence;
        out.submitted_ms = now;
        out.duration_ms = 0;
        out.ready_outputs = kModelOutputs;
        std::memcpy(out.logits.data(), pinned_logits_.data(), out.logits.size());
        for (std::size_t i = 0; i < kModelOutputs; ++i) {
            out.scores[i] = static_cast<float>(out.logits[i] - kOutputZeroPoint) * kOutputScale;
        }
        return InferenceError::Ok;
    }
    return produce(sequence, now, pcm_q23, out);
}

void HostMockInferenceWorker::shutdown() noexcept {
    ready_ = false;
    pinned_ = false;
}

void HostMockInferenceWorker::force_next_logits(
    const std::array<std::int8_t, kModelOutputs>& logits) noexcept {
    pinned_logits_ = logits;
    pinned_ = true;
}
}  // namespace chirp
