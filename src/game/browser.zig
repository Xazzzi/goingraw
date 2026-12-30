//! The asset browser, or shop: materials, parts and ready-made things on a floating panel.
const std = @import("std");
const v = @import("vec.zig");
const ui = @import("ui.zig");
const panels = @import("panels.zig");
const math = @import("../math.zig");
const scene_types = @import("../render/scene.zig");
const catalog = @import("catalog.zig");
const paint = @import("paint.zig");
const model = @import("model.zig");
const menu = @import("menu.zig");
const tools = @import("tools.zig");
const prefabs = @import("prefabs.zig");
const building = @import("building.zig");
const drive = @import("drive.zig");
const systems = @import("systems.zig");
const blueprint = @import("blueprint.zig");
const logic = @import("logic.zig");
const draw = @import("draw.zig");
const game_mod = @import("game.zig");
const Game = game_mod.Game;

pub const width = 1560;
pub const height = 1070;
/// Metres per pixel: it stands further off than the hand panels.
const unit = 0.00095;
pub const half_width = @as(f32, width) * unit / 2;
pub const half_height = @as(f32, height) * unit / 2;

/// A new category is a value here, its name and its entries in `entry`.
pub const Category = enum { materials, parts, sheets, machines, furniture, building, blueprints };
const category_names = std.enums.directEnumArray(Category, []const u8, 0, .{
    .materials = "Materials",
    .parts = "Parts",
    .sheets = "Sheets",
    .machines = "Machines",
    .furniture = "Furniture",
    .building = "Build",
    .blueprints = "Blueprints",
});

pub const Item = union(enum) {
    /// Null gives each part its own material.
    material: ?catalog.Material,
    part: catalog.Kind,
    /// One of `catalog.sheets`.
    sheet: u8,
    prefab: prefabs.Kind,
    piece: building.Piece,
    /// Its number in the library.
    blueprint: u32,
};

/// What an entry would put into the world: its look and its figures.
pub const Sample = struct {
    parts: []const model.Part = &.{},
    price: f32 = 0,
    mass: f32 = 0,
    joints: u32 = 0,
    engines: u32 = 0,
    fuel: f32 = 0,
    charge: f32 = 0,
    /// A fitting shown in a wall, whose price and mass are its own.
    fitting: bool = false,
    /// Parts in all, where `parts` holds only what is drawn.
    count: usize = 0,
    extent: ?v.Vec3 = null,
};

pub const cards_across = 3;
pub const cards_down = 3;
pub const per_page = cards_across * cards_down;
const card_width = 328;
const card_height = 270;
const card_gap = 16;
const grid_top = 120;
const detail: ui.Rect = .{ .x = 1064, .y = grid_top, .w = width - 1064 - ui.margin, .h = 842 };
const footer_top = 982;
/// Parts of a blueprint drawn on a card.
const card_parts = 150;

pub const Target = union(enum) { tab: Category, close, card: usize, previous, next, delete };

fn cardRect(slot: usize) ui.Rect {
    const column: f32 = @floatFromInt(slot % cards_across);
    const row: f32 = @floatFromInt(slot / cards_across);
    return .{ .x = ui.margin + column * (card_width + card_gap), .y = grid_top + row * (card_height + card_gap), .w = card_width, .h = card_height };
}

pub fn rectOf(target: Target) ui.Rect {
    return switch (target) {
        .tab => |c| .{ .x = ui.margin + @as(f32, @floatFromInt(@backingInt(c))) * 196, .y = ui.margin, .w = 188, .h = 72 },
        .close => .{ .x = width - ui.margin - 72, .y = ui.margin, .w = 72, .h = 72 },
        .card => |slot| cardRect(slot),
        .previous => .{ .x = ui.margin, .y = footer_top, .w = 200, .h = 64 },
        .next => .{ .x = ui.margin + 2 * (card_width + card_gap) + card_width - 200, .y = footer_top, .w = 200, .h = 64 },
        .delete => .{ .x = detail.x + 24, .y = detail.y + detail.h - 76, .w = detail.w - 48, .h = 58 },
    };
}

const machine_count = @backingInt(prefabs.Kind.table);
const prefab_count = std.enums.values(prefabs.Kind).len;
const made_count = prefab_count + std.enums.values(building.Piece).len;
const listed_parts = blk: {
    var out: []const catalog.Kind = &.{};
    for (std.enums.values(catalog.Kind)) |k| {
        if (!catalog.parts[@backingInt(k)].hidden) out = out ++ [_]catalog.Kind{k};
    }
    break :blk out;
};

