//! Turns a scene into instance batches and per-view constants for native/gr_scene.cpp.
const std = @import("std");
const gr = @import("../gr.zig");
const atlas = @import("font_atlas");
const math = @import("../math.zig");
const meshes = @import("meshes.zig");
const terrain = @import("../terrain.zig");
const daylight = @import("../daylight.zig");
pub const land = @import("land.zig");
const Land = land.Land;
const trees = @import("trees.zig");
const meadow = @import("meadow.zig");
const foliage = @import("foliage.zig");
const gltf = @import("gltf.zig");
pub const toolmesh = @import("toolmesh.zig");
pub const scene_types = @import("scene.zig");

pub const Scene = scene_types.Scene;
pub const ui = scene_types.ui;
pub const Effects = scene_types.Effects;
pub const MeshId = scene_types.MeshId;
pub const Vertex = scene_types.Vertex;
pub const Instance = scene_types.Instance;
const mesh = scene_types.mesh;

const max_instances = 32768;
/// The sizes of the native mesh buffers.
const max_vertices = 1 << 20;
const max_indices = 1 << 22;
const max_boards = scene_types.ui.max_boards;
const max_quads = 16384;
const max_paint = 1 << 19;

/// The shader reads such a mesh's colour, relief and gloss from textures.
const textured: u32 = 4;
/// Cut-out cards, a meadow's patch and a tree's wood, see native/gr_scene.cpp.
const leaves: u32 = 8;
const grassy: u32 = 16;
const bark: u32 = 32;
const Source = struct { json: []const u8, bin: []const u8 };
/// In the order of the first pieces of toolmesh and of the texture layers in native/gr_scene.cpp.
const tool_files = [_]Source{
    .{ .json = @embedFile("drill.gltf"), .bin = @embedFile("drill.bin") },
    .{ .json = @embedFile("wrench.gltf"), .bin = @embedFile("wrench.bin") },
    .{ .json = @embedFile("crowbar.gltf"), .bin = @embedFile("crowbar.bin") },
    .{ .json = @embedFile("can.gltf"), .bin = @embedFile("can.bin") },
};

const shader_names = [_][]const u8{
    "scene.vert",     "scene.frag",      "shadow.vert",      "sky.frag",       "board.vert",
    "board.frag",     "fullscreen.vert", "ssao.frag",        "ssao_blur.frag", "bloom_down.frag",
    "bloom_up.frag",  "composite.frag",  "tree.vert",        "leaf.frag",      "leaf_shadow.frag",
    "bark.frag",      "meadow.vert",     "meadow.frag",      "prefilter.comp", "brdf.comp",
    "sky.comp",       "clouds.comp",
};

const shaders: [shader_names.len]gr.Shader = blk: {
    var out: [shader_names.len]gr.Shader = undefined;
    for (shader_names, &out) |name, *shader| {
        const code align(4) = @embedFile(name ++ ".spv").*;
        const stored = struct {
            const bytes align(4) = code;
        };
        shader.* = .{ .code = &stored.bytes, .size = stored.bytes.len };
    }
    break :blk out;
};

/// GPU milliseconds of the last finished frame: the shadow map and all views together.
pub const GpuTime = struct {
    shadow_ms: f32 = 0,
    views_ms: f32 = 0,
    /// Sky and far shadows, near shadow, world, SSAO, bloom, composite; views summed.
    parts: [6]f32 = @splat(0),

    pub fn total(self: GpuTime) f32 {
        return self.shadow_ms + self.views_ms;
    }
};

