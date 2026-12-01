#include "chirp/device_runtime.hpp"
#include "species_catalog.hpp"

#include <chrono>
#include <iostream>
#include <memory>

int main() {
    using namespace chirp;
    using namespace std::chrono_literals;

    std::cout << "HOST DEVICE LOOP: synthetic PCM and confirmed species\n";
    std::array<AssetInfo, kSpeciesCount> assets{};
    for (const auto& entry : kSpeciesCatalog) assets[entry.id] = entry.asset;

    MemoryConfigStore config;
    MemoryEventStorage events;
    DeviceCore core(config, events);
    BindingService binding(config);
    FactoryResetService reset(config, core, binding);
    DeviceSession session(binding, core, reset, "ChirpCanvas", "sim");
    HostMockInferenceWorker inference;
    if (inference.init({}) != InferenceError::Ok) return 1;
    const auto confirm_fixture = [](const InferenceWindowResult&, auto& ids) {
        ids[0] = 37;
        return 1;
    };
    auto runtime = std::make_unique<DeviceRuntime>(core, reset, session, inference, confirm_fixture);
    if (!runtime->start(0, assets, {1700000000, TimeValidity::Valid})) return 1;

    const std::array<std::int32_t, kAudioSamplesPerMs * 100> pcm{};
    for (MonotonicMs end = 100; end <= 3000; end += 100) {
        if (runtime->poll(end)) runtime->refresh_complete(end, true);
        runtime->push_audio(pcm.data(), pcm.size(), end);
    }
    const auto deadline = std::chrono::steady_clock::now() + 2s;
    while (runtime->stats().processed == 0 && std::chrono::steady_clock::now() < deadline) {
        runtime->poll(3000);
        std::this_thread::sleep_for(1ms);
    }

    const auto stats = runtime->stats();
    std::cout << "windows=" << stats.processed << " hits=" << stats.accepted_hits
              << " summaries=" << core.log().retained() << '\n';
    runtime->stop();
    inference.shutdown();
    return stats.accepted_hits == 1 ? 0 : 1;
}