pub fn entry(library: *const blueprint.Library, category: Category, index: usize) ?Item {
    switch (category) {
        .blueprints => return if (index < library.items.items.len) .{ .blueprint = library.items.items[index].number } else null,
        .materials => {
            const all = std.enums.values(catalog.Material);
            if (index == 0) return .{ .material = null };
            return if (index <= all.len) .{ .material = all[index - 1] } else null;
        },
        .parts => return if (index < listed_parts.len) .{ .part = listed_parts[index] } else null,
        .sheets => return if (index < catalog.sheets.len) .{ .sheet = @intCast(index) } else null,
        .machines => return if (index < machine_count) .{ .prefab = @fromBackingInt(@intCast(index)) } else null,
        // the house is listed with the building pieces
        .furniture => return if (index < @backingInt(prefabs.Kind.house) - machine_count) .{ .prefab = @fromBackingInt(@intCast(machine_count + index)) } else null,
        .building => {
            const pieces = std.enums.values(building.Piece);
            if (index < pieces.len) return .{ .piece = pieces[index] };
            return if (index == pieces.len) .{ .prefab = .house } else null;
        },
    }
}

pub fn count(library: *const blueprint.Library, category: Category) usize {
    var n: usize = 0;
    while (entry(library, category, n) != null) n += 1;
    return n;
}

pub fn pages(library: *const blueprint.Library, category: Category) usize {
    return @max(1, (count(library, category) + per_page - 1) / per_page);
}

pub fn name(library: *const blueprint.Library, item: Item) []const u8 {
    return switch (item) {
        .blueprint => |n| if (library.find(n)) |b| b.name else "",
        .material => |m| if (m) |some| catalog.material(some).name else "Own material",
        .part => |k| catalog.info(k).name,
        .sheet => |i| catalog.sheets[i].name,
        .prefab => |k| prefabs.info(k).name,
        .piece => |k| building.names[@backingInt(k)],
    };
}

