//! The geometry of cut, bevelled and drilled parts: the size box, clipped by planes and bored through.
const std = @import("std");
const v = @import("vec.zig");
const catalog = @import("catalog.zig");
const model = @import("model.zig");
const Vertex = @import("../render/scene.zig").Vertex;
const Part = model.Part;
const Hole = model.Hole;

/// A convex solid with 6 box faces, the cuts, one more being tried, and the bevels.
const max_faces = 6 + model.max_planes + 1 + model.max_bevels;
const max_points = max_faces;
/// Face sources of the bevels start here.
const bevel_source = 6 + model.max_planes + 1;
pub const max_vertices = 2 * max_faces;
const eps = 1e-5;
/// The thinnest piece a cut may leave.
pub const thinnest = 0.01;
/// What must stay between a hole and an edge, a cut face or another hole.
const wall = 0.005;
const segments = 24;
/// An edge is aimed at within this, or within a share of the face's width, so thin faces stay cuttable.
const edge_reach = 0.015;
const edge_share = 0.2;

pub const Error = error{ Misses, TooThin, CrossesHole, TooManyCuts, Slanted, NearEdge, Overlaps, TooManyHoles, NotBox, TooWide, NearHole, TooManyBevels };

const Face = struct {
    points: [max_points]v.Vec3 = undefined,
    len: usize = 0,
    normal: v.Vec3,
    offset: f32,
    /// 0 to 5 are the box's (axis * 2, plus 1 for the negative side), 6 and on the cuts, then the bevels.
    source: u8,

    fn add(f: *Face, p: v.Vec3) void {
        if (f.len == max_points) return;
        f.points[f.len] = p;
        f.len += 1;
    }

    fn area(f: *const Face) f32 {
        var sum: v.Vec3 = .{ 0, 0, 0 };
        for (1..f.len - 1) |i| sum = v.add(sum, v.cross(v.sub(f.points[i], f.points[0]), v.sub(f.points[i + 1], f.points[0])));
        return v.length(sum) / 2;
    }

    fn has(f: *const Face, p: v.Vec3) bool {
        for (f.points[0..f.len]) |q| if (v.distance(p, q) < 1e-4) return true;
        return false;
    }
};

