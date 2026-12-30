// Plays a scripted headset and controllers to a running goingraw and checks the decoded frames.
#include "headset.h"

#import <CoreImage/CoreImage.h>

#include <chrono>
#include <csignal>
#include <simd/simd.h>

namespace
{
constexpr float kIpd = 0.068f;
// How long before the head a headset app following controller_sample_time = "current" samples the controllers.
constexpr float kLead = 0.025f;
constexpr float kFov[4] = {-0.94f, 0.70f, 0.75f, -0.96f};
const simd_float3 kStart = {0.3f, 1.6f, 0.2f};
const simd_quatf kStartYaw = simd_quaternion(0.5f, simd_float3{0, 1, 0});

enum Phase { FaceDown, Level, Lifted, Worn, Still, Moving, Hands, Pressed, Swung, SwungNewest, Occluded, Away, PressedA, PressedX, Settings, Done };
constexpr float kEnds[] = {1.5f, 3.5f, 4.2f, 6.7f, 7.7f, 10.7f, 11.7f, 12.7f, 15.7f, 18.7f, 19.7f, 20.9f, 22.4f, 23.9f, 27.4f};

struct Pose
{
    simd_float3 position;
    simd_quatf orientation;
};

simd_quatf Yaw(float angle) { return simd_quaternion(angle, simd_float3{0, 1, 0}); }

const Pose kWorn = {kStart, kStartYaw};
// As a Quest 3 lay face down on a desk, turned so that its forward axis gives the yaw opposite to kStartYaw.
const Pose kFaceDown = {{-0.4f, 0.79f, -0.6f}, simd_mul(Yaw(-0.377f), simd_normalize(simd_quaternion(-0.715f, 0.019f, 0.038f, 0.698f)))};
const Pose kLevel = {{-0.4f, 0.78f, -0.6f}, Yaw(-0.6f)};
const Pose kAway = {{-0.5f, 1.2f, 1.0f}, Yaw(0.5f + float(M_PI))};
const Pose kTilted = {{-0.6f, 1.3f, 1.1f}, Yaw(2.7f)};

// Poses of the controllers are given as seen from the worn head.
simd_float3 ToWorld(simd_float3 local) { return kWorn.position + simd_act(kWorn.orientation, local); }

Phase PhaseAt(float time)
{
    int phase = 0;
    while (phase < Done && time >= kEnds[phase])
        ++phase;
    return Phase(phase);
}

Pose HeadAt(float time)
{
    const Phase phase = PhaseAt(time);
    if (phase == FaceDown)
        return kFaceDown;
    // Nudged on the desk by 3 cm halfway through.
    if (phase == Level)
        return {kLevel.position + simd_float3{time > 2.3f ? 0.03f : 0, 0, 0}, kLevel.orientation};
    if (phase == Lifted)
    {
        const float along = (time - kEnds[Level]) / (kEnds[Lifted] - kEnds[Level]);
        return {simd_mix(kLevel.position, kStart, simd_float3(along)), simd_slerp(kLevel.orientation, kStartYaw, along)};
    }
    if (phase == Away || phase == PressedA)
        return kAway;
    if (phase == PressedX)
        return {kTilted.position, simd_mul(kTilted.orientation, simd_quaternion(-0.5f, simd_float3{1, 0, 0}))};
    if (phase == Settings) // facing the panel
        return {kTilted.position, simd_mul(kTilted.orientation, Yaw(0.663f))};
    // A worn head is never quite still.
    if (phase != Moving)
        return {kStart + simd_float3{0.004f * sinf(time * float(M_PI) * 2), 0, 0}, kStartYaw};
    const float t = (time - kEnds[Still]) * float(M_PI) * 2 / 3;
    const simd_float3 offset = {0.4f * sinf(t), 0.15f * sinf(2 * t), 0.5f * sinf(t)};
    const simd_quatf turn = simd_mul(simd_quaternion(0.35f * sinf(t), simd_float3{0, 1, 0}),
                                     simd_mul(simd_quaternion(0.2f * sinf(2 * t), simd_float3{1, 0, 0}),
                                              simd_quaternion(0.3f * sinf(t), simd_float3{0, 0, 1})));
    return {kStart + simd_act(kStartYaw, offset), simd_mul(kStartYaw, turn)};
}

Pose GripAt(Phase phase, int hand)
{
    if (phase == Occluded)
        return {hand ? simd_float3{0.1f, -0.1f, -1} : simd_float3{-0.1f, -0.1f, -2.6f}, simd_quaternion(0.f, 0.f, 0.f, 1.f)};
    return {{hand ? 0.3f : -0.3f, -0.35f, -0.6f}, simd_quaternion(0.f, 0.f, 0.f, 1.f)};
}

Pose AimAt(Phase phase, int hand)
{
    const Pose grip = GripAt(phase, hand);
    return {grip.position, simd_quaternion(hand ? -0.6f : 0.6f, simd_float3{0, 1, 0})};
}

// Back and forth between -1 and 1 at a constant speed.
constexpr float kSweep = 0.45f;
float Swing(float time)
{
    const float along = fmodf(time, 2 * kSweep) / kSweep;
    return along < 1 ? 2 * along - 1 : 3 - 2 * along;
}

// The left controller slides at 1 m/s and the right one turns at 2 rad/s, both lower than the triangle.
Pose SwungGrip(float time, int hand)
{
    if (hand)
        return {{0.35f, -0.5f, -0.8f}, Yaw(-0.35f + 0.45f * Swing(time))};
    return {{-0.325f + 0.225f * Swing(time), -0.5f, -0.8f}, Yaw(0)};
}

// As on a real controller, the aim pose starts away from the grip.
Pose SwungAim(float time, int hand)
{
    const Pose grip = SwungGrip(time, hand);
    return {grip.position + simd_act(grip.orientation, simd_float3{0, 0.03f, -0.05f}), grip.orientation};
}

simd_float3 WorldTurn(simd_quatf from, simd_quatf to, float seconds)
{
    const simd_quatf turn = simd_mul(to, simd_inverse(from));
    return simd_imag(turn) * 2 / seconds;
}

void Store(float* position, float* orientation, Pose pose)
{
    memcpy(position, &pose.position, 12);
    memcpy(orientation, &pose.orientation, 16);
}

// The head is as at time, the controllers as they were lead seconds before it.
TrackingPacket PacketAt(float time, float lead)
{
    const Phase phase = PhaseAt(time);
    TrackingPacket packet{};
    Store(packet.headPosition, packet.headOrientation, HeadAt(time));
    packet.ipd = kIpd;
    memcpy(packet.eyeFov, kFov, sizeof(kFov));
    if (phase < Hands)
        return packet;
    packet.trackingFlags = TRACKING_FLAG_LEFT_CONTROLLER_ACTIVE | TRACKING_FLAG_RIGHT_CONTROLLER_ACTIVE;
    Pose poses[4] = {GripAt(phase, 0), GripAt(phase, 1), AimAt(phase, 0), AimAt(phase, 1)};
    const bool swung = phase == Swung || phase == SwungNewest;
    if (swung)
        for (int i = 0; i < 4; ++i)
            poses[i] = i < 2 ? SwungGrip(time - lead, i) : SwungAim(time - lead, i - 2);
    for (Pose& pose : poses)
        pose = {ToWorld(pose.position), simd_mul(kStartYaw, pose.orientation)};
    Store(packet.leftControllerPos, packet.leftControllerRot, poses[0]);
    Store(packet.rightControllerPos, packet.rightControllerRot, poses[1]);
    Store(packet.leftControllerAimPos, packet.leftControllerAimRot, poses[2]);
    Store(packet.rightControllerAimPos, packet.rightControllerAimRot, poses[3]);
    packet.leftTrigger = packet.rightTrigger = phase == Pressed || swung ? 1 : 0;
    packet.trackingFlags |= 0x7F80; // all controller velocities are valid, as on a Quest 3
    float* velocities[4][2] = {{packet.leftControllerLinearVelocity, packet.leftControllerAngularVelocity},
                               {packet.rightControllerLinearVelocity, packet.rightControllerAngularVelocity},
                               {packet.leftControllerAimLinearVelocity, packet.leftControllerAimAngularVelocity},
                               {packet.rightControllerAimLinearVelocity, packet.rightControllerAimAngularVelocity}};
    for (int i = 0; swung && i < 4; ++i)
    {
        constexpr float step = 0.002f;
        const auto at = i < 2 ? SwungGrip : SwungAim;
        const Pose before = at(time - lead - step, i % 2), after = at(time - lead + step, i % 2);
        const simd_float3 linear = simd_act(kStartYaw, after.position - before.position) / (2 * step);
        const simd_float3 angular = simd_act(kStartYaw, WorldTurn(before.orientation, after.orientation, 2 * step));
        memcpy(velocities[i][0], &linear, 12);
        memcpy(velocities[i][1], &angular, 12);
    }
    const float held = time - kEnds[phase - 1];
    if (held > 0.2f && held < 0.4f)
        packet.buttonState = phase == PressedA      ? BUTTON_A
                             : phase == PressedX    ? BUTTON_X
                             : phase == SwungNewest ? BUTTON_B
                                                    : 0;
    if (phase == Settings)
    {
        // Strength one step down and braking off, on the panel that main() asked for.
        const auto during = [&](float from) { return held > from && held < from + 0.2f; };
        packet.rightThumbstick[1] = during(0.6f) || during(1.4f) ? -1 : 0;
        packet.rightThumbstick[0] = during(1.0f) ? -1 : during(1.8f) ? 1 : 0;
    }
    return packet;
}

struct Image
{
    const uint8_t* base;
    size_t stride, eyeWidth, height;

