// Real RKNN adapter for the frozen B0-p100 model. Built only when
// CHIRP_ENABLE_RKNN=ON and CHIRP_RKNN_SDK_DIR points at local artifacts
// (include/rknn_api.h + lib/librknnmrt.so). Board runtime: /oem/usr/lib
// librknnmrt 2.5.0 with the 0.9.8 compat driver; neither binary lives in Git.
// The I/O staging logic lives in chirp/rknn_layout.hpp (host-tested); only the
// rknn_api call sequence below is board-only. Successful execution here is an
// L4 board result and must not be claimed from host or cross-build runs.
#include "integer_frontend.h"
#include "frontend_quant.h"
#include "rknn_api.h"

#include <chirp/rknn_layout.hpp>

#include <cstdio>
#include <cstring>
#include <memory>
#include <mutex>
#include <vector>

namespace chirp {
class RknnInferenceWorker final : public InferenceWorker {
public:
    ~RknnInferenceWorker() override { shutdown(); }

    InferenceError init(const InferenceArtifacts& artifacts) override {
        std::lock_guard<std::mutex> guard(mutex_);
        if (ready_) return InferenceError::AlreadyInitialized;
        const InferenceError status = validate_artifacts(artifacts);
        if (status != InferenceError::Ok) return status;

        model_ = std::fopen(artifacts.model_path.c_str(), "rb");
        if (model_ == nullptr) return InferenceError::ArtifactsMissing;
        if (rknn_init(&ctx_, model_, artifacts.model_bytes, 0) != RKNN_OK) {
            std::fclose(model_);
            model_ = nullptr;
            return InferenceError::RuntimeInitFailed;
        }

        rknn_io_num io_num{};
        if (rknn_query(ctx_, RKNN_QUERY_IO_NUM, &io_num, sizeof(io_num)) != RKNN_OK ||
            io_num.n_input != 1 || io_num.n_output != 1) {
            return fail(InferenceError::RuntimeInitFailed);
        }
        rknn_tensor_attr in{};
        in.index = 0;
        if (rknn_query(ctx_, RKNN_QUERY_NATIVE_INPUT_ATTR, &in, sizeof(in)) != RKNN_OK) {
            if (rknn_query(ctx_, RKNN_QUERY_INPUT_ATTR, &in, sizeof(in)) != RKNN_OK) {
                return fail(InferenceError::RuntimeInitFailed);
            }
        }
        rknn_tensor_attr out{};
        out.index = 0;
        if (rknn_query(ctx_, RKNN_QUERY_NATIVE_OUTPUT_ATTR, &out, sizeof(out)) != RKNN_OK &&
            rknn_query(ctx_, RKNN_QUERY_OUTPUT_ATTR, &out, sizeof(out)) != RKNN_OK) {
            return fail(InferenceError::RuntimeInitFailed);
        }
        if (in.type != RKNN_TENSOR_INT8 || out.type != RKNN_TENSOR_INT8) {
            return fail(InferenceError::RuntimeInitFailed);
        }

        const char* reason = "";
        in_view_ = to_view(in);
        out_view_ = to_view(out);
        if (!validate_input_attr(in_view_, kWindowC, kWindowH, kWindowW, &reason) ||
            !validate_output_attr(out_view_, &reason)) {
            std::fprintf(stderr, "[rknn] contract rejected: %s\n", reason);
            return fail(InferenceError::RuntimeInitFailed);
        }

        in_mem_ = rknn_create_mem(ctx_, in.size_with_stride);
        out_mem_ = rknn_create_mem(ctx_, out.size_with_stride);
        if (in_mem_ == nullptr || out_mem_ == nullptr) {
            return fail(InferenceError::RuntimeInitFailed);
        }
        // Zero-point padding: stride tail stays at zp for every window.
        std::memset(in_mem_->virt_addr, static_cast<int>(kInputZeroPoint), in.size_with_stride);
        std::memset(out_mem_->virt_addr, 0, out.size_with_stride);
        in_attr_set_ = in;
        in_attr_set_.pass_through = 1;  // buffer already holds native INT8 codes
        if (rknn_set_io_mem(ctx_, in_mem_, &in_attr_set_) != RKNN_OK ||
            rknn_set_io_mem(ctx_, out_mem_, &out) != RKNN_OK) {
            return fail(InferenceError::RuntimeInitFailed);
        }

        frontend_ = birdnet_frontend_create();
        if (frontend_ == nullptr) return fail(InferenceError::RuntimeInitFailed);
        window_.resize(kFrontendWindowBytes);
        ready_ = true;
        return InferenceError::Ok;
    }

