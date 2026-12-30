//! The panels the player can move, resize and close. All their grip and trigger input is here.
const std = @import("std");
const v = @import("vec.zig");
const ui = @import("ui.zig");
const input = @import("../input.zig");
const hud = @import("hud.zig");
const menu = @import("menu.zig");
const palette = @import("palette.zig");
const gizmo = @import("gizmo.zig");
const draw_mod = @import("draw.zig");
const modes = @import("modes.zig");
const Game = @import("game.zig").Game;

pub const Id = enum { status, menu, browser, palette, shape, help, settings };
const count = std.enums.values(Id).len;

/// Where the player put a panel, and how large they made it.
pub const Spot = struct { pose: ?v.Pose = null, scale: f32 = 1 };

const Grab = struct { id: Id, near: bool, offset: v.Pose };
/// Both hands on one panel: how it was when the second one took hold.
const Pinch = struct { apart: f32, scale: f32, from_middle: v.Vec3, rotation: v.Quat };

const touch_reach = 0.05;
const cross_near = 0.12;
const cross_size = 56;
const cross_touch = 0.035;
/// A panel let go this near the watch goes into it.
const wrist_reach = 0.14;
const smallest = 0.4;
const largest = 3.0;

pub const Panels = struct {
    spots: std.enums.EnumArray(Id, Spot) = .initFill(.{}),
    grabs: [2]?Grab = .{ null, null },
    pinch: ?Pinch = null,
    /// The panels that show their X.
    crosses: [count]bool = @splat(false),

    pub fn holding(p: *const Panels, hand: usize) bool {
        return p.grabs[hand] != null;
    }

    fn held(p: *const Panels, id: Id) bool {
        for (p.grabs) |grab| if (grab != null and grab.?.id == id) return true;
        return false;
    }
};

/// A panel's own geometry, moved and sized as the player left it.
pub fn apply(g: *const Game, id: Id, base: ui.Geometry) ui.Geometry {
    const spot = g.panels.spots.get(id);
    var out = base;
    out.pose = spot.pose orelse base.pose;
    out.unit = base.unit * spot.scale;
    return out;
}

/// Where the panel is, if it is up.
pub fn geometry(g: *Game, id: Id) ?ui.Geometry {
    return switch (id) {
        .status => hud.statusGeometry(g),
        .menu => if (g.menu.open) g.menu.geometry() else null,
        .browser => if (g.browser.open) g.browser.geometry(g) else null,
        .palette => if (palette.Palette.visible(g)) g.palette.geometry(g) else null,
        .shape => gizmo.panelGeometry(g),
        .help => if (g.help) apply(g, .help, draw_mod.helpGeometry()) else null,
        .settings => if (g.overlay) |o| apply(g, .settings, o.geometry()) else null,
    };
}

/// Whether the panel is an object in the world, hidden by what is in front of it.
pub fn placed(g: *const Game, id: Id) bool {
    if (g.panels.held(id)) return false;
    return g.panels.spots.get(id).pose != null or id == .help;
}

/// Call after a panel's board is begun.
pub fn layer(g: *const Game, id: Id, c: *ui.Canvas) void {
    if (placed(g, id)) c.inWorld();
}

fn distanceTo(panel: ui.Geometry, at: v.Vec3) f32 {
    const local = v.unapply(panel.pose, at);
    const x = @max(@abs(local[0]) - panel.width * panel.unit / 2, 0);
    const y = @max(@abs(local[1]) - panel.height * panel.unit / 2, 0);
    return v.length(.{ x, y, local[2] });
}

/// The panel the hand is on, unless it holds a part or runs a tool.
fn touched(g: *Game, hand: usize) ?Id {
    const h = &g.hands[hand];
    if (!h.tracked or h.hold != null or g.seated != null or (hand == input.right and modes.running(g))) return null;
    var found: ?Id = null;
    var best: f32 = touch_reach;
    for (std.enums.values(Id)) |id| {
        const d = distanceTo(geometry(g, id) orelse continue, h.grip.position);
        if (d < best) {
            best = d;
            found = id;
        }
    }
    return found;
}

/// Whether the hand is on a panel, which makes its grip the panel's.
pub fn has(g: *Game, hand: usize) bool {
    return g.panels.holding(hand) or touched(g, hand) != null;
}

