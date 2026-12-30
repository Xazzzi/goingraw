//! The tools and the modes each one has, and the rings held open by a hand: tools on the right, building stock on the left.
const std = @import("std");
const v = @import("vec.zig");
const mapping = @import("modes.zig");
const catalog = @import("catalog.zig");
const model = @import("model.zig");
const tools = @import("tools.zig");
const building = @import("building.zig");
const prefabs = @import("prefabs.zig");
const browser = @import("browser.zig");
const shop = @import("shop.zig");
const paint = @import("paint.zig");
const input = @import("../input.zig");
const menu = @import("menu.zig");
const build_ring = @import("build_ring.zig");
const ui = @import("ui.zig");
const Game = @import("game.zig").Game;
const fasten = @import("fasten.zig");

/// A new tool is a value here, its row in `kinds`, its group in `groups`, an icon, its pieces in render/toolmesh.zig and their looks in hud.zig.
pub const Kind = enum { cable, spray, decals, trowel, drill, fabricator, welder, grinder, wrench, nailer, crowbar, pencil, tape, protractor, scanner, impact, hammer };
pub const count: comptime_int = std.enums.values(Kind).len;

pub const Group = struct { name: []const u8, kinds: []const Kind };
/// Clockwise from the top; the group with no tools is the empty hand.
pub const groups = [_]Group{
    .{ .name = "Join", .kinds = &.{ .welder, .nailer, .hammer, .wrench, .cable, .impact } },
    .{ .name = "Shape", .kinds = &.{ .grinder, .drill, .crowbar } },
    .{ .name = "Measure", .kinds = &.{ .tape, .protractor, .pencil, .scanner } },
    .{ .name = "Hand", .kinds = &.{} },
    .{ .name = "Paint", .kinds = &.{ .spray, .decals } },
    .{ .name = "Build", .kinds = &.{ .fabricator, .trowel } },
};
/// Ring pixels are smaller than a panel's, as the ring is close.
const pixel = 0.0004;
const size = 850;
const inner = 150;
const outer = 364;
const icon_radius = 280;
/// Metres the hand moves before anything is pointed at.
pub const dead_zone = 0.03;
/// And before the group pointed at opens, or Back is taken.
pub const enter = 0.08;
pub const max_entries = 18;

/// The group `kind` is in; null is the empty hand.
pub fn groupOf(kind: ?Kind) usize {
    for (groups, 0..) |group, i| {
        if (kind) |k| {
            if (std.mem.indexOfScalar(Kind, group.kinds, k) != null) return i;
        } else if (group.kinds.len == 0) return i;
    }
    unreachable;
}

/// The middle of sector `i` of `n`, clockwise from up.
pub fn turnOf(i: usize, n: usize) f32 {
    return @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n)) * std.math.tau;
}

/// Where item `i` of an opened group of `n` lies; Back faces where the hand came from.
pub fn itemTurn(group_turn: f32, i: usize, n: usize) f32 {
    return group_turn + std.math.pi + turnOf(i + 1, n + 1);
}

/// One sector: what it is called and what it shows.
pub const Entry = struct {
    name: []const u8,
    icon: ?ui.Icon = null,
    swatch: ?[3]f32 = null,
    /// What is in hand or in use.
    current: bool = false,
    wanted: bool = false,
};

pub const Side = enum { tools, build };

pub const Info = struct {
    name: []const u8,
    /// For the ring.
    short: []const u8,
    /// The first is what the tool does when first taken.
    modes: []const tools.Tool,
    joint: model.JointKind = .wire,
};

