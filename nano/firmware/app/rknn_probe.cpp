// Exercises the real SDK and frontend without attached peripherals.
#include "chirp/inference_worker.hpp"

#include <algorithm>
#include <cstdio>
#include <cstring>
#include <vector>

int main(int argc, char** argv) {
    auto worker = chirp::create_rknn_worker();
    if (argc == 2 && std::strcmp(argv[1], "--check") == 0) {
        // LD_BIND_NOW=1 validates the dynamic SDK symbols without loading a model.
        std::puts("RKNN probe started; use a model path to run inference.");
        return worker->ready() ? 1 : 0;
    }
    if (argc != 2 && argc != 3) {
        std::fprintf(stderr, "usage: %s MODEL.rknn [window-q23.raw]\n", argv[0]);
        return 2;
    }

    // Silence exercises the pipeline. A fixture can supply actual Q23 input.
    std::vector<std::int32_t> samples(chirp::kPcmWindowSamples);
    if (argc == 3) {
        std::FILE* input = std::fopen(argv[2], "rb");
        if (!input) {
            std::perror("open PCM fixture");
            return 2;
        }
        const auto count = std::fread(samples.data(), sizeof(samples[0]), samples.size(), input);
        const bool fits = std::fgetc(input) == EOF && !std::ferror(input);
        std::fclose(input);
        if (count != samples.size() || !fits) {
            std::fputs("fixture must be exactly 96000 little-endian int32 Q23 samples\n", stderr);
            return 2;
        }
    }

    chirp::InferenceArtifacts artifacts;
    artifacts.model_path = argv[1];
    const auto init = worker->init(artifacts);
    if (init != chirp::InferenceError::Ok) {
        std::fprintf(stderr, "init: %s\n", chirp::inference_error_text(init));
        return 3;
    }
    chirp::InferenceWindowResult result;
    const auto run = worker->submit(1, 0, samples.data(), result);
    worker->shutdown();
    if (run != chirp::InferenceError::Ok || result.ready_outputs != chirp::kModelOutputs) {
        std::fprintf(stderr, "submit: %s (outputs=%u)\n", chirp::inference_error_text(run),
                     static_cast<unsigned>(result.ready_outputs));
        return 4;
    }

    const auto best = std::max_element(result.logits.begin(), result.logits.end());
    std::printf("outputs=%u argmax=%zu elapsed_ms=%u\n", static_cast<unsigned>(result.ready_outputs),
                static_cast<std::size_t>(best - result.logits.begin()), result.duration_ms);
    std::fputs("logits:", stdout);
    for (const auto code : result.logits) std::printf(" %d", static_cast<int>(code));
    std::putchar('\n');
    return 0;
}
