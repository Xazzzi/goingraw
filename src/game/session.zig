//! The player's own world and the tutorial beside it. The tutorial is a game of its own and saves
//! nothing but how far it got, so it cannot touch the world or the save slots.
const std = @import("std");
const modes = @import("modes.zig");
const v = @import("vec.zig");
const tutorial = @import("tutorial.zig");
const seat = @import("seat.zig");
const game_mod = @import("game.zig");
const Game = game_mod.Game;

/// The step by name, so that the steps may be reordered. `left` is whether the player went to their own yard.
const Progress = struct { at: []const u8 = tutorial.steps[0].name, done: bool = false, left: bool = false };

pub const Session = struct {
    world: *Game,
    /// Kept after leaving, so that it goes on where it was.
    lesson: ?*Game = null,
    learning: bool = false,
    progress: Progress = .{},
    /// The first update goes to the TV: the player has not left it yet.
    fresh: bool = false,

    pub fn init(gpa: std.mem.Allocator, io: std.Io, options: game_mod.Options) !Session {
        var s: Session = .{ .world = try Game.init(gpa, io, options) };
        modes.Settings.load(s.world);
        if (options.save_dir != null) {
            s.progress = s.read();
            s.fresh = !s.progress.left;
        }
        return s;
    }

    pub fn deinit(s: *Session) void {
        s.world.autosaveNow();
        if (s.lesson) |lesson| lesson.deinit();
        s.world.deinit();
    }

    /// The game in play.
    pub fn game(s: *const Session) *Game {
        return if (s.learning) s.lesson.? else s.world;
    }

    pub fn update(s: *Session, in: game_mod.Input) !void {
        if (s.fresh) {
            s.fresh = false;
            try s.enter(in, false);
        }
        const g = s.game();
        try g.update(in);
        const request = g.request;
        g.request = .none;
        switch (request) {
            .none => {},
            .start => try s.enter(in, false),
            .restart => try s.enter(in, true),
            .leave => try s.leave(in),
        }
        if (s.lesson) |lesson| if (s.learning) {
            const l = lesson.lesson.?;
            const done = s.progress.done or l.finished();
            const at = l.current().name;
            if (!std.mem.eql(u8, at, s.progress.at) or done != s.progress.done or s.progress.left) {
                s.progress = .{ .at = at, .done = done };
                s.write();
            }
        };
    }

    fn enter(s: *Session, in: game_mod.Input, again: bool) !void {
        const from = s.game();
        const world = s.world;
        if (s.lesson) |lesson| if (again or lesson.lesson.?.finished()) {
            from.dropAll();
            // the hands may be in the lesson that goes
            var hands = from.hands;
            for (&hands) |*h| h.hold = null;
            world.hands = hands;
            lesson.deinit();
            s.lesson = null;
            s.learning = false;
            return s.make(in, world, 0);
        };
        if (s.lesson) |lesson| return s.go(in, from, lesson, true);
        try s.make(in, from, if (again or s.progress.done) 0 else tutorial.find(s.progress.at));
    }

    fn make(s: *Session, in: game_mod.Input, from: *Game, step: usize) !void {
        const made = try Game.init(s.world.gpa, s.world.io, .{ .starter = false, .frozen = true });
        errdefer made.deinit();
        made.lesson = try made.gpa.create(tutorial.Level);
        made.lesson.?.* = .{};
        try tutorial.begin(made, step);
        s.lesson = made;
        s.progress = .{ .at = made.lesson.?.current().name, .done = s.progress.done };
        s.write();
        try s.go(in, from, made, true);
    }

    fn leave(s: *Session, in: game_mod.Input) !void {
        if (!s.learning) return;
        s.progress.left = true;
        s.write();
        try s.go(in, s.lesson.?, s.world, false);
    }

    /// Hands the controllers over, so that a button still down is not pressed again.
    fn go(s: *Session, in: game_mod.Input, from: *Game, to: *Game, learning: bool) !void {
        from.dropAll();
        from.state.cancel();
        seat.leave(from);
        from.menu.open = false;
        from.browser.open = false;
        from.panels.grabs = .{ null, null };
        from.panels.pinch = null;
        for (&to.hands, from.hands) |*hand, old| {
            hand.now = old.now;
            hand.trigger_down = old.trigger_down;
            hand.grip_down = old.grip_down;
            hand.chord = old.chord;
        }
        if (!learning and !std.meta.eql(to.settings, from.settings)) {
            to.settings = from.settings;
            modes.Settings.save(to);
        }
        to.settings = from.settings;
        to.modes.front = from.modes.front;
        s.learning = learning;
        var same = in;
        same.dt = 0;
        try to.update(same);
    }

    fn path(s: *const Session, buffer: []u8) ?[]const u8 {
        const dir = s.world.save_dir orelse return null;
        return std.fmt.bufPrint(buffer, "{s}/tutorial.json", .{dir}) catch null;
    }

    /// Starts over when there is no file, or a damaged one.
    fn read(s: *const Session) Progress {
        var buffer: [1024]u8 = undefined;
        const bytes = std.Io.Dir.cwd().readFileAlloc(s.world.io, s.path(&buffer) orelse return .{}, s.world.gpa, .limited(1024)) catch return .{};
        defer s.world.gpa.free(bytes);
        const parsed = std.json.parseFromSlice(Progress, s.world.gpa, bytes, .{ .ignore_unknown_fields = true }) catch return .{};
        defer parsed.deinit();
        var out = parsed.value;
        // the text goes with the file
        out.at = tutorial.steps[tutorial.find(out.at)].name;
        return out;
    }

    fn write(s: *const Session) void {
        var buffer: [1024]u8 = undefined;
        const file = s.path(&buffer) orelse return;
        var text: [128]u8 = undefined;
        const bytes = std.fmt.bufPrint(&text, "{f}\n", .{std.json.fmt(s.progress, .{})}) catch return;
        const cwd = std.Io.Dir.cwd();
        cwd.createDirPath(s.world.io, s.world.save_dir.?) catch return;
        cwd.writeFile(s.world.io, .{ .sub_path = file, .data = bytes }) catch |err| s.game().say("Progress not saved: {t}", .{err});
    }
};