pub const kinds = std.enums.directEnumArray(Kind, Info, 0, .{
    .cable = .{ .name = "Cable spool", .short = "Cable", .modes = &.{.joint}, .joint = .wire },
    .spray = .{ .name = "Spray can", .short = "Spray", .modes = &.{ .spray, .paint } },
    .decals = .{ .name = "Decal gun", .short = "Decals", .modes = &.{ .decal, .peel } },
    .trowel = .{ .name = "Trowel", .short = "Trowel", .modes = &.{.build} },
    .drill = .{ .name = "Drill", .short = "Drill", .modes = &.{.drill} },
    .fabricator = .{ .name = "Fabricator", .short = "Fabricator", .modes = &.{ .spawn, .copy, .shape, .capture } },
    .welder = .{ .name = "Welder", .short = "Welder", .modes = &.{.weld} },
    .grinder = .{ .name = "Angle grinder", .short = "Grinder", .modes = &.{ .cut, .bevel } },
    .wrench = .{ .name = "Wrench", .short = "Wrench", .modes = &.{ .big_bolt, .tune, .bind } },
    .nailer = .{ .name = "Nailgun", .short = "Nailgun", .modes = &.{ .pin, .nail, .rivet, .screw } },
    .crowbar = .{ .name = "Crowbar", .short = "Crowbar", .modes = &.{.delete} },
    .pencil = .{ .name = "Pencil", .short = "Pencil", .modes = &.{.pencil} },
    .tape = .{ .name = "Tape measure", .short = "Tape", .modes = &.{.tape} },
    .protractor = .{ .name = "Angle finder", .short = "Angle", .modes = &.{.protractor} },
    .scanner = .{ .name = "Scanner", .short = "Scanner", .modes = &.{.scan} },
    .impact = .{ .name = "Impact gun", .short = "Impact", .modes = &.{.bolt} },
    .hammer = .{ .name = "Hammer", .short = "Hammer", .modes = &.{.hammer} },
});

pub fn info(k: Kind) *const Info {
    return &kinds[@backingInt(k)];
}

/// The physical tool that does `tool`; null is the empty hand.
pub fn of(tool: tools.Tool, joint: model.JointKind) ?Kind {
    return switch (tool) {
        .grab => null,
        .spawn, .shape, .copy, .capture, .mirror => .fabricator,
        .pencil => .pencil,
        .tape => .tape,
        .protractor => .protractor,
        .scan => .scanner,
        .weld => .welder,
        // what reaches across a gap comes off the spool, what is fitted where parts touch from the fabricator
        .joint => if (model.jointInfo(joint).link or model.jointInfo(joint).two_points) .cable else .fabricator,
        .tune, .bind, .big_bolt => .wrench,
        .bolt => .impact,
        .pin, .nail, .rivet, .screw => .nailer,
        .hammer => .hammer,
        .build => .trowel,
        .paint, .spray => .spray,
        .decal, .peel => .decals,
        .delete => .crowbar,
        .cut, .bevel => .grinder,
        .drill => .drill,
    };
}

pub const Setting = struct { tool: tools.Tool, joint: model.JointKind };

const defaults = blk: {
    var out: [count]Setting = undefined;
    for (kinds, &out) |k, *s| s.* = .{ .tool = k.modes[0], .joint = k.joint };
    break :blk out;
};

