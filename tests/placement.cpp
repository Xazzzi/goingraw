// Checks when the scene is placed, with recorded and made-up head movement.
#include "../native/placement.h"

#include <cstdio>
#include <functional>

static int failures = 0;

static void expect(const char* name, bool ok, float seconds) {
    printf("%s %s: %.1f s\n", ok ? "PASS" : "FAIL", name, seconds);
    failures += !ok;
}

static XrPosef yaw(float angle, XrVector3f position) {
    return {{0, std::sin(angle / 2), 0, std::cos(angle / 2)}, position};
}

// Seconds until the scene is placed, or -1.
static float placedAfter(float seconds, std::optional<float> floor, const std::function<XrPosef(float)>& headAt) {
    Placement placement;
    for (int i = 0; i < seconds * 120; i++) {
        const XrPosef head = headAt(i / 120.0f);
        const auto height = floor ? std::optional(head.position.y - *floor) : std::nullopt;
        if (placement.update(1'000'000'000 + XrTime(i) * 8'333'333, head, height) == Placement::Step::Place)
            return i / 120.0f;
    }
    return -1;
}

struct Recorded { float time; XrPosef head; };

// The headset's log has a pose every 2.25 s; the head is taken to move evenly in between.
static XrPosef between(const Recorded* poses, int count, float time) {
    int i = 0;
    while (i < count - 2 && time >= poses[i + 1].time) i++;
    const Recorded &a = poses[i], &b = poses[i + 1];
    const float part = std::min((time - a.time) / (b.time - a.time), 1.0f);
    const auto mix = [&](float from, float to) { return from + (to - from) * part; };
    const auto &p = a.head.orientation, &q = b.head.orientation;
    XrQuaternionf turn{mix(p.x, q.x), mix(p.y, q.y), mix(p.z, q.z), mix(p.w, q.w)};
    const float length = std::sqrt(turn.x * turn.x + turn.y * turn.y + turn.z * turn.z + turn.w * turn.w);
    turn = {turn.x / length, turn.y / length, turn.z / length, turn.w / length};
    return {turn, {mix(a.head.position.x, b.head.position.x), mix(a.head.position.y, b.head.position.y),
                   mix(a.head.position.z, b.head.position.z)}};
}

int main() {
    const Recorded looksAround[] = {
        {0, {{0.022f, -0.083f, 0.041f, -0.995f}, {0.024f, 1.216f, 0.049f}}},
        {2.25f, {{0.053f, -0.275f, 0.055f, -0.959f}, {-0.020f, 1.215f, 0.064f}}},
        {4.5f, {{-0.045f, -0.044f, 0.029f, -0.998f}, {0.036f, 1.243f, 0.100f}}},
        {6.75f, {{-0.026f, -0.013f, 0.022f, -0.999f}, {0.041f, 1.238f, 0.101f}}},
    };
    const Recorded nearlyStill[] = {
        {0, {{-0.037f, 0.009f, 0.021f, -0.999f}, {-0.008f, 1.213f, 0.100f}}},
        {2.25f, {{-0.030f, 0.010f, 0.019f, -0.999f}, {0.006f, 1.212f, 0.095f}}},
        {4.5f, {{-0.027f, 0.024f, 0.024f, -0.999f}, {0.011f, 1.212f, 0.094f}}},
    };
    float at = placedAfter(6, 0, [&](float t) { return between(looksAround, 4, t); });
    expect("a head that looks around", at > 1 && at <= 3.1f, at);
    at = placedAfter(4, 0, [&](float t) { return between(nearlyStill, 3, t); });
    expect("a head held nearly still", at > 1 && at <= 3.1f, at);
    at = placedAfter(4, {}, [&](float t) { return between(looksAround, 4, t); });
    expect("the same without a known floor", at > 1 && at <= 3.1f, at);
    at = placedAfter(6, 0, [](float t) { return yaw(0, {t < 0.4f ? 0 : t < 2.7f ? 0.003f : 0.006f, 1.2f, 0}); });
    expect("a head that moves twice in 3 s", at > 1 && at <= 3.1f, at);
    at = placedAfter(6, 0, [](float t) { return yaw(0.6f * std::sin(2 * t), {0.06f * std::sin(2 * t), 1.6f, 0}); });
    expect("a head that keeps turning", at > 1 && at <= 3.1f, at);

    at = placedAfter(60, 0, [](float) { return yaw(0, {0, 0.75f, 0}); });
    expect("never on a desk", at < 0, at);
    at = placedAfter(60, {}, [](float) { return yaw(0, {0, 0.75f, 0}); });
    expect("never on a desk without a known floor", at < 0, at);
    at = placedAfter(60, 0, [](float) { return yaw(0, {0, 1.2f, 0}); });
    expect("never on a high shelf", at < 0, at);
    at = placedAfter(60, 0, [](float t) { return yaw(0, {0.01f * std::floor(t), 0.75f, 0}); });
    expect("never on a desk that is nudged every second", at < 0, at);
    at = placedAfter(60, 0, [](float t) { return yaw(0, {0.03f * std::floor(t / 10), 1.1f, 0}); });
    expect("never on a standing desk that is nudged now and then", at < 0, at);
    at = placedAfter(5, 0, [](float t) { return yaw(0, {0.5f * t, 1.2f, 0}); });
    expect("not while it is carried", at < 0, at);
    at = placedAfter(5, 0, [](float t) {
        return XrPosef{{-0.7071f, 0, 0, 0.7071f}, {0.01f * std::sin(6 * t), 1.2f, 0}};
    });
    expect("not while it faces the floor", at < 0, at);
    return failures != 0;
}