pub const Poly = struct {
    faces: [max_faces]Face = undefined,
    len: usize = 0,

    pub fn box(half: v.Vec3) Poly {
        var out: Poly = .{};
        for (0..6) |source| {
            const k = source / 2;
            const sign: f32 = if (source % 2 == 0) 1 else -1;
            var normal: v.Vec3 = .{ 0, 0, 0 };
            normal[k] = sign;
            var face: Face = .{ .normal = normal, .offset = half[k], .source = @intCast(source) };
            // counter-clockwise seen from outside
            const corners = [4][2]f32{ .{ -1, -1 }, .{ 1, -1 }, .{ 1, 1 }, .{ -1, 1 } };
            for (0..4) |i| {
                const c = corners[if (sign > 0) i else 3 - i];
                var p: v.Vec3 = undefined;
                p[k] = sign * half[k];
                p[(k + 1) % 3] = c[0] * half[(k + 1) % 3];
                p[(k + 2) % 3] = c[1] * half[(k + 2) % 3];
                face.add(p);
            }
            out.faces[out.len] = face;
            out.len += 1;
        }
        return out;
    }

    /// The least and the most of dot(normal, x) - offset over the corners.
    fn reach(poly: *const Poly, normal: v.Vec3, offset: f32) [2]f32 {
        var out = [2]f32{ std.math.inf(f32), -std.math.inf(f32) };
        for (poly.faces[0..poly.len]) |f| for (f.points[0..f.len]) |p| {
            const x = v.dot(normal, p) - offset;
            out = .{ @min(out[0], x), @max(out[1], x) };
        };
        return out;
    }

    /// Keeps what is at or below the plane.
    pub fn clip(poly: *Poly, normal: v.Vec3, offset: f32, source: u8) void {
        if (poly.reach(normal, offset)[1] <= eps) return;
        var cap: Face = .{ .normal = normal, .offset = offset, .source = source };
        var kept: usize = 0;
        for (0..poly.len) |index| {
            const f = poly.faces[index];
            var made: Face = .{ .normal = f.normal, .offset = f.offset, .source = f.source };
            for (f.points[0..f.len], 0..) |a, i| {
                const b = f.points[(i + 1) % f.len];
                const da = v.dot(normal, a) - offset;
                const db = v.dot(normal, b) - offset;
                if (da <= eps) {
                    made.add(a);
                    if (da >= -eps) addUnique(&cap, a);
                }
                if ((da < -eps and db > eps) or (da > eps and db < -eps)) {
                    const x = v.add(a, v.scale(v.sub(b, a), da / (da - db)));
                    made.add(x);
                    addUnique(&cap, x);
                }
            }
            if (made.len >= 3) {
                poly.faces[kept] = made;
                kept += 1;
            }
        }
        poly.len = kept;
        if (cap.len < 3 or poly.len == max_faces) return;
        var middle: v.Vec3 = .{ 0, 0, 0 };
        for (cap.points[0..cap.len]) |p| middle = v.add(middle, p);
        middle = v.scale(middle, 1 / @as(f32, @floatFromInt(cap.len)));
        const across = v.normalize(v.sub(cap.points[0], middle));
        const Order = struct {
            middle: v.Vec3,
            across: v.Vec3,
            up: v.Vec3,
            fn angle(o: @This(), p: v.Vec3) f32 {
                const d = v.sub(p, o.middle);
                return std.math.atan2(v.dot(d, o.up), v.dot(d, o.across));
            }
            fn before(o: @This(), a: v.Vec3, b: v.Vec3) bool {
                return o.angle(a) < o.angle(b);
            }
        };
        std.mem.sort(v.Vec3, cap.points[0..cap.len], Order{ .middle = middle, .across = across, .up = v.cross(normal, across) }, Order.before);
        poly.faces[poly.len] = cap;
        poly.len += 1;
    }

    fn hasFace(poly: *const Poly, source: usize) bool {
        for (poly.faces[0..poly.len]) |f| if (f.source == source) return true;
        return false;
    }

    fn addUnique(face: *Face, p: v.Vec3) void {
        for (face.points[0..face.len]) |q| if (v.distance(p, q) < 1e-4) return;
        face.add(p);
    }

    pub fn volume(poly: *const Poly) f32 {
        var six: f32 = 0;
        for (poly.faces[0..poly.len]) |f| {
            for (1..f.len - 1) |i| six += v.dot(f.points[0], v.cross(f.points[i], f.points[i + 1]));
        }
        return six / 6;
    }

    pub fn bounds(poly: *const Poly) [2]v.Vec3 {
        var low: v.Vec3 = @splat(std.math.inf(f32));
        var high: v.Vec3 = @splat(-std.math.inf(f32));
        for (poly.faces[0..poly.len]) |f| for (f.points[0..f.len]) |p| {
            for (0..3) |i| {
                low[i] = @min(low[i], p[i]);
                high[i] = @max(high[i], p[i]);
            }
        };
        return .{ low, high };
    }

    /// Each corner once.
    pub fn vertices(poly: *const Poly, out: *[max_vertices]v.Vec3) []const v.Vec3 {
        var n: usize = 0;
        for (poly.faces[0..poly.len]) |f| next: for (f.points[0..f.len]) |p| {
            for (out[0..n]) |q| if (v.distance(p, q) < 1e-4) continue :next;
            if (n == max_vertices) break;
            out[n] = p;
            n += 1;
        };
        return out[0..n];
    }
};

pub fn of(p: Part) Poly {
    var out = Poly.box(p.half());
    for (p.cuts(), 0..) |plane, i| out.clip(plane[0..3].*, plane[3], @intCast(6 + i));
    for (p.chamfers(), 0..) |plane, i| out.clip(plane[0..3].*, plane[3], @intCast(bevel_source + i));
    return out;
}

pub fn cuttable(k: catalog.Kind) bool {
    return switch (k) {
        .beam, .plate, .block, .rod, .pipe, .sheet => true,
        else => false,
    };
}

pub fn drillable(k: catalog.Kind) bool {
    return k == .beam or k == .plate or k == .block or k == .sheet;
}

