#include "chirp/recognition_plan.hpp"

#include <cstring>

namespace chirp {
namespace {
constexpr std::uint8_t kVersion = 1;
constexpr std::size_t kSegmentBytes = 4;

bool segment_active(const PlanSegment& segment, std::uint16_t minute) noexcept {
    if (segment.end_minute > segment.start_minute) {
        return minute >= segment.start_minute && minute < segment.end_minute;
    }
    // Cross-midnight: [start, 1440) plus [0, end).
    return minute >= segment.start_minute || minute < segment.end_minute;
}

void sort_segments(RecognitionPlan& plan) noexcept {
    // Simple insertion sort; kMaxPlanSegments is tiny.
    for (std::size_t i = 1; i < plan.segment_count; ++i) {
        const auto key = plan.segments[i];
        std::size_t j = i;
        while (j > 0 && plan.segments[j - 1].start_minute > key.start_minute) {
            plan.segments[j] = plan.segments[j - 1];
            --j;
        }
        plan.segments[j] = key;
    }
}
}  // namespace

PlanValidation validate_plan(const RecognitionPlan& plan) noexcept {
    if (plan.mode != PlanMode::RecognizeWithin && plan.mode != PlanMode::PauseWithin) {
        return PlanValidation::InvalidMode;
    }
    if (plan.segment_count > kMaxPlanSegments) return PlanValidation::TooManySegments;
    for (std::size_t i = 0; i < plan.segment_count; ++i) {
        const auto& segment = plan.segments[i];
        if (segment.start_minute >= kMinutesPerDay || segment.end_minute >= kMinutesPerDay ||
            segment.start_minute == segment.end_minute) {
            return PlanValidation::SegmentRange;
        }
        for (std::size_t j = 0; j < i; ++j) {
            const auto& earlier = plan.segments[j];
            if (earlier.start_minute == segment.start_minute &&
                earlier.end_minute == segment.end_minute) {
                return PlanValidation::SegmentRepeat;
            }
        }
    }
    return PlanValidation::Ok;
}

bool recognition_active(const RecognitionPlan& plan, std::uint16_t minute_of_day) noexcept {
    if (!plan.enabled) return false;  // REC-01: off stays off until re-enabled
    if (minute_of_day >= kMinutesPerDay) return false;
    bool in_union = false;
    for (std::size_t i = 0; i < plan.segment_count && !in_union; ++i) {
        in_union = segment_active(plan.segments[i], minute_of_day);
    }
    return plan.mode == PlanMode::RecognizeWithin ? in_union : !in_union;
}

std::optional<RecognitionPlan> PlanService::read() const {
    std::uint8_t raw[kMaxRecordBytes];
    std::size_t total = 0;
    const auto status = store_.read_record(kRecPlan, raw, sizeof(raw), total);
    if (status == ConfigReadStatus::Missing) return RecognitionPlan{};
    if (status != ConfigReadStatus::Found) return std::nullopt;

    std::uint8_t decoded[kMaxRecordBytes];
    std::size_t size = 0;
    if (!decode_record(raw, total, decoded, sizeof(decoded), size) ||
        size < 4 || decoded[0] != kVersion || decoded[1] > 1 || decoded[2] > 1) {
        return std::nullopt;
    }
    const std::size_t count = decoded[3];
    if (count > kMaxPlanSegments || size != 4 + count * kSegmentBytes) return std::nullopt;

    RecognitionPlan plan;
    plan.enabled = decoded[1] != 0;
    plan.mode = static_cast<PlanMode>(decoded[2]);
    plan.segment_count = static_cast<std::uint8_t>(count);
    for (std::size_t i = 0; i < count; ++i) {
        const std::uint8_t* p = decoded + 4 + i * kSegmentBytes;
        plan.segments[i] = {get_u16(p), get_u16(p + 2)};
    }
    if (validate_plan(plan) != PlanValidation::Ok) return std::nullopt;
    return plan;
}

bool PlanService::replace(const RecognitionPlan& candidate) {
    if (validate_plan(candidate) != PlanValidation::Ok) return false;
    RecognitionPlan sorted = candidate;
    sort_segments(sorted);
    std::uint8_t payload[4 + kMaxPlanSegments * kSegmentBytes];
    payload[0] = kVersion;
    payload[1] = sorted.enabled ? 1 : 0;
    payload[2] = sorted.mode == PlanMode::RecognizeWithin ? 0 : 1;
    payload[3] = sorted.segment_count;
    for (std::size_t i = 0; i < sorted.segment_count; ++i) {
        std::uint8_t* p = payload + 4 + i * kSegmentBytes;
        put_u16(p, sorted.segments[i].start_minute);
        put_u16(p + 2, sorted.segments[i].end_minute);
    }
    std::uint8_t raw[kMaxRecordBytes];
    const std::size_t total =
        encode_record(payload, 4 + sorted.segment_count * kSegmentBytes, raw, sizeof(raw));
    if (total == 0 || !store_.write(kRecPlan, raw, total)) return false;
    return true;
}

bool PlanService::set_enabled(bool enabled) {
    auto plan = read();
    if (!plan) return false;
    plan->enabled = enabled;
    return replace(*plan);
}
}  // namespace chirp
