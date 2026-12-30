#pragma once
#include <openxr/openxr.h>

#include <algorithm>
#include <bit>
#include <cmath>
#include <optional>

// Decides when a headset is worn, so that the scene can stay where it is. A headset on a desk is motionless
// but for a nudge, one being put on is carried around, and a worn head moves a little nearly all the time.
class Placement {
public:
    enum class Step { Stay, Follow, Place }; // Follow moves the scene in front of the head for now

    bool placed = false;

    // height is above the floor, if that is known
    Step update(XrTime now, const XrPosef& head, std::optional<float> height) {
        if (!started_ || distance(anchor_, head) > carried) {
            started_ = true;
            anchor_ = followed_ = mark_ = head;
            windowStart_ = now;
            windows_ = 0;
            movedWindows_ = 0;
            moved_ = false;
            return Step::Follow;
        }
        Step step = Step::Stay;
        if (travel(followed_, head) > 0.1f) {
            followed_ = head;
            step = Step::Follow;
        }
        if (travel(mark_, head) > 0.002f) {
            mark_ = head;
            moved_ = true;
        }
        if (now - windowStart_ < window) return step;
        windowStart_ = now;
        windows_++;
        movedWindows_ = uint8_t(movedWindows_ << 1 | moved_);
        moved_ = false;

        const auto& q = head.orientation;
        const bool level = 1 - 2 * (q.x * q.x + q.z * q.z) > 0.7f;
        return level && worn(height) ? Step::Place : step;
    }

private:
    static constexpr XrDuration window = 500'000'000;
    static constexpr float carried = 0.15f; // more than turning a head moves it
    static constexpr float deskHeight = 0.9f;

    bool worn(std::optional<float> height) const {
        if (height && *height < deskHeight) return (movedWindows_ & 7) == 7;
        const int moved = std::popcount(movedWindows_);
        return moved >= 3 || (height && windows_ >= 6 && moved >= 2);
    }

    static float distance(const XrPosef& from, const XrPosef& to) {
        const auto &p = from.position, &q = to.position;
        return std::hypot(p.x - q.x, p.y - q.y, p.z - q.z);
    }

    // How far a point about 30 cm from the head's centre has moved, in metres.
    static float travel(const XrPosef& from, const XrPosef& to) {
        const auto& [ax, ay, az, aw] = from.orientation;
        const auto& [bx, by, bz, bw] = to.orientation;
        const float turned = 2 * std::acos(std::min(1.0f, std::fabs(ax * bx + ay * by + az * bz + aw * bw)));
        return distance(from, to) + 0.3f * turned;
    }

    bool started_ = false;
    XrPosef anchor_, followed_, mark_;
    XrTime windowStart_ = 0;
    int windows_ = 0;
    uint8_t movedWindows_ = 0; // the last eight, the newest in bit 0
    bool moved_ = false;
};
