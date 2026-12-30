//! Bakes the texture array of alpha cut-out cards for plants. u runs right, v down; twigs root at (0.5, 1).
const std = @import("std");

pub const size = 512;
pub const Layer = enum(u8) { broadleaf, blossom, conifer, bush, birch, clump, blossom_clump, conifer_far, clock, yellow, weed, seed };
pub const layer_count = @typeInfo(Layer).@"enum".field_names.len;
pub const levels = std.math.log2_int(u32, size) + 1;

const layer_bytes = size * size * 4;
const tau = std.math.tau;
const pi = std.math.pi;

/// All layers one after another, mip 0. Colour is sRGB with coverage in alpha; detail is the
/// tangent-space normal x (+u) and y (+v) around 128, translucency and occlusion (255 = open).
pub const Atlas = struct {
    color: []u8,
    detail: []u8,

    pub fn deinit(a: Atlas, gpa: std.mem.Allocator) void {
        gpa.free(a.color);
        gpa.free(a.detail);
    }
};

pub fn bake(gpa: std.mem.Allocator) !Atlas {
    const color = try gpa.alloc(u8, layer_bytes * layer_count);
    errdefer gpa.free(color);
    const detail = try gpa.alloc(u8, layer_bytes * layer_count);
    errdefer gpa.free(detail);
    const pixels = try gpa.alloc(Pixel, size * size);
    defer gpa.free(pixels);
    const scratch = try gpa.alloc([4]f32, size * size / 3 + 16);
    defer gpa.free(scratch);
    for (0..layer_count) |i| {
        @memset(pixels, @splat(0));
        var canvas: Canvas = .{ .pixels = pixels, .random = .{ .state = 0x9e3779b9 +% @as(u64, i) *% 0x6c62272e07bb0142 } };
        draw(&canvas, @fromBackingInt(@intCast(i)));
        resolve(pixels, scratch, color[i * layer_bytes ..][0..layer_bytes], detail[i * layer_bytes ..][0..layer_bytes]);
    }
    return .{ .color = color, .detail = detail };
}

/// Every mip of one layer, largest first.
pub const Chain = struct {
    color: []u8,
    detail: []u8,

    pub const Level = struct { size: u32, color: []const u8, detail: []const u8 };

    pub fn level(c: Chain, i: usize) Level {
        var offset: usize = 0;
        var s: usize = size;
        for (0..i) |_| {
            offset += s * s * 4;
            s /= 2;
        }
        return .{ .size = @intCast(s), .color = c.color[offset..][0 .. s * s * 4], .detail = c.detail[offset..][0 .. s * s * 4] };
    }

    pub fn deinit(c: Chain, gpa: std.mem.Allocator) void {
        gpa.free(c.color);
        gpa.free(c.detail);
    }
};

/// Scales alpha per mip so that as much passes a 0.5 alpha test as in mip 0 (Castano).
pub fn mips(gpa: std.mem.Allocator, atlas: Atlas, which: Layer) !Chain {
    var total: usize = 0;
    for (0..levels) |i| total += (@as(usize, size) >> @intCast(i)) * (@as(usize, size) >> @intCast(i)) * 4;
    const color = try gpa.alloc(u8, total);
    errdefer gpa.free(color);
    const detail = try gpa.alloc(u8, total);
    errdefer gpa.free(detail);
    const base = @as(usize, @backingInt(which)) * layer_bytes;
    @memcpy(color[0..layer_bytes], atlas.color[base..][0..layer_bytes]);
    @memcpy(detail[0..layer_bytes], atlas.detail[base..][0..layer_bytes]);

    // unscaled alpha of the previous level, so that scaling does not compound
    const alpha = try gpa.alloc(f32, size * size);
    defer gpa.free(alpha);
    var passing: usize = 0;
    for (alpha, 0..) |*a, i| {
        a.* = @floatFromInt(color[i * 4 + 3]);
        passing += @intFromBool(color[i * 4 + 3] >= 128);
    }
    const coverage = @as(f32, @floatFromInt(passing)) / (size * size);

    var source: usize = 0;
    var width: usize = size;
    while (width > 1) : (width /= 2) {
        const half = width / 2;
        const target = source + width * width * 4;
        var histogram: [1024]u32 = @splat(0);
        for (0..half) |y| {
            for (0..half) |x| {
                var rgb: [3]f32 = @splat(0);
                var data: [4]f32 = @splat(0);
                var weight: f32 = 0;
                var sum: f32 = 0;
                for ([4]usize{ 0, 1, width, width + 1 }) |step| {
                    const i = y * 2 * width + x * 2 + step;
                    const w = alpha[i] + 0.01;
                    for (&rgb, color[source + i * 4 ..][0..3]) |*c, v| c.* += w * @as(f32, @floatFromInt(v));
                    for (&data, detail[source + i * 4 ..][0..4]) |*c, v| c.* += w * @as(f32, @floatFromInt(v));
                    weight += w;
                    sum += alpha[i];
                }
                const o = y * half + x;
                for (color[target + o * 4 ..][0..3], rgb) |*out, c| out.* = @intFromFloat(c / weight + 0.5);
                for (detail[target + o * 4 ..][0..4], data) |*out, c| out.* = @intFromFloat(c / weight + 0.5);
                alpha[o] = sum / 4;
                histogram[@min(1023, @as(usize, @intFromFloat(alpha[o] * 4)))] += 1;
            }
        }
        const wanted: u32 = @intFromFloat(coverage * @as(f32, @floatFromInt(half * half)) + 0.5);
        var above: u32 = 0;
        var bin: usize = 1023;
        while (bin > 1) : (bin -= 1) {
            if (above + histogram[bin] / 2 >= wanted) break;
            above += histogram[bin];
        }
        const threshold = @as(f32, @floatFromInt(bin + 1)) / 4;
        for (0..half * half) |i| color[target + i * 4 + 3] = @intFromFloat(@min(255, alpha[i] * (127.5 / threshold) + 0.5));
        source = target;
    }
    return .{ .color = color, .detail = detail };
}