/// The panel a grip would take: the one the hand is on, else the one its ray is on.
fn under(g: *Game, hand: usize) ?struct { id: Id, near: bool } {
    if (touched(g, hand)) |id| return .{ .id = id, .near = true };
    const h = &g.hands[hand];
    if (g.touched(h.*) != null) return null;
    const direction = v.rotate(h.aim_pose.rotation, .{ 0, 0, -1 });
    var found: ?Id = null;
    var best = h.aim.distance + 0.001;
    for (std.enums.values(Id)) |id| {
        // the help board lets the ray through, so it is taken only where nothing is in front
        if (h.aim.what != .menu and (id != .help or h.aim.what == .part)) continue;
        const hit = (geometry(g, id) orelse continue).hit(h.aim_pose.position, direction) orelse continue;
        if (hit.distance < best) {
            best = hit.distance;
            found = id;
        }
    }
    return .{ .id = found orelse return null, .near = false };
}

fn holder(g: *const Game, hand: usize, near: bool) v.Pose {
    return if (near) g.hands[hand].grip else g.hands[hand].aim_pose;
}

fn anchor(g: *const Game, hand: usize, id: Id, near: bool, pose: v.Pose) Grab {
    return .{ .id = id, .near = near, .offset = v.compose(v.inverse(holder(g, hand, near)), pose) };
}

fn middle(g: *const Game) v.Vec3 {
    return v.scale(v.add(g.hands[0].grip.position, g.hands[1].grip.position), 0.5);
}

fn apart(g: *const Game) f32 {
    return @max(v.distance(g.hands[0].grip.position, g.hands[1].grip.position), 0.05);
}

fn take(g: *Game, hand: usize) void {
    const h = &g.hands[hand];
    if (!h.gripPressed() or h.hold != null or g.seated != null or (hand == input.right and (g.ring.open or modes.running(g)))) return;
    const found = under(g, hand) orelse return;
    const panel = geometry(g, found.id).?;
    // nothing else may take this grip
    h.grip_was = true;
    const p = &g.panels;
    if (p.grabs[1 - hand]) |other| if (other.id == found.id) {
        p.pinch = .{ .apart = apart(g), .scale = p.spots.get(found.id).scale, .from_middle = v.sub(panel.pose.position, middle(g)), .rotation = panel.pose.rotation };
    };
    p.spots.getPtr(found.id).pose = panel.pose;
    p.grabs[hand] = anchor(g, hand, found.id, found.near, panel.pose);
    g.pulse(hand, 0.4, 0.03);
}

fn release(g: *Game, hand: usize) void {
    const p = &g.panels;
    const id = p.grabs[hand].?.id;
    p.grabs[hand] = null;
    const other = 1 - hand;
    const spot = p.spots.get(id);
    if (p.pinch != null) {
        p.pinch = null;
        if (p.grabs[other] != null) p.grabs[other] = anchor(g, other, id, true, spot.pose orelse return);
        return;
    }
    if (p.grabs[other] != null or hand == input.left) return;
    const watch = hud.watchPose(g) orelse return;
    const near = v.distance(g.hands[hand].grip.position, watch.position) < wrist_reach or
        (spot.pose != null and v.distance(spot.pose.?.position, watch.position) < wrist_reach);
    if (!near) return;
    close(g, id);
    g.pulse(hand, 0.6, 0.05);
}

fn move(g: *Game) void {
    const p = &g.panels;
    if (p.pinch) |pinch| {
        const id = p.grabs[0].?.id;
        const scale = std.math.clamp(pinch.scale * apart(g) / pinch.apart, smallest, largest);
        const at = v.add(middle(g), v.scale(pinch.from_middle, scale / pinch.scale));
        p.spots.set(id, .{ .pose = .{ .position = at, .rotation = pinch.rotation }, .scale = scale });
        return;
    }
    for (p.grabs, 0..) |maybe, hand| {
        const grab = maybe orelse continue;
        var pose = v.compose(holder(g, hand, grab.near), grab.offset);
        if (!grab.near) pose.rotation = menu.facing(pose.position, g.head.position).rotation;
        p.spots.getPtr(grab.id).pose = pose;
    }
}

