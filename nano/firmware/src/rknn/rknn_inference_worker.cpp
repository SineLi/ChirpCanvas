// Real RKNN adapter for the frozen B0-p100 model. Built only when
// CHIRP_ENABLE_RKNN=ON and CHIRP_RKNN_SDK_DIR points at local artifacts
// (include/rknn_api.h + lib/librknnmrt.so). Both board profiles use
// librknnmrt 2.5.0 with an ABI-matched 0.9.8 driver outside Git.
// The I/O staging logic lives in chirp/rknn_layout.hpp (host-tested); only the
// rknn_api call sequence below is board-only. Successful execution here is an
// L4 board result and must not be claimed from host or cross-build runs.
#include "integer_frontend.h"
#include "frontend_quant.h"
#include "rknn_api.h"

#include <chirp/rknn_layout.hpp>
#include <chirp/sha256.hpp>
#include <fstream>

#include <algorithm>
#include <array>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <limits>
#include <memory>
#include <mutex>

#include <fcntl.h>
#include <sys/mman.h>
#include <unistd.h>

namespace chirp {
class RknnInferenceWorker final : public InferenceWorker {
public:
    ~RknnInferenceWorker() override { shutdown(); }

    InferenceError init(const InferenceArtifacts& artifacts) override {
        std::lock_guard<std::mutex> guard(mutex_);
        if (ready()) return InferenceError::AlreadyInitialized;
        if (artifacts.model_path.empty() || artifacts.model_bytes == 0 ||
            artifacts.model_bytes > std::numeric_limits<std::uint32_t>::max()) {
            return InferenceError::InvalidArgument;
        }
        const InferenceError status = validate_artifacts(artifacts);
        if (status != InferenceError::Ok) return status;

        if (!map_model(artifacts)) return InferenceError::RuntimeInitFailed;
        if (rknn_init(&ctx_, model_, static_cast<std::uint32_t>(model_bytes_), 0, nullptr) !=
            RKNN_SUCC) {
            return initialization_failed("rknn_init");
        }
        context_live_ = true;

        if (!bind_tensor_buffers()) return initialization_failed("bind tensor buffers");
        frontend_ = birdnet_frontend_create();
        if (!frontend_) return initialization_failed("create integer frontend");

        ready_ = true;
        return InferenceError::Ok;
    }

    bool ready() const noexcept override { return ready_.load(); }

    InferenceError submit(std::uint64_t sequence, MonotonicMs now,
                          const std::int32_t* pcm_q23, InferenceWindowResult& result) override {
        std::lock_guard<std::mutex> guard(mutex_);
        if (!ready()) return InferenceError::NotInitialized;
        if (pcm_q23 == nullptr) return InferenceError::InvalidArgument;
        const auto start = std::chrono::steady_clock::now();
        const int frontend_status =
            birdnet_frontend_run(frontend_, pcm_q23, window_.data(), frontend_gain, frontend_offset);
        if (frontend_status == -2) return InferenceError::PcmOutOfRange;
        if (frontend_status != 0) return InferenceError::RuntimeFailed;

        scatter_window(window_.data(), static_cast<std::uint8_t*>(in_mem_->virt_addr), in_view_);
        if (rknn_mem_sync(ctx_, in_mem_, RKNN_MEMORY_SYNC_TO_DEVICE) != RKNN_SUCC) {
            return InferenceError::RuntimeFailed;
        }
        if (rknn_run(ctx_, nullptr) != RKNN_SUCC) {
            return InferenceError::RuntimeFailed;
        }
        if (rknn_mem_sync(ctx_, out_mem_, RKNN_MEMORY_SYNC_FROM_DEVICE) != RKNN_SUCC) {
            return InferenceError::RuntimeFailed;
        }
        result.sequence = sequence;
        result.submitted_ms = now;
        result.ready_outputs = kModelOutputs;
        std::memcpy(result.logits.data(), out_mem_->virt_addr, kModelOutputs);
        dequantize_logits(result.logits.data(), kModelOutputs, result.scores.data());
        result.duration_ms = static_cast<std::uint32_t>(std::chrono::duration_cast<std::chrono::milliseconds>(
            std::chrono::steady_clock::now() - start).count());
        return InferenceError::Ok;
    }

