//! Holding the other hand's trigger lists the tool's modes: point the tool at one and let go.
const std = @import("std");
const v = @import("vec.zig");
const ui = @import("ui.zig");
const ring = @import("ring.zig");
const menu = @import("menu.zig");
const model = @import("model.zig");
const shop = @import("shop.zig");
const tools = @import("tools.zig");
const building = @import("building.zig");
const scene_types = @import("../render/scene.zig");
const input = @import("../input.zig");
const Game = @import("game.zig").Game;
const fasten = @import("fasten.zig");

/// A shorter pull steps to the next mode.
const hold_time = 0.3;
pub const width = 400;
const header = 80;
const row = 52;
const distance = 0.9;
const unit = 0.00075;

pub const Entry = union(enum) { tool: tools.Tool, joint: model.JointKind, universal, piece: building.Piece, bit: u8, fastener: struct { tool: tools.Tool, size: u8 } };

pub const Picker = struct {
    /// When the other trigger went down.
    since: ?f32 = null,
    kind: ring.Kind = .welder,
    open: bool = false,
    pose: v.Pose = .{},
    hover: ?u32 = null,

    pub fn geometry(p: *const Picker) ui.Geometry {
        return .{ .pose = p.pose, .width = width, .height = heightOf(count(p.kind)), .unit = unit };
    }

    /// Distance to the list along a ray; remembers the entry.
    pub fn ray(p: *Picker, origin: v.Vec3, direction: v.Vec3) ?f32 {
        p.hover = null;
        if (!p.open) return null;
        const hit = p.geometry().hit(origin, direction) orelse return null;
        const at = (hit.at[1] - header) / row;
        if (at < 0 or at >= @as(f32, @floatFromInt(count(p.kind)))) return null;
        p.hover = @intFromFloat(at);
        return hit.distance;
    }

    fn rect(index: u32) ui.Rect {
        return .{ .x = 16, .y = header + @as(f32, @floatFromInt(index)) * row + 3, .w = width - 32, .h = row - 6 };
    }

    /// The middle of an entry's row.
    pub fn point(p: *const Picker, index: u32) v.Vec3 {
        return p.geometry().world(rect(index).centre(), 0);
    }
};

fn heightOf(n: u32) f32 {
    return header + @as(f32, @floatFromInt(n)) * row + 16;
}

/// Rods, ropes, belts, wires and pipes, which reach both parts.
const reaching = [_]Entry{ .{ .joint = .wire }, .{ .joint = .hose }, .{ .joint = .link }, .{ .joint = .rope }, .{ .joint = .spring }, .{ .joint = .strut }, .{ .joint = .shaft }, .universal, .{ .joint = .belt } };
/// The fabricator's modes, then the mechanisms fitted where two parts touch.
const fitted = [_]Entry{ .{ .tool = .spawn }, .{ .tool = .copy }, .{ .tool = .shape }, .{ .tool = .capture }, .{ .joint = .motor }, .{ .joint = .servo }, .{ .joint = .steer }, .{ .joint = .slider }, .{ .joint = .piston }, .{ .joint = .ball } };
const wrenched = sized(.big_bolt) ++ [_]Entry{ .{ .tool = .tune }, .{ .tool = .bind } };

fn sized(comptime tool: tools.Tool) [fasten.range(tool).len]Entry {
    const r = fasten.range(tool);
    var out: [r.len]Entry = undefined;
    for (&out, 0..) |*e, i| e.* = .{ .fastener = .{ .tool = tool, .size = r.first + i } };
    return out;
}

const bolts = sized(.bolt);

const nails = [_]Entry{.{ .tool = .pin }} ++ sized(.nail) ++ sized(.rivet) ++ sized(.screw);

pub fn count(kind: ring.Kind) u32 {
    return @intCast(switch (kind) {
        .cable => reaching.len,
        .fabricator => fitted.len,
        .wrench => wrenched.len,
        .trowel => std.enums.values(building.Piece).len,
        .drill => shop.bits.len,
        .nailer => nails.len,
        .impact => bolts.len,
        else => ring.info(kind).modes.len,
    });
}

pub fn entry(kind: ring.Kind, index: u32) Entry {
    return switch (kind) {
        .cable => reaching[index],
        .fabricator => fitted[index],
        .wrench => wrenched[index],
        .trowel => .{ .piece = std.enums.values(building.Piece)[index] },
        .drill => .{ .bit = @intCast(index) },
        .nailer => nails[index],
        .impact => bolts[index],
        else => .{ .tool = ring.info(kind).modes[index] },
    };
}

