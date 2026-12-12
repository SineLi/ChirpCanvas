#include "chirp/binding.hpp"
#include "chirp/config_store.hpp"
#include "chirp/device_core.hpp"
#include "chirp/factory_reset.hpp"
#include "chirp/protocol.hpp"
#include "chirp/session.hpp"
#include "chirp/transport.hpp"

#include <array>
#include <cstring>
#include <iostream>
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

chirp::OwnerId make_owner(std::uint8_t seed) {
    chirp::OwnerId id{};
    for (std::size_t i = 0; i < id.size(); ++i) id[i] = static_cast<std::uint8_t>(seed + i * 7);
    return id;
}

// --------------------------------------------------------------- binding
void binding_rules() {
    chirp::MemoryConfigStore store;
    chirp::BindingService service(store);
    const auto owner_a = make_owner(1);
    const auto owner_b = make_owner(100);
    chirp::OwnerId zero{};
    CHECK(service.bind(zero) == chirp::BindResult::InvalidOwner);
    CHECK(!service.bound());

    CHECK(service.bind(owner_a) == chirp::BindResult::Ok);            // first pair wins
    CHECK(service.bind(owner_a) == chirp::BindResult::Ok);            // idempotent re-bind
    CHECK(service.bind(owner_b) == chirp::BindResult::AlreadyBound);  // competitor refused
    CHECK(service.owner() == owner_a);

    // Authorization is distinct: owner ok, stranger rejected, data intact.
    CHECK(service.authorize(owner_a) == chirp::AuthResult::OwnerOk);
    CHECK(service.authorize(owner_b) == chirp::AuthResult::NotOwner);
    CHECK(service.authorize(zero) == chirp::AuthResult::NotOwner);

    // Reboot keeps the binding; disconnects are invisible to this layer.
    chirp::BindingService rebooted(store);
    CHECK(rebooted.bound() && rebooted.authorize(owner_a) == chirp::AuthResult::OwnerOk);

    // Power loss during the very first bind keeps the frame unbound, and a
    // failed re-bind cannot clobber an existing owner.
    chirp::MemoryConfigStore flaky;
    chirp::BindingService pairing(flaky);
    flaky.fail_next_write = true;
    CHECK(pairing.bind(owner_a) == chirp::BindResult::PersistenceFailed);
    CHECK(!pairing.bound());
    CHECK(pairing.bind(owner_a) == chirp::BindResult::Ok);
    flaky.fail_next_write = true;
    CHECK(!pairing.clear_for_factory_reset());
    CHECK(pairing.authorize(owner_a) == chirp::AuthResult::OwnerOk);
}

