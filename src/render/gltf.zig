//! Reads one static triangle mesh from a .gltf with its single .bin; node transforms are left out.
const std = @import("std");
const Vertex = @import("scene.zig").Vertex;

const Accessor = struct { bufferView: u32, byteOffset: usize = 0, componentType: u32, count: usize, type: []const u8 };
const View = struct { byteOffset: usize = 0, byteLength: usize, byteStride: ?usize = null };
const Attributes = struct { POSITION: u32, NORMAL: u32, TEXCOORD_0: u32 };
const Primitive = struct { attributes: Attributes, indices: u32 };
const Mesh = struct { primitives: []const Primitive };
const Document = struct { accessors: []const Accessor, bufferViews: []const View, meshes: []const Mesh };

const float_type = 5126;
const short_type = 5123;
const int_type = 5125;

pub const Model = struct {
    vertices: []Vertex,
    indices: []u32,

    pub fn deinit(m: Model, gpa: std.mem.Allocator) void {
        gpa.free(m.vertices);
        gpa.free(m.indices);
    }
};

/// The bytes of element `i`, checked against the view and the buffer.
fn element(doc: Document, bin: []const u8, index: u32, i: usize, size: usize) ![]const u8 {
    if (index >= doc.accessors.len) return error.BadModel;
    const a = doc.accessors[index];
    if (a.bufferView >= doc.bufferViews.len or i >= a.count) return error.BadModel;
    const view = doc.bufferViews[a.bufferView];
    const at = a.byteOffset +| i *| (view.byteStride orelse size);
    if (at +| size > view.byteLength or view.byteOffset +| view.byteLength > bin.len) return error.BadModel;
    return bin[view.byteOffset + at ..][0..size];
}

fn floats(comptime n: usize, doc: Document, bin: []const u8, index: u32, i: usize) ![n]f32 {
    const bytes = try element(doc, bin, index, i, 4 * n);
    if (doc.accessors[index].componentType != float_type) return error.BadModel;
    var out: [n]f32 = undefined;
    for (&out, 0..) |*f, k| f.* = @bitCast(std.mem.readInt(u32, bytes[k * 4 ..][0..4], .little));
    return out;
}

/// The first primitive of mesh `mesh`.
pub fn load(gpa: std.mem.Allocator, json: []const u8, bin: []const u8, mesh: usize) !Model {
    const parsed = try std.json.parseFromSlice(Document, gpa, json, .{ .ignore_unknown_fields = true });
    defer parsed.deinit();
    const doc = parsed.value;
    if (mesh >= doc.meshes.len or doc.meshes[mesh].primitives.len == 0) return error.BadModel;
    const p = doc.meshes[mesh].primitives[0];
    const a = p.attributes;
    if (a.POSITION >= doc.accessors.len or p.indices >= doc.accessors.len) return error.BadModel;

    const count = doc.accessors[a.POSITION].count;
    if (count > 1 << 16) return error.BadModel;
    const vertices = try gpa.alloc(Vertex, count);
    errdefer gpa.free(vertices);
    for (vertices, 0..) |*v, i| v.* = .{
        .position = try floats(3, doc, bin, a.POSITION, i),
        .normal = try floats(3, doc, bin, a.NORMAL, i),
        .uv = try floats(2, doc, bin, a.TEXCOORD_0, i),
    };

    const list = doc.accessors[p.indices];
    if (list.count > 1 << 18) return error.BadModel;
    const indices = try gpa.alloc(u32, list.count);
    errdefer gpa.free(indices);
    for (indices, 0..) |*out, i| {
        out.* = switch (list.componentType) {
            short_type => std.mem.readInt(u16, (try element(doc, bin, p.indices, i, 2))[0..2], .little),
            int_type => std.mem.readInt(u32, (try element(doc, bin, p.indices, i, 4))[0..4], .little),
            else => return error.BadModel,
        };
        if (out.* >= count) return error.BadModel;
    }
    return .{ .vertices = vertices, .indices = indices };
}

test "a triangle is read, and a view past the buffer is refused" {
    var bin: [3 * 12 + 3 * 12 + 3 * 8 + 6]u8 = @splat(0);
    std.mem.writeInt(u16, bin[98..100], 1, .little);
    std.mem.writeInt(u16, bin[100..102], 2, .little);
    const json =
        \\{"accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3"},
        \\{"bufferView":1,"componentType":5126,"count":3,"type":"VEC3"},
        \\{"bufferView":2,"componentType":5126,"count":3,"type":"VEC2"},
        \\{"bufferView":3,"componentType":5123,"count":3,"type":"SCALAR"}],
        \\"bufferViews":[{"byteLength":36},{"byteOffset":36,"byteLength":36},
        \\{"byteOffset":72,"byteLength":24},{"byteOffset":96,"byteLength":6}],
        \\"meshes":[{"primitives":[{"attributes":{"POSITION":0,"NORMAL":1,"TEXCOORD_0":2},"indices":3}]}]}
    ;
    const model = try load(std.testing.allocator, json, &bin, 0);
    defer model.deinit(std.testing.allocator);
    try std.testing.expectEqualSlices(u32, &.{ 0, 1, 2 }, model.indices);
    try std.testing.expectError(error.BadModel, load(std.testing.allocator, json, bin[0..100], 0));
}
