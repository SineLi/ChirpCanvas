#pragma once
#include "chirp/activity.hpp"

#include <array>
#include <cstdint>

namespace chirp {
// Factory asset pack contract (§7): every deployment_index 0..255 must resolve
// to a processed artwork, readable offline. The manifest is plain CSV with one
// line per index: `index,size_class,bytes,relative_path` where size_class is
// s|m|l and bytes is the exact file size. Production hashes are verified by
// the pack build script; boot-time verification here checks sizes (cheap) and
// completeness (mandatory).
constexpr std::size_t kAssetPackEntries = 256;

struct AssetPackEntry {
    bool available = false;
    SizeClass size = SizeClass::Small;
    std::uint64_t bytes = 0;
};

class AssetPack {
public:
    // Parses the manifest. Returns false when any line is malformed, an index
    // is out of range, an index repeats, or some index is missing entirely.
    bool load_manifest(const char* manifest_path);
    // Verifies every manifest-referenced file exists under `root` with the
    // recorded size. Requires load_manifest() first; returns false on the
    // first mismatch.
    bool verify_files_with_paths(const char* manifest_path, const char* root);
    const AssetPackEntry& entry(std::uint16_t deployment_index) const;
    bool complete() const noexcept { return resolved_ == kAssetPackEntries; }
    std::size_t resolved() const noexcept { return resolved_; }

private:
    std::array<AssetPackEntry, kAssetPackEntries> entries_{};
    std::size_t resolved_ = 0;
};
}  // namespace chirp