pub const Ring = struct {
    side: Side = .tools,
    open: bool = false,
    /// In stage space, so that it comes along when the player walks or turns.
    local: v.Pose = .{},
    /// Where the hand was when the ring now shown opened, in stage space.
    origin: v.Vec3 = .{ 0, 0, 0 },
    /// The group opened, none on the first ring.
    group: ?usize = null,
    /// The sector pointed at. In an opened group, 0 is Back.
    hover: ?usize = null,
    /// The way the hand went to open the group.
    came: f32 = 0,
    since: f64 = 0,
    moved: bool = false,
    /// The mode each tool was last used in.
    last: [count]Setting = defaults,
    /// The tool before the one in hand, for a tap; the outer null is none yet.
    previous: ??Kind = null,

    pub fn hand(r: *const Ring) usize {
        return if (r.side == .tools) input.right else input.left;
    }

    pub fn geometry(r: *const Ring, g: *const Game) ui.Geometry {
        return .{ .pose = v.compose(g.worldFromStage(), r.local), .width = size, .height = size, .unit = pixel };
    }

    fn groupCount(r: *const Ring) usize {
        return if (r.side == .tools) groups.len else build_ring.groups.len;
    }

    /// The sectors now shown.
    pub fn entries(r: *const Ring, g: *const Game, out: *[max_entries]Entry) []Entry {
        const i = r.group orelse {
            const n = r.groupCount();
            for (out[0..n], 0..) |*e, at| e.* = if (r.side == .tools) toolGroup(g, at) else build_ring.group(at);
            return out[0..n];
        };
        out[0] = .{ .name = "Back", .icon = .left };
        if (r.side == .build) return out[0 .. 1 + build_ring.items(g, i, out[1..]).len];
        for (groups[i].kinds, out[1..][0..groups[i].kinds.len]) |k, *e| {
            const wanted = if (g.lesson) |l| l.current().tool == k else false;
            e.* = .{ .name = info(k).short, .icon = iconOf(k), .current = held(g) == k, .wanted = wanted };
        }
        return out[0 .. 1 + groups[i].kinds.len];
    }

    fn turnAt(r: *const Ring, at: usize, n: usize) f32 {
        return if (r.group == null) turnOf(at, n) else r.came + std.math.pi + turnOf(at, n);
    }

    fn show(r: *Ring, g: *Game) void {
        r.open = true;
        r.group = null;
        r.hover = null;
        r.moved = false;
        r.since = g.time;
        r.centre(g);
        g.pulse(r.hand(), 0.5, 0.03);
    }

    /// Puts the ring about the hand, facing the eyes.
    fn centre(r: *Ring, g: *Game) void {
        const h = g.hands[r.hand()];
        const from_world = v.inverse(g.worldFromStage());
        var at = h.grip.position;
        // never so near the eyes that it cannot be seen whole
        const away = v.sub(at, g.head.position);
        const far = v.length(away);
        if (far < 0.55) at = v.add(g.head.position, v.scale(if (far > 0.05) v.scale(away, 1 / far) else v.rotate(g.head.rotation, .{ 0, 0, -1 }), 0.55));
        r.local = v.compose(from_world, menu.facing(at, g.head.position));
        r.origin = v.apply(from_world, h.grip.position);
    }

    fn point(r: *Ring, g: *Game) void {
        const h = g.hands[r.hand()];
        const now = v.apply(v.inverse(g.worldFromStage()), h.grip.position);
        const moved = v.rotate(v.conj(r.local.rotation), v.sub(now, r.origin));
        const far = std.math.hypot(moved[0], moved[1]);
        if (far < dead_zone) {
            r.hover = null;
            return;
        }
        r.moved = true;
        var buffer: [max_entries]Entry = undefined;
        const n = r.entries(g, &buffer).len;
        const turn = std.math.atan2(moved[0], moved[1]);
        const first = r.turnAt(0, n);
        const at: usize = @intCast(@mod(@as(i32, @intFromFloat(@round((turn - first) / std.math.tau * @as(f32, @floatFromInt(n))))), @as(i32, @intCast(n))));
        if (r.hover != at) g.pulse(r.hand(), 0.25, 0.012);
        r.hover = at;
        if (far < enter) return;
        if (r.group == null) {
            // the empty hand has nothing to open
            if (r.side == .tools and groups[at].kinds.len == 0) return;
            r.group = at;
            r.came = turnOf(at, n);
        } else if (at == 0) {
            r.group = null;
        } else return;
        r.hover = null;
        r.centre(g);
        g.pulse(r.hand(), 0.6, 0.02);
    }

    /// Opens with a hand's chord and takes what it points at when the chord ends.
    pub fn update(r: *Ring, g: *Game, began: bool) !void {
        const h = g.hands[r.hand()];
        if (g.seated != null or !h.tracked) {
            r.open = false;
            return;
        }
        if (began) r.show(g);
        if (!r.open) return;
        if (h.chord.held()) return r.point(g);
        r.open = false;
        if (!r.moved and mapping.quickTap(g, r.since)) {
            if (r.side == .build) return build_ring.tapped(g);
            if (r.previous) |kind| take(g, kind);
            return;
        }
        const at = r.hover orelse return;
        if (r.group) |i| {
            if (at == 0) return;
            if (r.side == .build) return build_ring.choose(g, i, at - 1);
            take(g, groups[i].kinds[at - 1]);
        } else if (r.side == .tools and groups[at].kinds.len == 0) take(g, null);
    }

    fn toolGroup(g: *const Game, i: usize) Entry {
        const group = groups[i];
        const in_hand = held(g);
        const wanted: ?Kind = if (g.lesson) |l| l.current().tool else null;
        return .{
            .name = group.name,
            .icon = iconOf(if (group.kinds.len == 0) null else if (groupOf(in_hand) == i) in_hand else group.kinds[0]),
            .current = groupOf(in_hand) == i,
            .wanted = wanted != null and wanted != in_hand and groupOf(wanted) == i,
        };
    }

    pub fn render(r: *const Ring, g: *const Game, c: *ui.Canvas) void {
        r.geometry(g).begin(c);
        c.onTop();
        var buffer: [max_entries]Entry = undefined;
        const list = r.entries(g, &buffer);
        const n = list.len;
        const middle: [2]f32 = .{ size / 2, size / 2 };
        const half = std.math.pi / @as(f32, @floatFromInt(n));
        const narrow = n > 10;
        for (list, 0..) |e, i| {
            const over = r.hover == i;
            const turn = r.turnAt(i, n);
            const reach: f32 = if (over) outer + 12 else outer;
            c.add(.{ .sector = .{ .at = middle, .inner = inner, .outer = reach, .middle = turn, .half = half, .gap = 8, .color = if (over) ui.accent else ui.glass, .petal = true } });
            if (e.current) c.add(.{ .sector = .{ .at = middle, .inner = inner, .outer = inner + 14, .middle = turn, .half = half, .gap = 8, .color = ui.accent } });
            const at: [2]f32 = .{ middle[0] + icon_radius * @sin(turn), middle[1] - icon_radius * @cos(turn) };
            const color = if (over) ui.white else ui.ink;
            const lift: f32 = if (n > 14) 0 else 16;
            if (e.swatch) |s| {
                const rect: ui.Rect = .{ .x = at[0] - 30, .y = at[1] - lift - 30, .w = 60, .h = 60 };
                c.box(rect, 30, .{ s[0], s[1], s[2], 1 });
                c.stroke(rect, 30, 3, color);
            } else if (e.icon) |icon| c.icon(.{ at[0], at[1] - lift }, if (narrow) 56 else 72, icon, color);
            const label: f32 = @min(150, 1.7 * icon_radius * half);
            // past this many the middle has the name
            if (n <= 14) c.text(.{ .at = .{ at[0], at[1] + (if (narrow) @as(f32, 44) else 38) }, .size = 30, .color = color, .string = e.name, .anchor = .center, .bold = over, .width = label });
            if (e.wanted) c.box(.{ .x = at[0] + 34, .y = at[1] - 58, .w = 24, .h = 24 }, 12, .{ 0.05, 0.75, 0.4, 1 });
        }
        const hub: ui.Rect = .{ .x = middle[0] - inner + 12, .y = middle[1] - inner + 12, .w = 2 * inner - 24, .h = 2 * inner - 24 };
        c.box(hub, hub.w / 2, ui.glass);
        c.stroke(hub, hub.w / 2, 3, ui.accent);
        const title = if (r.hover) |i| list[i].name else if (r.group) |i| (if (r.side == .tools) groups[i].name else build_ring.groups[i]) else "Cancel";
        c.text(.{ .at = .{ middle[0], middle[1] }, .size = 34, .color = ui.ink, .string = title, .anchor = .center, .bold = true, .width = 240 });
    }
};