/// Sets `share` after the size, planes or holes changed.
pub fn refresh(p: *Part) void {
    if (!p.shaped()) {
        p.share = 1;
        return;
    }
    var volume = of(p.*).volume();
    for (p.drilled()) |h| volume -= std.math.pi * h.radius * h.radius * p.size[h.axis];
    p.share = std.math.clamp(volume / (p.size[0] * p.size[1] * p.size[2]), 1e-3, 1);
}

/// The least and the most of dot(normal, x) - offset over the hole's cylinder.
fn span(p: Part, h: Hole, normal: v.Vec3, offset: f32) [2]f32 {
    const along = normal[h.axis];
    const middle = v.dot(normal, h.center) - offset;
    const reach = @abs(along) * p.size[h.axis] / 2 + h.radius * @sqrt(@max(1 - along * along, 0));
    return .{ middle - reach, middle + reach };
}

pub const Split = struct {
    /// The first is where dot(normal, x) <= offset.
    pieces: [2]Part,
};

/// Cuts a part along a plane of its own frame; `normal` must be a unit vector.
pub fn split(p: Part, normal: v.Vec3, offset: f32) Error!Split {
    if (catalog.info(p.kind).form == .cylinder) return slice(p, normal, offset);
    const whole = of(p);
    const low, const high = whole.reach(normal, offset);
    if (low > -thinnest / 2.0 or high < thinnest / 2.0) return error.Misses;
    var out: Split = undefined;
    for (&out.pieces, [_]f32{ 1, -1 }, 0..) |*piece, side, which| {
        const n = v.scale(normal, side);
        const d = offset * side;
        var half = whole;
        half.clip(n, d, 6 + model.max_planes);
        const lo, const hi = half.bounds();
        const size = v.sub(hi, lo);
        // a sheet is thinner than a cut may leave a part, and stays as thick as it is
        for (size, p.size) |s, was| if (s < @min(thinnest, was) - eps) return error.TooThin;
        if (half.volume() < thinnest * thinnest * @min(thinnest, @min(p.size[0], p.size[1], p.size[2])) / 2.0) return error.TooThin;
        const middle = v.scale(v.add(lo, hi), 0.5);
        piece.* = p;
        piece.size = size;
        piece.position = v.apply(p.pose(), middle);

        // only planes that still make a face are kept: a square cut leaves a plain box
        var planes: [model.max_planes + 1][4]f32 = undefined;
        @memcpy(planes[0..p.plane_count], p.cuts());
        var bevels = p.bevels;
        planes[p.plane_count] = .{ n[0], n[1], n[2], d };
        const count = p.plane_count + 1;
        var tight = Poly.box(v.scale(size, 0.5));
        for (planes[0..count], 0..) |*plane, i| {
            plane[3] -= v.dot(plane[0..3].*, middle);
            tight.clip(plane[0..3].*, plane[3], @intCast(6 + i));
        }
        for (bevels[0..p.bevel_count], 0..) |*plane, i| {
            plane[3] -= v.dot(plane[0..3].*, middle);
            tight.clip(plane[0..3].*, plane[3], @intCast(bevel_source + i));
        }
        piece.plane_count = 0;
        piece.planes = @splat(@splat(0));
        for (planes[0..count], 0..) |plane, i| {
            if (!tight.hasFace(6 + i)) continue;
            if (piece.plane_count == model.max_planes) return error.TooManyCuts;
            piece.planes[piece.plane_count] = plane;
            piece.plane_count += 1;
        }
        piece.bevel_count = 0;
        piece.bevels = @splat(@splat(0));
        for (bevels[0..p.bevel_count], 0..) |plane, i| {
            if (!tight.hasFace(bevel_source + i)) continue;
            piece.bevels[piece.bevel_count] = plane;
            piece.bevel_count += 1;
        }

        piece.hole_count = 0;
        piece.holes = @splat(.{});
        for (p.drilled()) |h| {
            const range = span(p, h, normal, offset);
            if (range[0] < -0.001 and range[1] > 0.001) return error.CrossesHole;
            if ((range[0] + range[1] < 0) != (which == 0)) continue;
            var moved = h;
            moved.center = v.sub(h.center, middle);
            moved.center[h.axis] = 0;
            piece.holes[piece.hole_count] = moved;
            piece.hole_count += 1;
        }
        refresh(piece);
    }
    return out;
}

