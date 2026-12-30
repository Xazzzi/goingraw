//! Which sounds an event can take: recordings for knocks and steps, synthesis for tools and machines.
const std = @import("std");
const sound = @import("../game/sound.zig");
const synth = @import("synth.zig");
const wav = @import("wav.zig");

const Kind = sound.Kind;
const Surface = sound.Surface;

/// Surfaces that sound alike.
pub const Family = enum { metal, wood, stone, glass, soft, grass, gravel, dirt, water };

pub fn family(s: Surface) Family {
    return switch (s) {
        .steel, .aluminium, .lead => .metal,
        .wood, .plywood => .wood,
        .concrete, .brick, .rock => .stone,
        .glass, .polycarbonate => .glass,
        .rubber, .plastic, .drywall => .soft,
        .grass => .grass,
        .gravel => .gravel,
        .dirt => .dirt,
        .water => .water,
    };
}

const Group = enum {
    hit_metal, hit_wood, hit_stone, hit_glass, hit_soft,
    break_metal, break_wood, break_stone, break_glass,
    step_metal, step_wood, step_stone, step_grass, step_gravel, step_dirt, step_soft, step_water,
    click,
};

/// Names of the recordings, as scripts/setup.sh leaves them.
const files = std.enums.directEnumArray(Group, []const []const u8, 0, .{
    .hit_metal = &.{ "metal_hit_01", "metal_hit_02", "metal_hit_03", "metal_hit_04", "metal_hit_05" },
    .hit_wood = &.{ "wood_hit_01", "wood_hit_02", "wood_hit_03", "wood_hit_04", "wood_hit_05", "wood_hit_06" },
    .hit_stone = &.{ "bfh1_rock_hit_01", "bfh1_rock_falling_01", "bfh1_rock_falling_02" },
    .hit_glass = &.{ "bfh1_glass_hit_01", "bfh1_glass_hit_02" },
    .hit_soft = &.{ "bfh1_hit_01", "bfh1_hit_02", "bfh1_hit_03", "bfh1_hit_04" },
    .break_metal = &.{ "bfh1_metal_falling_01", "bfh1_metal_falling_02" },
    .break_wood = &.{ "bfh1_wood_breaking_01", "bfh1_wood_breaking_02", "bfh1_wood_breaking_03" },
    .break_stone = &.{ "bfh1_rock_breaking_01", "bfh1_rock_breaking_02" },
    .break_glass = &.{ "bfh1_glass_breaking_01", "bfh1_glass_breaking_02" },
    .step_metal = &.{ "metal_sheet_01", "metal_sheet_02" },
    .step_wood = &.{ "sfx100v2_footstep_wood_01", "sfx100v2_footstep_wood_02", "sfx100v2_footstep_wood_03", "sfx100v2_footstep_wood_04" },
    .step_stone = &.{"stone01"},
    .step_grass = &.{ "leaves01", "leaves02" },
    .step_gravel = &.{"gravel"},
    .step_dirt = &.{"mud02"},
    .step_soft = &.{ "sfx100v2_footstep_01", "sfx100v2_footstep_02" },
    .step_water = &.{ "sfx100v2_footstep_wet_01", "sfx100v2_footstep_wet_02" },
    .click = &.{"switch_01"},
});

const Made = enum {
    cut_wood, cut_metal, cut_stone, cut_soft,
    grind, drill_wood, drill_metal, drill_stone,
    weld, weld_loop, spray, scrape_wood, scrape_metal, scrape_stone,
    engine, motor, jet, rolling, tap, horn, wind,
    grinding_metal, grinding_wood, grinding_stone, drilling_wood, drilling_metal, drilling_stone,
    spin_up, spin_down, arc, ratchet, clunk, rivet, hammer, scratch, beep, visor, rattle, creak,
};

