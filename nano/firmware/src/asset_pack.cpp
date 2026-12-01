#include "chirp/asset_pack.hpp"

#include <cstdio>
#include <cstring>

namespace chirp {
namespace {
bool parse_line(const char* line, std::uint16_t& index, AssetPackEntry& entry,
                char (&path)[256]) {
    // index,size_class,bytes,path
    unsigned parsed_index = 0;
    char size_class = 0;
    unsigned long long bytes = 0;
    if (std::sscanf(line, "%u,%c,%llu,%255[^\r\n]", &parsed_index, &size_class, &bytes, path) != 4) {
        return false;
    }
    if (parsed_index >= kAssetPackEntries) return false;
    SizeClass size = SizeClass::Small;
    if (size_class == 's') size = SizeClass::Small;
    else if (size_class == 'm') size = SizeClass::Medium;
    else if (size_class == 'l') size = SizeClass::Large;
    else return false;
    index = static_cast<std::uint16_t>(parsed_index);
    entry.available = true;
    entry.size = size;
    entry.bytes = bytes;
    return path[0] != '\0';
}

bool file_matches(const char* root, const char* relative, std::uint64_t expected_bytes) {
    char full[512];
    if (std::snprintf(full, sizeof(full), "%s/%s", root, relative) >= static_cast<int>(sizeof(full))) {
        return false;
    }
    std::FILE* file = std::fopen(full, "rb");
    if (file == nullptr) return false;
    std::fseek(file, 0, SEEK_END);
    const long size = std::ftell(file);
    std::fclose(file);
    return size >= 0 && static_cast<std::uint64_t>(size) == expected_bytes;
}
}  // namespace

const AssetPackEntry& AssetPack::entry(std::uint16_t deployment_index) const {
    return entries_[deployment_index < kAssetPackEntries ? deployment_index : 0];
}

bool AssetPack::load_manifest(const char* manifest_path) {
    if (manifest_path == nullptr) return false;
    entries_.fill(AssetPackEntry{});
    resolved_ = 0;
    std::FILE* file = std::fopen(manifest_path, "rb");
    if (file == nullptr) return false;
    char line[512];
    bool ok = true;
    while (std::fgets(line, sizeof(line), file) != nullptr) {
        if (line[0] == '\0' || line[0] == '#' || line[0] == '\n' || line[0] == '\r') continue;
        std::uint16_t index = 0;
        AssetPackEntry entry;
        char path[256];
        if (!parse_line(line, index, entry, path)) {
            ok = false;
            break;
        }
        if (entries_[index].available) {
            ok = false;  // duplicate index
            break;
        }
        entries_[index] = entry;
        ++resolved_;
    }
    ok = ok && !std::ferror(file);
    std::fclose(file);
    if (!ok || resolved_ != kAssetPackEntries) {
        entries_.fill(AssetPackEntry{});
        resolved_ = 0;
        return false;
    }
    return true;
}

bool AssetPack::verify_files_with_paths(const char* manifest_path, const char* root) {
    if (!complete() || manifest_path == nullptr || root == nullptr) return false;
    std::FILE* file = std::fopen(manifest_path, "rb");
    if (file == nullptr) return false;
    char line[512];
    std::array<bool, kAssetPackEntries> seen{};
    std::size_t verified = 0;
    bool ok = true;
    while (ok && std::fgets(line, sizeof(line), file) != nullptr) {
        if (line[0] == '\0' || line[0] == '#' || line[0] == '\n' || line[0] == '\r') continue;
        std::uint16_t index = 0;
        AssetPackEntry entry;
        char path[256];
        if (!parse_line(line, index, entry, path) || seen[index] ||
            entry.bytes != entries_[index].bytes || entry.size != entries_[index].size ||
            !file_matches(root, path, entry.bytes)) {
            ok = false;
            break;
        }
        seen[index] = true;
        ++verified;
    }
    ok = ok && !std::ferror(file);
    std::fclose(file);
    return ok && verified == kAssetPackEntries;
}
}  // namespace chirp