/// Rods and pipes are only cut square across.
fn slice(p: Part, normal: v.Vec3, offset: f32) Error!Split {
    if (@abs(normal[1]) < 0.999) return error.Slanted;
    const at = offset / normal[1];
    const half = p.size[1] / 2;
    if (@abs(at) > half - thinnest) return error.Misses;
    var out: Split = .{ .pieces = @splat(p) };
    for (&out.pieces, [_][2]f32{ .{ -half, at }, .{ at, half } }) |*piece, ends| {
        piece.size[1] = ends[1] - ends[0];
        piece.position = v.apply(p.pose(), .{ 0, (ends[0] + ends[1]) / 2, 0 });
    }
    if (normal[1] < 0) std.mem.swap(Part, &out.pieces[0], &out.pieces[1]);
    return out;
}

/// The part with a hole of `radius` through `center` along `axis`.
pub fn drill(p: Part, axis: u32, center: v.Vec3, radius: f32) Error!Part {
    if (p.hole_count == model.max_holes) return error.TooManyHoles;
    var h: Hole = .{ .center = center, .radius = radius, .axis = axis };
    h.center[axis] = 0;
    const half = p.half();
    for (0..3) |i| {
        if (i != axis and @abs(h.center[i]) + radius + wall > half[i] + eps) return error.NearEdge;
    }
    for (p.cuts()) |plane| if (span(p, h, plane[0..3].*, plane[3])[1] > -wall) return error.NearEdge;
    for (p.chamfers()) |plane| if (span(p, h, plane[0..3].*, plane[3])[1] > -wall) return error.NearEdge;
    for (p.drilled()) |other| {
        var apart: f32 = 0;
        if (other.axis == axis) {
            apart = v.distance(other.center, h.center);
        } else {
            const third = 3 - axis - other.axis;
            apart = @abs(other.center[third] - h.center[third]);
        }
        if (apart < radius + other.radius + wall) return error.Overlaps;
    }
    var out = p;
    out.holes[out.hole_count] = h;
    out.hole_count += 1;
    refresh(&out);
    return out;
}

/// The hole whose mouth is at `point` of the part's frame, within `slack` of its rim.
pub fn holeAt(p: Part, point: v.Vec3, slack: f32) ?Hole {
    for (p.drilled()) |h| {
        var d = v.sub(point, h.center);
        if (@abs(d[h.axis]) > p.size[h.axis] / 2 + slack) continue;
        d[h.axis] = 0;
        if (v.length(d) <= h.radius + slack) return h;
    }
    return null;
}

/// How far outside the part a point of its frame is; negative inside.
pub fn outside(p: Part, point: v.Vec3) f32 {
    var out: f32 = -std.math.inf(f32);
    for (0..3) |i| out = @max(out, @abs(point[i]) - p.size[i] / 2);
    for (p.cuts()) |plane| out = @max(out, v.dot(plane[0..3].*, point) - plane[3]);
    for (p.chamfers()) |plane| out = @max(out, v.dot(plane[0..3].*, point) - plane[3]);
    return out;
}

/// Where two faces meet, in the part's frame, with their normals.
pub const Edge = struct {
    a: v.Vec3,
    b: v.Vec3,
    normals: [2]v.Vec3,

    pub fn same(e: Edge, other: Edge) bool {
        return v.distance(v.add(e.a, e.b), v.add(other.a, other.b)) < 2e-3;
    }

    /// The chamfer that takes `width` off both faces; 45 degrees on a square edge.
    pub fn plane(e: Edge, width: f32) [4]f32 {
        const n = v.normalize(v.add(e.normals[0], e.normals[1]));
        // the sine of half the angle between the normals
        const half = @sqrt(@max(1 - v.dot(e.normals[0], e.normals[1]), 0) / 2);
        return .{ n[0], n[1], n[2], v.dot(n, e.a) - width * half };
    }

    /// Degrees between the chamfer and either face.
    pub fn slope(e: Edge) f32 {
        return std.math.radiansToDegrees(std.math.acos(std.math.clamp(v.dot(e.normals[0], e.normals[1]), -1, 1))) / 2;
    }
};