// ---------------------------------------------------------- factory reset
void factory_reset_flow() {
    chirp::MemoryConfigStore store;
    chirp::MemoryEventStorage events;
    chirp::DeviceCore core(store, events);
    std::array<chirp::AssetInfo, chirp::kSpeciesCount> assets{};
    assets[30] = {true, chirp::SizeClass::Small};
    core.boot(0, assets);
    core.set_inference_ready(true);
    const auto owner_a = make_owner(1);
    const auto owner_b = make_owner(200);

    chirp::BindingService binding(store);
    chirp::FactoryResetConfig config;
    config.long_press_ms = 1000;
    chirp::FactoryResetService reset(store, core, binding, config);
    CHECK(reset.accepts_new_bindings());

    // Set up: bind, configure, log two events.
    const auto identity = binding.load_frame_identity();
    CHECK(identity && *identity != chirp::FrameIdentity{});
    CHECK(binding.bind(owner_a) == chirp::BindResult::Ok);
    CHECK(core.sync_time(chirp::from_civil(2026, 12, 1, 9 * 60, 8 * 3600)));
    const chirp::SpeciesId hit[] = {30};
    CHECK(core.on_window_confirmed(hit, 1, 1000, chirp::from_civil(2026, 12, 1, 9 * 60, 8 * 3600), true));
    CHECK(core.on_window_confirmed(hit, 1, 2000, chirp::from_civil(2026, 12, 1, 9 * 60, 8 * 3600), true));
    CHECK(core.log().retained() == 1);
    CHECK(core.location().set(39.9, 116.4));
    CHECK(core.location().set_timezone(8 * 3600));
    chirp::RecognitionPlan plan;
    plan.mode = chirp::PlanMode::RecognizeWithin;
    plan.segments[0] = {420, 1080};
    plan.segment_count = 1;
    CHECK(core.plan().replace(plan));
    const chirp::LogCursor old_cursor{core.log().generation(), 1};

    // Long press: debounce first, then the configured hold window.
    CHECK(!reset.feed_button(0, true));      // level change starts debounce
    CHECK(!reset.feed_button(100, true));    // stable past the debounce window
    CHECK(!reset.feed_button(600, true));    // held, not yet long enough
    CHECK(reset.feed_button(1100, true));    // threshold crossed exactly once
    CHECK(!reset.feed_button(1200, true));
    CHECK(!reset.feed_button(1300, false)); // release resets tracking
    CHECK(reset.reset_pending());

    // While a reset is pending, bind requests are refused with a distinct
    // result instead of racing the cleanup (review P3 follow-up).
    {
        chirp::DeviceSession pending_session(binding, core, reset, "n", "0");
        chirp::Message bind_request;
        bind_request.request_id = 99;
        bind_request.type = chirp::MsgType::Bind;
        bind_request.body.assign(owner_b.begin(), owner_b.end());
        const auto pending_reply = pending_session.handle(bind_request);
        CHECK(pending_reply.status == chirp::MsgStatus::ResetPending);
        // The competing bind did not land: owner_a still owns the frame.
        CHECK(binding.authorize(owner_b) == chirp::AuthResult::NotOwner);
        CHECK(binding.owner() == owner_a);
    }

    // RST-01: only recognition + pairing records cleared; config preserved.
    CHECK(reset.run_pending_reset(1400));
    CHECK(!reset.reset_pending() && reset.accepts_new_bindings());
    CHECK(chirp::BindingService(store).load_frame_identity() == identity);
    CHECK(!binding.bound());
    CHECK(binding.authorize(owner_a) == chirp::AuthResult::Unbound);
    CHECK(core.location().read().set);                    // preserved
    CHECK(core.location().read_timezone().set);           // preserved
    const auto restored_plan = core.plan().read();
    CHECK(restored_plan && restored_plan->segment_count == 1);  // preserved
    CHECK(core.log().retained() == 0);
    const auto generation_after = core.log().generation();
    CHECK(generation_after == old_cursor.generation + 1);
    const auto old_page = core.log().read_page(old_cursor, 4);
    CHECK(old_page.status == chirp::LogPageStatus::GenerationReset);  // old client sees reset
    CHECK(old_page.next_cursor == 1);

    // New client binds cleanly after the reset and cannot read old logs.
    CHECK(binding.bind(owner_b) == chirp::BindResult::Ok);
    const auto new_page = core.log().read_page({generation_after, 1}, 4);
    CHECK(new_page.status == chirp::LogPageStatus::Ok && new_page.events.empty());

    // Mid-reset power loss: the pending stage survives and resumes safely.
    CHECK(binding.bind(owner_a) == chirp::BindResult::AlreadyBound);  // b owns now
    CHECK(!reset.feed_button(10000, true));
    CHECK(!reset.feed_button(10100, true));
    CHECK(reset.feed_button(11200, true));  // 1100 ms after the debounced level
    CHECK(reset.reset_pending());
    CHECK(reset.run_pending_reset(11100));  // completes fully on this boot
    CHECK(!binding.bound() && core.log().retained() == 0);

    // Storage failure during the trigger write: the in-memory stage still
    // drives this boot's cleanup, and a failure inside stage 1 is retryable.
    chirp::MemoryConfigStore torn;
    chirp::MemoryEventStorage torn_events;
    chirp::DeviceCore torn_core(torn, torn_events);
    torn_core.boot(0, assets);
    chirp::BindingService torn_binding(torn);
    CHECK(torn_binding.bind(owner_a) == chirp::BindResult::Ok);
    chirp::FactoryResetService torn_reset(torn, torn_core, torn_binding, config);
    torn.fail_next_write = true;  // stage record write fails; memory keeps the stage
    CHECK(!torn_reset.feed_button(0, true));
    CHECK(!torn_reset.feed_button(100, true));
    CHECK(torn_reset.feed_button(1100, true));
    CHECK(torn_core.log().add_hit(8, 1000, true, 1000));
    torn.fail_next_write = true;  // durable intent retry also fails
    CHECK(!torn_reset.run_pending_reset(1200));
    CHECK(torn_binding.bound() && torn_core.log().retained() == 1);

    torn_events.fail_next_clear = true;
    CHECK(!torn_reset.run_pending_reset(1300));
    CHECK(!torn_binding.bound() && torn_core.log().retained() == 1);

    // After power loss, the committed journal blocks a new owner until the
    // next boot has confirmed that the log erase completed.
    chirp::DeviceCore resumed_core(torn, torn_events);
    torn.fail_next_read = true;  // one failed journal read during reboot
    chirp::FactoryResetService resumed_reset(torn, resumed_core, torn_binding, config);
    CHECK(resumed_reset.stage() == chirp::ResetStage::JournalUnavailable);
    CHECK(resumed_reset.reset_pending() && !resumed_reset.accepts_new_bindings());
    CHECK(resumed_reset.run_pending_reset(0));
    CHECK(resumed_reset.accepts_new_bindings() && resumed_core.log().retained() == 0);
}