const recipes = std.enums.directEnumArray(Made, synth.Recipe, 0, .{
    .cut_wood = .{ .length = 0.8, .noise_level = 0.9, .low = 300, .high = 2500, .pulse = 8, .decay = true },
    .cut_metal = .{ .length = 0.8, .noise_level = 0.8, .low = 2500, .high = 9000, .tone = 1850, .tone_level = 0.12, .pulse = 45, .decay = true },
    .cut_stone = .{ .length = 0.8, .noise_level = 1, .low = 600, .high = 4500, .crackle = 0.004, .pulse = 30, .decay = true },
    .cut_soft = .{ .length = 0.4, .noise_level = 0.7, .low = 800, .high = 3000, .decay = true },
    .grind = .{ .length = 0.7, .noise_level = 0.8, .low = 3000, .high = 11000, .tone = 620, .tone_level = 0.1, .crackle = 0.006, .decay = true },
    .drill_wood = .{ .length = 0.9, .tone = 140, .tone_level = 0.2, .harmonics = 0.7, .noise_level = 0.6, .low = 200, .high = 1800, .decay = true },
    .drill_metal = .{ .length = 0.9, .tone = 210, .tone_level = 0.18, .harmonics = 0.8, .noise_level = 0.6, .low = 2000, .high = 7000, .pulse = 70, .decay = true },
    .drill_stone = .{ .length = 0.9, .tone = 90, .tone_level = 0.25, .noise_level = 1, .low = 300, .high = 3500, .pulse = 28, .decay = true },
    .weld = .{ .length = 0.6, .noise_level = 0.25, .low = 1500, .high = 9000, .tone = 100, .tone_level = 0.12, .crackle = 0.03, .decay = true },
    .weld_loop = .{ .length = 1, .noise_level = 0.25, .low = 1500, .high = 9000, .tone = 100, .tone_level = 0.12, .crackle = 0.02 },
    .spray = .{ .length = 1, .noise_level = 0.5, .low = 3500, .high = 12000 },
    .scrape_wood = .{ .length = 1, .noise_level = 0.7, .low = 200, .high = 1500, .pulse = 17 },
    .scrape_metal = .{ .length = 1, .noise_level = 0.5, .low = 1500, .high = 6000, .tone = 1320, .tone_level = 0.06, .pulse = 23 },
    .scrape_stone = .{ .length = 1, .noise_level = 0.8, .low = 300, .high = 3000, .crackle = 0.002, .pulse = 13 },
    .engine = .{ .length = 1, .tone = 46, .tone_level = 0.3, .harmonics = 0.75, .noise_level = 0.25, .low = 60, .high = 900, .pulse = 23 },
    .motor = .{ .length = 1, .tone = 230, .tone_level = 0.15, .harmonics = 0.55, .noise_level = 0.1, .low = 500, .high = 3000 },
    .jet = .{ .length = 1, .noise_level = 0.9, .low = 150, .high = 2500 },
    .rolling = .{ .length = 1, .noise_level = 0.8, .low = 60, .high = 500, .pulse = 9 },
    .tap = .{ .length = 0.09, .noise_level = 0.6, .low = 700, .high = 4000, .tone = 330, .tone_level = 0.2, .decay = true },
    // low, so that it is air and not a hiss
    .wind = .{ .length = 10, .noise_level = 0.8, .low = 60, .high = 350, .pulse = 0.2 },
    .horn = .{ .length = 0.7, .tone = 392, .tone_level = 0.3, .harmonics = 0.7 },
    // loops of a tool under load, which do not fade
    .grinding_metal = .{ .length = 1, .noise_level = 0.8, .low = 3000, .high = 11000, .tone = 620, .tone_level = 0.1, .crackle = 0.006 },
    .grinding_wood = .{ .length = 1, .noise_level = 0.9, .low = 300, .high = 3000, .tone = 190, .tone_level = 0.1, .pulse = 38 },
    .grinding_stone = .{ .length = 1, .noise_level = 1, .low = 800, .high = 6000, .crackle = 0.008, .pulse = 27 },
    .drilling_wood = .{ .length = 1, .tone = 140, .tone_level = 0.2, .harmonics = 0.7, .noise_level = 0.6, .low = 200, .high = 1800, .pulse = 11 },
    .drilling_metal = .{ .length = 1, .tone = 210, .tone_level = 0.18, .harmonics = 0.8, .noise_level = 0.6, .low = 2000, .high = 7000, .pulse = 70 },
    .drilling_stone = .{ .length = 1, .tone = 90, .tone_level = 0.25, .noise_level = 1, .low = 300, .high = 3500, .pulse = 28 },
    .spin_up = .{ .length = 0.35, .tone = 230, .tone_level = 0.15, .harmonics = 0.55, .noise_level = 0.1, .low = 500, .high = 3000, .sweep = 0.8 },
    .spin_down = .{ .length = 0.7, .tone = 230, .tone_level = 0.15, .harmonics = 0.55, .noise_level = 0.08, .low = 500, .high = 2000, .sweep = -0.7, .decay = true },
    .arc = .{ .length = 0.15, .noise_level = 0.7, .low = 1500, .high = 10000, .crackle = 0.08, .decay = true },
    .ratchet = .{ .length = 0.06, .noise_level = 0.7, .low = 2000, .high = 8000, .tone = 1100, .tone_level = 0.2, .decay = true },
    .clunk = .{ .length = 0.25, .noise_level = 0.6, .low = 100, .high = 1200, .tone = 120, .tone_level = 0.35, .decay = true },
    .rivet = .{ .length = 0.18, .noise_level = 1, .low = 600, .high = 7000, .tone = 480, .tone_level = 0.2, .decay = true },
    .hammer = .{ .length = 0.3, .noise_level = 0.5, .low = 500, .high = 5000, .tone = 760, .tone_level = 0.3, .harmonics = 0.6, .decay = true },
    .scratch = .{ .length = 0.2, .noise_level = 0.6, .low = 2500, .high = 6000, .pulse = 35, .decay = true },
    .beep = .{ .length = 0.09, .tone = 1500, .tone_level = 0.25, .harmonics = 0.2, .decay = true },
    .visor = .{ .length = 0.14, .noise_level = 0.5, .low = 300, .high = 2500, .tone = 240, .tone_level = 0.2, .decay = true },
    .rattle = .{ .length = 1, .noise_level = 0.9, .low = 400, .high = 6000, .tone = 180, .tone_level = 0.2, .pulse = 20 },
    .creak = .{ .length = 1, .noise_level = 0.25, .low = 200, .high = 1500, .tone = 310, .tone_level = 0.2, .harmonics = 0.8, .pulse = 6, .crackle = 0.001 },
});