fn name(e: Entry) []const u8 {
    return switch (e) {
        .tool => |t| tools.tools[@backingInt(t)].name,
        .joint => |k| model.jointInfo(k).name,
        .universal => "Universal shaft",
        .piece => |k| building.names[@backingInt(k)],
        .bit => |b| shop.bits[b].name,
        .fastener => |f| fasten.sizes[@backingInt(fasten.range(f.tool).kind)][f.size].name,
    };
}

fn current(g: *const Game, e: Entry) bool {
    return switch (e) {
        .tool => |t| g.tool == t,
        .joint => |k| g.tool == .joint and g.state.joint == k and !(k == .shaft and g.state.universal),
        .universal => g.tool == .joint and g.state.joint == .shaft and g.state.universal,
        .piece => |k| g.state.piece == k,
        .bit => |b| g.state.bit == b,
        .fastener => |f| g.tool == f.tool and g.state.fastener[fasten.slot(f.tool)] == f.size,
    };
}

fn choose(g: *Game, e: Entry) void {
    switch (e) {
        .tool => |t| tools.select(g, t),
        .joint => |k| {
            g.state.joint = k;
            g.state.universal = false;
            tools.select(g, .joint);
        },
        .universal => {
            g.state.joint = .shaft;
            g.state.universal = true;
            tools.select(g, .joint);
        },
        .piece => |k| {
            g.state.piece = k;
            tools.select(g, .build);
        },
        .bit => |b| {
            g.state.bit = b;
            tools.select(g, .drill);
        },
        .fastener => |f| {
            g.state.fastener[fasten.slot(f.tool)] = f.size;
            tools.select(g, f.tool);
        },
    }
    g.say("{s}: {s}", .{ ring.info(g.picker.kind).name, ring.modeName(g) });
}

/// Watches the other hand's trigger. True while the list is up, when the tool hand does nothing else.
pub fn update(g: *Game) bool {
    const p = &g.picker;
    const other = &g.hands[input.left];
    const kind = ring.held(g);
    if (p.since != null and (kind != p.kind or g.seated != null)) p.* = .{};
    const since = p.since orelse {
        if (g.seated == null and kind != null and other.hold == null and other.triggerPressed())
            p.* = .{ .since = g.time, .kind = kind.? };
        return false;
    };
    if (other.trigger_down) {
        if (!p.open and g.time - since >= hold_time and count(p.kind) > 1) show(g);
        return p.open;
    }
    const picked = if (p.open) p.hover else null;
    const was_open = p.open;
    p.since = null;
    p.open = false;
    if (!was_open) ring.nextMode(g) else if (picked) |i| choose(g, entry(p.kind, i));
    return was_open;
}

/// The current mode lies on the tool's ray, so letting go without moving keeps it.
fn show(g: *Game) void {
    const p = &g.picker;
    const aim = g.hands[input.right].aim_pose;
    const at = v.add(aim.position, v.rotate(aim.rotation, .{ 0, 0, -distance }));
    p.pose = menu.facing(at, g.head.position);
    var index: u32 = 0;
    for (0..count(p.kind)) |i| if (current(g, entry(p.kind, @intCast(i)))) {
        index = @intCast(i);
    };
    p.pose.position = v.sub(v.add(at, at), p.point(index));
    p.open = true;
    g.pulse(input.left, 0.5, 0.03);
}

pub fn render(g: *const Game, c: *ui.Canvas) void {
    const p = &g.picker;
    if (!p.open) return;
    const geometry = p.geometry();
    geometry.begin(c);
    c.onTop();
    ui.background(c, geometry.width, geometry.height);
    c.icon(.{ 44, 48 }, 40, ring.iconOf(p.kind), ui.accent);
    c.text(.{ .at = .{ 76, 48 }, .size = 34, .color = ui.ink, .string = ring.info(p.kind).name, .bold = true, .width = width - 96 });
    for (0..count(p.kind)) |i| {
        const index: u32 = @intCast(i);
        const e = entry(p.kind, index);
        ui.labelled(c, Picker.rect(index), name(e), 32, .{ .selected = current(g, e), .hover = p.hover == index, .down = ui.pressing(g) });
    }
}