/// Premultiplied r, g, b, a, normal x, y, translucency, occlusion.
const Pixel = @Vector(8, f32);

const Random = struct {
    state: u64,

    fn float(r: *Random) f32 {
        r.state +%= 0x9e3779b97f4a7c15;
        var z = r.state;
        z = (z ^ (z >> 30)) *% 0xbf58476d1ce4e5b9;
        z = (z ^ (z >> 27)) *% 0x94d049bb133111eb;
        return @as(f32, @floatFromInt((z ^ (z >> 31)) >> 40)) / (1 << 24);
    }

    fn range(r: *Random, low: f32, high: f32) f32 {
        return low + (high - low) * r.float();
    }
};

const Shape = enum { line, leaf, petal, disc };

/// A shape along the spine from a to b, in uv units.
const Stroke = struct {
    a: [2]f32,
    b: [2]f32,
    /// Half width.
    w: f32,
    shape: Shape = .leaf,
    /// Sideways bow of the spine at its middle.
    bend: f32 = 0,
    /// Width at b over width at a, for lines.
    taper: f32 = 1,
    wave: f32 = 0,
    color: [3]f32,
    tilt: [2]f32 = .{ 0, 0 },
    /// How much the two halves lean apart.
    fold: f32 = 0,
    /// Lightness of the middle line over the blade.
    midrib: f32 = 0,
    translucency: f32 = 0.6,
    occlusion: f32 = 1,
    opacity: f32 = 1,

    fn profile(s: Stroke, t: f32) f32 {
        const x = std.math.clamp(t, 0, 1);
        const f: f32 = switch (s.shape) {
            .line => 1 + (s.taper - 1) * x,
            .leaf => blk: {
                const q = @sqrt(x) * @sqrt(@sqrt(x));
                break :blk 4 * q * (1 - q) * (0.55 + 0.45 * @min(1, 4 * q * (1 - q)));
            },
            .petal => if (x < 0.62) x * (1.24 - x) / 0.3844 else @sqrt(@max(0, 1 - (x - 0.62) * (x - 0.62) / 0.1444)),
            .disc => 2 * @sqrt(x * (1 - x)),
        };
        return if (s.wave == 0) s.w * f else s.w * f * (1 + s.wave * @sin(x * 37));
    }
};

