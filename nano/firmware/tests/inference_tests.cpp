#include "chirp/inference_worker.hpp"
#include "chirp/rknn_layout.hpp"
#include "chirp/sha256.hpp"

#include "frontend_quant.h"
#include "integer_frontend.h"

#include <array>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <string>
#include <vector>

namespace {
int checks = 0;
void check(bool condition, const char* expression, int line) {
    ++checks;
    if (!condition) {
        std::cerr << "FAIL line " << line << ": " << expression << '\n';
        std::exit(1);
    }
}
#define CHECK(expression) check((expression), #expression, __LINE__)

void sha256_vectors() {
    chirp::Sha256 hash;
    std::array<std::uint8_t, 32> digest{};
    hash.finish(digest);
    char hex[65];
    chirp::hex_digest(digest, hex);
    CHECK(std::strcmp(hex, "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855") == 0);

    hash.reset();
    hash.update("abc", 3);
    hash.finish(digest);
    chirp::hex_digest(digest, hex);
    CHECK(std::strcmp(hex, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad") == 0);

    // Chunked updates must match the one-shot digest of the same bytes.
    const std::string long_input = "The quick brown fox jumps over the lazy dog";
    chirp::Sha256 one_shot;
    one_shot.update(long_input.data(), long_input.size());
    one_shot.finish(digest);
    char expected[65];
    chirp::hex_digest(digest, expected);
    for (std::size_t chunk : {std::size_t{1}, std::size_t{7}, std::size_t{64}}) {
        chirp::Sha256 incremental;
        std::size_t offset = 0;
        while (offset < long_input.size()) {
            const std::size_t take = (offset + chunk < long_input.size()) ? chunk : long_input.size() - offset;
            incremental.update(long_input.data() + offset, take);
            offset += take;
        }
        incremental.finish(digest);
        char actual[65];
        chirp::hex_digest(digest, actual);
        CHECK(std::strcmp(actual, expected) == 0);
    }
}

std::filesystem::path make_temp_file(const char* name, std::size_t bytes,
                                     std::uint8_t fill = 0xA5) {
    const auto dir = std::filesystem::temp_directory_path();
    const auto path = dir / name;
    std::ofstream stream(path, std::ios::binary | std::ios::trunc);
    std::vector<std::uint8_t> payload(bytes, fill);
    stream.write(reinterpret_cast<const char*>(payload.data()),
                 static_cast<std::streamsize>(payload.size()));
    return path;
}

void artifact_validation() {
    chirp::InferenceArtifacts no_path;
    chirp::HostMockInferenceWorker skip;
    CHECK(skip.init(no_path) == chirp::InferenceError::Ok);
    CHECK(skip.ready());

    const auto path = make_temp_file("chirp_model_ok.bin", 1024);
    chirp::InferenceArtifacts sized;
    sized.model_path = path.string();
    sized.model_bytes = 1024;
    chirp::HostMockInferenceWorker worker;
    CHECK(worker.init(sized) == chirp::InferenceError::Ok);
    CHECK(worker.init(sized) == chirp::InferenceError::AlreadyInitialized);
    worker.shutdown();
    CHECK(!worker.ready());
    CHECK(worker.init(sized) == chirp::InferenceError::Ok);  // reusable after shutdown

    chirp::InferenceArtifacts wrong_size = sized;
    wrong_size.model_bytes = 1025;
    chirp::HostMockInferenceWorker rejected;
    CHECK(rejected.init(wrong_size) == chirp::InferenceError::ArtifactsMissing);
    CHECK(!rejected.ready());
    chirp::InferenceArtifacts missing = wrong_size;
    missing.model_path = path.string() + ".absent";
    CHECK(chirp::HostMockInferenceWorker().init(missing) == chirp::InferenceError::ArtifactsMissing);

    // Hash mode: right size, wrong hash must be distinguishable.
    chirp::Sha256 hash;
    hash.update(std::vector<std::uint8_t>(1024, 0xA5).data(), 1024);
    std::array<std::uint8_t, 32> digest{};
    hash.finish(digest);
    chirp::InferenceArtifacts hashed = sized;
    hashed.verify_model_hash = true;
    chirp::hex_digest(digest, hashed.model_sha256.data());
    CHECK(chirp::HostMockInferenceWorker().init(hashed) == chirp::InferenceError::Ok);
    hashed.model_sha256[0] ^= 0x01;
    CHECK(chirp::HostMockInferenceWorker().init(hashed) == chirp::InferenceError::ArtifactsHashMismatch);
    std::error_code cleanup;
    std::filesystem::remove(path, cleanup);
}

void mock_worker_contract() {
    chirp::HostMockInferenceWorker worker;
    CHECK(worker.init({}) == chirp::InferenceError::Ok);
    std::array<std::int32_t, chirp::kPcmWindowSamples> pcm{};
    pcm[0] = 100;
    pcm[123] = -4000;

    chirp::InferenceWindowResult first;
    CHECK(worker.submit(1, 3000, pcm.data(), first) == chirp::InferenceError::Ok);
    CHECK(first.sequence == 1 && first.submitted_ms == 3000);
    CHECK(first.ready_outputs == chirp::kModelOutputs);
    // Deterministic: identical input yields identical codes.
    chirp::InferenceWindowResult repeat;
    CHECK(worker.submit(1, 3000, pcm.data(), repeat) == chirp::InferenceError::Ok);
    CHECK(std::memcmp(first.logits.data(), repeat.logits.data(), chirp::kModelOutputs) == 0);
    // Different content changes the result; scores follow the frozen dequant.
    pcm[999] = 8388607;
    chirp::InferenceWindowResult changed;
    CHECK(worker.submit(2, 6000, pcm.data(), changed) == chirp::InferenceError::Ok);
    CHECK(std::memcmp(first.logits.data(), changed.logits.data(), chirp::kModelOutputs) != 0);
    CHECK(changed.scores[0] ==
          static_cast<float>(changed.logits[0] - chirp::kOutputZeroPoint) * chirp::kOutputScale);
    CHECK(worker.submit(3, 9000, nullptr, changed) == chirp::InferenceError::InvalidArgument);
    pcm[42] = 8388608;  // outside Q23
    CHECK(worker.submit(4, 12000, pcm.data(), changed) == chirp::InferenceError::PcmOutOfRange);
    pcm[42] = -8388609;
    CHECK(worker.submit(4, 12000, pcm.data(), changed) == chirp::InferenceError::PcmOutOfRange);
    worker.shutdown();
    CHECK(worker.submit(5, 15000, pcm.data(), changed) == chirp::InferenceError::NotInitialized);
}

void pinned_logits_hook() {
    chirp::HostMockInferenceWorker worker;
    CHECK(worker.init({}) == chirp::InferenceError::Ok);
    std::array<std::int8_t, chirp::kModelOutputs> forced{};
    forced[7] = 100;   // any species id may be driven for integration tests
    forced[8] = -100;
    worker.force_next_logits(forced);
    std::array<std::int32_t, chirp::kPcmWindowSamples> silence{};
    chirp::InferenceWindowResult result;
    CHECK(worker.submit(9, 0, silence.data(), result) == chirp::InferenceError::Ok);
    CHECK(std::memcmp(result.logits.data(), forced.data(), chirp::kModelOutputs) == 0);
    // Pin clears after one window; next submit returns to the derived path.
    chirp::InferenceWindowResult second;
    CHECK(worker.submit(10, 0, silence.data(), second) == chirp::InferenceError::Ok);
    CHECK(std::memcmp(second.logits.data(), forced.data(), chirp::kModelOutputs) != 0);
}

void frontend_contract() {
    // Vendored frozen frontend: sizes, determinism and Q23 rejection only.
    const std::uint32_t workspace = birdnet_frontend_workspace_bytes();
    CHECK(workspace > 0);
    CHECK(workspace < 4u * 1024u * 1024u);
    void* frontend = birdnet_frontend_create();
    CHECK(frontend != nullptr);

    std::array<std::int32_t, chirp::kPcmWindowSamples> pcm{};
    for (std::size_t i = 0; i < pcm.size(); ++i) {
        pcm[i] = static_cast<std::int32_t>((i % 64) * 131072);  // gentle synthetic tone
    }
    std::vector<std::int8_t> window(chirp::kFrontendWindowBytes);
    CHECK(birdnet_frontend_run(frontend, pcm.data(), window.data(), frontend_gain, frontend_offset) == 0);
    std::vector<std::int8_t> repeat(chirp::kFrontendWindowBytes);
    CHECK(birdnet_frontend_run(frontend, pcm.data(), repeat.data(), frontend_gain, frontend_offset) == 0);
    CHECK(std::memcmp(window.data(), repeat.data(), window.size()) == 0);

    pcm[5] = 8388608;  // one sample outside Q23 rejects the whole window
    CHECK(birdnet_frontend_run(frontend, pcm.data(), window.data(), frontend_gain, frontend_offset) == -2);
    CHECK(birdnet_frontend_run(frontend, nullptr, window.data(), frontend_gain, frontend_offset) == -1);
    birdnet_frontend_destroy(frontend);
}

void rknn_layout_contract() {
    // Frozen NHWC native attr from the board attrs evidence.
    chirp::TensorAttrView input{};
    input.fmt_id = chirp::kFmtNhwc;
    input.n_dims = 4;
    input.dims[0] = 1;
    input.dims[1] = 224;
    input.dims[2] = 281;
    input.dims[3] = 3;
    input.w_stride = 288;
    input.zp = chirp::kInputZeroPoint;
    input.size = static_cast<std::uint32_t>(chirp::kFrontendWindowBytes);
    input.size_with_stride = 193536;
    const char* reason = "";
    CHECK(chirp::validate_input_attr(input, chirp::kWindowC, chirp::kWindowH, chirp::kWindowW, &reason));
    CHECK(reason[0] == '\0');

    chirp::TensorAttrView drifted = input;
    drifted.w_stride = 281;  // unpadded layout would break zero-point padding
    CHECK(!chirp::validate_input_attr(drifted, chirp::kWindowC, chirp::kWindowH, chirp::kWindowW, &reason));
    CHECK(reason[0] != '\0');
    drifted = input;
    drifted.w_stride = chirp::kWindowW - 1;
    drifted.size_with_stride = chirp::kWindowH * drifted.w_stride * chirp::kWindowC;
    CHECK(!chirp::validate_input_attr(drifted, chirp::kWindowC, chirp::kWindowH, chirp::kWindowW, &reason));
    drifted = input;
    drifted.dims[0] = 2;
    CHECK(!chirp::validate_input_attr(drifted, chirp::kWindowC, chirp::kWindowH, chirp::kWindowW, &reason));
    drifted = input;
    drifted.zp = 0;
    CHECK(!chirp::validate_input_attr(drifted, chirp::kWindowC, chirp::kWindowH, chirp::kWindowW, &reason));

    chirp::TensorAttrView output{};
    output.n_dims = 2;
    output.dims[0] = 1;
    output.dims[1] = 256;
    output.zp = chirp::kOutputZeroPoint;
    output.size = 256;
    output.size_with_stride = 256;
    output.n_elems = 256;
    CHECK(chirp::validate_output_attr(output, &reason));
    output.n_elems = 255;
    CHECK(!chirp::validate_output_attr(output, &reason));

    // Scatter into a tiny NHWC strided buffer pre-filled with zp; padding must survive.
    chirp::TensorAttrView tiny{};
    tiny.fmt_id = chirp::kFmtNhwc;
    tiny.n_dims = 4;
    tiny.dims[0] = 1;
    tiny.dims[1] = 2;
    tiny.dims[2] = 4;
    tiny.dims[3] = 3;
    tiny.w_stride = 6;
    tiny.zp = -52;
    std::array<std::int8_t, chirp::kFrontendWindowBytes> packed{};
    for (std::size_t i = 0; i < packed.size(); ++i) packed[i] = static_cast<std::int8_t>(i % 251);
    // The scatter helper uses the frozen 224x281 constants, so exercise the
    // offset math directly for the tiny layout and the packed path separately.
    CHECK(chirp::native_offset(tiny, 0, 0, 0, 0) == 0);
    CHECK(chirp::native_offset(tiny, 0, 1, 0, 0) == 1);
    CHECK(chirp::native_offset(tiny, 0, 0, 1, 0) == tiny.w_stride * 3);
    CHECK(chirp::native_offset(tiny, 0, 2, 1, 3) == tiny.w_stride * 3 + 3 * 3 + 2);
    // Compact NHWC (w_stride == 0) must fall back to the packed W*C row pitch.
    chirp::TensorAttrView tiny_packed = tiny;
    tiny_packed.w_stride = 0;
    CHECK(chirp::native_offset(tiny_packed, 0, 0, 1, 0) == 4 * 3);
    CHECK(chirp::native_offset(tiny_packed, 0, 2, 1, 3) == 4 * 3 + 3 * 3 + 2);
    // A frozen-size compact NHWC attr passes the window validation too.
    chirp::TensorAttrView compact_frozen{};
    compact_frozen.fmt_id = chirp::kFmtNhwc;
    compact_frozen.n_dims = 4;
    compact_frozen.dims[0] = 1;
    compact_frozen.dims[1] = 224;
    compact_frozen.dims[2] = 281;
    compact_frozen.dims[3] = 3;
    compact_frozen.w_stride = 0;
    compact_frozen.zp = chirp::kInputZeroPoint;
    compact_frozen.size = static_cast<std::uint32_t>(chirp::kFrontendWindowBytes);
    compact_frozen.size_with_stride = static_cast<std::uint32_t>(chirp::kFrontendWindowBytes);
    const char* packed_reason = "";
    CHECK(chirp::validate_input_attr(compact_frozen, chirp::kWindowC, chirp::kWindowH,
                                     chirp::kWindowW, &packed_reason));
    chirp::TensorAttrView contiguous{};
    contiguous.fmt_id = chirp::kFmtNchw;
    contiguous.n_dims = 4;
    contiguous.dims[0] = 1;
    contiguous.dims[1] = 3;
    contiguous.dims[2] = 224;
    contiguous.dims[3] = 281;
    contiguous.w_stride = 0;
    contiguous.zp = chirp::kInputZeroPoint;
    contiguous.size = static_cast<std::uint32_t>(chirp::kFrontendWindowBytes);
    contiguous.size_with_stride = static_cast<std::uint32_t>(chirp::kFrontendWindowBytes);
    std::vector<std::uint8_t> mirrored(chirp::kFrontendWindowBytes, static_cast<std::uint8_t>(0x7F));
    chirp::scatter_window(packed.data(), mirrored.data(), contiguous);
    CHECK(std::memcmp(mirrored.data(), packed.data(), chirp::kFrontendWindowBytes) == 0);

    chirp::TensorAttrView full = input;
    // Fill byte 0xFB never appears in packed values (i % 251 <= 0xFA), so the
    // surviving fill count is exactly the stride padding.
    std::vector<std::uint8_t> native_full(full.size_with_stride, static_cast<std::uint8_t>(0xFB));
    chirp::scatter_window(packed.data(), native_full.data(), full);
    for (std::uint32_t c = 0; c < 3; ++c) {
        for (std::uint32_t h = 0; h < 224; ++h) {
            for (std::uint32_t w = 0; w < 281; ++w) {
                const auto src = static_cast<std::size_t>((c * 224 + h) * 281 + w);
                CHECK(native_full[chirp::native_offset(full, 0, c, h, w)] ==
                      static_cast<std::uint8_t>(packed[src]));
            }
        }
    }
    std::size_t padding = 0;
    for (std::size_t i = 0; i < native_full.size(); ++i) {
        if (native_full[i] == 0xFB) ++padding;
    }
    CHECK(padding == full.size_with_stride - chirp::kFrontendWindowBytes);  // 21*224

    std::array<float, chirp::kModelOutputs> scores{};
    chirp::dequantize_logits(packed.data(), 4, scores.data());
    CHECK(scores[0] == static_cast<float>(packed[0] - chirp::kOutputZeroPoint) * chirp::kOutputScale);
}
}  // namespace

int main() {
    sha256_vectors();
    artifact_validation();
    mock_worker_contract();
    pinned_logits_hook();
    frontend_contract();
    rknn_layout_contract();
    std::cout << "Inference checks passed: " << checks << '\n';
    return 0;
}
