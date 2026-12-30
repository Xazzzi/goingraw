//! What the game hands the renderer each frame. World space: metres, Y up, right-handed.
const math = @import("../math.zig");
pub const ui = @import("ui.zig");

pub const MeshId = enum(u32) { _ };

/// Built-in meshes. All fit in [-0.5, 0.5]^3 with the axis of round shapes along Y; size them with `model`.
pub const mesh = struct {
    pub const box: MeshId = @fromBackingInt(0);
    /// A box whose edges stay rounded by 2 cm at any scale.
    pub const beveled_box: MeshId = @fromBackingInt(1);
    pub const cylinder: MeshId = @fromBackingInt(2);
    pub const sphere: MeshId = @fromBackingInt(3);
    /// Radius 0.25, total height 1.
    pub const capsule: MeshId = @fromBackingInt(4);
    pub const cone: MeshId = @fromBackingInt(5);
    /// Ring radius 0.375, tube radius 0.125.
    pub const torus: MeshId = @fromBackingInt(6);
    /// Tyre with tread, inner radius 0.3; scale by (diameter, width, diameter).
    pub const wheel: MeshId = @fromBackingInt(7);
    /// Spoked rim that fits inside `wheel` at the same scale.
    pub const rim: MeshId = @fromBackingInt(8);
    /// 20 teeth, outer diameter 1.
    pub const gear: MeshId = @fromBackingInt(9);
    /// Coil spring of 6 turns, outer diameter 1, length 1.
    pub const spring: MeshId = @fromBackingInt(10);
    /// Hollow pipe section, outer diameter 1, inner 0.8.
    pub const tube: MeshId = @fromBackingInt(11);
    /// Flat square in XZ facing up.
    pub const plane: MeshId = @fromBackingInt(12);
    /// Triangle in XY with its apex up, extruded along Z.
    pub const prism: MeshId = @fromBackingInt(13);
    /// The end of a hip roof: a unit base with the apex above the middle of its -Z edge.
    pub const hip_end: MeshId = @fromBackingInt(14);
    /// The land's own, see land.zig: a unit square of 32 quads with a skirt, and stones.
    pub const land_patch: MeshId = @fromBackingInt(15);
    pub const rock: MeshId = @fromBackingInt(16);
    /// Mountains far off all round, in metres.
    pub const horizon: MeshId = @fromBackingInt(17);
    /// Coarse ones, drawn for those that are small in view.
    pub const beveled_box_far: MeshId = @fromBackingInt(18);
    pub const cylinder_far: MeshId = @fromBackingInt(19);
    pub const sphere_far: MeshId = @fromBackingInt(20);
    pub const capsule_far: MeshId = @fromBackingInt(21);
    pub const torus_far: MeshId = @fromBackingInt(22);
    pub const count = 23;
};

/// Values for `Material.pattern`.
pub const pattern = struct {
    pub const plain: f32 = 0;
    pub const wood: f32 = 1;
    pub const brushed_metal: f32 = 2;
    pub const rubber: f32 = 3;
    pub const concrete: f32 = 4;
    pub const brick: f32 = 5;
    /// Set color[3] below 1 to see through it.
    pub const glass: f32 = 6;
    pub const ground: f32 = 7;
    pub const tiles: f32 = 8;
    pub const planks: f32 = 9;
    /// The land's materials, blended by place, slope and height.
    pub const terrain: f32 = 10;
    pub const mountain: f32 = 11;
};

pub const Vertex = extern struct { position: [3]f32, normal: [3]f32, uv: [2]f32 = .{ 0, 0 } };

pub const Material = extern struct {
    /// Linear RGB and opacity.
    color: [4]f32 = .{ 0.8, 0.8, 0.8, 1 },
    metallic: f32 = 0,
    roughness: f32 = 0.6,
    /// Light given off, in multiples of `color`.
    emissive: f32 = 0,
    /// Procedural surface pattern chosen in the shader, 0 is plain.
    pattern: f32 = 0,
};