pub fn close(g: *Game, id: Id) void {
    switch (id) {
        .status => g.watch.popped = null,
        .menu => g.menu.open = false,
        .browser => g.browser.open = false,
        .palette => g.palette.closed = true,
        .shape => g.state.gizmo = .{},
        .help => g.help = false,
        .settings => {
            g.overlay = null;
            g.overlay_closed = true;
        },
    }
    g.panels.spots.getPtr(id).pose = null;
    g.panels.crosses[@backingInt(id)] = false;
}

/// The X, centred on the panel's top right corner.
pub fn cross(panel: ui.Geometry) ui.Geometry {
    const corner: v.Vec3 = .{ panel.width * panel.unit / 2, panel.height * panel.unit / 2, 0.006 };
    return .{ .pose = v.compose(panel.pose, .{ .position = corner }), .width = cross_size, .height = cross_size, .unit = panel.unit };
}

/// Distance to the nearest X on the ray.
pub fn crossRay(g: *Game, origin: v.Vec3, direction: v.Vec3) ?f32 {
    var nearest: ?f32 = null;
    for (std.enums.values(Id)) |id| {
        if (!g.panels.crosses[@backingInt(id)]) continue;
        const hit = cross(geometry(g, id) orelse continue).hit(origin, direction) orelse continue;
        if (nearest == null or hit.distance < nearest.?) nearest = hit.distance;
    }
    return nearest;
}

fn crosses(g: *Game) void {
    const p = &g.panels;
    for (std.enums.values(Id)) |id| {
        p.crosses[@backingInt(id)] = false;
        if (p.held(id)) continue;
        const panel = geometry(g, id) orelse continue;
        var grown = panel;
        grown.width += cross_size;
        grown.height += cross_size;
        const near = for (g.hands, 0..) |h, hand| {
            if (!h.tracked or h.hold != null) continue;
            if (distanceTo(panel, h.grip.position) < cross_near) break true;
            if (hand == input.right and grown.hit(h.aim_pose.position, v.rotate(h.aim_pose.rotation, .{ 0, 0, -1 })) != null) break true;
        } else false;
        if (!near) continue;
        p.crosses[@backingInt(id)] = true;
        const x = cross(panel);
        for (&g.hands, 0..) |*h, hand| {
            if (!h.triggerPressed() or h.hold != null) continue;
            const touching = v.distance(h.grip.position, x.pose.position) < cross_touch * p.spots.get(id).scale;
            const pointed = hand == input.right and h.aim.what == .menu and x.hit(h.aim_pose.position, v.rotate(h.aim_pose.rotation, .{ 0, 0, -1 })) != null;
            if (!touching and !pointed) continue;
            // the press is spent
            h.trigger_was = true;
            g.pulse(hand, 0.5, 0.03);
            close(g, id);
            break;
        }
    }
}

pub fn update(g: *Game) void {
    const p = &g.panels;
    // a closed panel comes to the player when it is opened again
    for (std.enums.values(Id)) |id| {
        if (geometry(g, id) == null) p.spots.getPtr(id).pose = null;
    }
    hud.watch(g);
    for (0..2) |hand| {
        if (p.grabs[hand]) |grab| {
            const h = g.hands[hand];
            if (!h.tracked or g.seated != null or geometry(g, grab.id) == null) {
                p.grabs[hand] = null;
                p.pinch = null;
            } else if (if (g.settings.press_grab) h.gripPressed() else !h.grip_down) {
                // the press that lets go takes nothing else
                g.hands[hand].grip_was = g.hands[hand].grip_down;
                release(g, hand);
            }
        } else take(g, hand);
    }
    move(g);
    crosses(g);
}

pub fn render(g: *Game, c: *ui.Canvas) void {
    for (std.enums.values(Id)) |id| {
        if (!g.panels.crosses[@backingInt(id)]) continue;
        const x = cross(geometry(g, id) orelse continue);
        x.begin(c);
        layer(g, id, c);
        c.box(.{ .x = 0, .y = 0, .w = cross_size, .h = cross_size }, cross_size / 2, ui.danger);
        c.icon(.{ cross_size / 2, cross_size / 2 }, 36, .close, ui.white);
    }
}