pub const Browser = struct {
    open: bool = false,
    category: Category = .materials,
    page: usize = 0,
    /// In stage space, so that the panel comes along when the player walks or turns.
    local: v.Pose = .{},
    /// The pixel the ray is on.
    hover: ?[2]f32 = null,
    picked: ?Item = null,
    scrolled: bool = false,
    /// The blueprint whose Delete was pressed once.
    armed: ?u32 = null,
    /// Ready-made things, built once in a world of their own.
    made: ?*[made_count]Sample = null,

    pub fn deinit(b: *Browser, gpa: std.mem.Allocator) void {
        const made = b.made orelse return;
        for (made) |s| gpa.free(s.parts);
        gpa.destroy(made);
        b.made = null;
    }

    pub fn pose(b: *const Browser, g: *const Game) v.Pose {
        return v.compose(g.worldFromStage(), b.local);
    }

    /// Opens ahead of the player, a little below the eyes.
    pub fn show(b: *Browser, g: *Game) !void {
        try b.prepare(g);
        var forward = v.rotate(g.head.rotation, .{ 0, 0, -1 });
        forward[1] = 0;
        forward = v.normalize(forward);
        const at = v.add(g.head.position, v.add(v.scale(forward, 1.25), .{ 0, -0.15, 0 }));
        b.local = v.compose(v.inverse(g.worldFromStage()), menu.facing(at, g.head.position));
        b.open = true;
        b.hover = null;
        b.armed = null;
        g.panels.spots.getPtr(.browser).pose = null;
        g.menu.open = false;
    }

    pub fn geometry(b: *const Browser, g: *const Game) ui.Geometry {
        return panels.apply(g, .browser, .{ .pose = b.pose(g), .width = width, .height = height, .unit = unit });
    }

    /// Distance to the panel along a ray from the front; remembers the pixel.
    pub fn ray(b: *Browser, g: *const Game, origin: v.Vec3, direction: v.Vec3) ?f32 {
        b.hover = null;
        if (!b.open) return null;
        const hit = b.geometry(g).hit(origin, direction) orelse return null;
        b.hover = hit.at;
        return hit.distance;
    }

    pub const Button = struct { rect: ui.Rect, target: Target };

    pub fn hovered(b: *const Browser, g: *const Game) ?Button {
        const at = b.hover orelse return null;
        var targets: [std.enums.values(Category).len + per_page + 4]Target = undefined;
        var n: usize = 0;
        for (std.enums.values(Category)) |category| {
            targets[n] = .{ .tab = category };
            n += 1;
        }
        for (0..per_page) |slot| {
            if (entry(&g.library, b.category, b.page * per_page + slot) == null) break;
            targets[n] = .{ .card = slot };
            n += 1;
        }
        for ([_]Target{ .close, .previous, .next }) |t| {
            targets[n] = t;
            n += 1;
        }
        if (b.deletable() != null) {
            targets[n] = .delete;
            n += 1;
        }
        for (targets[0..n]) |t| if (rectOf(t).has(at)) return .{ .rect = rectOf(t), .target = t };
        return null;
    }

    fn hoveredItem(b: *const Browser, g: *const Game) ?Item {
        const over = b.hovered(g) orelse return null;
        return if (over.target == .card) entry(&g.library, b.category, b.page * per_page + over.target.card) else null;
    }

    /// The world point of the middle of a button.
    pub fn point(b: *const Browser, g: *const Game, target: Target) v.Vec3 {
        return b.geometry(g).world(rectOf(target).centre(), 0);
    }

    /// Shows the new blueprint when the browser is next looked at.
    pub fn captured(b: *Browser, number: u32) void {
        b.category = .blueprints;
        b.page = 0;
        b.picked = .{ .blueprint = number };
        b.armed = null;
    }

    /// The picked blueprint, while its category is shown.
    fn deletable(b: *const Browser) ?u32 {
        const item = b.picked orelse return null;
        return if (b.category == .blueprints and item == .blueprint) item.blueprint else null;
    }

    /// The first press asks, the second deletes.
    fn delete(b: *Browser, g: *Game, number: u32) !void {
        if (b.armed != number) {
            b.armed = number;
            return g.say("Press again to delete", .{});
        }
        b.armed = null;
        var buffer: [32]u8 = undefined;
        const gone = print(&buffer, "{s}", .{name(&g.library, .{ .blueprint = number })});
        g.library.remove(g.gpa, g.io, g.save_dir, number) catch |err| return g.say("Not deleted: {t}", .{err});
        b.picked = null;
        b.page = @min(b.page, pages(&g.library, b.category) - 1);
        if (g.state.blueprint == number) {
            g.state.blueprint = null;
            if (g.tool == .spawn) tools.select(g, .grab);
        }
        g.say("Deleted {s}", .{gone});
    }

    fn turn(b: *Browser, library: *const blueprint.Library, by: isize) void {
        b.armed = null;
        const n: isize = @intCast(pages(library, b.category));
        b.page = @intCast(@mod(@as(isize, @intCast(b.page)) + by, n));
    }

    pub fn press(b: *Browser, g: *Game) !void {
        const over = b.hovered(g) orelse return;
        g.pressed = g.time;
        g.pulse(game_mod.right_hand, 0.3, 0.015);
        if (over.target == .delete) if (b.deletable()) |number| return b.delete(g, number);
        b.armed = null;
        switch (over.target) {
            .tab => |category| {
                b.category = category;
                b.page = 0;
            },
            .close => b.open = false,
            .previous => b.turn(&g.library, -1),
            .next => b.turn(&g.library, 1),
            .card => if (b.hoveredItem(g)) |item| try b.pick(g, item),
            .delete => {},
        }
    }

    /// Selects the entry for the fabricator or the trowel.
    pub fn pick(b: *Browser, g: *Game, item: Item) !void {
        b.picked = item;
        switch (item) {
            .material => |m| {
                g.state.material = m;
                g.state.painting = false;
                // the brush stays in hand: it applies materials too
                if (g.tool == .paint) return;
                g.state.prefab = null;
                g.state.blueprint = null;
                tools.select(g, .spawn);
            },
            .part => |k| try menu.run(g, .{ .part = k }),
            .sheet => |i| try menu.run(g, .{ .sheet = i }),
            .prefab => |k| try menu.run(g, .{ .prefab = k }),
            .piece => |k| try menu.run(g, .{ .piece = k }),
            .blueprint => |n| {
                g.state.blueprint = n;
                g.state.prefab = null;
                g.state.turn = 0;
                tools.select(g, .spawn);
            },
        }
    }

    /// The right stick pages while the ray is on the panel.
    pub fn update(b: *Browser, g: *Game) void {
        const h = g.hands[game_mod.right_hand];
        const y = h.now.stick[1];
        if (@abs(y) < 0.35) b.scrolled = false;
        if (!b.scrolls(g) or b.scrolled or @abs(y) < 0.7) return;
        b.scrolled = true;
        b.turn(&g.library, if (y > 0) -1 else 1);
    }

    pub fn scrolls(b: *const Browser, g: *const Game) bool {
        return b.open and g.seated == null and g.hands[game_mod.right_hand].aim.what == .menu;
    }

    pub fn sample(b: *const Browser, g: *const Game, item: Item, buffer: *[3]model.Part) Sample {
        switch (item) {
            .material => |m| {
                // no single material: show three
                const shown: []const catalog.Material = if (m) |some| &.{some} else &.{ .wood, .steel, .rubber };
                for (shown, 0..) |material, i| {
                    buffer[i] = model.Part.init(.block, .{ @as(f32, @floatFromInt(i)) * 0.24, 0, 0 });
                    buffer[i].material = material;
                }
                return measure(buffer[0..shown.len]);
            },
            .part => |k| {
                buffer[0] = model.Part.init(k, .{ 0, 0, 0 });
                buffer[0].material = g.state.material orelse buffer[0].material;
                buffer[0].paint = g.state.paint;
                return measure(buffer[0..1]);
            },
            .sheet => |i| {
                buffer[0] = model.Part.sheet(i, .{ 0, 0, 0 });
                buffer[0].paint = g.state.paint;
                // stood on edge, so that the panel shows its face
                buffer[0].rotation = v.axisAngle(.{ 1, 0, 0 }, std.math.pi / 2.0);
                return measure(buffer[0..1]);
            },
            .prefab => |k| return b.made.?[@backingInt(k)],
            .piece => |k| return b.made.?[prefab_count + @backingInt(k)],
            .blueprint => |n| {
                const made = g.library.find(n) orelse return .{};
                var out = measure(made.preview);
                // the preview may leave small parts out
                out.price = made.price;
                out.mass = made.mass;
                out.joints = @intCast(made.joints.len);
                out.count = made.parts.len;
                out.extent = made.extent;
                return out;
            },
        }
    }

    fn prepare(b: *Browser, g: *Game) !void {
        if (b.made != null) return;
        const gpa = g.gpa;
        const scratch = try Game.init(gpa, g.io, .{ .save_dir = null, .starter = false, .frozen = true });
        defer scratch.deinit();
        const made = try gpa.create([made_count]Sample);
        made.* = @splat(.{});
        b.made = made;
        errdefer b.deinit(gpa);
        for (std.enums.values(prefabs.Kind)) |k| made[@backingInt(k)] = try build(scratch, .{ .prefab = k });
        for (std.enums.values(building.Piece)) |k| made[prefab_count + @backingInt(k)] = try build(scratch, .{ .piece = k });
    }

    pub fn render(b: *const Browser, g: *const Game, c: *ui.Canvas) void {
        b.geometry(g).begin(c);
        panels.layer(g, .browser, c);
        ui.background(c, width, height);
        const over = b.hovered(g);
        const down = ui.pressing(g);
        for (std.enums.values(Category)) |category| {
            const hover = over != null and std.meta.eql(over.?.target, .{ .tab = category });
            ui.labelled(c, rectOf(.{ .tab = category }), category_names[@backingInt(category)], 34, .{ .selected = category == b.category, .hover = hover, .down = down });
        }
        const shut = rectOf(.close);
        c.icon(shut.centre(), 36, .close, ui.button(c, shut, .{ .hover = over != null and over.?.target == .close, .down = down }));
        for (0..per_page) |slot| {
            const item = entry(&g.library, b.category, b.page * per_page + slot) orelse break;
            const rect = cardRect(slot);
            const hover = over != null and std.meta.eql(over.?.target, .{ .card = slot });
            const picked = current(g, item);
            _ = ui.button(c, rect, .{ .hover = hover, .down = down });
            if (picked) {
                c.stroke(rect.grown(2), ui.round, 5, ui.accent);
                c.box(.{ .x = rect.x + rect.w - 52, .y = rect.y + 12, .w = 40, .h = 40 }, 20, ui.accent);
                c.icon(.{ rect.x + rect.w - 32, rect.y + 32 }, 28, .check, ui.white);
            }
            c.text(.{ .at = .{ rect.x + rect.w / 2, rect.y + 204 }, .size = 34, .color = ui.ink, .string = name(&g.library, item), .anchor = .center, .bold = true, .width = rect.w - 20 });
            var parts: [3]model.Part = undefined;
            var buffer: [32]u8 = undefined;
            const price = switch (item) {
                .material => |m| if (m) |some| print(&buffer, "${d:.2}/kg", .{catalog.material(some).price}) else "per part",
                else => print(&buffer, "${d:.0}", .{b.sample(g, item, &parts).price}),
            };
            c.text(.{ .at = .{ rect.x + rect.w / 2, rect.y + 242 }, .size = 32, .color = ui.muted, .string = price, .anchor = .center });
        }
        c.box(detail, ui.round, ui.tile);
        if (b.hoveredItem(g) orelse b.picked orelse entry(&g.library, b.category, b.page * per_page)) |item| b.details(g, item, c);
        if (b.category == .blueprints) {
            if (g.library.items.items.len == 0) {
                for ([_][]const u8{ "Nothing saved yet.", "", "Take the Fabricator, change its mode", "to Blueprint, and trigger the thing", "you built." }, 0..) |string, i|
                    c.text(.{ .at = .{ 80, 220 + 52 * @as(f32, @floatFromInt(i)) }, .size = 38, .color = ui.ink, .string = string });
            } else if (b.deletable()) |number| {
                const armed = b.armed == number;
                const hover = over != null and over.?.target == .delete;
                ui.labelled(c, rectOf(.delete), if (armed) "Really delete?" else "Delete", 34, .{ .hover = hover, .down = down, .danger = armed });
            } else c.text(.{ .at = rectOf(.delete).centre(), .size = 32, .color = ui.muted, .string = "Pick to delete", .anchor = .center });
        }

        for ([_]Target{ .previous, .next }, [_]ui.Icon{ .left, .right }, [_][]const u8{ "Prev", "Next" }) |target, icon, label| {
            const rect = rectOf(target);
            const color = ui.button(c, rect, .{ .hover = over != null and std.meta.eql(over.?.target, target), .down = down });
            const forward = target == .next;
            c.icon(.{ rect.x + if (forward) rect.w - 34 else 34, rect.centre()[1] }, 30, icon, color);
            c.text(.{ .at = rect.centre(), .size = 34, .color = color, .string = label, .anchor = .center });
        }
        c.print(.{ .at = .{ ui.margin + card_width * 1.5 + card_gap, footer_top + 32 }, .size = 32, .color = ui.muted, .string = "", .anchor = .center }, "Page {d}/{d}", .{ b.page + 1, pages(&g.library, b.category) });
        const material = if (g.state.material) |m| catalog.material(m).name else "own";
        c.icon(.{ detail.x + 26, footer_top + 32 }, 36, .cube, ui.accent);
        c.print(.{ .at = .{ detail.x + 56, footer_top + 32 }, .size = 34, .color = ui.ink, .string = "", .bold = true, .width = detail.w - 60 }, "Material: {s}", .{material});
    }

    fn details(b: *const Browser, g: *const Game, item: Item, c: *ui.Canvas) void {
        var parts: [3]model.Part = undefined;
        const s = b.sample(g, item, &parts);
        var list: List = .{ .canvas = c };
        c.text(.{ .at = .{ detail.x + 24, 440 }, .size = 40, .color = ui.ink, .string = name(&g.library, item), .bold = true, .width = detail.w - 48 });
        switch (item) {
            .material => |maybe| {
                const m = catalog.material(maybe orelse return list.note("Each part has its own"));
                list.price("${d:.2}/kg", .{m.price});
                list.add("Density", "{d} kg/m3", .{m.density});
                list.add("Compression", "{d} MPa", .{m.compression});
                list.add("Tension", "{d} MPa", .{m.tension});
                list.add("Friction", "{d:.2}", .{m.friction});
                list.add("By volume", "${d:.0}/m3", .{m.price * m.density});
            },
            .part => |k| {
                const p = s.parts[0];
                const m = catalog.material(p.material);
                list.price("${d:.0}", .{s.price});
                list.add("Material", "{s}", .{m.name});
                list.add("Size", "{d:.0} x {d:.0} x {d:.0} cm", .{ p.size[0] * 100, p.size[1] * 100, p.size[2] * 100 });
                list.add("Mass", "{d:.1} kg", .{s.mass});
                list.add("Density", "{d} kg/m3", .{m.density});
                list.add("Compression", "{d} MPa", .{m.compression});
                list.add("Tension", "{d} MPa", .{m.tension});
                figures(&list, k, p.size);
            },
            .sheet => {
                const p = s.parts[0];
                const m = catalog.material(p.material);
                list.price("${d:.0}", .{s.price});
                list.add("Material", "{s}", .{m.name});
                list.add("Size", "{d:.0} x {d:.0} cm", .{ p.size[0] * 100, p.size[2] * 100 });
                list.add("Thickness", "{d} mm", .{@round(p.size[1] * 10000) / 10});
                list.add("Mass", "{d:.1} kg", .{s.mass});
                list.add("Density", "{d} kg/m3", .{m.density});
                list.add("Compression", "{d} MPa", .{m.compression});
                list.add("Tension", "{d} MPa", .{m.tension});
                list.note("Grinder, drill, weld, pin");
            },
            .blueprint => {
                const size = s.extent orelse return;
                list.price("${d:.0}", .{s.price});
                list.add("Size", "{d:.1} x {d:.1} x {d:.1} m", .{ size[0], size[1], size[2] });
                list.add("Mass", "{d:.0} kg", .{s.mass});
                list.add("Parts", "{d}", .{s.count});
                list.add("Joints", "{d}", .{s.joints});
                if (item == .blueprint) if (g.library.find(item.blueprint)) |made| {
                    var lines: [2][64]u8 = undefined;
                    const in = logic.ports(made.parts, .in, &lines[0]);
                    const out = logic.ports(made.parts, .out, &lines[1]);
                    if (in.len > 0) list.add("Inputs", "{s}", .{in});
                    if (out.len > 0) list.add("Outputs", "{s}", .{out});
                };
                machineFigures(&list, s);
            },
            .prefab, .piece => {
                list.price("${d:.0}", .{s.price});
                const size = bounds(s.parts)[1];
                list.add("Size", "{d:.1} x {d:.1} x {d:.1} m", .{ size[0], size[1], size[2] });
                list.add("Mass", "{d:.0} kg", .{s.mass});
                if (s.fitting) list.note("Shown in a 4 m wall") else {
                    list.add("Parts", "{d}", .{s.parts.len});
                    list.add("Joints", "{d}", .{s.joints});
                }
                if (item == .piece) {
                    const m = catalog.material(heaviest(s.parts, s.fitting));
                    list.add("Mostly", "{s}", .{m.name});
                    list.add("Compression", "{d} MPa", .{m.compression});
                    list.add("Tension", "{d} MPa", .{m.tension});
                    list.note("Sample size; drawn");
                    list.note("pieces cost by size");
                    return;
                }
                machineFigures(&list, s);
            },
        }
    }

    fn machineFigures(list: *List, s: Sample) void {
        if (s.engines > 0) {
            list.add("Engine torque", "{d} Nm", .{drive.engine.torque * @as(f32, @floatFromInt(s.engines))});
            list.add("Engine power", "{d:.1} kW", .{engine_watts * @as(f32, @floatFromInt(s.engines)) / 1000});
            list.add("Fuel", "{d:.0} L", .{s.fuel});
        }
        if (s.charge > 0) list.add("Battery", "{d:.0} Wh", .{s.charge});
    }

    /// Small turning models of the entries, in front of the panel.
    pub fn draw3d(b: *const Browser, g: *Game) void {
        const over = b.hoveredItem(g);
        const surface = b.geometry(g);
        const at = surface.pose;
        const size = surface.unit / 0.00062;
        var parts: [3]model.Part = undefined;
        for (0..per_page) |slot| {
            const item = entry(&g.library, b.category, b.page * per_page + slot) orelse break;
            const spin: f32 = if (over != null and std.meta.eql(over.?, item)) g.time * 1.5 else 0.6;
            const shown = b.sample(g, item, &parts).parts;
            const rect = cardRect(slot);
            preview(g, at, shown[0..@min(shown.len, card_parts)], layersOf(g, item), surface.local(.{ rect.x + rect.w / 2, rect.y + 88 }, 0.043 * size), 0.077 * size, spin);
        }
        const item = over orelse b.picked orelse entry(&g.library, b.category, b.page * per_page) orelse return;
        const shown = b.sample(g, item, &parts).parts;
        preview(g, at, shown[0..@min(shown.len, card_parts)], layersOf(g, item), surface.local(.{ detail.x + detail.w / 2, 272 }, 0.062 * size), 0.118 * size, g.time * 0.6);
    }
};

