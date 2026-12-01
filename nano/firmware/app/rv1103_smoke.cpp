#include "board_capture.hpp"
#include "chirp/sqlite_config_store.hpp"
#include "chirp/sqlite_hit_log.hpp"
#include "species_catalog.hpp"

#include <algorithm>
#include <atomic>
#include <csignal>
#include <cstdio>
#include <cstdlib>
#include <ctime>
#include <iostream>
#include <string>
#include <sys/stat.h>

namespace {
using namespace chirp;
constexpr std::uint16_t kDiagnosticRules = UINT16_MAX;
constexpr MonotonicMs kSettleMs = 1500;
static_assert(std::atomic<bool>::is_always_lock_free);
std::atomic<bool> stopping{false};

void request_stop(int) { stopping.store(true, std::memory_order_relaxed); }

unsigned read_number(const char* value) {
    char* end = nullptr;
    const auto number = std::strtoul(value, &end, 10);
    if (end == value || *end || number > 60000) return 0;
    return static_cast<unsigned>(number);
}

struct Measurements {
    std::uint64_t frames = 0;
    std::uint64_t admitted = 0;
    unsigned overruns = 0;
    std::array<MonotonicMs, 600> latencies{};
    std::size_t count = 0;

    std::size_t confirm_fixture(const InferenceWindowResult& result,
                                 std::array<SpeciesId, kSpeciesCount>& ids) {
        if (count < latencies.size()) latencies[count++] = monotonic_ms() - result.submitted_ms;
        // A known fixture tests durable hits, independent of ambient audio.
        // The calibrated decision policy for real birds belongs to a later stage.
        ids[0] = 37;
        return 1;
    }
    MonotonicMs p95() {
        if (!count) return 0;
        std::sort(latencies.begin(), latencies.begin() + count);
        return latencies[(count * 95 + 99) / 100 - 1];
    }
};

void poll_device(DeviceRuntime& runtime) {
    const auto now = monotonic_ms();
    if (runtime.poll(now)) runtime.refresh_complete(now, true);
}

bool capture_for(BoardCapture& source, DeviceRuntime& runtime, MonotonicMs duration_ms,
                 Measurements& measure) {
    const auto target_frames = duration_ms * kAudioSamplesPerMs;
    const auto deadline = monotonic_ms() + duration_ms + 1000;
    BoardCapture::Period period;
    auto last_data = monotonic_ms();
    while (!stopping.load(std::memory_order_relaxed) && measure.frames < target_frames &&
           monotonic_ms() < deadline) {
        const auto status = source.read(period);
        poll_device(runtime);
        if (status == BoardCapture::Result::Data) {
            const auto frames = static_cast<std::size_t>(
                std::min<std::uint64_t>(period.frames, target_frames - measure.frames));
            const auto end_ms = period.end_ms - (period.frames - frames) / kAudioSamplesPerMs;
            measure.frames += frames;
            last_data = monotonic_ms();
            measure.admitted += runtime.push_audio(period.pcm.data(), frames, end_ms);
        } else if (status == BoardCapture::Result::Overrun) {
            ++measure.overruns;
            runtime.audio_gap();
            if (!source.restart()) return false;
        } else if (status == BoardCapture::Result::Error || monotonic_ms() - last_data >= 1000) {
            return false;
        }
    }
    // Finish an in-flight result before shutting down the writer.
    const auto settle = monotonic_ms() + kSettleMs;
    auto stats = runtime.stats();
    while (stats.processed + stats.discarded + stats.inference_errors < stats.submitted &&
           monotonic_ms() < settle) {
        poll_device(runtime);
        std::this_thread::sleep_for(std::chrono::milliseconds(5));
        stats = runtime.stats();
    }
    return measure.frames == target_frames;
}
}  // namespace