pub const Instance = extern struct {
    model: math.Mat4,
    material: Material,
    /// Where its paint block starts in `Scene.paint`; 0 is none.
    paint: u32 = 0,
    /// Tells parts apart, so that one always wins where their faces coincide; 0 is none.
    part: u32 = 0,
    unused: [2]u32 = @splat(0),
};

/// `panel` and `pointer` are UI: hidden by nothing in the world, drawn under and over the boards.
/// `placed` belongs to a panel in the world, so it is hidden as the world is.
/// `hand` is in the world but casts no shadow.
pub const Layer = enum { world, hand, placed, panel, pointer };

pub const Draw = struct { mesh: MeshId, instance: Instance, layer: Layer = .world };

/// A mesh the game made itself, in metres in the part's frame. Equal keys mean equal geometry.
/// When `dynamic` is true, vertices are updated in place every frame without growing the shape cache.
pub const Shape = struct { key: u64, vertices: []const Vertex, indices: []const u32, dynamic: bool = false };

const custom_bit: u32 = 1 << 31;

/// The mesh of the scene's `index`th shape.
pub fn custom(index: usize) MeshId {
    return @fromBackingInt(custom_bit | @as(u32, @intCast(index)));
}
pub fn customIndex(id: MeshId) ?u32 {
    const raw = @backingInt(id);
    return if (raw & custom_bit != 0) raw ^ custom_bit else null;
}

pub const max_lights = 8;

/// The cells of the faked global light, see game/light.zig.
pub const grid = struct {
    pub const cell = 0.25;
    pub const nx = 128;
    pub const ny = 48;
    pub const nz = 128;
    pub const cells = nx * ny * nz;
};

/// Texels run along x, then y, then z, from the corner at `origin`; a new `version` means new texels.
pub const LightGrid = struct {
    origin: [3]f32,
    version: u32,
    /// How many lamp channels are filled.
    lamp_count: u32,
    /// Sky seen and whether the cell is free.
    sky: *const [grid.cells * 2]u8,
    /// Whether each of eight lamps reaches the cell, four to a texel.
    lamps: [2]*const [grid.cells * 4]u8,
};

/// A lamp that lights what is near it.
pub const Light = extern struct {
    position: [3]f32 = .{ 0, 0, 0 },
    /// Where its light ends; 0 is no light.
    radius: f32 = 0,
    color: [3]f32 = .{ 0, 0, 0 },
    /// 1 + its channel of the light grid, 0 for no shadow.
    shadow: f32 = 0,
};

pub const Scene = struct {
    draws: []const Draw = &.{},
    shapes: []const Shape = &.{},
    /// Sprayed paint and decals: colours, then a block per painted part, see game/paint.zig.
    paint: []const u32 = &.{},
    boards: []const ui.Board = &.{},
    /// What the boards show.
    items: []const ui.Item = &.{},
    /// Those past max_lights are dropped.
    lights: []const Light = &.{},
    /// Null leaves everything open to the sky.
    light_grid: ?LightGrid = null,
    /// Of the day, 0 to 24: sets the sun, the sky and the light, see daylight.zig.
    hour: f32 = 7.4,
    /// Where shadows matter most, usually the player.
    focus: [3]f32 = .{ 0, 0, 0 },
    time: f32 = 0,
    /// Where the views are, to draw what is small from there with less detail; null draws all in full.
    eye: ?[3]f32 = null,
    /// Which way the player looks, to leave out small plants behind; zero draws them all round.
    look: [3]f32 = .{ 0, 0, 0 },
    /// Rectangles on the plan (min x, min z, max x, max z) where no grass grows: under floors.
    bare: []const [4]f32 = &.{},
    /// The player rig: the view pose given to the renderer is in stage space.
    world_from_stage: math.Mat4 = math.identity,
    /// The renderer's own land, see terrain.zig.
    ground: bool = true,
    exposure: f32 = 1,
};

pub const Msaa = enum(u8) { off = 1, x2 = 2, x4 = 4 };

pub const Effects = struct {
    msaa: Msaa = .x4,
    shadows: bool = true,
    ssao: bool = true,
    bloom: bool = true,
    vignette: bool = true,
};