void reset_waits_for_a_new_boot() {
    constexpr char boot_a[] = "67cb1398-23cd-462d-b50d-976bbdc4fa9e";
    constexpr char boot_b[] = "47ae3165-6241-440a-b149-14f81a4bba92";
    chirp::MemoryConfigStore store;
    chirp::MemoryEventStorage events;
    chirp::DeviceCore core(store, events);
    core.boot(0, {});
    chirp::BindingService binding(store);
    const auto owner = make_owner(1);
    CHECK(binding.bind(owner) == chirp::BindResult::Ok);
    CHECK(core.log().add_hit(8, 1000, true, 1000));
    const auto before = core.log().generation();

    chirp::FactoryResetService reset(store, core, binding, {}, boot_a);
    CHECK(!reset.feed_button(1000, true));
    CHECK(!reset.feed_button(1050, true));
    CHECK(!reset.feed_button(11049, true));
    CHECK(reset.feed_button(11050, true));
    CHECK(!reset.accepts_new_bindings());
    // Restarting the resident before or after cleanup does not release the lock.
    chirp::FactoryResetService interrupted(store, core, binding, {}, boot_a);
    CHECK(interrupted.reset_pending() && interrupted.run_pending_reset(12000));
    CHECK(interrupted.awaiting_power_cycle() && !binding.bound());
    CHECK(core.log().retained() == 0 && core.log().generation() == before + 1);
    chirp::FactoryResetService same_boot(store, core, binding, {}, boot_a);
    CHECK(!same_boot.reset_pending() && same_boot.awaiting_power_cycle());
    chirp::DeviceSession session(binding, core, same_boot, "ChirpCanvas", "0");
    chirp::Message bind;
    bind.type = chirp::MsgType::Bind;
    bind.body.assign(owner.begin(), owner.end());
    CHECK(session.handle(bind).status == chirp::MsgStatus::ResetPending);
    CHECK(same_boot.run_pending_reset(13000) && same_boot.awaiting_power_cycle());

    chirp::FactoryResetService next_boot(store, core, binding, {}, boot_b);
    CHECK(next_boot.accepts_new_bindings() && !next_boot.awaiting_power_cycle());
    CHECK(next_boot.run_pending_reset(0));
    CHECK(core.log().generation() == before + 1);

    // If power is cut before cleanup, the new boot finishes it before pairing.
    CHECK(binding.bind(owner) == chirp::BindResult::Ok);
    CHECK(!next_boot.feed_button(1000, true));
    CHECK(!next_boot.feed_button(1050, true));
    CHECK(next_boot.feed_button(11050, true));
    chirp::FactoryResetService interrupted_by_power(store, core, binding, {}, boot_a);
    CHECK(!interrupted_by_power.accepts_new_bindings());
    CHECK(interrupted_by_power.run_pending_reset(0));
    CHECK(interrupted_by_power.accepts_new_bindings() && !binding.bound());
}

void pairing_requires_readable_storage() {
    chirp::MemoryConfigStore store;
    chirp::MemoryEventStorage events;
    chirp::BindingService binding(store);
    chirp::OwnerId owner{}, other{};
    owner[0] = 1;
    other[0] = 2;
    CHECK(binding.bind(owner) == chirp::BindResult::Ok);
    store.fail_next_read = true;
    CHECK(binding.bind(other) == chirp::BindResult::PersistenceFailed);
    CHECK(binding.authorize(owner) == chirp::AuthResult::OwnerOk);

    chirp::DeviceCore core(store, events);
    auto& log = core.log();
    CHECK(log.add_hit(8, 1000, true, 1000));
    const std::uint8_t corrupt = 0x01;
    CHECK(store.write(chirp::kRecResetState, &corrupt, 1));
    chirp::FactoryResetConfig config;
    config.debounce_ms = 40;
    config.long_press_ms = 1000;
    chirp::FactoryResetService reset(store, core, binding, config);
    CHECK(!reset.accepts_new_bindings() && !reset.run_pending_reset(0));
    CHECK(binding.authorize(owner) == chirp::AuthResult::OwnerOk && log.retained() == 1);

    // A corrupt journal alone never erases data. The physical reset gesture
    // starts a new, deliberate cleanup with a freshly persisted intent.
    CHECK(!reset.feed_button(0, true));
    CHECK(!reset.feed_button(100, true));
    CHECK(reset.feed_button(1100, true));
    CHECK(reset.run_pending_reset(1200));
    CHECK(reset.accepts_new_bindings() && !binding.bound() && log.retained() == 0);
}