const Canvas = struct {
    pixels: []Pixel,
    random: Random,

    fn draw(c: *Canvas, s: Stroke) void {
        const d = [2]f32{ s.b[0] - s.a[0], s.b[1] - s.a[1] };
        const length = @sqrt(d[0] * d[0] + d[1] * d[1]);
        if (length < 1e-5) return;
        const axis = [2]f32{ d[0] / length, d[1] / length };
        const side = [2]f32{ -axis[1], axis[0] };
        const reach = s.w * (1 + s.wave) * @max(1, s.taper) + @abs(s.bend) + 1.0 / @as(f32, size);
        var low: [2]usize = undefined;
        var high: [2]usize = undefined;
        for (0..2) |k| {
            low[k] = @intFromFloat(std.math.clamp((@min(s.a[k], s.b[k]) - reach) * size, 0, size));
            high[k] = @intFromFloat(std.math.clamp((@max(s.a[k], s.b[k]) + reach) * size + 1, 0, size));
        }
        const bow = 4 * s.bend;
        const margin = (1.2 + 3 * @abs(s.bend) / length) / @as(f32, size);
        for (low[1]..high[1]) |y| {
            for (low[0]..high[0]) |x| {
                const p = [2]f32{ (@as(f32, @floatFromInt(x)) + 0.5) / size - s.a[0], (@as(f32, @floatFromInt(y)) + 0.5) / size - s.a[1] };
                const along = p[0] * axis[0] + p[1] * axis[1];
                const t = along / length;
                if (along < -margin or along > length + margin) continue;
                const across = p[0] * side[0] + p[1] * side[1] - bow * t * (1 - t);
                const half = s.profile(t);
                const inside = half - @abs(across);
                if (inside < -margin) continue;
                var cover: f32 = 1;
                if (inside < margin or along < margin or along > length - margin) {
                    var hits: u32 = 0;
                    for (0..4) |j| {
                        for (0..4) |i| {
                            const q = [2]f32{
                                p[0] + (@as(f32, @floatFromInt(i)) - 1.5) / (4.0 * size),
                                p[1] + (@as(f32, @floatFromInt(j)) - 1.5) / (4.0 * size),
                            };
                            const u = (q[0] * axis[0] + q[1] * axis[1]) / length;
                            if (u < 0 or u > 1) continue;
                            const v = q[0] * side[0] + q[1] * side[1] - bow * u * (1 - u);
                            hits += @intFromBool(@abs(v) <= s.profile(u));
                        }
                    }
                    if (hits == 0) continue;
                    cover = @as(f32, @floatFromInt(hits)) / 16;
                }
                cover *= s.opacity;
                const rel = std.math.clamp(across / @max(half, 1e-5), -1, 1);
                var color = s.color;
                var normal = s.tilt;
                const lean = if (s.shape == .line) rel * 0.7 else if (rel < 0) -s.fold else s.fold;
                normal[0] += side[0] * lean;
                normal[1] += side[1] * lean;
                if (s.midrib != 0) {
                    const rib = @max(0, 1 - @abs(across) * size / (1.0 + 2.2 * (1 - t)));
                    // side veins run forwards off the midrib
                    const phase = t * length * 55 - @abs(across) * 75;
                    const vein: f32 = if (@abs(rel) < 0.85 and phase - @floor(phase) < 0.16) 0.3 else 0;
                    const lift = 1 + s.midrib * @max(rib, vein) - 0.1 * @abs(rel) + (if (rel < 0) @as(f32, -0.05) else 0.05);
                    for (&color) |*v| v.* *= lift;
                }
                const sample: Pixel = .{ color[0], color[1], color[2], 1, normal[0], normal[1], s.translucency, s.occlusion };
                const out = &c.pixels[y * size + x];
                out.* = sample * @as(Pixel, @splat(cover)) + out.* * @as(Pixel, @splat(1 - cover));
            }
        }
    }

    fn line(c: *Canvas, a: [2]f32, b: [2]f32, width: f32, taper: f32, color: [3]f32) void {
        c.draw(.{ .a = a, .b = b, .w = width, .shape = .line, .taper = taper, .color = color, .translucency = 0.05, .occlusion = 0.7 });
    }

    fn jitter(c: *Canvas, color: [3]f32, amount: f32) [3]f32 {
        const light = 1 + c.random.range(-amount, amount);
        const warm = c.random.range(-amount, amount) * 0.5;
        return .{ color[0] * light * (1 + warm), color[1] * light, color[2] * light * (1 - warm) };
    }

    /// One leaf with its own turn and tone; kept inside the card.
    fn leaf(c: *Canvas, at: [2]f32, angle: f32, length: f32, ratio: f32, color: [3]f32, age: f32) void {
        var l = length;
        var tip: [2]f32 = undefined;
        for (0..4) |_| {
            tip = .{ at[0] + @sin(angle) * l, at[1] - @cos(angle) * l };
            if (@min(tip[0], tip[1]) > 0.02 and @max(tip[0], tip[1]) < 0.98) break;
            l *= 0.75;
        } else return;
        const r = &c.random;
        const tilt = [2]f32{ r.range(-0.55, 0.55), r.range(-0.55, 0.55) };
        const tone = 0.82 + 0.2 * age + 0.07 * (tilt[1] * -0.5 + tilt[0] * -0.3);
        var tinted = c.jitter(color, 0.09);
        // some lean to yellow-green, some to olive
        const hue = r.range(-1, 1);
        tinted[0] *= 1 + 0.16 * hue;
        tinted[2] *= 1 - 0.12 * hue;
        for (&tinted) |*v| v.* *= tone;
        c.draw(.{
            .a = at,
            .b = tip,
            .w = l * ratio,
            .bend = l * r.range(-0.1, 0.1),
            .color = tinted,
            .tilt = tilt,
            .fold = r.range(0.1, 0.35),
            .midrib = 0.11,
            .translucency = r.range(0.5, 0.85),
            .occlusion = 0.45 + 0.55 * age,
        });
    }

    fn flower(c: *Canvas, at: [2]f32, radius: f32, age: f32) void {
        const r = &c.random;
        const turn = r.range(0, tau);
        const squash = r.range(0.65, 1);
        const lie = r.range(0, pi);
        const pink = r.float();
        const tone = 0.8 + 0.2 * age;
        const base = [3]f32{ 250 * tone, (246 - 24 * pink) * tone, (242 - 14 * pink) * tone };
        const tilt = [2]f32{ r.range(-0.4, 0.4), r.range(-0.4, 0.4) };
        for (0..5) |i| {
            const a = turn + @as(f32, @floatFromInt(i)) * tau / 5.0;
            const x = @cos(a) * radius;
            const y = @sin(a) * radius * squash;
            const tip = [2]f32{ at[0] + x * @cos(lie) - y * @sin(lie), at[1] + x * @sin(lie) + y * @cos(lie) };
            c.draw(.{ .a = at, .b = tip, .w = radius * 0.44, .shape = .petal, .color = c.jitter(base, 0.04), .tilt = .{ tilt[0] + @cos(a) * 0.25, tilt[1] + @sin(a) * 0.25 }, .translucency = 0.8, .occlusion = 0.6 + 0.4 * age });
        }
        c.dot(at, radius * 0.17, .{ 206 * tone, 168 * tone, 112 * tone }, age);
    }

    fn dot(c: *Canvas, at: [2]f32, radius: f32, color: [3]f32, age: f32) void {
        c.draw(.{ .a = .{ at[0] - radius, at[1] }, .b = .{ at[0] + radius, at[1] }, .w = radius, .shape = .disc, .color = color, .translucency = 0.4, .occlusion = 0.6 + 0.4 * age });
    }
};