pub fn iconOf(kind: ?Kind) ui.Icon {
    return switch (kind orelse return .hand) {
        inline else => |k| @field(ui.Icon, @tagName(k)),
    };
}

pub fn held(g: *const Game) ?Kind {
    return of(g.tool, g.state.joint);
}

/// Takes the tool in the mode it was left in; null empties the hand.
pub fn take(g: *Game, kind: ?Kind) void {
    g.pulse(input.right, 0.5, 0.03);
    const before = held(g);
    if (before != kind) g.ring.previous = before;
    const k = kind orelse return tools.select(g, .grab);
    const last = g.ring.last[@backingInt(k)];
    g.state.joint = last.joint;
    tools.select(g, last.tool);
    g.say("{s}: {s}", .{ info(k).name, modeName(g) });
}

fn decalName(shape: u8) []const u8 {
    if (shape < paint.shapes.len) return paint.shapes[shape];
    const characters = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ";
    const at = std.mem.indexOfScalar(u8, characters, shape) orelse return "Decal";
    return characters[at..][0..1];
}

/// The right stick pushed up or down: the next or the last size of the tool in hand. True if it has any.
pub fn adjust(g: *Game, up: bool) bool {
    const value: *u8, const first: u8, const len: u8 = switch (g.tool) {
        .drill => .{ &g.state.bit, 0, shop.bits.len },
        .bolt, .big_bolt, .rivet, .screw => .{ &g.state.fastener[fasten.slot(g.tool)], fasten.range(g.tool).first, fasten.range(g.tool).len },
        else => return false,
    };
    value.* = first + (value.* - first + (if (up) 1 else len - 1)) % len;
    g.pulse(input.right, 0.2, 0.01);
    g.say("{s}", .{modeName(g)});
    return true;
}