    void shutdown() noexcept override {
        std::lock_guard<std::mutex> guard(mutex_);
        release_resources();
    }

private:
    bool map_model(const InferenceArtifacts& artifacts) {
        const int fd = open(artifacts.model_path.c_str(), O_RDONLY | O_CLOEXEC);
        if (fd < 0) return false;
        // The archived runner maps the file instead of copying 31 MiB into RAM.
        // Keep it mapped until the RKNN context is destroyed.
        const auto bytes = static_cast<std::size_t>(artifacts.model_bytes);
        const bool overlay = !artifacts.field_overlay_path.empty();
        void* mapped = mmap(nullptr, bytes, PROT_READ | (overlay ? PROT_WRITE : 0), MAP_PRIVATE, fd, 0);
        close(fd);
        if (mapped == MAP_FAILED) return false;
        if (overlay && !apply_field_overlay(mapped, bytes, artifacts.field_overlay_path)) {
            munmap(mapped, bytes);
            return false;
        }
        model_ = mapped;
        model_bytes_ = bytes;
        return true;
    }

    static bool apply_field_overlay(void* mapped, std::size_t bytes, const std::string& path) {
        constexpr std::size_t kPage = 4096;
        constexpr unsigned kPages = 196;
        constexpr char kExpected[] = "8185333743ef3ea27c3e6d518e35ea40d7e395027c35bfc2fc5ee92f41df9b06";
        std::ifstream input(path, std::ios::binary);
        std::array<std::uint8_t, 4> address{};
        std::size_t prev = 0;
        if (bytes < kPage) return false;
        for (unsigned i = 0; i < kPages; ++i) {
            if (!input.read(reinterpret_cast<char*>(address.data()), address.size())) return false;
            const std::size_t offset = address[0] | (static_cast<std::uint32_t>(address[1]) << 8) |
                (static_cast<std::uint32_t>(address[2]) << 16) | (static_cast<std::uint32_t>(address[3]) << 24);
            if (offset % kPage || offset > bytes - kPage || (i && offset <= prev)) return false;
            if (!input.read(static_cast<char*>(mapped) + offset, kPage)) return false;
            prev = offset;
        }
        if (input.peek() != std::char_traits<char>::eof()) return false;
        std::array<std::uint8_t, 32> digest{};
        char hex[65];
        Sha256 hash;
        hash.update(mapped, bytes);
        hash.finish(digest);
        hex_digest(digest, hex);
        if (std::strcmp(hex, kExpected) || mprotect(mapped, bytes, PROT_READ) != 0) return false;
        std::printf("FIELD OVERLAY verified effective_sha256=%s pages=%u\n", hex, kPages);
        return true;
    }

    bool query_tensor(rknn_query_cmd native, rknn_query_cmd fallback, rknn_tensor_attr& attr) {
        if (rknn_query(ctx_, native, &attr, sizeof(attr)) == RKNN_SUCC) return true;
        // A failed native query may have written part of the attribute struct.
        attr = {};
        return rknn_query(ctx_, fallback, &attr, sizeof(attr)) == RKNN_SUCC;
    }