fn layersOf(g: *const Game, item: Item) ?*const paint.Layers {
    if (item != .blueprint) return null;
    return &(g.library.find(item.blueprint) orelse return null).layers;
}

fn preview(g: *Game, panel: v.Pose, parts: []const model.Part, layers: ?*const paint.Layers, at: v.Vec3, fit: f32, spin: f32) void {
    if (parts.len == 0) return;
    const middle, const size = bounds(parts);
    const scale = fit / @max(std.math.hypot(size[0], size[2]), size[1], 1e-3);
    const rotation = v.mul(panel.rotation, v.mul(v.axisAngle(.{ 1, 0, 0 }, 0.4), v.yaw(spin)));
    const to = math.mul(
        v.matrix(.{ .position = v.apply(panel, at), .rotation = rotation }, @splat(scale)),
        math.translate(v.scale(middle, -1)),
    );
    const view = &g.view;
    const first = view.draws.items.len;
    for (parts) |p| {
        // the paint is told where the shrunken part ends up
        const shrunk: v.Pose = .{ .position = v.apply(panel, at), .rotation = rotation };
        const posed = v.compose(shrunk, .{ .position = v.scale(v.sub(p.position, middle), scale), .rotation = p.rotation });
        if (layers) |l| view.paint_at = view.words.add(l, p, posed, scale, null);
        draw.part(view, p, draw.lookOf(p), false);
        view.paint_at = 0;
    }
    for (view.draws.items[first..]) |*d| {
        d.layer = if (panels.placed(g, .browser)) .placed else .panel;
        d.instance.model = math.mul(to, d.instance.model);
        // see-through ones would be unsorted, and the panel blends over them
        d.instance.material.color[3] = 1;
        d.instance.material.emissive += 0.12;
    }
}

