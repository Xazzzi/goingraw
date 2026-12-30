//! Tool and machine sounds made at start: recordings of them would not differ by material.
const std = @import("std");

pub const rate = 48000;

pub const Recipe = struct {
    /// Seconds; a loop repeats without a click.
    length: f32,
    /// Hz of the tone, 0 for none.
    tone: f32 = 0,
    harmonics: f32 = 0.5,
    tone_level: f32 = 0,
    noise_level: f32 = 0,
    /// Band of the noise in Hz.
    low: f32 = 100,
    high: f32 = 8000,
    /// Share of the pitch gained over the length, or lost if negative.
    sweep: f32 = 0,
    /// Pulses a second that shape the whole, 0 for steady.
    pulse: f32 = 0,
    /// Share of sparse clicks, as in a welding arc.
    crackle: f32 = 0,
    /// Fades out over its length.
    decay: bool = false,
};

pub fn make(gpa: std.mem.Allocator, r: Recipe, seed: u64) ![]f32 {
    const n: usize = @intFromFloat(r.length * rate);
    const out = try gpa.alloc(f32, n);
    var random = std.Random.DefaultPrng.init(seed);
    const rng = random.random();
    var slow: f32 = 0;
    var fast: f32 = 0;
    const a_low = 1 - @exp(-std.math.tau * r.low / rate);
    const a_high = 1 - @exp(-std.math.tau * r.high / rate);
    // whole periods, so that loops meet their own start
    const tone = if (r.tone > 0) @round(r.tone * r.length) / r.length else 0;
    const pulse = if (r.pulse > 0) @round(r.pulse * r.length) / r.length else 0;
    for (out, 0..) |*sample, i| {
        const t = @as(f32, @floatFromInt(i)) / rate;
        const white = rng.float(f32) * 2 - 1;
        fast += a_high * (white - fast);
        slow += a_low * (white - slow);
        var x = (fast - slow) * r.noise_level;
        if (tone > 0) {
            var k: f32 = 1;
            var level: f32 = r.tone_level;
            while (k <= 6) : (k += 1) {
                const bent = t * (1 - @max(r.sweep, 0) * (1 - t / (2 * r.length)) + @min(r.sweep, 0) * t / (2 * r.length));
                x += @sin(std.math.tau * tone * k * bent) * level;
                level *= r.harmonics;
            }
        }
        if (pulse > 0) x *= 0.35 + 0.65 * std.math.pow(f32, 0.5 + 0.5 * @cos(std.math.tau * pulse * t), 3);
        if (r.crackle > 0 and rng.float(f32) < r.crackle) x += (rng.float(f32) * 2 - 1) * 0.9;
        if (r.decay) {
            const left = 1 - t / r.length;
            x *= left * left * @min(t * 200, 1);
        }
        sample.* = std.math.clamp(x, -1, 1);
    }
    return out;
}
