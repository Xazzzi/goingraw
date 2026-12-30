//! What the game wants heard this frame. It only reports; src/audio plays.
const v = @import("vec.zig");
const catalog = @import("catalog.zig");

/// What was touched; the first names match catalog.Material.
pub const Surface = enum {
    wood, steel, aluminium, rubber, concrete, brick, glass, plastic, lead, plywood, polycarbonate, drywall,
    grass, dirt, gravel, rock, water,

    pub fn of(m: catalog.Material) Surface {
        return @fromBackingInt(@intCast(@backingInt(m)));
    }
};

pub const Kind = enum {
    // once
    impact, breaking, footstep, grab, place, remove, click, ui,
    cut, weld, nail, unweld, bore, decal, horn,
    spin_up, spin_down, arc, ratchet, clunk, rivet, hammer, scratch, beep, visor,
    // report every frame while it lasts
    grinding, drilling, welding, spraying, scraping, engine, motor, jet, rolling, rattling, prying,
};

pub const Event = struct {
    kind: Kind,
    surface: Surface = .steel,
    position: v.Vec3,
    /// 0 to 1: how hard or loud.
    strength: f32 = 1,
    /// Playback speed, as for an engine's revolutions.
    pitch: f32 = 1,
    /// Tells apart sources that last, such as two engines.
    source: u32 = 0,
};

/// One frame's events; more than fit are dropped, quietest first.
pub const Queue = struct {
    items: [64]Event = undefined,
    len: usize = 0,

    pub fn clear(q: *Queue) void {
        q.len = 0;
    }

    pub fn add(q: *Queue, event: Event) void {
        if (q.len < q.items.len) {
            q.items[q.len] = event;
            q.len += 1;
            return;
        }
        var quietest: usize = 0;
        for (q.items, 0..) |e, i| {
            if (e.strength < q.items[quietest].strength) quietest = i;
        }
        if (event.strength > q.items[quietest].strength) q.items[quietest] = event;
    }

    pub fn slice(q: *const Queue) []const Event {
        return q.items[0..q.len];
    }
};