fn fromLine(point: v.Vec3, a: v.Vec3, b: v.Vec3, segment: bool) f32 {
    const along = v.sub(b, a);
    var t = v.dot(v.sub(point, a), along) / @max(v.dot(along, along), 1e-12);
    if (segment) t = std.math.clamp(t, 0, 1);
    return v.distance(point, v.add(a, v.scale(along, t)));
}

/// The edge of the aimed face that the point is on; `held`, from the frame before, has a longer reach.
pub fn edgeAt(p: Part, point: v.Vec3, normal: v.Vec3, held: ?Edge) ?Edge {
    const poly = of(p);
    var face: ?*const Face = null;
    var nearest = std.math.inf(f32);
    for (poly.faces[0..poly.len]) |*f| {
        const off = @abs(v.dot(f.normal, point) - f.offset);
        if (v.dot(f.normal, normal) < 0.8 or off >= nearest) continue;
        face = f;
        nearest = off;
    }
    const f = face orelse return null;
    var best: ?Edge = null;
    nearest = std.math.inf(f32);
    for (0..f.len) |i| {
        const a = f.points[i];
        const b = f.points[(i + 1) % f.len];
        var width: f32 = 0;
        for (f.points[0..f.len]) |q| width = @max(width, fromLine(q, a, b, false));
        const other = for (poly.faces[0..poly.len]) |*o| {
            if (o != f and o.has(a) and o.has(b)) break o;
        } else continue;
        // nearly flat is no edge
        if (v.dot(f.normal, other.normal) > 0.99) continue;
        const edge: Edge = .{ .a = a, .b = b, .normals = .{ f.normal, other.normal } };
        const kept = if (held) |k| edge.same(k) else false;
        const distance = fromLine(point, a, b, true);
        if (distance > @min(edge_reach, edge_share * width) * @as(f32, if (kept) 1.4 else 1)) continue;
        if (kept) return edge;
        if (distance >= nearest) continue;
        best = edge;
        nearest = distance;
    }
    return best;
}

/// The part with a chamfer of `width` along the edge. Every face it had is left, so the size stays.
pub fn bevel(p: Part, edge: Edge, width: f32) Error!Part {
    if (!drillable(p.kind)) return error.NotBox;
    if (p.bevel_count == model.max_bevels) return error.TooManyBevels;
    const plane = edge.plane(width);
    for (p.drilled()) |h| if (span(p, h, plane[0..3].*, plane[3])[1] > -wall) return error.NearHole;
    var out = p;
    out.bevels[out.bevel_count] = plane;
    out.bevel_count += 1;
    const before = of(p);
    const after = of(out);
    if (after.len != before.len + 1) return error.TooWide;
    for (before.faces[0..before.len]) |f| {
        const left = for (after.faces[0..after.len]) |*g| {
            if (g.source == f.source) break g.area();
        } else return error.TooWide;
        if (left < @min(1e-5, f.area() / 2)) return error.TooWide;
    }
    refresh(&out);
    return out;
}

/// Whether every bevel still makes a face and the box is still filled out, after a resize.
pub fn sound(p: Part) bool {
    const poly = of(p);
    for (0..p.bevel_count) |i| if (!poly.hasFace(bevel_source + i)) return false;
    const low, const high = poly.bounds();
    for (0..3) |k| {
        if (@abs(high[k] - p.size[k] / 2) > 0.002 or @abs(low[k] + p.size[k] / 2) > 0.002) return false;
    }
    return true;
}

