// Declarations for native/gr.h, native/xr.h, native/window.h and native/mirror.h
pub const Context = opaque {};
pub const Window = opaque {};
pub const Target = opaque {};
pub const Xr = opaque {};
pub const Mirror = opaque {};

pub const Pose = extern struct {
    orientation: [4]f32 = .{ 0, 0, 0, 1 },
    position: [3]f32 = .{ 0, 0, 0 },
};

pub const View = extern struct {
    pose: Pose = .{},
    /// Angles: left, right, up, down.
    fov: [4]f32,
};

pub const Hand = extern struct {
    tracked: c_int = 0,
    predicted: c_int = 1,
    grip: Pose = .{},
    aim: Pose = .{},
    trigger: f32 = 0,
    /// Right and up, -1 to 1.
    stick: [2]f32 = .{ 0, 0 },
    squeeze: f32 = 0,
    primary: c_int = 0,
    secondary: c_int = 0,
    stick_click: c_int = 0,
};

pub const XrFrame = extern struct {
    should_render: c_int,
    stage: c_int,
    time: i64,
    period: i64,
    views: [2]View,
    hands: [2]Hand,
    head: Pose,
};

pub const XrState = enum(c_int) { failed, exit, idle, running };

pub extern fn gr_window_create(title: [*:0]const u8, width: u32, height: u32) ?*Window;
pub extern fn gr_window_poll(window: *Window) c_int;
pub extern fn gr_window_destroy(window: *Window) void;

pub extern fn gr_mirror_create() *Mirror;
pub extern fn gr_mirror_run(mirror: *Mirror) void;
pub extern fn gr_mirror_destroy(mirror: *Mirror) void;
pub extern fn gr_mirror_stop(mirror: *Mirror) void;
pub extern fn gr_mirror_show(mirror: *Mirror, on: c_int) void;
pub extern fn gr_mirror_shown(mirror: *const Mirror) c_int;
pub extern fn gr_mirror_frame(mirror: *Mirror, ctx: *Context, eye: *Target, time: i64) void;
pub extern fn gr_mirror_release(mirror: *Mirror) void;

pub extern fn gr_create(window: ?*Window) ?*Context;
pub extern fn gr_destroy(ctx: *Context) void;
pub extern fn gr_driver_name(ctx: *const Context) [*:0]const u8;
pub extern fn gr_device_name(ctx: *const Context) [*:0]const u8;
pub extern fn gr_error_count(ctx: *const Context) c_int;

pub extern fn gr_target_create(ctx: *Context, width: u32, height: u32) ?*Target;
pub extern fn gr_target_destroy(target: *Target) void;
pub extern fn gr_acquire(ctx: *Context) ?*Target;
pub extern fn gr_present(ctx: *Context) c_int;
pub extern fn gr_target_size(target: *const Target, width: *u32, height: *u32) void;

pub const Scene3d = opaque {};
pub const Shader = extern struct { code: [*]const u8, size: usize };
pub const Batch = extern struct { mesh: u32, first: u32, count: u32 };
pub const BoardDraw = extern struct { model: [4][4]f32, size: [2]f32, first: u32, count: u32, depth: u32 };
/// A shape of a board, see shaders/board.frag.
pub const Quad = extern struct { rect: [4]f32, uv: [4]f32 = .{ 0, 0, 0, 0 }, color: [4]f32, params: [4]f32 };

pub const Frame = extern struct {
    instances: *const anyopaque,
    instance_count: u32,
    batches: [*]const Batch,
    /// Batches before this cast shadows, before `opaque_batches` are solid, the rest blend.
    shadow_batches: u32,
    opaque_batches: u32,
    batch_count: u32,
    /// Where the UI's batches start: those under the boards, then those over them.
    placed_batch: u32,
    panel_batch: u32,
    pointer_batch: u32,
    boards: [*]const BoardDraw,
    board_count: u32,
    quads: [*]const Quad,
    quad_count: u32,
    shadows: c_int,
    sun: [3]f32,
    moon: [3]f32,
    hour: f32,
    focus: [3]f32,
    time: f32,
    exposure: f32,
    lights: [8][8]f32,
    paint: [*]const u32,
    paint_count: u32,
    grid: [4]f32,
    grid_version: u32,
    grid_texels: [3][*]const u8,
    /// Further batches that only cast into the near shadow map.
    casters: [*]const Batch,
    caster_count: u32,
};

pub const ViewConstants = extern struct {
    view_proj: [4][4]f32,
    world_from_view: [4][4]f32,
    view_from_world: [4][4]f32,
    tangents: [4]f32,
};

pub extern fn gr_scene_create(ctx: *Context, shaders: [*]const Shader, count: u32) ?*Scene3d;
pub extern fn gr_scene_destroy(scene: *Scene3d) void;
pub extern fn gr_scene_add_mesh(scene: *Scene3d, vertices: *const anyopaque, vertex_count: u32, indices: [*]const u32, index_count: u32, flags: u32) c_int;
pub extern fn gr_scene_update_vertices(scene: *Scene3d, mesh: u32, vertices: *const anyopaque, vertex_count: u32) c_int;
pub extern fn gr_scene_set_foliage(scene: *Scene3d, layer: u32, color: [*]const u8, detail: [*]const u8) c_int;
pub extern fn gr_scene_set_land(scene: *Scene3d, samples: *const anyopaque, count: u32) c_int;
pub extern fn gr_scene_static_casters(scene: *Scene3d, instances: *const anyopaque, instance_count: u32, batches: [*]const Batch, batch_count: u32) c_int;
pub extern fn gr_scene_truncate(scene: *Scene3d, mesh_count: u32) void;
pub extern fn gr_scene_prepare(scene: *Scene3d, frame: *const Frame) c_int;
pub extern fn gr_scene_draw(scene: *Scene3d, target: *Target, view: *const ViewConstants, ssao: c_int, bloom: c_int, vignette: c_int, msaa: c_int) c_int;
pub extern fn gr_scene_render(scene: *Scene3d, frame: *const Frame, targets: [*]const *Target, views: [*]const ViewConstants, view_count: u32, ssao: c_int, bloom: c_int, vignette: c_int, msaa: c_int) c_int;
pub extern fn gr_scene_gpu_time(scene: *Scene3d, shadow_ms: *f32, views_ms: *f32, part_ms: *[6]f32) void;

/// Advance widths in ems of ASCII 32 to 126, regular then bold.
pub extern fn gr_font_advances(out: *[2][95]f32) void;

pub extern fn gr_wait_idle(ctx: *Context) void;
pub extern fn gr_read(ctx: *Context, target: *Target, out: [*]u8) c_int;

pub extern fn gr_xr_create(predict_hands: c_int, verbose: c_int, config: ?[*:0]const u8) ?*Xr;
pub extern fn gr_xr_destroy(xr: *Xr) void;
pub extern fn gr_xr_context(xr: *Xr) *Context;
pub extern fn gr_xr_runtime_name(xr: *const Xr) [*:0]const u8;
pub extern fn gr_xr_live_settings(xr: *const Xr) ?[*:0]const u8;
pub extern fn gr_xr_set_prediction(xr: *Xr, on: c_int) void;
pub extern fn gr_xr_poll(xr: *Xr) XrState;
pub extern fn gr_xr_request_exit(xr: *Xr) c_int;
pub extern fn gr_xr_begin_frame(xr: *Xr, frame: *XrFrame) c_int;
pub extern fn gr_xr_acquire(xr: *Xr, eye: u32) ?*Target;
pub extern fn gr_xr_release(xr: *Xr, eye: u32) c_int;
pub extern fn gr_xr_end_frame(xr: *Xr) c_int;