/// A bowed twig as a polyline.
const Twig = struct {
    points: [9][2]f32,

    fn init(from: [2]f32, angle: f32, length: f32, curl: f32) Twig {
        var t: Twig = undefined;
        t.points[0] = from;
        var a = angle;
        for (1..9) |i| {
            a += curl / 8.0;
            var p = .{ t.points[i - 1][0] + @sin(a) * length / 8.0, t.points[i - 1][1] - @cos(a) * length / 8.0 };
            p[0] = std.math.clamp(p[0], 0.05, 0.95);
            p[1] = std.math.clamp(p[1], 0.05, 1);
            t.points[i] = p;
        }
        return t;
    }

    fn at(t: Twig, s: f32) struct { p: [2]f32, angle: f32 } {
        const f = std.math.clamp(s, 0, 0.999) * 8;
        const i: usize = @intFromFloat(f);
        const k = f - @floor(f);
        const a = t.points[i];
        const b = t.points[i + 1];
        return .{ .p = .{ a[0] + (b[0] - a[0]) * k, a[1] + (b[1] - a[1]) * k }, .angle = std.math.atan2(b[0] - a[0], a[1] - b[1]) };
    }

    fn draw(t: Twig, c: *Canvas, width: f32, color: [3]f32) void {
        for (0..8) |i| {
            const k: f32 = @floatFromInt(i);
            c.line(t.points[i], t.points[i + 1], width * (1 - k / 10.0), 1 - 0.1 / (1 - k / 10.0), color);
        }
    }
};

const bark = [3]f32{ 92, 74, 56 };

/// Short shoots off every twig, to carry many small leaves.
fn twiglets(c: *Canvas, twigs: []const Twig, out: []Twig, width: f32) void {
    const r = &c.random;
    for (out, 0..) |*t, i| {
        const from = twigs[i % twigs.len].at(r.range(0.2, 0.95));
        const side: f32 = if (i / twigs.len % 2 == 0) 1 else -1;
        t.* = .init(from.p, from.angle + side * r.range(0.5, 1.2), r.range(0.07, 0.15), -side * r.range(0.1, 0.6));
        t.draw(c, width, bark);
    }
}

/// A stem with alternating side twigs, the usual spray of a broadleaf.
fn spray(c: *Canvas, twigs: []Twig, spread: f32, curl: f32, width: f32) void {
    const r = &c.random;
    twigs[0] = .init(.{ 0.5, 1 }, r.range(-0.1, 0.1), 0.78, r.range(-0.3, 0.3));
    for (twigs[1..], 1..) |*twig, i| {
        const t = 0.12 + 0.76 * @as(f32, @floatFromInt(i - 1)) / @as(f32, @floatFromInt(twigs.len - 1));
        const from = twigs[0].at(t);
        const side: f32 = if (i % 2 == 0) 1 else -1;
        twig.* = .init(from.p, from.angle + side * spread * r.range(0.75, 1.2), r.range(0.3, 0.46) * (1 - 0.45 * t), -side * curl * r.range(0.5, 1.5));
    }
    for (twigs, 0..) |twig, i| twig.draw(c, if (i == 0) width else width * 0.55, bark);
}

fn leafy(c: *Canvas, twigs: []const Twig, count: u32, length: [2]f32, ratio: [2]f32, color: [3]f32, splay: [2]f32) void {
    const r = &c.random;
    for (0..count) |i| {
        const age = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(count));
        const twig = twigs[i % twigs.len];
        const n: f32 = @floatFromInt(i / twigs.len);
        const per = @as(f32, @floatFromInt(count)) / @as(f32, @floatFromInt(twigs.len));
        const end = i / twigs.len == 0;
        const s: f32 = if (end) 1 else std.math.clamp(0.2 + 0.8 * @mod(n * 0.618, 1.0) + r.range(-0.5, 0.5) / per, 0.1, 1);
        const at = twig.at(s);
        const side: f32 = if (r.float() < 0.5) -1 else 1;
        const angle = at.angle + if (end) r.range(-0.3, 0.3) else side * r.range(splay[0], splay[1]);
        const reach = r.range(0.004, 0.022);
        const root = [2]f32{ at.p[0] + @sin(angle) * reach, at.p[1] - @cos(angle) * reach };
        c.line(at.p, root, 0.0013, 1, .{ 110, 110, 60 });
        c.leaf(root, angle, r.range(length[0], length[1]), r.range(ratio[0], ratio[1]), color, age);
    }
}

