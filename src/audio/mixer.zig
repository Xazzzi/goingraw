//! Places the game's events around the listener and mixes them to stereo.
const std = @import("std");
const v = @import("../game/vec.zig");
const sound = @import("../game/sound.zig");
const bank_mod = @import("bank.zig");
const Bank = bank_mod.Bank;

/// Samples a lasting sound plays on after it was last reported.
const hang = 4800;
const range = 40.0;

const Voice = struct {
    samples: []const f32 = &.{},
    at: f64 = 0,
    rate: f64 = 1,
    gain: [2]f32 = .{ 0, 0 },
    /// The gain heard now, moving toward `gain`.
    now: [2]f32 = .{ 0, 0 },
    /// Nonzero for a lasting sound.
    key: u64 = 0,
    left: u32 = 0,
};

pub const Mixer = struct {
    bank: *const Bank,
    voices: [48]Voice = @splat(.{}),
    lock: std.atomic.Mutex = .unlocked,
    random: std.Random.DefaultPrng = .init(1),
    volume: f32 = 0.8,

    fn acquire(m: *Mixer) void {
        while (!m.lock.tryLock()) std.atomic.spinLoopHint();
    }

    pub fn update(m: *Mixer, events: []const sound.Event, listener: v.Pose) void {
        m.acquire();
        defer m.lock.unlock();
        m.keep(1, m.bank.ambience(), .{ 0.12, 0.12 }, 1);
        for (events) |e| {
            const offset = v.sub(e.position, listener.position);
            const distance = v.length(offset);
            if (distance > range) continue;
            const side: f32 = if (distance > 0.05) v.dot(v.scale(offset, 1 / distance), v.rotate(listener.rotation, .{ 1, 0, 0 })) else 0;
            const fall = 1 / (1 + distance * distance / 9);
            const pick = m.random.random().int(u32);
            const choice = m.bank.choose(e.kind, e.surface, pick) orelse continue;
            const level = choice.gain * std.math.clamp(e.strength, 0, 1) * fall;
            // equal power, never fully in one ear
            const angle = (std.math.clamp(side, -1, 1) * 0.8 + 1) * std.math.pi / 4.0;
            const gain: [2]f32 = .{ level * @cos(angle), level * @sin(angle) };
            if (bank_mod.lasts(e.kind)) {
                const key = (@as(u64, @intFromEnum(e.kind)) + 1) << 32 | e.source;
                m.keep(key, choice.samples, gain, e.pitch);
            } else {
                const voice = m.free(gain) orelse continue;
                // no two alike
                const vary = 0.94 + 0.12 * m.random.random().float(f32);
                voice.* = .{ .samples = choice.samples, .rate = e.pitch * vary, .gain = gain, .now = gain };
            }
        }
    }

    fn keep(m: *Mixer, key: u64, samples: []const f32, gain: [2]f32, pitch: f32) void {
        const voice = for (&m.voices) |*voice| {
            if (voice.key == key and voice.samples.len > 0) break voice;
        } else m.free(gain) orelse return;
        if (voice.key != key or voice.samples.len == 0) voice.* = .{ .samples = samples, .key = key };
        voice.samples = samples;
        voice.at = @mod(voice.at, @as(f64, @floatFromInt(samples.len)));
        voice.gain = gain;
        voice.rate = pitch;
        voice.left = hang;
    }

    /// A silent voice, else the quietest one-shot if the new sound is louder.
    fn free(m: *Mixer, gain: [2]f32) ?*Voice {
        var quietest: ?*Voice = null;
        for (&m.voices) |*voice| {
            if (voice.samples.len == 0) return voice;
            if (voice.key == 0 and (quietest == null or voice.gain[0] + voice.gain[1] < quietest.?.gain[0] + quietest.?.gain[1])) quietest = voice;
        }
        const found = quietest orelse return null;
        return if (found.gain[0] + found.gain[1] < gain[0] + gain[1]) found else null;
    }

    /// Fills interleaved stereo frames; runs on the audio thread.
    pub fn render(m: *Mixer, out: []f32) void {
        @memset(out, 0);
        m.acquire();
        defer m.lock.unlock();
        for (&m.voices) |*voice| {
            if (voice.samples.len == 0) continue;
            const length: f64 = @floatFromInt(voice.samples.len);
            var i: usize = 0;
            while (i + 1 < out.len) : (i += 2) {
                const looping = voice.key != 0;
                if (!looping and voice.at >= length) {
                    voice.samples = &.{};
                    break;
                }
                var target = voice.gain;
                if (looping) {
                    if (voice.left == 0) {
                        target = .{ 0, 0 };
                        if (voice.now[0] + voice.now[1] < 0.001) {
                            voice.* = .{};
                            break;
                        }
                    } else voice.left -= 1;
                }
                const whole: usize = @intFromFloat(voice.at);
                const next = if (whole + 1 < voice.samples.len) voice.samples[whole + 1] else if (looping) voice.samples[0] else 0;
                const part: f32 = @floatCast(voice.at - @floor(voice.at));
                const x = voice.samples[whole] + (next - voice.samples[whole]) * part;
                for (0..2) |c| {
                    voice.now[c] += (target[c] - voice.now[c]) * 0.002;
                    out[i + c] += x * voice.now[c];
                }
                voice.at += voice.rate;
                if (looping and voice.at >= length) voice.at -= length;
            }
        }
        for (out) |*s| s.* = std.math.clamp(s.* * m.volume, -1, 1);
    }
};