const Hull = struct {
    points: [max_vertices]v.Vec3,
    count: usize,
    normals: [max_faces]v.Vec3,
    faces: usize,
    edges: [max_vertices]v.Vec3,
    lines: usize,

    fn init(p: Part) Hull {
        const poly = of(p);
        var out: Hull = undefined;
        var local: [max_vertices]v.Vec3 = undefined;
        const corners = poly.vertices(&local);
        out.count = corners.len;
        for (corners, out.points[0..corners.len]) |c, *w| w.* = v.apply(p.pose(), c);
        out.faces = poly.len;
        out.lines = 0;
        for (poly.faces[0..poly.len], out.normals[0..poly.len]) |f, *n| {
            n.* = v.rotate(p.rotation, f.normal);
            next: for (0..f.len) |i| {
                const e = v.rotate(p.rotation, v.normalize(v.sub(f.points[(i + 1) % f.len], f.points[i])));
                for (out.edges[0..out.lines]) |other| if (@abs(v.dot(e, other)) > 0.999) continue :next;
                if (out.lines == max_vertices) break;
                out.edges[out.lines] = e;
                out.lines += 1;
            }
        }
        return out;
    }

    fn range(h: *const Hull, axis: v.Vec3) [2]f32 {
        var out = [2]f32{ std.math.inf(f32), -std.math.inf(f32) };
        for (h.points[0..h.count]) |p| {
            const x = v.dot(p, axis);
            out = .{ @min(out[0], x), @max(out[1], x) };
        }
        return out;
    }

    fn apart(a: *const Hull, b: *const Hull, axis: v.Vec3, margin: f32) bool {
        const length = v.length(axis);
        if (length < 1e-3) return false;
        const x = a.range(axis);
        const y = b.range(axis);
        return @max(y[0] - x[1], x[0] - y[1]) > margin * length;
    }
};

/// Whether two parts are within `margin` of each other, slanted faces and all.
pub fn touches(a: Part, b: Part, margin: f32) bool {
    if (!v.boxesTouch(a.pose(), a.half(), b.pose(), b.half(), margin)) return false;
    if (!a.clipped() and !b.clipped()) return true;
    const x = Hull.init(a);
    const y = Hull.init(b);
    for (x.normals[0..x.faces]) |n| if (x.apart(&y, n, margin)) return false;
    for (y.normals[0..y.faces]) |n| if (x.apart(&y, n, margin)) return false;
    for (x.edges[0..x.lines]) |e| for (y.edges[0..y.lines]) |f| if (x.apart(&y, v.cross(e, f), margin)) return false;
    return true;
}

const Mesh = struct {
    gpa: std.mem.Allocator,
    vertices: *std.ArrayList(Vertex),
    indices: *std.ArrayList(u32),

    /// A flat or smooth fan, counter-clockwise from the front.
    fn fan(m: Mesh, points: []const v.Vec3, normals: []const v.Vec3) !void {
        const first: u32 = @intCast(m.vertices.items.len);
        for (points, 0..) |p, i| try m.vertices.append(m.gpa, .{ .position = p, .normal = normals[if (normals.len == 1) 0 else i] });
        for (1..points.len - 1) |i| try m.indices.appendSlice(m.gpa, &.{ first, first + @as(u32, @intCast(i)), first + @as(u32, @intCast(i + 1)) });
    }
};

/// The part's faces and the walls of its holes, in its own frame.
pub fn mesh(p: Part, gpa: std.mem.Allocator, vertices: *std.ArrayList(Vertex), indices: *std.ArrayList(u32)) !void {
    const out: Mesh = .{ .gpa = gpa, .vertices = vertices, .indices = indices };
    const poly = of(p);
    for (poly.faces[0..poly.len]) |*f| {
        const bored = f.source < 6 and for (p.drilled()) |h| {
            if (h.axis == f.source / 2) break true;
        } else false;
        if (!bored) {
            try out.fan(f.points[0..f.len], &.{f.normal});
            continue;
        }
        for (p.drilled()) |h| if (h.axis == f.source / 2) try around(out, p, f, h);
    }
    const step = std.math.tau / @as(f32, segments);
    for (p.drilled()) |h| {
        const half = p.size[h.axis] / 2;
        for (0..segments) |j| {
            var corners: [4]v.Vec3 = undefined;
            var normals: [4]v.Vec3 = undefined;
            for (&corners, &normals, [4]usize{ j, j, j + 1, j + 1 }, [4]f32{ -1, 1, 1, -1 }) |*c, *n, at, end| {
                const angle = @as(f32, @floatFromInt(at)) * step;
                var radial: v.Vec3 = .{ 0, 0, 0 };
                radial[(h.axis + 1) % 3] = @cos(angle);
                radial[(h.axis + 2) % 3] = @sin(angle);
                c.* = v.add(h.center, v.scale(radial, h.radius));
                c[h.axis] = end * half;
                n.* = v.scale(radial, -1);
            }
            try out.fan(&corners, &normals);
        }
    }
}

const Flat = [2]f32;