fn draw(c: *Canvas, layer: Layer) void {
    const r = &c.random;
    switch (layer) {
        .broadleaf => {
            var twigs: [9]Twig = undefined;
            spray(c, &twigs, 1.0, 0.5, 0.0075);
            var fine: [36]Twig = undefined;
            twiglets(c, &twigs, &fine, 0.0024);
            leafy(c, &fine, 270, .{ 0.058, 0.094 }, .{ 0.28, 0.36 }, .{ 108, 136, 62 }, .{ 0.35, 1.35 });
        },
        .bush => {
            var twigs: [13]Twig = undefined;
            spray(c, &twigs, 1.05, 0.6, 0.006);
            var fine: [60]Twig = undefined;
            twiglets(c, &twigs, &fine, 0.0018);
            leafy(c, &fine, 660, .{ 0.035, 0.056 }, .{ 0.29, 0.38 }, .{ 103, 131, 62 }, .{ 0.4, 1.4 });
        },
        .blossom => {
            var twigs: [8]Twig = undefined;
            spray(c, &twigs, 1.0, 0.45, 0.0075);
            var fine: [30]Twig = undefined;
            twiglets(c, &twigs, &fine, 0.0024);
            leafy(c, &fine, 130, .{ 0.033, 0.056 }, .{ 0.26, 0.34 }, .{ 138, 156, 74 }, .{ 0.3, 1.2 });
            const count = 185;
            for (0..count) |i| {
                const twig = fine[i % fine.len];
                const s: f32 = if (i < fine.len) 0.95 else r.range(0.15, 1);
                const at = twig.at(s).p;
                const p = [2]f32{ std.math.clamp(at[0] + r.range(-0.03, 0.03), 0.05, 0.95), std.math.clamp(at[1] + r.range(-0.03, 0.03), 0.05, 0.95) };
                c.flower(p, r.range(0.018, 0.029), @as(f32, @floatFromInt(i)) / count);
            }
        },
        .birch => {
            var twigs: [11]Twig = undefined;
            twigs[0] = .init(.{ 0.5, 1 }, 0.02, 0.84, r.range(-0.3, 0.3));
            for (twigs[1..], 1..) |*twig, i| {
                const t = 0.05 + 0.07 * @as(f32, @floatFromInt(i - 1));
                const from = twigs[0].at(t);
                const side: f32 = if (i % 2 == 0) 1 else -1;
                // they curl towards the tip, which hangs lowest in the world
                const angle = side * r.range(0.8, 1.3);
                twig.* = .init(from.p, angle, r.range(0.3, 0.5) * (1 - 0.4 * t), -angle * r.range(0.7, 1));
            }
            for (twigs, 0..) |twig, i| twig.draw(c, if (i == 0) 0.0045 else 0.0022, .{ 84, 66, 56 });
            leafy(c, &twigs, 390, .{ 0.029, 0.046 }, .{ 0.34, 0.44 }, .{ 128, 156, 70 }, .{ 0.3, 1.1 });
        },
        .conifer => conifer(c),
        .clump => clump(c, 0),
        .blossom_clump => clump(c, 0.55),
        .conifer_far => coniferFar(c),
        .clock => clock(c),
        .yellow => yellow(c),
        .weed => weed(c),
        .seed => seedStem(c),
    }
}

/// Needles along both sides of a shoot.
fn needles(c: *Canvas, a: [2]f32, b: [2]f32, length: f32, step: f32, color: [3]f32, age: f32) void {
    const r = &c.random;
    const d = [2]f32{ b[0] - a[0], b[1] - a[1] };
    const span = @sqrt(d[0] * d[0] + d[1] * d[1]);
    const angle = std.math.atan2(d[0], -d[1]);
    const count: u32 = @intFromFloat(@max(2, span / step));
    for (0..count) |i| {
        const t = (@as(f32, @floatFromInt(i)) + r.float()) / @as(f32, @floatFromInt(count));
        const at = [2]f32{ a[0] + d[0] * t, a[1] + d[1] * t };
        const tip = t * t;
        for ([2]f32{ -1, 1 }) |side| {
            const turn = angle + side * r.range(0.6, 1.25);
            const l = length * r.range(0.7, 1.15) * (1 - 0.35 * tip);
            const end = [2]f32{ std.math.clamp(at[0] + @sin(turn) * l, 0.008, 0.992), std.math.clamp(at[1] - @cos(turn) * l, 0.008, 0.992) };
            const tone = 0.62 + 0.3 * age + 0.42 * tip + r.range(-0.1, 0.1);
            c.draw(.{ .a = at, .b = end, .w = 0.0024, .shape = .line, .taper = 0.35, .color = .{ color[0] * tone, color[1] * tone, color[2] * tone }, .tilt = .{ side * @cos(angle) * 0.4 + r.range(-0.2, 0.2), side * @sin(angle) * 0.4 + r.range(-0.2, 0.2) }, .translucency = 0.2 + 0.2 * tip, .occlusion = 0.4 + 0.4 * age + 0.2 * tip });
        }
    }
}