    // Which eye's half to look at, and which eye's position and field of view to expect there.
    simd_float2 Project(Pose head, int eye, simd_float3 world) const
    {
        const simd_float3 offset = {(eye ? 0.5f : -0.5f) * kIpd, 0, 0};
        const simd_float3 eyePosition = head.position + simd_act(head.orientation, offset);
        const simd_float3 v = simd_act(simd_inverse(head.orientation), world - eyePosition);
        const float left = tanf(eye ? -kFov[1] : kFov[0]), right = tanf(eye ? -kFov[0] : kFov[1]);
        const float up = tanf(kFov[2]), down = tanf(kFov[3]);
        return {(v.x / -v.z - left) / (right - left) * eyeWidth, (up - v.y / -v.z) / (up - down) * height};
    }

    simd_float3 Ray(Pose head, int eye, simd_float2 p) const
    {
        const float left = tanf(eye ? -kFov[1] : kFov[0]), right = tanf(eye ? -kFov[0] : kFov[1]);
        const float up = tanf(kFov[2]), down = tanf(kFov[3]);
        const simd_float3 v = {left + p.x / eyeWidth * (right - left), up - p.y / height * (up - down), -1};
        return simd_normalize(simd_act(head.orientation, v));
    }

    simd_float3 At(int eye, simd_float2 p) const
    {
        const uint8_t* pixel = base + stride * size_t(p.y) + 4 * (eye * eyeWidth + size_t(p.x));
        return simd_float3{float(pixel[2]), float(pixel[1]), float(pixel[0])} / 255;
    }
};

struct Share
{
    uint32_t samples = 0, matching = 0;