/// One face around one of its holes. Each hole has the cell of the face nearer to it than to the
/// others, measured so that the cells of holes that do not overlap hold their whole circles.
fn around(out: Mesh, p: Part, f: *const Face, h: Hole) !void {
    const k: usize = h.axis;
    const a = (k + 1) % 3;
    const b = (k + 2) % 3;
    const front = f.normal[k] > 0;
    const c: Flat = .{ h.center[a], h.center[b] };
    var cell: [max_points + model.max_holes]Flat = undefined;
    var n: usize = f.len;
    for (0..f.len) |i| {
        const x = f.points[if (front) i else f.len - 1 - i];
        cell[i] = .{ x[a], x[b] };
    }
    for (p.drilled()) |o| {
        if (o.axis != h.axis or std.meta.eql(o.center, h.center)) continue;
        const d: Flat = .{ 2 * (o.center[a] - c[0]), 2 * (o.center[b] - c[1]) };
        const limit = o.center[a] * o.center[a] + o.center[b] * o.center[b] - c[0] * c[0] - c[1] * c[1] - o.radius * o.radius + h.radius * h.radius;
        var next: [cell.len]Flat = undefined;
        var m: usize = 0;
        for (0..n) |i| {
            const x = cell[i];
            const y = cell[(i + 1) % n];
            const dx = d[0] * x[0] + d[1] * x[1] - limit;
            const dy = d[0] * y[0] + d[1] * y[1] - limit;
            if (dx <= 0 and m < next.len) {
                next[m] = x;
                m += 1;
            }
            if ((dx < 0 and dy > 0 or dx > 0 and dy < 0) and m < next.len) {
                const t = dx / (dx - dy);
                next[m] = .{ x[0] + (y[0] - x[0]) * t, x[1] + (y[1] - x[1]) * t };
                m += 1;
            }
        }
        cell = next;
        n = m;
    }
    if (n < 3) return;

    const step = std.math.tau / @as(f32, segments);
    var angles: [segments + cell.len]f32 = undefined;
    var count: usize = 0;
    for (0..segments) |j| {
        angles[count] = @as(f32, @floatFromInt(j)) * step;
        count += 1;
    }
    for (cell[0..n]) |x| {
        angles[count] = @mod(std.math.atan2(x[1] - c[1], x[0] - c[0]), std.math.tau);
        count += 1;
    }
    std.mem.sort(f32, angles[0..count], {}, std.sort.asc(f32));
    const Ray = struct {
        fn outer(polygon: []const Flat, from: Flat, angle: f32) Flat {
            const dir: Flat = .{ @cos(angle), @sin(angle) };
            var best: f32 = 1e9;
            for (polygon, 0..) |x, i| {
                const y = polygon[(i + 1) % polygon.len];
                const normal: Flat = .{ y[1] - x[1], x[0] - y[0] };
                const towards = normal[0] * dir[0] + normal[1] * dir[1];
                if (towards <= 1e-9) continue;
                best = @min(best, (normal[0] * (x[0] - from[0]) + normal[1] * (x[1] - from[1])) / towards);
            }
            return .{ from[0] + dir[0] * best, from[1] + dir[1] * best };
        }
    };
    for (0..count) |i| {
        const from = angles[i];
        const to = if (i + 1 < count) angles[i + 1] else angles[0] + std.math.tau;
        if (to - from < 1e-4) continue;
        var flat: [4]Flat = .{ Ray.outer(cell[0..n], c, from), Ray.outer(cell[0..n], c, to), undefined, undefined };
        // on the chord of the wall's polygon, so that face and wall meet
        for ([_]f32{ to, from }, flat[2..]) |angle, *x| {
            const middle = (@floor((from + to) / 2 / step) + 0.5) * step;
            const radius = h.radius * @cos(step / 2) / @cos(angle - middle);
            x.* = .{ c[0] + @cos(angle) * radius, c[1] + @sin(angle) * radius };
        }
        var points: [4]v.Vec3 = undefined;
        for (&points, 0..) |*x, j| {
            const q = flat[if (front) j else 3 - j];
            x[k] = f.normal[k] * p.size[k] / 2;
            x[a] = q[0];
            x[b] = q[1];
        }
        try out.fan(&points, &.{f.normal});
    }
}