/// The middle and the extent of the box around the parts.
fn bounds(parts: []const model.Part) [2]v.Vec3 {
    var low: v.Vec3 = @splat(std.math.inf(f32));
    var high: v.Vec3 = @splat(-std.math.inf(f32));
    for (parts) |p| {
        const e = v.extents(p.rotation, p.half());
        for (0..3) |i| {
            low[i] = @min(low[i], p.position[i] - e[i]);
            high[i] = @max(high[i], p.position[i] + e[i]);
        }
    }
    return .{ v.scale(v.add(low, high), 0.5), v.sub(high, low) };
}

fn measure(parts: []const model.Part) Sample {
    var s: Sample = .{ .parts = parts };
    for (parts) |p| {
        s.price += p.price();
        s.mass += p.mass();
        const holds = catalog.fuelCapacity(p.kind, p.size);
        switch (p.kind) {
            .engine => {
                s.engines += 1;
                s.fuel += holds;
            },
            .tank => s.fuel += holds,
            .battery => s.charge += holds,
            else => {},
        }
    }
    return s;
}

/// Builds one ready-made thing in an empty world and measures it.
fn build(s: *Game, item: Item) !Sample {
    s.sim.clear();
    s.doc.clear(s.gpa);
    var first: usize = 0;
    var fitting = false;
    switch (item) {
        .prefab => |k| try prefabs.info(k).build(s, .{ 0, 0, 0 }, 0),
        .piece => |k| switch (k) {
            .room => _ = try building.room(s, .{ 0, 0, 0 }, .{ 3, 0, 3 }),
            .wall => _ = try building.place(s, building.wallPart(.{ 0, 0, 0 }, .{ 2, 0, 0 }, 0).?),
            .fence, .railing => {
                var p = model.Part.init(if (k == .fence) .fence else .railing, .{ 0, 0, 0 });
                p.position[1] = p.size[1] / 2;
                _ = try building.place(s, p);
            },
            .floor, .roof => _ = try building.place(s, building.slabPart(if (k == .floor) .floor else .roof, .{ 0, 0, 0 }, .{ 2, 0, 2 }, 0).?),
            .gable, .hip => _ = try building.place(s, building.roofPart(if (k == .hip) .hip else .gable, .{ 0, 0, 0 }, .{ 3, 0, 4 }, 0, false).?),
            .window, .doorway, .door, .garage => {
                const wall = try building.place(s, building.wallPart(.{ -2, 0, 0 }, .{ 2, 0, 0 }, 0).?);
                try s.sync();
                _ = try building.cut(s, wall, .{ 0, 1.3, 0 }, k, 1);
                fitting = true;
            },
            .stairs, .lstairs => try building.stairs(s, .{ 0, 0, 0 }, 0, k == .lstairs),
            .ramp => try building.ramp(s, .{ 0, 0, 0 }, 0),
            .light => {
                _ = try building.room(s, .{ 0, 0, 0 }, .{ 3, 0, 3 });
                try s.sync();
                first = s.doc.parts.items.len;
                _ = try building.ceilingLamp(s, 1.5, building.slab, 1.5);
            },
        },
        else => unreachable,
    }
    const parts = try s.gpa.dupe(model.Part, s.doc.parts.items[first..]);
    var out = measure(parts);
    // an opening costs and weighs what goes into it, not the wall around it
    out.fitting = fitting;
    if (fitting) {
        out.price = 0;
        out.mass = 0;
        for (parts) |p| {
            if (p.kind == .wall) continue;
            out.price += p.price();
            out.mass += p.mass();
        }
    }
    for (s.doc.joints.items) |j| out.price += model.jointInfo(j.kind).price;
    out.joints = @intCast(s.doc.joints.items.len);
    return out;
}

