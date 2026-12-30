//! The left hand's ring: what to build with, and the panels.
const std = @import("std");
const catalog = @import("catalog.zig");
const tools = @import("tools.zig");
const menu = @import("menu.zig");
const fasten = @import("fasten.zig");
const ring = @import("ring.zig");
const input = @import("../input.zig");
const Game = @import("game.zig").Game;

/// Clockwise from the top.
pub const groups = [_][]const u8{ "Materials", "Recent", "Fasteners", "Sizes", "Colours", "Panels" };
const Group = enum { materials, recent, fasteners, sizes, colours, panels };

const fasteners = [_]struct { name: []const u8, tool: tools.Tool }{
    .{ .name = "Bolt", .tool = .bolt },
    .{ .name = "Big bolt", .tool = .big_bolt },
    .{ .name = "Rivet", .tool = .rivet },
    .{ .name = "Screw", .tool = .screw },
};
const panels = [_][]const u8{ "Shop", "Blueprints", "Settings" };
const materials = std.enums.values(catalog.Material);

/// The parts last picked, newest first.
pub const Recent = struct {
    kinds: [6]catalog.Kind = .{ .block, .beam, .plate, .rod, .wheel, .gear },

    pub fn add(r: *Recent, kind: catalog.Kind) void {
        var i = std.mem.indexOfScalar(catalog.Kind, &r.kinds, kind) orelse r.kinds.len - 1;
        while (i > 0) : (i -= 1) r.kinds[i] = r.kinds[i - 1];
        r.kinds[0] = kind;
    }
};

/// The fastener whose size the ring offers: the one in hand, else a bolt.
fn sized(g: *const Game) tools.Tool {
    for (fasteners) |f| if (g.tool == f.tool) return f.tool;
    return .bolt;
}

pub fn group(i: usize) ring.Entry {
    return .{ .name = groups[i], .icon = switch (@as(Group, @enumFromInt(i))) {
        .materials => .cube,
        .recent => .fabricator,
        .fasteners => .wrench,
        .sizes => .impact,
        .colours => .spray,
        .panels => .coin,
    } };
}

/// Fills `out` with a group's entries.
pub fn items(g: *const Game, i: usize, out: []ring.Entry) []ring.Entry {
    var n: usize = 0;
    switch (@as(Group, @enumFromInt(i))) {
        .materials => {
            out[0] = .{ .name = "Own", .icon = .hand, .current = g.state.material == null };
            for (materials, out[1..][0..materials.len]) |m, *e| e.* = .{ .name = catalog.material(m).name, .swatch = catalog.material(m).look.color[0..3].*, .current = g.state.material == m };
            n = 1 + materials.len;
        },
        .recent => for (g.recent.kinds) |k| {
            out[n] = .{ .name = catalog.info(k).name, .icon = .cube, .current = g.tool == .spawn and g.state.kind == k };
            n += 1;
        },
        .fasteners => for (fasteners) |f| {
            out[n] = .{ .name = f.name, .icon = ring.iconOf(ring.of(f.tool, g.state.joint)), .current = g.tool == f.tool };
            n += 1;
        },
        .sizes => {
            const tool = sized(g);
            const range = fasten.range(tool);
            for (0..range.len) |k| {
                const size = fasten.sizes[@backingInt(range.kind)][range.first + k];
                out[n] = .{ .name = size.name, .icon = ring.iconOf(ring.of(tool, g.state.joint)), .current = g.state.fastener[fasten.slot(tool)] == range.first + k };
                n += 1;
            }
        },
        .colours => for (catalog.paints[0..@min(catalog.paints.len, out.len)], 0..) |p, k| {
            out[n] = .{ .name = p.name, .swatch = p.color, .current = g.state.paint == k };
            n += 1;
        },
        .panels => for (panels, [_]@TypeOf(out[0].icon.?){ .coin, .cube, .check }) |name, icon| {
            out[n] = .{ .name = name, .icon = icon };
            n += 1;
        },
    }
    return out[0..n];
}

pub fn choose(g: *Game, i: usize, item: usize) !void {
    g.pulse(input.left, 0.5, 0.03);
    switch (@as(Group, @enumFromInt(i))) {
        .materials => try g.browser.pick(g, .{ .material = if (item == 0) null else materials[item - 1] }),
        .recent => try menu.run(g, .{ .part = g.recent.kinds[item] }),
        .fasteners => tools.select(g, fasteners[item].tool),
        .sizes => {
            const tool = sized(g);
            tools.select(g, tool);
            g.state.fastener[fasten.slot(tool)] = @intCast(fasten.range(tool).first + item);
            g.say("{s}", .{fasten.sizes[@backingInt(fasten.range(tool).kind)][fasten.range(tool).first + item].name});
        },
        .colours => {
            g.state.paint = @intCast(item);
            g.state.spray.color = @intCast(item);
            g.say("{s}", .{catalog.paints[item].name});
        },
        .panels => switch (item) {
            0 => try g.browser.show(g),
            1 => {
                g.browser.category = .blueprints;
                try g.browser.show(g);
            },
            else => {
                g.panels.spots.getPtr(.menu).pose = null;
                if (!g.menu.open) g.menu.toggle();
            },
        },
    }
}

/// A tap opens or shuts the shop.
pub fn tapped(g: *Game) !void {
    if (g.browser.open) g.browser.open = false else try menu.run(g, .assets);
}