const fir = [3]f32{ 58, 92, 70 };

fn conifer(c: *Canvas) void {
    const r = &c.random;
    const main: Twig = .init(.{ 0.5, 1 }, 0, 0.93, r.range(-0.08, 0.08));
    main.draw(c, 0.011, bark);
    const pairs = 15;
    for (0..pairs * 2) |i| {
        const t = 0.04 + 0.9 * @as(f32, @floatFromInt(i / 2)) / pairs + r.range(-0.015, 0.015) + 0.02 * @as(f32, @floatFromInt(i % 2));
        const from = main.at(t);
        const side: f32 = if (i % 2 == 0) 1 else -1;
        const angle = from.angle + side * r.range(0.85, 1.15);
        const length = (0.43 * (1 - t * 0.82) + 0.035) * r.range(0.75, 1.08);
        const twig: Twig = .init(from.p, angle, length, -side * r.range(0.15, 0.5));
        twig.draw(c, 0.0045, bark);
        const age = @as(f32, @floatFromInt(i)) / (pairs * 2);
        for (0..8) |k| needles(c, twig.points[k], twig.points[k + 1], 0.05, 0.0057, fir, age);
    }
    for (0..8) |k| needles(c, main.points[k], main.points[k + 1], 0.055, 0.006, fir, 1);
}

/// A fir tier seen from the side: drooping boughs under one tip.
fn coniferFar(c: *Canvas) void {
    const r = &c.random;
    c.line(.{ 0.5, 1 }, .{ 0.5, 0.08 }, 0.018, 0.2, .{ 70, 56, 44 });
    const count = 30;
    for (0..count) |i| {
        const age = @as(f32, @floatFromInt(i)) / count;
        const t = @mod(@as(f32, @floatFromInt(i)) * 0.618, 1.0);
        const from = [2]f32{ 0.5 + r.range(-0.02, 0.02), 0.08 + 0.66 * t };
        const side: f32 = if (i % 2 == 0) 1 else -1;
        const length = (0.1 + 0.42 * t) * r.range(0.7, 1.05);
        const bough: Twig = .init(from, side * r.range(1.8, 2.3), length, -side * r.range(0.3, 0.9));
        bough.draw(c, 0.006, .{ 62, 56, 44 });
        for (0..8) |k| needles(c, bough.points[k], bough.points[k + 1], 0.062 * (1 - 0.04 * @as(f32, @floatFromInt(k))), 0.0062, .{ 54, 88, 68 }, age);
    }
    needles(c, .{ 0.5, 0.2 }, .{ 0.5, 0.03 }, 0.055, 0.0062, .{ 54, 88, 68 }, 1);
}

/// Many sprigs in a ragged blob; `blossom` is the share of white in it.
fn clump(c: *Canvas, blossom: f32) void {
    const r = &c.random;
    const count = 55;
    var centres: [count][2]f32 = undefined;
    for (&centres, 0..) |*centre, i| {
        // a sunflower fills the disc evenly; drawing order is shuffled against it
        const k: f32 = @floatFromInt((i * 21) % count);
        const a = k * 2.39996 + r.range(-0.3, 0.3);
        const d = 0.38 * @sqrt((k + 0.3) / count) * r.range(0.8, 1.12);
        centre.* = .{ 0.5 + @cos(a) * d, 0.49 + @sin(a) * d };
    }
    for (centres, 0..) |centre, i| {
        const age = @as(f32, @floatFromInt(i)) / count;
        // sprigs differ in light, which reads as depth from far off; low and inner ones are shaded
        const light = 0.72 + 0.4 * age + r.range(-0.14, 0.14) - 0.55 * (centre[1] - 0.5);
        const spread = r.range(0.045, 0.085);
        for (0..50) |_| {
            const a = r.range(0, tau);
            const d = spread * @sqrt(r.float());
            const at = [2]f32{ centre[0] + @cos(a) * d, centre[1] + @sin(a) * d };
            if (r.float() < blossom) {
                const tone = std.math.clamp(light * 0.35 + 0.66, 0, 1);
                c.flower(at, r.range(0.011, 0.016), tone);
            } else c.leaf(at, a + r.range(-0.8, 0.8), r.range(0.022, 0.036), 0.36, .{ 106 * light, 136 * light, 62 * light }, age);
        }
    }
}