fn heaviest(parts: []const model.Part, fitting: bool) catalog.Material {
    var masses: [std.enums.values(catalog.Material).len]f32 = @splat(0);
    for (parts) |p| {
        if (!fitting or p.kind != .wall) masses[@backingInt(p.material)] += p.mass();
    }
    // a bare doorway is only the wall's
    var best: usize = @backingInt(catalog.Material.brick);
    for (masses, 0..) |m, i| {
        if (m > masses[best]) best = i;
    }
    return @fromBackingInt(@intCast(best));
}

/// The peak of torque times speed over the engine's torque curve.
const engine_watts = blk: {
    var best: f32 = 0;
    var i: u32 = 0;
    while (i <= 100) : (i += 1) {
        const share = @as(f32, @floatFromInt(i)) / 100;
        best = @max(best, drive.engine.curve(share) * share * drive.engine.top_speed);
    }
    break :blk best;
};

fn figures(list: *List, k: catalog.Kind, size: v.Vec3) void {
    const holds = catalog.fuelCapacity(k, size);
    switch (k) {
        .engine => {
            list.add("Torque", "{d} Nm", .{drive.engine.torque});
            list.add("Power", "{d:.1} kW", .{engine_watts / 1000});
            list.add("Top speed", "{d:.0} rpm", .{drive.engine.top_speed * 60 / std.math.tau});
            list.add("Own tank", "{d:.0} L", .{holds});
        },
        .tank, .water_tank => list.add("Holds", "{d:.0} L", .{holds}),
        .battery => list.add("Charge", "{d:.0} Wh", .{holds}),
        .alternator => list.add("Gives up to", "{d} W", .{@as(f32, systems.alternator_limit)}),
        .pump => {
            list.add("Moves", "{d:.0} L/s", .{@as(f32, systems.pump_rate)});
            list.add("Draws", "{d} W", .{@as(f32, systems.pump_watts)});
        },
        .lamp => list.add("Draws", "{d} W", .{@as(f32, systems.lamp_watts)}),
        else => {},
    }
}