int main(int argc, char** argv) {
    const unsigned seconds = argc == 6 ? read_number(argv[4]) : 0;
    const unsigned hop = argc == 6 ? read_number(argv[5]) : 0;
    if (seconds < 4 || seconds > 600 || (hop != 1000 && hop != 3000)) {
        std::cerr << "Usage: chirpcanvas_rv1103_smoke MODEL SCRATCH_DIR PCM_DEVICE SECONDS HOP_MS\n";
        return 2;
    }
    std::signal(SIGTERM, request_stop);
    std::signal(SIGINT, request_stop);
    umask(0077);

    auto inference = create_rknn_worker();
    InferenceArtifacts artifacts;
    artifacts.model_path = argv[1];
    const auto error = inference->init(artifacts);
    if (error != InferenceError::Ok) {
        std::cerr << "RKNN: " << inference_error_text(error) << '\n';
        return 1;
    }
    const std::string scratch(argv[2]);
    SqliteHitLogStore hits({30ULL * 24 * 60 * 60 * 1000, 4 * 1024 * 1024});
    SqliteConfigStore settings;
    HitLogBounds before;
    if (!hits.open((scratch + "/fixture-hits.db").c_str()) || !hits.bounds(before) ||
        !settings.open((scratch + "/fixture-config.db").c_str())) {
        std::cerr << "Unable to open diagnostic databases\n";
        return 1;
    }
    MemoryEventStorage summaries;
    HitLogRecorder recorder(hits);
    const HitLogFormat format{3000, static_cast<std::uint16_t>(hop), 1, 1, kDiagnosticRules};
    DeviceCore core(settings, summaries, {}, {}, &recorder, format);
    BindingService binding(settings);
    FactoryResetService reset(settings, core, binding);
    DeviceSession session(binding, core, reset, "ChirpCanvas", "diag");
    std::array<AssetInfo, kSpeciesCount> assets{};
    for (const auto& species : kSpeciesCatalog) assets[species.id] = species.asset;
    Measurements measure;
    auto loop = std::make_unique<DeviceRuntime>(core, reset, session, *inference,
        [&measure](const auto& result, auto& ids) { return measure.confirm_fixture(result, ids); });

    const auto board_utc = std::time(nullptr);
    constexpr UtcSeconds kFixtureEpoch = 1700000000;
    const UtcSeconds diagnostic_utc = board_utc >= kFixtureEpoch ? board_utc : kFixtureEpoch;
    if (!loop->start(monotonic_ms(), assets, {diagnostic_utc, TimeValidity::Valid})) return 1;
    BoardCapture capture;
    if (!capture.open(argv[3])) {
        std::perror("Unable to open ALSA capture");
        return 1;
    }

    const bool captured = capture_for(capture, *loop, seconds * 1000, measure);
    const bool flushed = loop->stop();
    const auto stats = loop->stats();
    const auto io = loop->log_stats();
    HitLogBounds after;
    const bool readable = hits.bounds(after);
    const auto hop_samples = hop * kAudioSamplesPerMs;
    const auto expected = 1 + (seconds * kAudioSampleRate - kPcmWindowSamples) / hop_samples;
    std::cout << "fixture=1 frames=" << measure.frames << " admitted=" << measure.admitted
              << " overrun=" << measure.overruns << " expected=" << expected
              << " submitted=" << stats.submitted << " processed=" << stats.processed
              << " busy=" << stats.skipped_busy << " discarded=" << stats.discarded
              << " inference_errors=" << stats.inference_errors << " hits=" << stats.accepted_hits
              << " rejected=" << stats.rejected_hits << " p95_ms=" << measure.p95()
              << " max_ms=" << stats.max_window_latency_ms << " io_failures=" << io.write_failures
              << " prune_failures=" << io.prune_failures << " before_seq=" << before.newest
              << " newest_seq=" << after.newest << " flushed=" << flushed << '\n';
    inference->shutdown();
    if (stopping.load(std::memory_order_relaxed)) return 130;
    return captured && readable && flushed && stats.submitted == expected &&
           measure.admitted == measure.frames &&
           stats.accepted_hits == stats.submitted && after.newest > before.newest &&
           !stats.skipped_busy && !measure.overruns && !io.write_failures && !io.prune_failures ? 0 : 1;
}