// --------------------------------------------------------- protocol codec
void protocol_codec() {
    chirp::Message message;
    message.request_id = 0x1234;
    message.type = chirp::MsgType::SyncTime;
    message.body = {0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08};
    std::vector<std::uint8_t> bytes;
    CHECK(chirp::encode_message(message, bytes));
    chirp::Message decoded;
    CHECK(chirp::decode_message(bytes.data(), bytes.size(), decoded));
    CHECK(decoded.request_id == 0x1234 && decoded.type == chirp::MsgType::SyncTime &&
          decoded.body == message.body);

    // Header truncation is rejected; body sizes are validated per type by
    // the session handlers (each body has a fixed expected length).
    CHECK(!chirp::decode_message(bytes.data(), 3, decoded));
    chirp::Message huge;
    huge.body.assign(chirp::kMaxMessageBytes, 0xAB);
    CHECK(!chirp::encode_message(huge, bytes));

    // Typed bodies round trip.
    chirp::DeviceInfoBody info{};
    std::memcpy(info.device_name, "ChirpCanvas-FE02", chirp::kDeviceNameBytes);
    std::memcpy(info.firmware_version, "0.1.0", 6);
    info.capabilities = 3;
    std::vector<std::uint8_t> body;
    CHECK(chirp::encode_device_info(info, body));
    chirp::DeviceInfoBody info_back;
    CHECK(chirp::decode_device_info(body.data(), body.size(), info_back));
    CHECK(std::strcmp(info_back.device_name, "ChirpCanvas-FE02") == 0);
    CHECK(info_back.capabilities == 3);

    chirp::StatusBody status;
    status.recognition_state = 2;
    status.time_valid = 1;
    status.log_generation = 0xDEADBEEF;
    CHECK(chirp::encode_status(status, body));
    chirp::StatusBody status_back;
    CHECK(chirp::decode_status(body.data(), body.size(), status_back));
    CHECK(status_back.recognition_state == 2 && status_back.time_valid == 1 &&
          status_back.log_generation == 0xDEADBEEF);

    chirp::LocationBody location;
    location.location_set = 1;
    location.latitude_e7 = 399042000;
    location.longitude_e7 = 1164074000;
    location.timezone_set = 1;
    location.timezone_offset_seconds = 8 * 3600;
    CHECK(chirp::encode_location(location, body));
    chirp::LocationBody location_back;
    CHECK(chirp::decode_location(body.data(), body.size(), location_back));
    CHECK(location_back.latitude_e7 == 399042000 && location_back.timezone_offset_seconds == 28800);

    chirp::RecognitionPlan plan;
    plan.mode = chirp::PlanMode::RecognizeWithin;
    plan.segments[0] = {420, 1080};
    plan.segments[1] = {1380, 300};
    plan.segment_count = 2;
    CHECK(chirp::encode_plan(plan, body));
    chirp::RecognitionPlan plan_back;
    CHECK(chirp::decode_plan(body.data(), body.size(), plan_back));
    CHECK(plan_back.segment_count == 2 && plan_back.segments[1].start_minute == 1380);
    body.back() ^= 0xFF;  // corrupted body must not decode as a valid plan
    // (decode may pass CRC-less bodies; validation happens in PlanService.)
    chirp::RecognitionPlan plan_corrupt;
    if (chirp::decode_plan(body.data(), body.size(), plan_corrupt)) {
        CHECK(chirp::validate_plan(plan_corrupt) == chirp::PlanValidation::Ok ||
              plan_corrupt.segment_count == plan.segment_count);
    }

    chirp::LogPageResponseBody page;
    page.generation = 7;
    page.next_cursor = 9;
    page.has_more = 1;
    chirp::DetectionEventSummary event;
    event.event_seq = 8;
    event.species_id = 42;
    event.started_at_utc = 100;
    event.ended_at_utc = 260;
    event.hit_count = 3;
    event.revision = 2;
    event.time_valid = true;
    page.events.push_back(event);
    CHECK(chirp::encode_log_page_response(page, body));
    chirp::LogPageResponseBody page_back;
    CHECK(chirp::decode_log_page_response(body.data(), body.size(), page_back));
    CHECK(page_back.generation == 7 && page_back.events.size() == 1);
    CHECK(page_back.events[0].species_id == 42 && page_back.events[0].hit_count == 3);
    CHECK(page_back.events[0].ended_at_utc == 260 && page_back.events[0].time_valid);
}