    void Add(bool match) { ++samples, matching += match; }
    float Get() const { return float(matching) / std::max(samples, 1u); }
};

bool Report(const char* name, const Share& share, float atLeast, float atMost = 1)
{
    const bool ok = share.samples >= 20 && share.Get() >= atLeast && share.Get() <= atMost;
    printf("%s %-40s %5.1f%% of %u\n", ok ? "PASS" : "FAIL", name, share.Get() * 100, share.samples);
    return ok;
}

constexpr int kGrid = 24;

// The world has sky above the horizon and grass below, with a few things in front of both.
void CheckLandscape(const Image& image, Pose head, int eye, Share& sky, Share& grass)
{
    for (int y = 0; y < kGrid; ++y)
        for (int x = 0; x < kGrid; ++x)
        {
            const simd_float2 p = {(x + 0.5f) / kGrid * image.eyeWidth, (y + 0.5f) / kGrid * image.height};
            const simd_float3 ray = image.Ray(head, eye, p), c = image.At(eye, p);
            if (ray.y > 0.25f)
                sky.Add(c.z >= 0.95f * c.x && c.z > 0.3f);
            if (ray.y < -0.35f)
                grass.Add(c.y > 1.1f * c.z && c.y > 0.85f * c.x);
        }
}

std::vector<simd_float3> Samples(const Image& image, int eye)
{
    std::vector<simd_float3> samples;
    for (int y = 0; y < kGrid; ++y)
        for (int x = 0; x < kGrid; ++x)
            samples.push_back(image.At(eye, {(x + 0.5f) / kGrid * image.eyeWidth, (y + 0.5f) / kGrid * image.height}));
    return samples;
}

// Mean difference in steps of 255.
float Difference(const std::vector<simd_float3>& a, const std::vector<simd_float3>& b)
{
    float sum = 0;
    for (size_t i = 0; i < a.size(); ++i)
        sum += simd_reduce_add(simd_abs(a[i] - b[i])) / 3;
    return sum / a.size() * 255;
}

struct Checker
{
    uint32_t swungFrames = 0;
    float swungFrom = 0, swungTo = 0;
    uint32_t frames[Done] = {};
    Share sky, grass, rolledSky, rolledGrass, stereo, motion, controllers[2], swapped;
    std::vector<simd_float3> earlier;
    float furthest = 0;
    dispatch_queue_t saving = dispatch_queue_create("save", DISPATCH_QUEUE_SERIAL);