fn clock(c: *Canvas) void {
    const r = &c.random;
    const centre = [2]f32{ 0.5, 0.5 };
    c.draw(.{ .a = .{ 0.06, 0.5 }, .b = .{ 0.94, 0.5 }, .w = 0.44, .shape = .disc, .color = .{ 214, 216, 210 }, .opacity = 0.22, .translucency = 0.9 });
    const count = 190;
    for (0..count) |i| {
        const z = 1 - 2 * (@as(f32, @floatFromInt((i * 71) % count)) + 0.5) / count;
        const a = @as(f32, @floatFromInt(i)) * 2.39996;
        const q = @sqrt(1 - z * z);
        const dir = [2]f32{ @cos(a) * q, @sin(a) * q };
        const reach = r.range(0.4, 0.445);
        const tip = [2]f32{ 0.5 + dir[0] * reach, 0.5 + dir[1] * reach };
        const light = 0.82 + 0.16 * @as(f32, @floatFromInt(i)) / count;
        const color = [3]f32{ 232 * light, 234 * light, 228 * light };
        const normal = [2]f32{ dir[0] * 0.8, dir[1] * 0.8 };
        c.draw(.{ .a = centre, .b = tip, .w = 0.0017, .shape = .line, .color = .{ color[0] * 0.85, color[1] * 0.85, color[2] * 0.82 }, .tilt = normal, .opacity = 0.75, .translucency = 0.9 });
        const turn = r.range(0, tau);
        for (0..6) |k| {
            const b = turn + @as(f32, @floatFromInt(k)) * tau / 6.0;
            const l = r.range(0.022, 0.036);
            c.draw(.{ .a = tip, .b = .{ tip[0] + @cos(b) * l, tip[1] + @sin(b) * l }, .w = 0.0024, .shape = .line, .taper = 0.4, .color = color, .tilt = normal, .translucency = 0.9 });
        }
    }
    c.dot(centre, 0.085, .{ 134, 126, 104 }, 0.6);
    for (0..70) |_| {
        const a = r.range(0, tau);
        const d = 0.1 * @sqrt(r.float());
        c.dot(.{ 0.5 + @cos(a) * d, 0.5 + @sin(a) * d }, 0.008, .{ 100, 84, 62 }, 0.5);
    }
}

fn yellow(c: *Canvas) void {
    const r = &c.random;
    const rings = [_]struct { count: u32, reach: f32, width: f32, color: [3]f32 }{
        .{ .count = 30, .reach = 0.47, .width = 0.034, .color = .{ 236, 190, 30 } },
        .{ .count = 28, .reach = 0.39, .width = 0.032, .color = .{ 250, 208, 36 } },
        .{ .count = 22, .reach = 0.29, .width = 0.028, .color = .{ 252, 214, 40 } },
        .{ .count = 16, .reach = 0.18, .width = 0.022, .color = .{ 246, 188, 26 } },
    };
    for (rings, 0..) |ring, level| {
        for (0..ring.count) |i| {
            const a = tau * (@as(f32, @floatFromInt(i)) + r.range(-0.3, 0.3)) / @as(f32, @floatFromInt(ring.count)) + @as(f32, @floatFromInt(level)) * 0.1;
            const l = ring.reach * r.range(0.86, 1.02);
            c.draw(.{ .a = .{ 0.5, 0.5 }, .b = .{ 0.5 + @cos(a) * l, 0.5 + @sin(a) * l }, .w = ring.width, .shape = .petal, .color = c.jitter(ring.color, 0.07), .tilt = .{ @cos(a) * 0.3 + r.range(-0.2, 0.2), @sin(a) * 0.3 + r.range(-0.2, 0.2) }, .fold = 0.2, .translucency = 0.55, .occlusion = 0.6 + 0.13 * @as(f32, @floatFromInt(level)) });
        }
    }
    for (0..60) |_| {
        const a = r.range(0, tau);
        const d = 0.09 * @sqrt(r.float());
        c.dot(.{ 0.5 + @cos(a) * d, 0.5 + @sin(a) * d }, 0.012, c.jitter(.{ 222, 150, 16 }, 0.15), 0.7);
    }
}

fn weed(c: *Canvas) void {
    const r = &c.random;
    const stalk = [3]f32{ 122, 144, 76 };
    c.line(.{ 0.5, 1 }, .{ 0.5, 0.82 }, 0.022, 0.8, stalk);
    c.draw(.{ .a = .{ 0.5, 0.91 }, .b = .{ 0.5, 0.02 }, .w = 0.175, .wave = 0.022, .color = .{ 96, 128, 58 }, .fold = 0.2, .translucency = 0.6 });
    // blemishes keep the broad blade from looking flat
    for (0..70) |_| c.draw(.{ .a = .{ r.range(0.38, 0.58), r.range(0.2, 0.75) }, .b = .{ r.range(0.43, 0.57), r.range(0.25, 0.7) }, .w = r.range(0.012, 0.03), .color = c.jitter(.{ 100, 134, 56 }, 0.14), .opacity = 0.2 });
    c.line(.{ 0.5, 0.91 }, .{ 0.5, 0.1 }, 0.012, 0.15, stalk);
    for (0..14) |i| {
        const side: f32 = if (i % 2 == 0) 1 else -1;
        const v = 0.82 - 0.095 * @as(f32, @floatFromInt(i / 2)) - 0.02 * @as(f32, @floatFromInt(i % 2));
        const reach = 0.135 * (1 - 0.55 * @abs(v - 0.52) / 0.45);
        c.draw(.{ .a = .{ 0.5, v }, .b = .{ 0.5 + side * reach, v - 0.11 }, .w = 0.004, .shape = .line, .taper = 0.2, .bend = -side * 0.022, .color = stalk, .translucency = 0.4 });
    }
}