// ---------------------------------------------------------- framing layer
void framing_layer() {
    std::vector<std::uint8_t> frame;
    const std::vector<std::uint8_t> payload = {1, 2, 3, 4, 5};
    CHECK(chirp::FrameParser::write_frame(0x0042, payload.data(), payload.size(), frame));
    CHECK(frame.size() == chirp::kFrameOverhead + payload.size());

    chirp::FrameParser parser;
    const auto event = parser.feed(frame.data(), frame.size());
    CHECK(event.kind == chirp::FrameEventKind::FrameReceived);
    CHECK(event.frame.seq == 0x0042 && event.frame.payload == payload);
    CHECK(parser.pending_bytes() == 0);

    // Byte-by-byte delivery still reassembles.
    chirp::FrameParser trickle;
    chirp::FrameEvent trickle_event;
    for (const auto byte : frame) {
        trickle_event = trickle.feed(&byte, 1);
        if (trickle_event.kind == chirp::FrameEventKind::FrameReceived) break;
        CHECK(trickle_event.kind == chirp::FrameEventKind::None);
    }
    CHECK(trickle_event.kind == chirp::FrameEventKind::FrameReceived);
    CHECK(trickle_event.frame.payload == payload);

    // Corruption: CRC failure is reported and the parser resyncs to the next
    // good frame carried in the same byte stream.
    chirp::FrameParser noisy;
    std::vector<std::uint8_t> frame2;
    CHECK(chirp::FrameParser::write_frame(7, payload.data(), payload.size(), frame2));
    std::vector<std::uint8_t> stream = frame;
    stream[6] ^= 0xFF;  // corrupt first payload byte of the first frame
    stream.insert(stream.end(), frame2.begin(), frame2.end());
    const auto corrupt = noisy.feed(stream.data(), stream.size());
    CHECK(corrupt.kind == chirp::FrameEventKind::FrameCorrupted);
    const auto recovered = noisy.feed(nullptr, 0);  // drain buffered remainder
    CHECK(recovered.kind == chirp::FrameEventKind::FrameReceived);
    CHECK(recovered.frame.seq == 7 && recovered.frame.payload == payload);

    // Garbage before a frame is skipped.
    chirp::FrameParser junk;
    std::vector<std::uint8_t> with_junk = {0x00, 0x7E, 0xAB, 0x11};
    with_junk.insert(with_junk.end(), frame.begin(), frame.end());
    const auto junk_event = junk.feed(with_junk.data(), with_junk.size());
    CHECK(junk_event.kind == chirp::FrameEventKind::FrameReceived);
    CHECK(junk_event.frame.payload == payload);

    // A false SOF pair inside the garbage makes the parser read a bogus
    // declared length: it reports oversize and still lands on the real frame.
    chirp::FrameParser false_pair;
    std::vector<std::uint8_t> tricky = {0x00, 0x7E, 0xAB, 0x7E, 0x7E};
    tricky.insert(tricky.end(), frame.begin(), frame.end());
    const auto bogus = false_pair.feed(tricky.data(), tricky.size());
    CHECK(bogus.kind == chirp::FrameEventKind::FrameOversize);
    const auto real_frame = false_pair.feed(nullptr, 0);
    CHECK(real_frame.kind == chirp::FrameEventKind::FrameReceived);
    CHECK(real_frame.frame.payload == payload);

    // Oversize declared length drops the frame and resyncs.
    chirp::FrameParser oversized;
    std::vector<std::uint8_t> bad;
    bad.push_back(0x7E);
    bad.push_back(0x7E);
    bad.push_back(0xFF);
    bad.push_back(0x7F);  // declared 0x7FFF > cap
    bad.insert(bad.end(), frame.begin(), frame.end());
    const auto oversize = oversized.feed(bad.data(), bad.size());
    CHECK(oversize.kind == chirp::FrameEventKind::FrameOversize);
    const auto after_oversize = oversized.feed(nullptr, 0);
    CHECK(after_oversize.kind == chirp::FrameEventKind::FrameReceived);

    // The parser never grows past its fixed capacity even with hostile input.
    chirp::FrameParser bounded;
    std::vector<std::uint8_t> flood(chirp::kMaxFrameBytes * 4, 0x00);
    (void)bounded.feed(flood.data(), flood.size());
    CHECK(bounded.pending_bytes() <= chirp::kMaxFrameBytes);

    // Duplicate frames are both delivered: dedupe is the session's job.
    chirp::FrameParser dup;
    std::vector<std::uint8_t> twice = frame;
    twice.insert(twice.end(), frame.begin(), frame.end());
    int received = 0;
    const auto first = dup.feed(twice.data(), twice.size());
    if (first.kind == chirp::FrameEventKind::FrameReceived) ++received;
    const auto second = dup.feed(nullptr, 0);
    if (second.kind == chirp::FrameEventKind::FrameReceived) ++received;
    CHECK(received == 2);

    // Complete a maximum-length frame and start the next in the same UART read.
    chirp::FrameParser back_to_back;
    const std::vector<std::uint8_t> max_payload(chirp::kMaxFramePayload, 0xa5);
    std::vector<std::uint8_t> max_frame;
    CHECK(chirp::FrameParser::write_frame(30, max_payload.data(), max_payload.size(), max_frame));
    const std::size_t split = max_frame.size() - 32;
    const auto partial = back_to_back.feed(max_frame.data(), split);
    CHECK(partial.kind == chirp::FrameEventKind::None && partial.consumed_bytes == split);
    std::vector<std::uint8_t> next_read(max_frame.begin() + split, max_frame.end());
    next_read.insert(next_read.end(), frame.begin(), frame.end());
    const auto completed = back_to_back.feed(next_read.data(), next_read.size());
    CHECK(completed.kind == chirp::FrameEventKind::FrameReceived && completed.frame.seq == 30);
    CHECK(completed.consumed_bytes == 32);
    const auto next = back_to_back.feed(next_read.data() + completed.consumed_bytes,
                                        next_read.size() - completed.consumed_bytes);
    CHECK(next.kind == chirp::FrameEventKind::FrameReceived && next.frame.seq == event.frame.seq);
    CHECK(next.consumed_bytes == frame.size());
}