    void OnFrame(float time, float sent, Pose head, CVPixelBufferRef buffer)
    {
        const Phase phase = PhaseAt(time);
        if (phase == Done || phase == FaceDown || phase == Lifted || phase == Worn ||
            (phase != Moving && phase != Still && PhaseAt(time - 0.4f) != phase))
            return;
        if (phase == Swung)
        {
            swungFrom = swungFrames++ ? swungFrom : sent;
            swungTo = sent;
        }
        // the settings panel needs a moment to be shown and changed
        if (++frames[phase] == (phase == Settings ? 200 : 30))
            Save(buffer, phase);
        if (frames[phase] % 8 || phase == Settings)
            return;
        CVPixelBufferLockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly);
        const Image image = {static_cast<const uint8_t*>(CVPixelBufferGetBaseAddress(buffer)),
                             CVPixelBufferGetBytesPerRow(buffer), CVPixelBufferGetWidth(buffer) / 2,
                             CVPixelBufferGetHeight(buffer)};
        const Pose rolled = {head.position, simd_mul(head.orientation, simd_quaternion(float(M_PI), simd_float3{0, 0, 1}))};
        for (int eye = 0; eye < 2; ++eye)
        {
            CheckLandscape(image, head, eye, sky, grass);
            CheckLandscape(image, rolled, eye, rolledSky, rolledGrass);
            if (phase == Hands || phase == Pressed)
                CheckControllers(image, head, eye, phase);
        }
        const std::vector<simd_float3> left = Samples(image, 0);
        stereo.Add(Difference(left, Samples(image, 1)) > 1);
        if (phase == Moving)
        {
            furthest = std::max(furthest, simd_distance(head.position, kStart));
            if (!earlier.empty())
                motion.Add(Difference(left, earlier) > 3);
            earlier = left;
        }
        CVPixelBufferUnlockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly);
    }

    // The game draws a blue band on the left wrist and an orange one on the right, just above the grips.
    static bool Banded(const Image& image, Pose head, int eye, Phase phase, int place, int colour)
    {
        const simd_float3 wrist = {place ? 0.026f : -0.026f, 0.078f, 0.02f};
        const simd_float2 p = image.Project(head, eye, ToWorld(GripAt(phase, place).position + wrist));
        for (float dy : {0.f, -16.f, 16.f, -40.f, 40.f})
            for (float dx : {0.f, -24.f, 24.f})
            {
                const simd_float3 c = image.At(eye, p + simd_float2{dx, dy});
                // skin is a paler orange, and dry grass a greener one
                if (colour ? c.x > 3 * c.z && c.x > 1.5f * c.y : c.z > 1.5f * c.x)
                    return true;
            }
        return false;
    }

    void CheckControllers(const Image& image, Pose head, int eye, Phase phase)
    {
        for (int hand = 0; hand < 2; ++hand)
        {
            controllers[hand].Add(Banded(image, head, eye, phase, hand, hand));
            swapped.Add(Banded(image, head, eye, phase, 1 - hand, hand));
        }
    }

    // Writing a PNG takes long enough to stall the stream, so it happens elsewhere.
    void Save(CVPixelBufferRef buffer, Phase phase)
    {
        CVPixelBufferRetain(buffer);
        dispatch_async(saving, ^{
            NSString* path = [NSString stringWithFormat:@"%s/phase%d.png", getenv("VR_TEST_OUT"), phase];
            CIImage* image = [CIImage imageWithCVPixelBuffer:buffer];
            CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
            [[CIContext context] writePNGRepresentationOfImage:image
                                                         toURL:[NSURL fileURLWithPath:path]
                                                        format:kCIFormatBGRA8
                                                    colorSpace:space
                                                       options:@{}
                                                         error:nil];
            CGColorSpaceRelease(space);
            CVPixelBufferRelease(buffer);
        });
    }

    bool ReportRate() const
    {
        const float rate = float(swungFrames - 1) / (swungTo - swungFrom);
        const bool ok = fabsf(rate - 90) < 2;
        printf("%s the client said 72 Hz, its display runs at 90 Hz, the stream at %.1f Hz\n", ok ? "PASS" : "FAIL", rate);
        return ok;
    }
};
} // namespace