    bool bind_tensor_buffers() {
        rknn_input_output_num counts{};
        if (rknn_query(ctx_, RKNN_QUERY_IN_OUT_NUM, &counts, sizeof(counts)) != RKNN_SUCC ||
            counts.n_input != 1 || counts.n_output != 1) return false;

        rknn_tensor_attr input{};
        rknn_tensor_attr output{};
        if (!query_tensor(RKNN_QUERY_NATIVE_INPUT_ATTR, RKNN_QUERY_INPUT_ATTR, input) ||
            !query_tensor(RKNN_QUERY_NATIVE_OUTPUT_ATTR, RKNN_QUERY_OUTPUT_ATTR, output)) return false;
        if (input.type != RKNN_TENSOR_INT8 || output.type != RKNN_TENSOR_INT8) return false;

        in_view_ = to_view(input);
        const char* reason = "";
        if (!validate_input_attr(in_view_, kWindowC, kWindowH, kWindowW, &reason) ||
            !validate_output_attr(to_view(output), &reason)) {
            std::fprintf(stderr, "[rknn] tensor contract: %s\n", reason);
            return false;
        }
        if (!(std::fabs(input.scale - kInputScale) <= 1e-6f &&
              std::fabs(output.scale - kOutputScale) <= 1e-6f)) {
            std::fputs("[rknn] tensor quantization scale mismatch\n", stderr);
            return false;
        }
        const auto input_bytes = std::max(input.size, input.size_with_stride);
        const auto output_bytes = std::max(output.size, output.size_with_stride);
        in_mem_ = rknn_create_mem(ctx_, input_bytes);
        out_mem_ = rknn_create_mem(ctx_, output_bytes);
        if (!in_mem_ || !out_mem_ || !in_mem_->virt_addr || !out_mem_->virt_addr) return false;

        // Scatter writes only the logical pixels. Leave the stride tail at the
        // frozen input zero point across all submissions.
        std::memset(in_mem_->virt_addr, static_cast<int>(kInputZeroPoint), input_bytes);
        std::memset(out_mem_->virt_addr, 0, output_bytes);
        input.pass_through = 1;  // The frontend already produces native INT8.
        return rknn_set_io_mem(ctx_, in_mem_, &input) == RKNN_SUCC &&
               rknn_set_io_mem(ctx_, out_mem_, &output) == RKNN_SUCC;
    }

    void release_resources() noexcept {
        if (frontend_ != nullptr) {
            birdnet_frontend_destroy(frontend_);
            frontend_ = nullptr;
        }
        // SDK-owned tensor buffers must be released before the context.
        if (in_mem_) rknn_destroy_mem(ctx_, in_mem_);
        if (out_mem_) rknn_destroy_mem(ctx_, out_mem_);
        if (context_live_) rknn_destroy(ctx_);
        if (model_) munmap(model_, model_bytes_);
        context_live_ = false;
        ctx_ = 0;
        in_mem_ = nullptr;
        out_mem_ = nullptr;
        model_ = nullptr;
        model_bytes_ = 0;
        ready_ = false;
    }

    static TensorAttrView to_view(const rknn_tensor_attr& attr) noexcept {
        TensorAttrView view;
        view.fmt_id = static_cast<std::int32_t>(attr.fmt);
        view.n_dims = attr.n_dims <= 4 ? attr.n_dims : 0;
        for (std::uint32_t i = 0; i < view.n_dims; ++i) view.dims[i] = attr.dims[i];
        view.w_stride = attr.w_stride;
        view.zp = attr.zp;
        view.size = attr.size;
        view.size_with_stride = attr.size_with_stride;
        view.n_elems = attr.n_elems;
        return view;
    }

    InferenceError initialization_failed(const char* step) {
        std::fprintf(stderr, "[rknn] initialization failed at %s\n", step);
        release_resources();
        return InferenceError::RuntimeInitFailed;
    }

    std::mutex mutex_;
    rknn_context ctx_ = 0;
    rknn_tensor_mem* in_mem_ = nullptr;
    rknn_tensor_mem* out_mem_ = nullptr;
    TensorAttrView in_view_{};
    void* frontend_ = nullptr;
    std::array<std::int8_t, kFrontendWindowBytes> window_{};
    void* model_ = nullptr;
    std::size_t model_bytes_ = 0;
    bool context_live_ = false;
    std::atomic<bool> ready_{false};
};

std::unique_ptr<InferenceWorker> create_rknn_worker() { return std::make_unique<RknnInferenceWorker>(); }
}  // namespace chirp