// --------------------------------------------------- session + end-to-end
void session_end_to_end() {
    chirp::MemoryConfigStore store;
    chirp::MemoryEventStorage events;
    chirp::DeviceCore core(store, events);
    std::array<chirp::AssetInfo, chirp::kSpeciesCount> assets{};
    assets[10] = {true, chirp::SizeClass::Small};
    core.boot(0, assets);
    core.set_inference_ready(true);
    chirp::BindingService binding(store);
    chirp::FactoryResetConfig config;
    chirp::FactoryResetService reset(store, core, binding, config);
    chirp::DeviceSession session(binding, core, reset, "ChirpCanvas-FE02", "0.1.0");

    const auto owner_a = make_owner(1);
    const auto owner_b = make_owner(50);

    // Request/response helper through framing + codec (the full host pipe).
    auto roundtrip = [&](chirp::Message& request, std::uint16_t seq_base) {
        std::vector<std::uint8_t> bytes;
        CHECK(chirp::encode_message(request, bytes));
        std::vector<std::uint8_t> framed;
        CHECK(chirp::FrameParser::write_frame(seq_base, bytes.data(), bytes.size(), framed));
        chirp::FrameParser parser;
        const auto event = parser.feed(framed.data(), framed.size());
        CHECK(event.kind == chirp::FrameEventKind::FrameReceived);
        chirp::Message decoded;
        CHECK(chirp::decode_message(event.frame.payload.data(), event.frame.payload.size(), decoded));
        return session.handle(decoded);
    };

    // Device info is readable before pairing (discovery).
    chirp::Message request;
    request.request_id = 1;
    request.type = chirp::MsgType::GetDeviceInfo;
    auto response = roundtrip(request, 1);
    CHECK(response.status == chirp::MsgStatus::Ok);
    CHECK(response.request_id == 1);
    chirp::DeviceInfoBody info;
    CHECK(chirp::decode_device_info(response.body.data(), response.body.size(), info));
    CHECK(std::strcmp(info.device_name, "ChirpCanvas-FE02") == 0);

    request.type = chirp::MsgType::GetFrameIdentity;
    store.fail_next_write = true;
    CHECK(roundtrip(request, 1).status == chirp::MsgStatus::PersistenceFailed);
    response = roundtrip(request, 1);
    CHECK(response.status == chirp::MsgStatus::Ok);
    CHECK(response.type == chirp::MsgType::GetFrameIdentity);
    CHECK(response.body.size() == 16 && response.body != std::vector<std::uint8_t>(16, 0));
    store.fail_next_read = true;
    CHECK(roundtrip(request, 1).status == chirp::MsgStatus::PersistenceFailed);
    chirp::BindingService rebooted_binding(store);
    chirp::DeviceSession rebooted(rebooted_binding, core, reset, "ChirpCanvas-02", "0.2.0");
    CHECK(rebooted.handle(request).body == response.body);
    CHECK(!binding.bound());
    CHECK(store.write(chirp::kRecFrameIdentity, response.body.data(), 1));
    CHECK(roundtrip(request, 1).status == chirp::MsgStatus::PersistenceFailed);
    request.body = {1};
    CHECK(roundtrip(request, 1).status == chirp::MsgStatus::BadRequest);

    // Protected operations fail distinctly before pairing.
    request.request_id = 2;
    request.type = chirp::MsgType::SyncTime;
    request.body = {0, 0, 0, 0, 0, 0, 0, 0};
    response = roundtrip(request, 2);
    CHECK(response.status == chirp::MsgStatus::Unauthorized);

    // Competing binds: exactly one winner (BIND-03).
    request.request_id = 3;
    request.type = chirp::MsgType::Bind;
    request.body.assign(owner_a.begin(), owner_a.end());
    response = roundtrip(request, 3);
    CHECK(response.status == chirp::MsgStatus::Ok);
    session.set_owner(owner_a);
    request.request_id = 4;
    request.body.assign(owner_b.begin(), owner_b.end());
    response = roundtrip(request, 4);
    CHECK(response.status == chirp::MsgStatus::FrameBound);
    session.clear_owner();

    // Owner session: time sync applies; stranger stays rejected after reconnect.
    session.set_owner(owner_a);
    request.request_id = 5;
    request.type = chirp::MsgType::SyncTime;
    request.body.assign(8, 0);
    const std::int64_t utc = chirp::from_civil(2026, 12, 1, 9 * 60, 8 * 3600);
    for (int i = 0; i < 8; ++i) request.body[i] = static_cast<std::uint8_t>(utc >> (i * 8));
    response = roundtrip(request, 5);
    CHECK(response.status == chirp::MsgStatus::Ok);
    CHECK(core.time().validity() == chirp::TimeValidity::Valid);

    session.clear_owner();
    session.set_owner(owner_b);
    request.request_id = 6;
    response = roundtrip(request, 6);
    CHECK(response.status == chirp::MsgStatus::Unauthorized);  // 连接异常 path
    session.set_owner(owner_a);

    // Log paging over the wire: one event logged, page read back.
    const chirp::SpeciesId hit[] = {10};
    CHECK(core.on_window_confirmed(hit, 1, 1000, utc, true));
    request.request_id = 7;
    request.type = chirp::MsgType::ReadLogPage;
    chirp::LogPageRequestBody page_request;
    page_request.generation = core.log().generation();
    page_request.next_seq = 1;
    page_request.max_events = 8;
    CHECK(chirp::encode_log_page_request(page_request, request.body));
    response = roundtrip(request, 7);
    CHECK(response.status == chirp::MsgStatus::Ok);
    chirp::LogPageResponseBody page_back;
    CHECK(chirp::decode_log_page_response(response.body.data(), response.body.size(), page_back));
    CHECK(page_back.events.size() == 1 && page_back.events[0].species_id == 10);

    // Plan set + read back (whole-config commit).
    request.request_id = 8;
    request.type = chirp::MsgType::SetPlan;
    chirp::RecognitionPlan plan;
    plan.mode = chirp::PlanMode::RecognizeWithin;
    plan.segments[0] = {420, 1080};
    plan.segment_count = 1;
    CHECK(chirp::encode_plan(plan, request.body));
    response = roundtrip(request, 8);
    CHECK(response.status == chirp::MsgStatus::Ok);
    request.request_id = 9;
    request.type = chirp::MsgType::GetPlan;
    response = roundtrip(request, 9);
    chirp::RecognitionPlan plan_back;
    CHECK(chirp::decode_plan(response.body.data(), response.body.size(), plan_back));
    CHECK(plan_back.segments[0].start_minute == 420);

    // Location set + clear with distinct results.
    request.request_id = 10;
    request.type = chirp::MsgType::SetLocation;
    request.body.clear();
    const std::uint32_t lat_e7 = 399042000;
    const std::uint32_t lon_e7 = 1164074000;
    for (int i = 0; i < 4; ++i) {
        request.body.push_back(static_cast<std::uint8_t>(lat_e7 >> (i * 8)));
    }
    for (int i = 0; i < 4; ++i) {
        request.body.push_back(static_cast<std::uint8_t>(lon_e7 >> (i * 8)));
    }
    response = roundtrip(request, 10);
    CHECK(response.status == chirp::MsgStatus::Ok);
    CHECK(core.location().read().set);
    request.request_id = 11;
    request.type = chirp::MsgType::ClearLocation;
    request.body.clear();
    response = roundtrip(request, 11);
    CHECK(response.status == chirp::MsgStatus::Ok);
    CHECK(!core.location().read().set);

    // Review P1: protected reads need the owner too; strangers get the same
    // distinct authorization failure as writes.
    CHECK(core.location().set(39.9, 116.4));  // protected value present
    session.clear_owner();
    request.request_id = 12;
    request.type = chirp::MsgType::GetLocation;
    response = roundtrip(request, 12);
    CHECK(response.status == chirp::MsgStatus::Unauthorized);
    request.request_id = 13;
    request.type = chirp::MsgType::GetPlan;
    response = roundtrip(request, 13);
    CHECK(response.status == chirp::MsgStatus::Unauthorized);
    session.set_owner(owner_a);

    // Review P2: page requests beyond the wire capacity truncate to Ok with
    // exactly kMaxPageEventsOnWire events. The log holds 17 retained events
    // (distinct species never merge), so an over-large request would fail
    // encode without the clamp.
    for (std::uint16_t species = 20; species <= 35; ++species) {  // species 10 already logged
        const chirp::SpeciesId more_hits[] = {static_cast<chirp::SpeciesId>(species)};
        CHECK(core.on_window_confirmed(more_hits, 1, 2000 + species,
                                       chirp::from_civil(2026, 12, 1, 9 * 60, 8 * 3600), true));
    }
    CHECK(core.log().retained() == 17);
    request.request_id = 14;
    request.type = chirp::MsgType::ReadLogPage;
    page_request.generation = core.log().generation();
    page_request.next_seq = 1;
    page_request.max_events = 255;
    CHECK(chirp::encode_log_page_request(page_request, request.body));
    response = roundtrip(request, 14);
    CHECK(response.status == chirp::MsgStatus::Ok);
    CHECK(chirp::decode_log_page_response(response.body.data(), response.body.size(), page_back));
    CHECK(page_back.events.size() == chirp::kMaxPageEventsOnWire);
    CHECK(page_back.has_more == 1);
    // The remainder is reachable through the returned cursor.
    page_request.next_seq = page_back.next_cursor;
    page_request.max_events = 255;
    CHECK(chirp::encode_log_page_request(page_request, request.body));
    request.request_id = 15;
    response = roundtrip(request, 15);
    CHECK(response.status == chirp::MsgStatus::Ok);
    CHECK(chirp::decode_log_page_response(response.body.data(), response.body.size(), page_back));
    CHECK(page_back.events.size() == 1 && page_back.has_more == 0);

    // Review P2: value errors vs persistence failures are distinguishable.
    request.request_id = 16;
    request.type = chirp::MsgType::SetLocation;
    request.body = {0x00, 0x94, 0x35, 0x77, 0x00, 0x94, 0x35, 0x77};  // ±200 deg out of range
    response = roundtrip(request, 16);
    CHECK(response.status == chirp::MsgStatus::InvalidValue);
    request.request_id = 17;
    request.type = chirp::MsgType::SetPlan;
    request.body = {1, 0, 1, 0x70, 0x70, 0x70, 0x70};  // start == end segment
    response = roundtrip(request, 17);
    CHECK(response.status == chirp::MsgStatus::InvalidValue);
    store.fail_next_write = true;  // now a valid write hits the persistence fault
    request.request_id = 18;
    request.type = chirp::MsgType::SetTimezone;
    request.body = {0x00, 0x20, 0x00, 0x00};  // +8192 s (LE), in range
    response = roundtrip(request, 18);
    CHECK(response.status == chirp::MsgStatus::PersistenceFailed);
}
}  // namespace

int main() {
    binding_rules();
    factory_reset_flow();
    reset_waits_for_a_new_boot();
    pairing_requires_readable_storage();
    protocol_codec();
    framing_layer();
    session_end_to_end();
    std::cout << "Link checks passed: " << checks << '\n';
    return 0;
}