pub const Choice = struct { samples: []const f32, gain: f32 };

pub const Bank = struct {
    gpa: std.mem.Allocator,
    recorded: std.enums.EnumArray(Group, std.ArrayList([]f32)) = .initFill(.empty),
    made: std.enums.EnumArray(Made, []f32) = .initFill(&.{}),
    missing: u32 = 0,

    /// `folder` holds the recordings; those that are not there stay silent.
    pub fn init(gpa: std.mem.Allocator, io: std.Io, folder: []const u8) !Bank {
        var b: Bank = .{ .gpa = gpa };
        errdefer b.deinit();
        for (std.enums.values(Made)) |m| b.made.set(m, try synth.make(gpa, recipes[@intFromEnum(m)], @intFromEnum(m) + 1));
        for (std.enums.values(Group)) |group| for (files[@intFromEnum(group)]) |name| {
            var path: [1024]u8 = undefined;
            const file = try std.fmt.bufPrint(&path, "{s}/{s}.wav", .{ folder, name });
            const samples = wav.read(gpa, io, file) catch {
                b.missing += 1;
                continue;
            };
            try b.recorded.getPtr(group).append(gpa, samples);
        };
        return b;
    }

    pub fn deinit(b: *Bank) void {
        for (&b.recorded.values) |*list| {
            for (list.items) |s| b.gpa.free(s);
            list.deinit(b.gpa);
        }
        for (b.made.values) |s| b.gpa.free(s);
    }

    pub fn ambience(b: *const Bank) []const f32 {
        return b.made.get(.wind);
    }

    fn tone(b: *const Bank, m: Made, gain: f32) ?Choice {
        return .{ .samples = b.made.get(m), .gain = gain };
    }

    fn one(b: *const Bank, group: Group, pick: u32, gain: f32) ?Choice {
        const list = b.recorded.getPtrConst(group).items;
        return if (list.len > 0) .{ .samples = list[pick % list.len], .gain = gain } else null;
    }

    /// `pick` chooses among the variants.
    pub fn choose(b: *const Bank, kind: Kind, surface: Surface, pick: u32) ?Choice {
        const f = family(surface);
        const hit: Group = switch (f) {
            .metal => .hit_metal,
            .wood => .hit_wood,
            .stone, .gravel => .hit_stone,
            .glass => .hit_glass,
            .soft, .grass, .dirt, .water => .hit_soft,
        };
        return switch (kind) {
            .impact => b.one(hit, pick, 0.8),
            .grab => b.one(hit, pick, 0.3),
            .place, .remove => b.one(hit, pick, 0.5),
            .breaking => b.one(switch (f) {
                .metal => .break_metal,
                .wood => .break_wood,
                .glass => .break_glass,
                else => .break_stone,
            }, pick, 1),
            .footstep => b.one(switch (f) {
                .metal => .step_metal,
                .wood => .step_wood,
                .stone, .glass => .step_stone,
                .soft => .step_soft,
                .grass => .step_grass,
                .gravel => .step_gravel,
                .dirt => .step_dirt,
                .water => .step_water,
            }, pick, 0.35),
            .click => b.one(.click, pick, 0.4),
            .ui => b.tone(.tap, 0.25),
            .cut => b.tone(switch (f) {
                .wood => .cut_wood,
                .metal => .cut_metal,
                .stone, .glass, .gravel => .cut_stone,
                else => .cut_soft,
            }, 0.7),
            .bore => b.tone(switch (f) {
                .metal => .drill_metal,
                .stone, .glass, .gravel => .drill_stone,
                else => .drill_wood,
            }, 0.7),
            .drilling => b.tone(switch (f) {
                .metal => .drilling_metal,
                .stone, .glass, .gravel => .drilling_stone,
                else => .drilling_wood,
            }, 0.6),
            .weld => b.tone(.weld, 0.7),
            .welding => b.tone(.weld_loop, 0.6),
            .nail => b.one(.hit_metal, pick, 0.5),
            .unweld => b.tone(.grind, 0.7),
            .grinding => b.tone(switch (f) {
                .metal => .grinding_metal,
                .stone, .glass, .gravel => .grinding_stone,
                else => .grinding_wood,
            }, 0.6),
            .spin_up => b.tone(.spin_up, 0.35),
            .spin_down => b.tone(.spin_down, 0.35),
            .arc => b.tone(.arc, 0.6),
            .ratchet => b.tone(.ratchet, 0.45),
            .clunk => b.tone(.clunk, 0.8),
            .rivet => b.tone(.rivet, 0.7),
            .hammer => b.tone(.hammer, 0.8),
            .scratch => b.tone(.scratch, 0.35),
            .beep => b.tone(.beep, 0.3),
            .visor => b.tone(.visor, 0.5),
            .rattling => b.tone(.rattle, 0.7),
            .prying => b.tone(.creak, 0.6),
            .decal => b.tone(.tap, 0.4),
            .horn => b.tone(.horn, 0.6),
            .spraying => b.tone(.spray, 0.35),
            .scraping => b.tone(switch (f) {
                .metal => .scrape_metal,
                .wood => .scrape_wood,
                else => .scrape_stone,
            }, 0.4),
            .engine => b.tone(.engine, 0.6),
            .motor => b.tone(.motor, 0.3),
            .jet => b.tone(.jet, 0.6),
            .rolling => b.tone(.rolling, 0.4),
        };
    }
};

pub fn lasts(kind: Kind) bool {
    return switch (kind) {
        .grinding, .drilling, .welding, .spraying, .scraping, .engine, .motor, .jet, .rolling, .rattling, .prying => true,
        else => false,
    };
}