pub const Renderer = struct {
    gpa: std.mem.Allocator,
    native: *gr.Scene3d,
    effects: Effects = .{},
    builder: meshes.Builder,
    mesh_count: u32 = 0,
    /// Meshes that stay; those after are shapes, dropped all at once when the buffers are full.
    kept: struct { meshes: u32 = 0, vertices: usize = 0, indices: usize = 0 } = .{},
    vertex_count: usize = 0,
    index_count: usize = 0,
    cached: std.AutoHashMapUnmanaged(u64, u32) = .empty,
    /// The mesh of each of the scene's shapes.
    resolved: std.ArrayList(u32) = .empty,
    land: Land,
    instances: []Instance,
    batches: std.ArrayList(gr.Batch) = .empty,
    counts: std.ArrayList(u32) = .empty,
    draw_meshes: std.ArrayList(u32) = .empty,
    /// What only casts into the near shadow map.
    shade: std.ArrayList(gr.Batch) = .empty,
    transparent: std.ArrayList(Transparent) = .empty,
    boards: [max_boards]gr.BoardDraw = undefined,
    board_count: u32 = 0,
    quads: []gr.Quad,
    advances: [2][95]f32 = undefined,
    frame: gr.Frame = undefined,

    const Transparent = struct { distance: f32, draw: u32 };

    pub fn init(gpa: std.mem.Allocator, ctx: *gr.Context) !Renderer {
        const instances = try gpa.alloc(Instance, max_instances);
        errdefer gpa.free(instances);
        const quads = try gpa.alloc(gr.Quad, max_quads);
        errdefer gpa.free(quads);
        const native = gr.gr_scene_create(ctx, &shaders, shaders.len) orelse return error.RendererFailed;
        errdefer gr.gr_scene_destroy(native);
        var self: Renderer = .{ .gpa = gpa, .native = native, .builder = .{ .gpa = gpa }, .land = .{ .gpa = gpa }, .instances = instances, .quads = quads };
        gr.gr_font_advances(&self.advances);
        errdefer self.builder.deinit();
        for (0..mesh.count) |id| {
            self.builder.clear();
            const flags = try self.builder.build(@intCast(id));
            _ = try self.upload(self.builder.vertices.items, self.builder.indices.items, flags);
        }
        try self.addTools();
        try self.addPlants();
        self.keep();
        if (gr.gr_scene_set_land(native, terrain.table().ptr, terrain.samples * terrain.samples) == 0) return error.RendererFailed;
        try self.setScenery();
        return self;
    }

    /// Hands over all that stands still and casts shadows, for the shadow maps of the whole land.
    fn setScenery(self: *Renderer) !void {
        var draws: std.ArrayList(scene_types.Draw) = .empty;
        defer draws.deinit(self.gpa);
        try self.land.statics(&draws);
        var used: u32 = 0;
        self.batches.clearRetainingCapacity();
        for (0..self.mesh_count) |id| {
            const first = used;
            for (draws.items) |item| {
                if (@backingInt(item.mesh) != id or used == max_instances) continue;
                self.instances[used] = item.instance;
                used += 1;
            }
            if (used > first) try self.batches.append(self.gpa, .{ .mesh = @intCast(id), .first = first, .count = used - first });
        }
        if (gr.gr_scene_static_casters(self.native, self.instances.ptr, used, self.batches.items.ptr, @intCast(self.batches.items.len)) == 0)
            return error.RendererFailed;
    }

    /// Uploads the trees and the meadow in the order of the land's slots, and the plants' atlas.
    fn addPlants(self: *Renderer) !void {
        self.land.plants = self.mesh_count;
        const atlas_maps = try foliage.bake(self.gpa);
        defer atlas_maps.deinit(self.gpa);
        const covered = covers(atlas_maps);
        for (std.enums.values(trees.Species)) |species| {
            for (0..trees.variants) |variant| {
                for (std.enums.values(trees.Lod)) |lod| {
                    const tree = try trees.build(self.gpa, species, @intCast(variant), lod);
                    defer tree.deinit(self.gpa);
                    trim(tree.leaves.vertices, &covered);
                    _ = try self.upload(tree.wood.vertices, tree.wood.indices, bark);
                    _ = try self.upload(tree.leaves.vertices, tree.leaves.indices, leaves);
                }
            }
        }
        for (std.enums.values(meadow.Level)) |level| {
            const patch = try meadow.build(self.gpa, level);
            defer patch.deinit(self.gpa);
            _ = try self.upload(patch.solid.vertices, patch.solid.indices, grassy);
            _ = try self.upload(patch.cards.vertices, patch.cards.indices, grassy | leaves);
        }
        for (std.enums.values(foliage.Layer)) |layer| {
            const chain = try foliage.mips(self.gpa, atlas_maps, layer);
            defer chain.deinit(self.gpa);
            if (gr.gr_scene_set_foliage(self.native, @backingInt(layer), chain.color.ptr, chain.detail.ptr) == 0)
                return error.RendererFailed;
        }
    }

    /// Of each atlas layer, the range of u that has any cover.
    fn covers(maps: foliage.Atlas) [foliage.layer_count][2]f32 {
        var out: [foliage.layer_count][2]f32 = undefined;
        for (&out, 0..) |*range, layer| {
            var low: usize = foliage.size - 1;
            var high: usize = 0;
            for (0..foliage.size) |y| {
                for (0..foliage.size) |x| {
                    if (maps.color[((layer * foliage.size + y) * foliage.size + x) * 4 + 3] < 64) continue;
                    low = @min(low, x);
                    high = @max(high, x);
                }
            }
            range.* = .{ @as(f32, @floatFromInt(low)) / foliage.size, @as(f32, @floatFromInt(high + 1)) / foliage.size };
        }
        return out;
    }

    /// Narrows each card to what its layer covers: empty texels cost as much as full ones.
    fn trim(vertices: []Vertex, covered: *const [foliage.layer_count][2]f32) void {
        var i: usize = 0;
        while (i + 1 < vertices.len) : (i += 2) {
            const a = vertices[i];
            const b = vertices[i + 1];
            const layer = @floor(a.uv[0]);
            const from = a.uv[0] - layer;
            const span = b.uv[0] - a.uv[0];
            for (vertices[i..][0..2], covered[@intFromFloat(layer)]) |*v, u| {
                const t = std.math.clamp((u - from) / span, 0, 1);
                for (&v.position, a.position, b.position) |*p, x, y| p.* = x + (y - x) * t;
                v.uv[0] = layer + from + span * t;
            }
        }
    }

    /// Uploads the tools in the order of toolmesh.Piece, after the built-in meshes.
    fn addTools(self: *Renderer) !void {
        var builder: toolmesh.Builder = .{ .gpa = self.gpa };
        defer builder.deinit();
        for (std.enums.values(toolmesh.Piece)) |piece| {
            const n = @backingInt(piece);
            if (n < tool_files.len) {
                const model = try gltf.load(self.gpa, tool_files[n].json, tool_files[n].bin, toolmesh.fits[n].mesh);
                defer model.deinit(self.gpa);
                toolmesh.place(toolmesh.fits[n], model.vertices);
                _ = try self.upload(model.vertices, model.indices, textured);
            } else {
                try builder.build(piece);
                _ = try self.upload(builder.vertices.items, builder.indices.items, 0);
            }
        }
    }

    pub fn deinit(self: *Renderer) void {
        gr.gr_scene_destroy(self.native);
        self.builder.deinit();
        self.land.deinit();
        self.batches.deinit(self.gpa);
        self.cached.deinit(self.gpa);
        self.resolved.deinit(self.gpa);
        self.counts.deinit(self.gpa);
        self.draw_meshes.deinit(self.gpa);
        self.shade.deinit(self.gpa);
        self.transparent.deinit(self.gpa);
        self.gpa.free(self.instances);
        self.gpa.free(self.quads);
    }

    /// Indices count from the mesh's first vertex. Not between prepare and the frame's last draw.
    pub fn addMesh(self: *Renderer, vertices: []const Vertex, indices: []const u32) !MeshId {
        self.dropShapes();
        const id = try self.upload(vertices, indices, 0);
        self.keep();
        return id;
    }

    fn keep(self: *Renderer) void {
        self.kept = .{ .meshes = self.mesh_count, .vertices = self.vertex_count, .indices = self.index_count };
    }

    fn dropShapes(self: *Renderer) void {
        gr.gr_scene_truncate(self.native, self.kept.meshes);
        self.mesh_count = self.kept.meshes;
        self.vertex_count = self.kept.vertices;
        self.index_count = self.kept.indices;
        self.cached.clearRetainingCapacity();
    }

    /// Uploads the shapes not yet on the GPU. One that cannot fit is not drawn.
    fn resolve(self: *Renderer, shapes: []const scene_types.Shape) !void {
        var vertices: usize = 0;
        var indices: usize = 0;
        var reused: usize = 0;
        for (shapes) |s| {
            if (self.cached.contains(s.key)) {
                reused += 1;
                continue;
            }
            vertices += s.vertices.len;
            indices += s.indices.len;
        }
        // dropping helps only if some cached shape is no longer drawn
        const full = self.vertex_count + vertices > max_vertices or self.index_count + indices > max_indices;
        if (full and self.cached.count() > reused) self.dropShapes();
        try self.resolved.resize(self.gpa, shapes.len);
        for (shapes, self.resolved.items) |s, *out| {
            if (self.cached.get(s.key)) |id| {
                if (s.dynamic and gr.gr_scene_update_vertices(self.native, id, s.vertices.ptr, @intCast(s.vertices.len)) == 0)
                    return error.MeshUpdateFailed;
                out.* = id;
            } else {
                out.* = id: {
                    if (self.vertex_count + s.vertices.len > max_vertices or self.index_count + s.indices.len > max_indices) break :id std.math.maxInt(u32);
                    const made = @backingInt(try self.upload(s.vertices, s.indices, 0));
                    try self.cached.put(self.gpa, s.key, made);
                    break :id made;
                };
            }
        }
    }

    fn meshOf(self: *const Renderer, id: MeshId) u32 {
        const index = scene_types.customIndex(id) orelse return @backingInt(id);
        return if (index < self.resolved.items.len) self.resolved.items[index] else std.math.maxInt(u32);
    }

    /// The mesh to draw: a coarse one where the whole covers under some 35 pixels.
    fn levelOf(self: *const Renderer, item: scene_types.Draw, eye: ?[3]f32) u32 {
        const id = self.meshOf(item.mesh);
        const from = eye orelse return id;
        const far: MeshId = switch (item.mesh) {
            mesh.beveled_box => mesh.beveled_box_far,
            mesh.cylinder => mesh.cylinder_far,
            mesh.sphere => mesh.sphere_far,
            mesh.capsule => mesh.capsule_far,
            mesh.torus => mesh.torus_far,
            else => return id,
        };
        const model = item.instance.model;
        var size: f32 = 0;
        for (model[0..3]) |axis| size = @max(size, axis[0] * axis[0] + axis[1] * axis[1] + axis[2] * axis[2]);
        var distance: f32 = 0;
        for (model[3][0..3], from) |a, b| distance += (a - b) * (a - b);
        return if (size < distance * 0.048 * 0.048) @backingInt(far) else id;
    }

    fn upload(self: *Renderer, vertices: []const Vertex, indices: []const u32, flags: u32) !MeshId {
        for (indices) |index| if (index >= vertices.len) return error.BadIndex;
        // plants' normals are soft, or offsets; both sides of their cards are drawn
        const skip_canonical = (flags & (meshes.rounded | meshes.draped | leaves | grassy)) != 0;
        var fixed: ?[]u32 = null;
        defer if (fixed) |buf| self.gpa.free(buf);
        if (!skip_canonical and indices.len >= 3) {
            var i: usize = 0;
            while (i + 2 < indices.len) : (i += 3) {
                const a = vertices[indices[i]];
                const b = vertices[indices[i + 1]];
                const c = vertices[indices[i + 2]];
                const e1 = [3]f32{ b.position[0] - a.position[0], b.position[1] - a.position[1], b.position[2] - a.position[2] };
                const e2 = [3]f32{ c.position[0] - a.position[0], c.position[1] - a.position[1], c.position[2] - a.position[2] };
                const cx = e1[1] * e2[2] - e1[2] * e2[1];
                const cy = e1[2] * e2[0] - e1[0] * e2[2];
                const cz = e1[0] * e2[1] - e1[1] * e2[0];
                const nx = a.normal[0] + b.normal[0] + c.normal[0];
                const ny = a.normal[1] + b.normal[1] + c.normal[1];
                const nz = a.normal[2] + b.normal[2] + c.normal[2];
                if (cx * nx + cy * ny + cz * nz < -1e-6) {
                    if (fixed == null) fixed = try self.gpa.dupe(u32, indices);
                    std.mem.swap(u32, &fixed.?[i + 1], &fixed.?[i + 2]);
                }
            }
        }
        const upload_indices = if (fixed) |buf| buf.ptr else indices.ptr;
        if (gr.gr_scene_add_mesh(self.native, vertices.ptr, @intCast(vertices.len), upload_indices, @intCast(indices.len), flags) == 0)
            return error.MeshFailed;
        self.vertex_count += vertices.len;
        self.index_count += indices.len;
        defer self.mesh_count += 1;
        return @fromBackingInt(self.mesh_count);
    }

    fn buildFrame(self: *Renderer, scene: *const Scene) !void {
        try self.resolve(scene.shapes);
        try self.batch(scene);
        self.layoutBoards(scene);
        self.environment(scene);
        self.frame.paint = scene.paint.ptr;
        self.frame.paint_count = @intCast(if (scene.paint.len <= max_paint) scene.paint.len else 0);
    }

    fn viewConstants(view: gr.View, scene: *const Scene) gr.ViewConstants {
        const world_from_view = math.mul(scene.world_from_stage, math.fromPose(view.pose));
        const view_from_world = math.invertRigid(world_from_view);
        const projection = math.projection(view.fov);
        return .{
            .view_proj = math.mul(projection, view_from_world),
            .world_from_view = world_from_view,
            .view_from_world = view_from_world,
            .tangents = .{ @tan(view.fov[0]), @tan(view.fov[1]), @tan(view.fov[2]), @tan(view.fov[3]) },
        };
    }

    /// Once per frame, before its views: batches the scene and renders the shadow map.
    /// Draws past 32768 instances, boards past 32 and unknown meshes are dropped.
    pub fn prepare(self: *Renderer, scene: *const Scene) !void {
        try self.buildFrame(scene);
        if (gr.gr_scene_prepare(self.native, &self.frame) == 0) return error.DrawFailed;
    }

    /// The scene must be the one given to prepare.
    pub fn draw(self: *Renderer, target: *gr.Target, view: gr.View, scene: *const Scene) !void {
        const constants = viewConstants(view, scene);
        const effects = self.effects;
        if (gr.gr_scene_draw(self.native, target, &constants, @intFromBool(effects.ssao), @intFromBool(effects.bloom), @intFromBool(effects.vignette), @intFromEnum(effects.msaa)) == 0)
            return error.DrawFailed;
    }

    /// Single-submission stereo: prepares buffers, renders shadow map and both eyes into per-eye Screens in one vkQueueSubmit.
    pub fn renderStereo(self: *Renderer, scene: *const Scene, targets: [2]*gr.Target, views: [2]gr.View) !void {
        try self.buildFrame(scene);
        const constants = [2]gr.ViewConstants{
            viewConstants(views[0], scene),
            viewConstants(views[1], scene),
        };
        const effects = self.effects;
        if (gr.gr_scene_render(self.native, &self.frame, &targets, &constants, 2, @intFromBool(effects.ssao), @intFromBool(effects.bloom), @intFromBool(effects.vignette), @intFromEnum(effects.msaa)) == 0)
            return error.DrawFailed;
    }

    pub fn gpuTime(self: *Renderer) GpuTime {
        var out: GpuTime = .{};
        gr.gr_scene_gpu_time(self.native, &out.shadow_ms, &out.views_ms, &out.parts);
        return out;
    }

    /// Counting sort of the opaque draws by mesh, then the transparent ones back to front.
    fn batch(self: *Renderer, scene: *const Scene) !void {
        try self.counts.resize(self.gpa, self.mesh_count);
        @memset(self.counts.items, 0);
        self.transparent.clearRetainingCapacity();
        self.batches.clearRetainingCapacity();

        try self.land.update(scene);
        // the land's casters are sorted and shadowed with the game's draws
        const groups = [_][]const scene_types.Draw{ scene.draws, self.land.casters.items };
        const total_draws = scene.draws.len + self.land.casters.items.len;
        try self.draw_meshes.resize(self.gpa, total_draws);
        const sort_from = scene.eye orelse scene.focus;
        var used: u32 = 0;
        var flat_idx: usize = 0;
        for (groups, 0..) |group, g_idx| for (group, 0..) |item, i| {
            const id = self.levelOf(item, scene.eye);
            self.draw_meshes.items[flat_idx] = id;
            flat_idx += 1;
            if (id >= self.mesh_count or used == max_instances) continue;
            used += 1;
            if (item.layer != .world) continue;
            if (item.instance.material.color[3] < 1) {
                if (g_idx == 0) {
                    const p = item.instance.model[3];
                    var distance: f32 = 0;
                    for (p[0..3], sort_from) |a, b| distance += (a - b) * (a - b);
                    try self.transparent.append(self.gpa, .{ .distance = distance, .draw = @intCast(i) });
                }
            } else self.counts.items[id] += 1;
        };

        var first: u32 = 0;
        for (self.counts.items, 0..) |*count, id| {
            const size = count.*;
            count.* = first;
            if (size != 0) try self.batches.append(self.gpa, .{ .mesh = @intCast(id), .first = first, .count = size });
            first += size;
        }
        var taken: u32 = 0;
        flat_idx = 0;
        for (groups) |group| for (group) |item| {
            const id = self.draw_meshes.items[flat_idx];
            flat_idx += 1;
            if (id >= self.mesh_count or taken == max_instances) continue;
            taken += 1;
            if (item.layer != .world or item.instance.material.color[3] < 1) continue;
            self.instances[self.counts.items[id]] = item.instance;
            self.counts.items[id] += 1;
        };

        const opaque_batches: u32 = @intCast(self.batches.items.len);
        // the rest of the land casts none; the ground first hides what is behind a hill
        for (land.order) |slot| {
            const list = self.land.lists[slot].items;
            const count: u32 = @intCast(@min(list.len, max_instances - used));
            if (count == 0) continue;
            @memcpy(self.instances[first..][0..count], list[0..count]);
            try self.batches.append(self.gpa, .{ .mesh = @backingInt(self.land.meshOf(slot)), .first = first, .count = count });
            first += count;
            used += count;
        }
        for (scene.draws) |item| {
            if (item.layer != .hand or first == max_instances or self.levelOf(item, scene.eye) >= self.mesh_count) continue;
            self.instances[first] = item.instance;
            try self.batches.append(self.gpa, .{ .mesh = self.meshOf(item.mesh), .first = first, .count = 1 });
            first += 1;
        }
        const solid_batches: u32 = @intCast(self.batches.items.len);
        std.sort.pdq(Transparent, self.transparent.items, {}, farther);
        for (self.transparent.items) |item| {
            const source = scene.draws[item.draw];
            self.instances[first] = source.instance;
            try self.batches.append(self.gpa, .{ .mesh = self.meshOf(source.mesh), .first = first, .count = 1 });
            first += 1;
        }
        var starts: [3]u32 = undefined;
        for ([_]scene_types.Layer{ .placed, .panel, .pointer }, &starts) |layer, *start| {
            start.* = @intCast(self.batches.items.len);
            for (scene.draws) |item| {
                if (item.layer != layer or first == used or self.levelOf(item, scene.eye) >= self.mesh_count) continue;
                self.instances[first] = item.instance;
                try self.batches.append(self.gpa, .{ .mesh = self.meshOf(item.mesh), .first = first, .count = 1 });
                first += 1;
            }
        }

        self.shade.clearRetainingCapacity();
        for (land.order) |slot| {
            const list = self.land.shade[slot].items;
            const count: u32 = @intCast(@min(list.len, max_instances - first));
            if (count == 0) continue;
            @memcpy(self.instances[first..][0..count], list[0..count]);
            try self.shade.append(self.gpa, .{ .mesh = @backingInt(self.land.meshOf(slot)), .first = first, .count = count });
            first += count;
        }
        self.frame.casters = self.shade.items.ptr;
        self.frame.caster_count = @intCast(self.shade.items.len);
        self.frame.placed_batch = starts[0];
        self.frame.panel_batch = starts[1];
        self.frame.pointer_batch = starts[2];
        self.frame.instances = self.instances.ptr;
        self.frame.instance_count = first;
        self.frame.batches = self.batches.items.ptr;
        self.frame.shadow_batches = opaque_batches;
        self.frame.opaque_batches = solid_batches;
        self.frame.batch_count = @intCast(self.batches.items.len);
    }

    fn farther(_: void, a: Transparent, b: Transparent) bool {
        return a.distance > b.distance;
    }

    fn layoutBoards(self: *Renderer, scene: *const Scene) void {
        // back to front, and those on top last
        var order: [max_boards]u8 = undefined;
        var far: [max_boards]f32 = undefined;
        const n = @min(scene.boards.len, max_boards);
        for (scene.boards[0..n], 0..) |board, i| {
            const eye = scene.eye orelse .{ 0, 0, 0 };
            var d: f32 = 0;
            for (0..3) |k| d += (board.model[3][k] - eye[k]) * (board.model[3][k] - eye[k]);
            far[i] = if (board.depth == .top) -1 else d;
            var at = i;
            while (at > 0 and far[order[at - 1]] < far[i]) : (at -= 1) order[at] = order[at - 1];
            order[at] = @intCast(i);
        }
        var used: u32 = 0;
        self.board_count = 0;
        for (order[0..n]) |i| {
            const board = scene.boards[i];
            const first = used;
            for (scene.items[board.first..][0..board.count]) |item| used += self.quadsOf(item, self.quads[used..]);
            if (used == first) continue;
            self.boards[self.board_count] = .{ .model = board.model, .size = .{ board.width, board.height }, .first = first, .count = used - first, .depth = @backingInt(board.depth) };
            self.board_count += 1;
        }
        self.frame.boards = &self.boards;
        self.frame.board_count = self.board_count;
        self.frame.quads = self.quads.ptr;
        self.frame.quad_count = used;
    }

    const box_kind = 0;
    const shadow_kind = 1;
    const glyph_kind = 2;
    const sector_kind = 3;
    // the font atlas of native/font.mm, in its texels
    const atlas_columns: u32 = atlas.FONT_COLUMNS;
    const atlas_rows: u32 = atlas.FONT_ROWS;
    const atlas_cell = 64;
    const atlas_em = 40;
    const atlas_pen = 10;
    const atlas_baseline = 46;
    const atlas_icon = 48;
    const first_icon = 12 * atlas_columns;
    const cap_height = 0.708;

    fn atlasUv(cell: u32) [4]f32 {
        const column: f32 = @floatFromInt(cell % atlas_columns);
        const row: f32 = @floatFromInt(cell / atlas_columns);
        return .{ column / atlas_columns, row / atlas_rows, 1.0 / @as(f32, atlas_columns), 1.0 / @as(f32, atlas_rows) };
    }

    fn box(rect: scene_types.ui.Rect, radius: f32, stroke: f32, color: [4]f32) gr.Quad {
        return .{ .rect = .{ rect.x, rect.y, rect.w, rect.h }, .color = color, .params = .{ box_kind, radius, stroke, 0 } };
    }

    /// Returns how many quads the item took.
    fn quadsOf(self: *const Renderer, item: scene_types.ui.Item, out: []gr.Quad) u32 {
        if (out.len == 0) return 0;
        switch (item) {
            .box => |b| out[0] = box(b.rect, b.radius, b.stroke, b.color),
            .shadow => |s| out[0] = .{ .rect = .{ s.rect.x, s.rect.y, s.rect.w, s.rect.h }, .color = s.color, .params = .{ shadow_kind, s.radius, s.blur, 0 } },
            .icon => |i| {
                const side = i.size * atlas_cell / atlas_icon;
                out[0] = .{ .rect = .{ i.at[0] - side / 2, i.at[1] - side / 2, side, side }, .uv = atlasUv(first_icon + @as(u32, @backingInt(i.icon))), .color = i.color, .params = .{ glyph_kind, 0, 0, 0 } };
            },
            .sector => |s| {
                // a petal ends in an arc of its own, rounder than the ring's, through the same corners
                const bulge = 1.24 * s.outer * @sin(s.half);
                const centre = s.outer * (@cos(s.half) - 0.733 * @sin(s.half));
                const far = if (s.petal) @max(s.outer, centre + bulge) else s.outer;
                out[0] = .{
                    .rect = .{ s.at[0] - far, s.at[1] - far, 2 * far, 2 * far },
                    .uv = .{ s.middle, s.half, centre, if (s.petal) bulge else 0 },
                    .color = s.color,
                    .params = .{ sector_kind, s.inner, s.outer, s.gap },
                };
            },
            .text => |t| {
                const weight: usize = @intFromBool(t.bold);
                var ems: f32 = 0;
                for (t.string) |c| ems += self.advances[weight][glyphOf(c)];
                var size = t.size;
                if (t.width > 0 and ems * size > t.width) size = t.width / ems;
                const wide = ems * size;
                var pen = t.at[0] - switch (t.anchor) {
                    .left => 0,
                    .center => wide / 2,
                    .right => wide,
                };
                var count: u32 = 0;
                if (t.backdrop) |color| {
                    out[0] = box(.{ .x = pen - size * 0.6, .y = t.at[1] - size * 0.9, .w = wide + size * 1.2, .h = size * 1.8 }, size * 0.9, 0, color);
                    count = 1;
                }
                const scale = size / atlas_em;
                const baseline = t.at[1] + cap_height / 2.0 * size;
                for (t.string) |c| {
                    const glyph = glyphOf(c);
                    if (glyph != 0) {
                        if (count == out.len) break;
                        out[count] = .{
                            .rect = .{ pen - atlas_pen * scale, baseline - atlas_baseline * scale, atlas_cell * scale, atlas_cell * scale },
                            .uv = atlasUv(@intCast(weight * 95 + glyph)),
                            .color = t.color,
                            .params = .{ glyph_kind, 0, 0, 0 },
                        };
                        count += 1;
                    }
                    pen += self.advances[weight][glyph] * size;
                }
                return count;
            },
        }
        return 1;
    }

    fn glyphOf(c: u8) usize {
        return if (c >= 32 and c < 127) c - 32 else '?' - 32;
    }

    fn environment(self: *Renderer, scene: *const Scene) void {
        self.frame.shadows = @intFromBool(self.effects.shadows);
        self.frame.sun = daylight.sun(scene.hour);
        self.frame.moon = daylight.moon(scene.hour);
        self.frame.hour = scene.hour;
        self.frame.focus = scene.focus;
        self.frame.time = scene.time;
        self.frame.exposure = scene.exposure;
        if (scene.light_grid) |g| {
            self.frame.grid = .{ g.origin[0], g.origin[1], g.origin[2], @floatFromInt(1 + g.lamp_count) };
            self.frame.grid_version = g.version;
            self.frame.grid_texels = .{ g.sky, g.lamps[0], g.lamps[1] };
        } else self.frame.grid = @splat(0);
        var lights: [scene_types.max_lights]scene_types.Light = @splat(.{});
        const count = @min(scene.lights.len, lights.len);
        @memcpy(lights[0..count], scene.lights[0..count]);
        @memcpy(std.mem.asBytes(&self.frame.lights), std.mem.asBytes(&lights));
    }
};