/// What the tool in hand is set to.
pub fn modeName(g: *const Game) []const u8 {
    const s = g.state;
    return switch (g.tool) {
        .drill => shop.bits[s.bit].name,
        .joint => if (s.joint == .shaft and s.universal) "Universal shaft" else model.jointInfo(s.joint).name,
        .bolt, .big_bolt, .rivet, .screw, .nail => fasten.sizes[@backingInt(fasten.range(g.tool).kind)][s.fastener[fasten.slot(g.tool)]].name,
        .build => building.names[@backingInt(s.piece)],
        .paint => if (s.painting) catalog.paints[s.paint].name else if (s.material) |m| catalog.material(m).name else "Own matl.",
        .spray => if (s.spray.color == 0) "Strip paint" else catalog.paints[s.spray.color].name,
        .decal => decalName(s.spray.shape),
        .spawn => if (s.blueprint) |n| browser.name(&g.library, .{ .blueprint = n }) else if (s.prefab) |p| prefabs.info(p).name else if (s.kind == .sheet) catalog.sheets[s.sheet].name else catalog.info(s.kind).name,
        else => tools.tools[@backingInt(g.tool)].name,
    };
}

/// The other hand's trigger steps through the modes of the tool.
pub fn nextMode(g: *Game) void {
    const k = held(g) orelse return;
    switch (k) {
        .cable => {
            g.state.joint = if (g.state.joint == .wire) .hose else .wire;
            tools.select(g, .joint);
        },
        .trowel => {
            const all = std.enums.values(building.Piece);
            g.state.piece = all[(@backingInt(g.state.piece) + 1) % all.len];
            tools.select(g, .build);
        },
        .impact => {
            const all = fasten.range(.bolt);
            g.state.fastener[0] = (g.state.fastener[0] + 1) % all.len;
            tools.select(g, .bolt);
        },
        .drill => {
            g.state.bit = @intCast((g.state.bit + 1) % shop.bits.len);
            tools.select(g, .drill);
        },
        else => {
            const modes = info(k).modes;
            if (modes.len < 2) return;
            // a tool from the menu that is only held like this one has no modes
            const at = std.mem.indexOfScalar(tools.Tool, modes, g.tool) orelse return;
            tools.select(g, modes[(at + 1) % modes.len]);
        },
    }
    g.pulse(input.left, 0.4, 0.02);
    g.say("{s}: {s}", .{ info(k).name, modeName(g) });
}