int main(int argc, char** argv)
{
    REQUIRE(argc == 3);
    const bool current = strcmp(argv[2], "current") == 0;
    const float lead = current ? kLead : 0;
    setvbuf(stdout, nullptr, _IONBF, 0);
    signal(SIGPIPE, SIG_IGN);

    using Clock = std::chrono::steady_clock;
    Clock::time_point start;
    const auto now = [&] { return std::chrono::duration<float>(Clock::now() - start).count(); };
    Checker checker;
    Headset headset;
    headset.refreshRateHz = 72; // as a Quest 3 does while its display changes to the rate it was asked for
    headset.capabilities = CLIENT_CAPABILITY_AUDIO_OUTPUT | (current ? CLIENT_CAPABILITY_CURRENT_TIME_CONTROLLERS : 0);
    headset.onFrame = [&](const TcpRenderPose& pose, CVPixelBufferRef image) {
        const float* p = pose.position;
        const float* q = pose.orientation;
        const float sent = float(double(pose.presentationTimeNs) / 1e9 -
                                 std::chrono::duration<double>(start.time_since_epoch()).count());
        checker.OnFrame(now(), sent, {{p[0], p[1], p[2]}, simd_quaternion(q[0], q[1], q[2], q[3])}, image);
    };
    start = Clock::now();
    headset.Start();
    start = Clock::now();
    float time = 0;
    bool asked = false;
    for (int i = 0; (time = now()) < kEnds[Done - 1]; ++i)
    {
        if (!asked && time > kEnds[Settings - 1] + 0.2f)
            asked = kill(atoi(argv[1]), SIGUSR1) == 0;
        TrackingPacket packet = PacketAt(time, lead);
        if (current)
        {
            packet.controllerSampleLeadMs = lead * 1000;
            packet.trackingFlags |= TRACKING_FLAG_CONTROLLER_SAMPLE_LEAD_VALID;
        }
        packet.timestampNs = int64_t(i + 1) * 1'000'000'000 / 90; // display times are evenly spaced
        headset.Track(packet);
        if (i % 90 == 0)
        {
            LatencyReport report{}; // as measured on a Quest 3
            report.receiveToDecoderSubmitMs = 0.1f;
            report.decodeLatencyMs = 13.8f;
            report.compositorLatencyMs = 0.9f;
            report.totalClientLatencyMs = 14.9f;
            report.displayedFrameAgeMs = 15.5f;
            headset.Control(report);
        }
        if (i == 970) // as after a lost frame, at a time when none is due
        {
            RequestKeyframe request{};
            request.type = ControlType::RequestKeyframe;
            request.reasonFlags = KEYFRAME_REASON_FRAME_LOSS;
            headset.Control(request);
        }
        std::this_thread::sleep_until(start + std::chrono::microseconds(int64_t(i + 1) * 1'000'000 / 90));
    }
    kill(atoi(argv[1]), SIGINT);
    headset.Stop();

    printf("frames: %u received, %u decoded; checked per phase:", headset.frames.load(), headset.decoded.load());
    for (uint32_t count : checker.frames)
        printf(" %u", count);
    printf("; head moved up to %.2f m\n", checker.furthest);
    bool ok = headset.decoded > 300;
    const bool announced = (headset.announce.serverFeatures & SERVER_FEATURE_CURRENT_TIME_CONTROLLERS) != 0;
    printf("%s server %s for current-time controllers\n", announced == current ? "PASS" : "FAIL",
           announced ? "asks" : "does not ask");
    ok &= announced == current;
    dispatch_sync(checker.saving, ^{});
    ok &= Report("sky above the horizon", checker.sky, 0.8f);
    ok &= Report("grass below it", checker.grass, 0.6f);
    ok &= Report("control: rolled head, sky must mismatch", checker.rolledSky, 0, 0.3f);
    ok &= Report("control: rolled head, grass must mismatch", checker.rolledGrass, 0, 0.3f);
    ok &= Report("the eyes see different pictures", checker.stereo, 0.95f);
    ok &= Report("the picture follows the moving head", checker.motion, 0.9f);
    ok &= Report("left controller where its grip is", checker.controllers[0], 0.9f);
    ok &= Report("right controller where its grip is", checker.controllers[1], 0.9f);
    ok &= Report("control: swapped controllers must mismatch", checker.swapped, 0, 0.1f);
    const bool heard = headset.audioFrames > 48000 && headset.audioPeak > 30;
    printf("%s sound reaches the headset: %.1f s, peak %d\n", heard ? "PASS" : "FAIL", headset.audioFrames / 48000.0,
           headset.audioPeak.load());
    ok &= heard;
    ok &= checker.ReportRate();
    printf("%s\n", ok ? "PASS" : "FAIL");
    return ok ? 0 : 1;
}
