//! Flat panels as lists of shapes, text and icons, in pixels from the top left; the renderer lays out the text.
const std = @import("std");
const math = @import("../math.zig");

/// sRGB and opacity.
pub const Color = [4]f32;

/// In the order native/font.mm draws them.
pub const Icon = enum(u8) { hand, cable, spray, decals, trowel, drill, fabricator, welder, grinder, wrench, nailer, crowbar, close, left, right, coin, cube, check, pencil, tape, protractor, scanner, impact, hammer };

pub const Rect = struct {
    x: f32,
    y: f32,
    w: f32,
    h: f32,

    pub fn has(r: Rect, at: [2]f32) bool {
        return at[0] >= r.x and at[0] < r.x + r.w and at[1] >= r.y and at[1] < r.y + r.h;
    }
    pub fn centre(r: Rect) [2]f32 {
        return .{ r.x + r.w / 2, r.y + r.h / 2 };
    }
    pub fn grown(r: Rect, by: f32) Rect {
        return .{ .x = r.x - by, .y = r.y - by, .w = r.w + 2 * by, .h = r.h + 2 * by };
    }
};

pub const Align = enum { left, center, right };

pub const Item = union(enum) {
    box: struct { rect: Rect, radius: f32, color: Color, stroke: f32 = 0 },
    shadow: struct { rect: Rect, radius: f32, blur: f32, color: Color },
    text: Text,
    /// Centred on the point.
    icon: struct { at: [2]f32, size: f32, color: Color, icon: Icon },
    /// Part of an annulus; angles are clockwise from up.
    sector: struct { at: [2]f32, inner: f32, outer: f32, middle: f32, half: f32, gap: f32, color: Color, petal: bool = false },
};

pub const Text = struct {
    /// `y` is the middle of the capitals.
    at: [2]f32,
    size: f32,
    color: Color,
    string: []const u8,
    bold: bool = false,
    anchor: Align = .left,
    /// Wider text is drawn smaller; 0 is no limit.
    width: f32 = 0,
    /// A pill behind the text, as wide as it is.
    backdrop: ?Color = null,
};

pub const Board = struct {
    /// Maps the quad [-1,1]x[-1,1] in XY to the world.
    model: math.Mat4,
    width: f32,
    height: f32,
    first: u32,
    count: u32,
    depth: Depth = .front,
};

/// `front` is drawn over the world, `top` after the other boards, `world` is hidden by what is nearer.
pub const Depth = enum(u32) { front, top, world };

pub const max_boards = 32;
const max_items = 2048;
const max_characters = 16384;

pub const Canvas = struct {
    items: [max_items]Item = undefined,
    item_count: u32 = 0,
    boards: [max_boards]Board = undefined,
    board_count: u32 = 0,
    characters: [max_characters]u8 = undefined,
    used: u32 = 0,

    pub fn clear(c: *Canvas) void {
        c.item_count = 0;
        c.board_count = 0;
        c.used = 0;
    }

    /// What is added next goes on this board.
    pub fn begin(c: *Canvas, model: math.Mat4, width: f32, height: f32) void {
        if (c.board_count == max_boards) return;
        c.boards[c.board_count] = .{ .model = model, .width = width, .height = height, .first = c.item_count, .count = 0 };
        c.board_count += 1;
    }

    pub fn onTop(c: *Canvas) void {
        if (c.board_count > 0) c.boards[c.board_count - 1].depth = .top;
    }

    pub fn inWorld(c: *Canvas) void {
        if (c.board_count > 0) c.boards[c.board_count - 1].depth = .world;
    }

    pub fn add(c: *Canvas, item: Item) void {
        if (c.board_count == 0 or c.item_count == max_items) return;
        c.items[c.item_count] = item;
        c.item_count += 1;
        c.boards[c.board_count - 1].count += 1;
    }

    pub fn box(c: *Canvas, rect: Rect, radius: f32, color: Color) void {
        c.add(.{ .box = .{ .rect = rect, .radius = radius, .color = color } });
    }
    pub fn stroke(c: *Canvas, rect: Rect, radius: f32, width: f32, color: Color) void {
        c.add(.{ .box = .{ .rect = rect, .radius = radius, .color = color, .stroke = width } });
    }
    pub fn icon(c: *Canvas, at: [2]f32, size: f32, which: Icon, color: Color) void {
        c.add(.{ .icon = .{ .at = at, .size = size, .color = color, .icon = which } });
    }

    /// The string is copied.
    pub fn text(c: *Canvas, options: Text) void {
        const string = options.string[0..@min(options.string.len, max_characters - c.used)];
        const kept = c.characters[c.used..][0..string.len];
        @memcpy(kept, string);
        c.used += @intCast(string.len);
        var copy = options;
        copy.string = kept;
        c.add(.{ .text = copy });
    }

    pub fn print(c: *Canvas, options: Text, comptime format: []const u8, arguments: anytype) void {
        var buffer: [128]u8 = undefined;
        var copy = options;
        copy.string = std.fmt.bufPrint(&buffer, format, arguments) catch "?";
        c.text(copy);
    }

    /// Whether any text on the canvas contains the string.
    pub fn shows(items: []const Item, string: []const u8) bool {
        for (items) |item| {
            if (item == .text and std.mem.indexOf(u8, item.text.string, string) != null) return true;
        }
        return false;
    }
};
