#pragma once
#include "chirp/config_store.hpp"

#include <array>
#include <cstddef>
#include <cstdint>
#include <optional>

namespace chirp {
// REC-01/REC-02: one persisted master switch plus one daily repeating plan.
// Minute granularity; start inclusive, end exclusive; end <= start means the
// segment ends on the next day. Per-segment mode would split the contract;
// the single mode applies to every added segment (REC-02).
enum class PlanMode : std::uint8_t { RecognizeWithin = 0, PauseWithin = 1 };

// Protocol maximum is an open question (待确认); this build cap is a test
// default and must be negotiated with the App before the schema freezes.
constexpr std::size_t kMaxPlanSegments = 16;
constexpr std::uint16_t kMinutesPerDay = 1440;

struct PlanSegment {
    std::uint16_t start_minute = 0;  // [0, 1440)
    std::uint16_t end_minute = 0;    // [0, 1440); == start rejected; < start -> next day
};

struct RecognitionPlan {
    bool enabled = true;
    PlanMode mode = PlanMode::PauseWithin;  // prototype default: empty pause list
    std::uint8_t segment_count = 0;
    std::array<PlanSegment, kMaxPlanSegments> segments{};

    std::size_t size() const noexcept { return segment_count; }
};

enum class PlanValidation : std::uint8_t {
    Ok = 0,
    TooManySegments,
    SegmentRange,   // start/end outside [0,1440) or start == end
    SegmentRepeat,  // a segment fully duplicates an earlier one
    InvalidMode,
};

// Full-config validation (REC-02 suggests whole-config commits so the device
// never briefly runs a half-updated plan).
PlanValidation validate_plan(const RecognitionPlan& plan) noexcept;

// Truth table from the requirements. Overlapping segments unite (建议 accepted
// in draft). Empty union: RecognizeWithin plans pause all day, PauseWithin
// plans run all day while enabled; a disabled master switch always stops.
bool recognition_active(const RecognitionPlan& plan, std::uint16_t minute_of_day) noexcept;

// Persisted service. replace() validates first and then persists; any failure
// keeps the previously stored plan readable (REC-02: device keeps the last
// valid plan on invalid config or send failure).
class PlanService {
public:
    explicit PlanService(ConfigStore& store) : store_(store) {}
    // A missing record uses the first-boot default. An unreadable record
    // cannot tell us whether the owner stopped recognition.
    std::optional<RecognitionPlan> read() const;
    // Returns false (state unchanged) on invalid plan or persistence failure.
    bool replace(const RecognitionPlan& plan);
    bool set_enabled(bool enabled);

private:
    ConfigStore& store_;
};
}  // namespace chirp