fn seedStem(c: *Canvas) void {
    const r = &c.random;
    const stem: Twig = .init(.{ 0.5, 1 }, -0.05, 0.93, 0.18);
    stem.draw(c, 0.0075, .{ 150, 158, 96 });
    for (0..46) |i| {
        const t = 0.6 + 0.4 * @as(f32, @floatFromInt(i)) / 46.0;
        const from = stem.at(t);
        const side: f32 = if (i % 2 == 0) 1 else -1;
        const angle = from.angle + side * r.range(0.3, 0.9);
        const reach = r.range(0.06, 0.24) * (1.25 - t);
        const end = [2]f32{ from.p[0] + @sin(angle) * reach, @max(0.09, from.p[1] - @cos(angle) * reach) };
        c.line(from.p, end, 0.0022, 0.7, .{ 162, 160, 104 });
        const lean = angle * 0.6;
        const l = r.range(0.05, 0.075);
        c.draw(.{ .a = end, .b = .{ end[0] + @sin(lean) * l, @max(0.012, end[1] - @cos(lean) * l) }, .w = 0.014, .color = c.jitter(.{ 184, 172, 112 }, 0.12), .midrib = 0.2, .tilt = .{ r.range(-0.4, 0.4), 0 }, .translucency = 0.7 });
    }
}

/// Fills transparent texels from their neighbourhood and packs the two textures.
fn resolve(pixels: []const Pixel, scratch: [][4]f32, color: []u8, detail: []u8) void {
    // a pyramid of average colour, from 256 down to 1
    var offsets: [levels]usize = undefined;
    var used: usize = 0;
    var width: usize = size / 2;
    var level: usize = 1;
    while (width > 0) : ({
        width /= 2;
        level += 1;
    }) {
        offsets[level] = used;
        for (0..width) |y| {
            for (0..width) |x| {
                var sum: [4]f32 = @splat(0);
                for ([4][2]usize{ .{ 0, 0 }, .{ 1, 0 }, .{ 0, 1 }, .{ 1, 1 } }) |d| {
                    const i = (y * 2 + d[1]) * width * 2 + x * 2 + d[0];
                    const v: [4]f32 = if (level == 1) .{ pixels[i][0], pixels[i][1], pixels[i][2], pixels[i][3] } else scratch[offsets[level - 1] + i];
                    for (&sum, v) |*s, k| s.* += k;
                }
                for (&sum) |*s| s.* /= 4;
                scratch[used + y * width + x] = sum;
            }
        }
        used += width * width;
    }
    for (pixels, 0..) |p, i| {
        const alpha = p[3];
        var rgb: [3]f32 = .{ 128, 128, 128 };
        var data: [4]f32 = .{ 0, 0, 0.5, 1 };
        if (alpha > 0.004) {
            rgb = .{ p[0] / alpha, p[1] / alpha, p[2] / alpha };
            data = .{ p[4] / alpha, p[5] / alpha, p[6] / alpha, p[7] / alpha };
        } else {
            var l: usize = 1;
            while (l < levels) : (l += 1) {
                const v = scratch[offsets[l] + (i / size >> @intCast(l)) * (@as(usize, size) >> @intCast(l)) + (i % size >> @intCast(l))];
                if (v[3] > 0.01) {
                    rgb = .{ v[0] / v[3], v[1] / v[3], v[2] / v[3] };
                    break;
                }
            }
        }
        for (color[i * 4 ..][0..3], rgb) |*out, v| out.* = byte(v);
        color[i * 4 + 3] = byte(alpha * 255);
        const n = [2]f32{ std.math.clamp(data[0], -0.9, 0.9), std.math.clamp(data[1], -0.9, 0.9) };
        detail[i * 4 ..][0..4].* = .{ byte(128 + n[0] * 127), byte(128 + n[1] * 127), byte(data[2] * 255), byte(data[3] * 255) };
    }
}

fn byte(v: f32) u8 {
    return @intFromFloat(std.math.clamp(v + 0.5, 0, 255));
}

fn passShare(color: []const u8) f32 {
    var n: usize = 0;
    for (0..color.len / 4) |i| n += @intFromBool(color[i * 4 + 3] >= 128);
    return @as(f32, @floatFromInt(n)) / @as(f32, @floatFromInt(color.len / 4));
}

test "atlas is deterministic, cut out and keeps its coverage in the mips" {
    const gpa = std.testing.allocator;
    const a = try bake(gpa);
    defer a.deinit(gpa);
    const b = try bake(gpa);
    defer b.deinit(gpa);
    try std.testing.expectEqualSlices(u8, a.color, b.color);
    try std.testing.expectEqualSlices(u8, a.detail, b.detail);
    for (0..layer_count) |i| {
        const chain = try mips(gpa, a, @fromBackingInt(@intCast(i)));
        defer chain.deinit(gpa);
        const full = passShare(chain.level(0).color);
        try std.testing.expect(full > 0.03 and full < 0.85);
        for (1..6) |l| try std.testing.expectApproxEqAbs(full, passShare(chain.level(l).color), 0.04);
    }
}