    bool ready() const noexcept override { return ready_; }

    InferenceError submit(std::uint64_t sequence, MonotonicMs now,
                          const std::int32_t* pcm_q23, InferenceWindowResult& result) override {
        std::lock_guard<std::mutex> guard(mutex_);
        if (!ready_) return InferenceError::NotInitialized;
        if (pcm_q23 == nullptr) return InferenceError::InvalidArgument;
        const int frontend_status =
            birdnet_frontend_run(frontend_, pcm_q23, window_.data(), frontend_gain, frontend_offset);
        if (frontend_status == -2) return InferenceError::PcmOutOfRange;
        if (frontend_status != 0) return InferenceError::RuntimeFailed;

        scatter_window(window_.data(), static_cast<std::uint8_t*>(in_mem_->virt_addr), in_view_);
        if (rknn_mem_sync(ctx_, in_mem_, RKNN_MEMORY_SYNC_TO_DEVICE) != RKNN_OK) {
            return InferenceError::RuntimeFailed;
        }
        if (rknn_run(ctx_, nullptr) != RKNN_OK) {
            return InferenceError::RuntimeFailed;
        }
        if (rknn_mem_sync(ctx_, out_mem_, RKNN_MEMORY_SYNC_FROM_DEVICE) != RKNN_OK) {
            return InferenceError::RuntimeFailed;
        }
        result.sequence = sequence;
        result.submitted_ms = now;
        result.ready_outputs = kModelOutputs;
        std::memcpy(result.logits.data(), out_mem_->virt_addr, kModelOutputs);
        dequantize_logits(result.logits.data(), kModelOutputs, result.scores.data());
        return InferenceError::Ok;
    }

    void shutdown() noexcept override {
        if (frontend_ != nullptr) {
            birdnet_frontend_destroy(frontend_);
            frontend_ = nullptr;
        }
        // rknn_destroy releases every rknn_create_mem block of this context.
        if (ctx_ != 0) {
            rknn_destroy(ctx_);
            ctx_ = 0;
        }
        in_mem_ = nullptr;
        out_mem_ = nullptr;
        if (model_ != nullptr) {
            std::fclose(model_);
            model_ = nullptr;
        }
        ready_ = false;
    }

private:
    static TensorAttrView to_view(const rknn_tensor_attr& attr) noexcept {
        TensorAttrView view;
        view.fmt_id = static_cast<std::int32_t>(attr.fmt);
        view.n_dims = attr.n_dims <= 4 ? attr.n_dims : 4;
        for (std::uint32_t i = 0; i < view.n_dims; ++i) view.dims[i] = attr.dims[i];
        view.w_stride = attr.w_stride;
        view.zp = attr.zp;
        view.size = attr.size;
        view.size_with_stride = attr.size_with_stride;
        view.n_elems = attr.n_elems;
        return view;
    }

    InferenceError fail(InferenceError status) {
        shutdown();
        return status;
    }

    std::mutex mutex_;
    rknn_context ctx_ = 0;
    rknn_tensor_mem* in_mem_ = nullptr;
    rknn_tensor_mem* out_mem_ = nullptr;
    rknn_tensor_attr in_attr_set_{};
    TensorAttrView in_view_{};
    TensorAttrView out_view_{};
    void* frontend_ = nullptr;
    std::vector<std::uint8_t> window_{};
    std::FILE* model_ = nullptr;
    bool ready_ = false;
};

std::unique_ptr<InferenceWorker> create_rknn_worker() { return std::make_unique<RknnInferenceWorker>(); }
}  // namespace chirp