/// The price and the rows of figures of the detail view.
const List = struct {
    canvas: *ui.Canvas,
    y: f32 = 548,

    fn price(list: *List, comptime format: []const u8, arguments: anytype) void {
        list.canvas.print(.{ .at = .{ detail.x + 24, 494 }, .size = 44, .color = ui.accent_down, .string = "", .bold = true }, format, arguments);
    }

    fn add(list: *List, label: []const u8, comptime format: []const u8, arguments: anytype) void {
        if (list.y > detail.y + detail.h - 30) return;
        list.canvas.text(.{ .at = .{ detail.x + 24, list.y }, .size = 32, .color = ui.muted, .string = label });
        list.canvas.print(.{ .at = .{ detail.x + detail.w - 24, list.y }, .size = 32, .color = ui.ink, .string = "", .anchor = .right, .width = detail.w - 170 }, format, arguments);
        list.canvas.box(.{ .x = detail.x + 24, .y = list.y + 18, .w = detail.w - 48, .h = 2 }, 1, .{ 0.55, 0.6, 0.68, 0.2 });
        list.y += 38;
    }

    fn note(list: *List, string: []const u8) void {
        if (list.y > detail.y + detail.h - 30) return;
        list.canvas.text(.{ .at = .{ detail.x + 24, list.y }, .size = 32, .color = ui.muted, .string = string });
        list.y += 38;
    }
};

fn current(g: *const Game, item: Item) bool {
    return switch (item) {
        .material => |m| g.state.material == m,
        .part => |k| g.tool == .spawn and g.state.prefab == null and g.state.blueprint == null and g.state.kind == k,
        .sheet => |i| g.tool == .spawn and g.state.prefab == null and g.state.blueprint == null and g.state.kind == .sheet and g.state.sheet == i,
        .prefab => |k| g.tool == .spawn and g.state.prefab == k,
        .blueprint => |n| g.tool == .spawn and g.state.blueprint == n,
        .piece => |k| g.tool == .build and g.state.piece == k,
    };
}

fn print(buffer: []u8, comptime format: []const u8, arguments: anytype) []const u8 {
    return std.fmt.bufPrint(buffer, format, arguments) catch "?";
}
