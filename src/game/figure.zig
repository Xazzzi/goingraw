//! Artist-sculpted 25-joint rigged VR human hands (W3C WebXR generic-hand GLB, MIT) with
//! real-time 4-bone linear blend skinning, anatomical thumb opposition, HL: Alyx style
//! per-finger curl-to-contact solving, and wrist-aligned forearm lofts.
const std = @import("std");
const v = @import("vec.zig");
const scene_types = @import("../render/scene.zig");

const Vertex = scene_types.Vertex;
const Vec3 = v.Vec3;
const Quat = v.Quat;

pub const vertex_count = 1360;
pub const index_count = 6942;
pub const joint_count = 25;

/// Center of the GLB wrist cuff in right-hand space (negate X for left hand).
pub const wrist_pos: Vec3 = .{ 0.0385, 0.056, 0.0104 };

const raw_glbs = [2][]const u8{
    @embedFile("hand_left.glb"),
    @embedFile("hand_right.glb"),
};

pub const FingerPose = struct {
    /// Knuckle (MCP) flex toward palm (rad, 0 = straight, ~1.4 = closed fist).
    mcp: f32 = 0.22,
    /// Middle (PIP) joint flex (rad).
    pip: f32 = 0.34,
    /// Tip (DIP) joint flex (rad).
    dip: f32 = 0.22,
    /// Side-to-side spread (rad, positive = ulnar toward pinky on right hand).
    splay: f32 = 0,
};

pub const HandPose = struct {
    /// Thumb CMC ulnar flexion across palm (rad).
    thumb_cmc: f32 = 0.16,
    /// Thumb CMC palmar abduction out in front of palm (rad).
    thumb_abduct: f32 = 0.24,
    /// Thumb CMC axial pronation/opposition so pad faces fingers (rad).
    thumb_roll: f32 = 0.26,
    /// Thumb MCP flex (rad).
    thumb_mcp: f32 = 0.20,
    /// Thumb IP tip flex (rad).
    thumb_ip: f32 = 0.16,
    /// Metacarpal arch cupping on ring & pinky CMC (rad).
    cup: f32 = 0.04,
    /// Index, middle, ring, pinky.
    fingers: [4]FingerPose = .{
        .{ .mcp = 0.18, .pip = 0.26, .dip = 0.16, .splay = -0.02 },
        .{ .mcp = 0.24, .pip = 0.36, .dip = 0.22, .splay = 0.0 },
        .{ .mcp = 0.32, .pip = 0.46, .dip = 0.28, .splay = 0.02 },
        .{ .mcp = 0.42, .pip = 0.54, .dip = 0.34, .splay = 0.04 },
    },

    pub fn lerp(a: HandPose, b: HandPose, t: f32) HandPose {
        const s = std.math.clamp(t, 0, 1);
        var out: HandPose = .{
            .thumb_cmc = a.thumb_cmc + (b.thumb_cmc - a.thumb_cmc) * s,
            .thumb_abduct = a.thumb_abduct + (b.thumb_abduct - a.thumb_abduct) * s,
            .thumb_roll = a.thumb_roll + (b.thumb_roll - a.thumb_roll) * s,
            .thumb_mcp = a.thumb_mcp + (b.thumb_mcp - a.thumb_mcp) * s,
            .thumb_ip = a.thumb_ip + (b.thumb_ip - a.thumb_ip) * s,
            .cup = a.cup + (b.cup - a.cup) * s,
        };
        for (0..4) |i| {
            out.fingers[i] = .{
                .mcp = a.fingers[i].mcp + (b.fingers[i].mcp - a.fingers[i].mcp) * s,
                .pip = a.fingers[i].pip + (b.fingers[i].pip - a.fingers[i].pip) * s,
                .dip = a.fingers[i].dip + (b.fingers[i].dip - a.fingers[i].dip) * s,
                .splay = a.fingers[i].splay + (b.fingers[i].splay - a.fingers[i].splay) * s,
            };
        }
        return out;
    }
};

/// Natural resting posture (Taylor & Schwarz Fig. 11: progressive cascade from index to pinky).
pub const relaxed: HandPose = .{};

/// Fallback parametric grip for arbitrary world objects (when no collider is supplied).
pub fn gripPose(radius: f32, index_flex: ?f32) HandPose {
    const c = std.math.clamp(1.0 - (radius - 0.015) * 15.0, 0.45, 1.05);
    const mcp = 1.05 * c + 0.16;
    const pip = 1.25 * c + 0.16;
    const dip = 0.78 * c + 0.10;
    var p: HandPose = .{
        .thumb_cmc = 0.36 * c + 0.12,
        .thumb_abduct = 0.52,
        .thumb_roll = 0.48,
        .thumb_mcp = 0.42 * c + 0.12,
        .thumb_ip = 0.36 * c + 0.10,
        .cup = 0.14 * c,
        .fingers = .{
            .{ .mcp = mcp * 0.94, .pip = pip * 0.94, .dip = dip * 0.92, .splay = 0.02 },
            .{ .mcp = mcp, .pip = pip, .dip = dip, .splay = 0.0 },
            .{ .mcp = mcp * 1.03, .pip = pip * 1.03, .dip = dip * 1.0, .splay = -0.02 },
            .{ .mcp = mcp * 1.06, .pip = pip * 1.06, .dip = dip * 1.02, .splay = -0.04 },
        },
    };
    if (index_flex) |f| {
        p.fingers[0] = .{
            .mcp = 0.45 + 0.45 * f,
            .pip = 0.62 + 0.64 * f,
            .dip = 0.36 + 0.40 * f,
            .splay = -0.02,
        };
    }
    return p;
}

pub const point_pose: HandPose = .{
    .thumb_cmc = 0.32,
    .thumb_abduct = 0.46,
    .thumb_roll = 0.42,
    .thumb_mcp = 0.38,
    .thumb_ip = 0.30,
    .cup = 0.12,
    .fingers = .{
        .{ .mcp = 0.03, .pip = 0.05, .dip = 0.02, .splay = -0.02 },
        .{ .mcp = 1.10, .pip = 1.32, .dip = 0.76, .splay = 0.0 },
        .{ .mcp = 1.16, .pip = 1.38, .dip = 0.80, .splay = -0.02 },
        .{ .mcp = 1.22, .pip = 1.42, .dip = 0.84, .splay = -0.04 },
    },
};

/// Analytical primitive for tool handle / body contact solving (in tool-local space).
pub const GripShape = union(enum) {
    capsule: struct { a: Vec3, b: Vec3, r: f32 },
    box: struct { center: Vec3, half: Vec3, r: f32 = 0.002 },

    pub fn sdf(self: GripShape, p: Vec3) f32 {
        return switch (self) {
            .capsule => |c| blk: {
                const ab = v.sub(c.b, c.a);
                const len2 = v.dot(ab, ab);
                const t = if (len2 > 1e-9) std.math.clamp(v.dot(v.sub(p, c.a), ab) / len2, 0, 1) else 0;
                const closest = v.add(c.a, v.scale(ab, t));
                break :blk v.distance(p, closest) - c.r;
            },
            .box => |b| blk: {
                const d: Vec3 = .{
                    @abs(p[0] - b.center[0]) - b.half[0],
                    @abs(p[1] - b.center[1]) - b.half[1],
                    @abs(p[2] - b.center[2]) - b.half[2],
                };
                const out: Vec3 = .{ @max(d[0], 0), @max(d[1], 0), @max(d[2], 0) };
                const inside = @min(@max(d[0], @max(d[1], d[2])), 0);
                break :blk v.length(out) + inside - b.r;
            },
        };
    }
};

pub const GripStyle = enum {
    power,
    pistol,
    spray,
    pencil,
};

pub const GripCollider = struct {
    shapes: [4]?GripShape = .{ null, null, null, null },
    trigger_pos: ?Vec3 = null,
    style: GripStyle = .power,

    pub fn sdf(self: GripCollider, p: Vec3) f32 {
        var d: f32 = 1e6;
        for (self.shapes) |maybe| {
            if (maybe) |s| d = @min(d, s.sdf(p));
        }
        return d;
    }
};

const SkinVert = struct {
    pos: Vec3,
    norm: Vec3,
    joints: [4]u8,
    weights: [4]f32,
};

const HandAsset = struct {
    ready: bool = false,
    verts: [vertex_count]SkinVert = undefined,
    indices: [index_count]u32 = undefined,
    /// Bind poses in canonical order: 0=wrist, 1..4=thumb, 5..9=index, 10..14=middle, 15..19=ring, 20..24=pinky.
    bind_pos: [joint_count]Vec3 = undefined,
    bind_rot: [joint_count]Quat = undefined,
};

var assets: [2]HandAsset = .{ .{}, .{} };

const GlbAccessor = struct { bufferView: u32, byteOffset: usize = 0, componentType: u32, count: usize };
const GlbView = struct { byteOffset: usize = 0, byteLength: usize, byteStride: ?usize = null };
const GlbAttrs = struct { POSITION: u32, NORMAL: u32, JOINTS_0: u32, WEIGHTS_0: u32 };
const GlbPrim = struct { attributes: GlbAttrs, indices: u32 };
const GlbMesh = struct { primitives: []const GlbPrim };
const GlbSkin = struct { joints: []const u32 };
const GlbNode = struct { translation: [3]f32 = .{ 0, 0, 0 }, rotation: [4]f32 = .{ 0, 0, 0, 1 } };
const GlbDoc = struct {
    accessors: []const GlbAccessor,
    bufferViews: []const GlbView,
    meshes: []const GlbMesh,
    skins: []const GlbSkin,
    nodes: []const GlbNode,
};

fn readElem(doc: GlbDoc, bin: []const u8, acc_idx: u32, i: usize, size: usize) []const u8 {
    const a = doc.accessors[acc_idx];
    const vw = doc.bufferViews[a.bufferView];
    const at = vw.byteOffset + a.byteOffset + i * (vw.byteStride orelse size);
    return bin[at..][0..size];
}

fn readF32(comptime n: usize, doc: GlbDoc, bin: []const u8, acc_idx: u32, i: usize) [n]f32 {
    const b = readElem(doc, bin, acc_idx, i, 4 * n);
    var out: [n]f32 = undefined;
    for (&out, 0..) |*f, k| f.* = @bitCast(std.mem.readInt(u32, b[k * 4 ..][0..4], .little));
    return out;
}

fn ensureLoaded(side: usize) *const HandAsset {
    const a = &assets[side];
    if (a.ready) return a;
    const glb = raw_glbs[side];
    const json_len = std.mem.readInt(u32, glb[12..16], .little);
    const json_bytes = glb[20..][0..json_len];
    const bin_hdr = 20 + json_len;
    const bin_len = std.mem.readInt(u32, glb[bin_hdr..][0..4], .little);
    const bin = glb[bin_hdr + 8 ..][0..bin_len];

    var fba_buf: [64 * 1024]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&fba_buf);
    const parsed = std.json.parseFromSlice(GlbDoc, fba.allocator(), json_bytes, .{ .ignore_unknown_fields = true }) catch unreachable;
    const doc = parsed.value;
    const prim = doc.meshes[0].primitives[0];
    const is_left = side == 0;

    for (0..vertex_count) |i| {
        const raw_j = readElem(doc, bin, prim.attributes.JOINTS_0, i, 4);
        var j_canon: [4]u8 = undefined;
        // Left GLB stores joints in exact reverse order (24 - canonical).
        for (0..4) |k| j_canon[k] = if (is_left) 24 - raw_j[k] else raw_j[k];
        a.verts[i] = .{
            .pos = readF32(3, doc, bin, prim.attributes.POSITION, i),
            .norm = readF32(3, doc, bin, prim.attributes.NORMAL, i),
            .joints = j_canon,
            .weights = readF32(4, doc, bin, prim.attributes.WEIGHTS_0, i),
        };
    }
    for (0..index_count) |i| {
        const b = readElem(doc, bin, prim.indices, i, 2);
        a.indices[i] = std.mem.readInt(u16, b[0..2], .little);
    }
    const joints = doc.skins[0].joints;
    for (0..joint_count) |ci| {
        const raw_ji = if (is_left) 24 - ci else ci;
        const node = doc.nodes[joints[raw_ji]];
        a.bind_pos[ci] = node.translation;
        a.bind_rot[ci] = v.unit(node.rotation);
    }
    a.ready = true;
    return a;
}

pub fn indicesOf(side: usize) []const u32 {
    return &ensureLoaded(side).indices;
}

const Skeleton = struct {
    pos: [joint_count]Vec3,
    rot: [joint_count]Quat,
};

fn applyChain(
    bp: *const [joint_count]Vec3,
    br: *const [joint_count]Quat,
    cp: *[joint_count]Vec3,
    cr: *[joint_count]Quat,
    ids: []const usize,
    deltas: []const Quat,
) void {
    for (ids, deltas, 0..) |ji, d_local, step| {
        if (step == 0) {
            cp[ji] = bp[ji];
            cr[ji] = v.unit(v.mul(br[ji], d_local));
        } else {
            const prev = ids[step - 1];
            const local_off = v.rotate(v.conj(br[prev]), v.sub(bp[ji], bp[prev]));
            const local_rot = v.mul(v.conj(br[prev]), br[ji]);
            cp[ji] = v.add(cp[prev], v.rotate(cr[prev], local_off));
            cr[ji] = v.unit(v.mul(v.mul(cr[prev], local_rot), d_local));
        }
    }
}

fn evalFinger(a: *const HandAsset, side: usize, fi: usize, fp: FingerPose, cup: f32, cp: *[joint_count]Vec3, cr: *[joint_count]Quat) void {
    const splay_sign: f32 = if (side == 0) -1.0 else 1.0;
    const base = 5 + fi * 5;
    // Ring (fi=2) and pinky (fi=3) metacarpals cup gently around the palmar arch (Taylor & Schwarz p. 32).
    const mc_cup: f32 = switch (fi) {
        2 => cup * 0.45,
        3 => cup,
        else => 0,
    };
    const mcp_rot = v.mul(v.axisAngle(.{ 0, 1, 0 }, splay_sign * fp.splay), v.axisAngle(.{ 1, 0, 0 }, -fp.mcp));
    applyChain(&a.bind_pos, &a.bind_rot, cp, cr, &.{ base, base + 1, base + 2, base + 3, base + 4 }, &.{
        v.axisAngle(.{ 1, 0, 0 }, -mc_cup),
        mcp_rot,
        v.axisAngle(.{ 1, 0, 0 }, -fp.pip),
        v.axisAngle(.{ 1, 0, 0 }, -fp.dip),
        v.identity,
    });
}

fn evalThumb(a: *const HandAsset, side: usize, pose: HandPose, cp: *[joint_count]Vec3, cr: *[joint_count]Quat) void {
    const splay_sign: f32 = if (side == 0) -1.0 else 1.0;
    // Anatomical thumb opposition: palmar abduction (+Y), axial pronation (+Z), then flexion (-X).
    const cmc_rot = v.mul(
        v.mul(
            v.axisAngle(.{ 0, 1, 0 }, splay_sign * pose.thumb_abduct),
            v.axisAngle(.{ 0, 0, 1 }, splay_sign * pose.thumb_roll),
        ),
        v.axisAngle(.{ 1, 0, 0 }, -pose.thumb_cmc),
    );
    applyChain(&a.bind_pos, &a.bind_rot, cp, cr, &.{ 1, 2, 3, 4 }, &.{
        cmc_rot,
        v.axisAngle(.{ 1, 0, 0 }, -pose.thumb_mcp),
        v.axisAngle(.{ 1, 0, 0 }, -pose.thumb_ip),
        v.identity,
    });
}

fn evalSkeleton(side: usize, pose: HandPose) Skeleton {
    const a = ensureLoaded(side);
    var sk: Skeleton = .{ .pos = a.bind_pos, .rot = a.bind_rot };
    evalThumb(a, side, pose, &sk.pos, &sk.rot);
    for (0..4) |fi| evalFinger(a, side, fi, pose.fingers[fi], pose.cup, &sk.pos, &sk.rot);
    return sk;
}

/// Minimum signed distance from a bone segment (a -> b in hand space) to the tool collider.
fn segmentClearance(tool_from_hand: v.Pose, col: GripCollider, p0_h: Vec3, p1_h: Vec3, bone_r: f32, skip_base: bool) f32 {
    const p0 = v.apply(tool_from_hand, p0_h);
    const p1 = v.apply(tool_from_hand, p1_h);
    var best: f32 = 1e6;
    if (skip_base) {
        inline for (.{ 0.65, 0.85, 1.0 }) |t| {
            const pt = v.add(p0, v.scale(v.sub(p1, p0), t));
            best = @min(best, col.sdf(pt) - bone_r);
        }
    } else {
        inline for (.{ 0.45, 0.72, 1.0 }) |t| {
            const pt = v.add(p0, v.scale(v.sub(p1, p0), t));
            best = @min(best, col.sdf(pt) - bone_r);
        }
    }
    return best;
}

fn fingerHits(
    a: *const HandAsset,
    side: usize,
    fi: usize,
    fp: FingerPose,
    cup: f32,
    tool_from_hand: v.Pose,
    col: GripCollider,
    from_seg: usize,
) bool {
    var cp = a.bind_pos;
    var cr = a.bind_rot;
    evalFinger(a, side, fi, fp, cup, &cp, &cr);
    const base = 5 + fi * 5;
    // Palmar skin radii minus ~2mm soft-tissue pad compression for a firm, snug grip
    const radii = [3]f32{ 0.0068, 0.0060, 0.0052 };
    for (from_seg..3) |s| {
        if (segmentClearance(tool_from_hand, col, cp[base + 1 + s], cp[base + 2 + s], radii[s], s == 0) <= 0.0) return true;
    }
    return false;
}

fn thumbHits(
    a: *const HandAsset,
    side: usize,
    pose: HandPose,
    tool_from_hand: v.Pose,
    col: GripCollider,
    finger_caps: []const GripShape,
    from_seg: usize,
) bool {
    var cp = a.bind_pos;
    var cr = a.bind_rot;
    evalThumb(a, side, pose, &cp, &cr);
    // Real measured GLB thumb radii so the thumb rests cleanly on the surface without clipping
    const radii = [2]f32{ 0.0110, 0.0095 };
    for (from_seg..2) |s| {
        const p0_h = cp[2 + s];
        const p1_h = cp[3 + s];
        if (segmentClearance(tool_from_hand, col, p0_h, p1_h, radii[s], false) <= 0.0) return true;
        // Also stop thumb cleanly against the curled index/middle fingers (no self-clipping!)
        const p0 = v.apply(tool_from_hand, p0_h);
        const p1 = v.apply(tool_from_hand, p1_h);
        for (finger_caps) |fc| {
            inline for (.{ 0.55, 0.80, 1.0 }) |t| {
                const pt = v.add(p0, v.scale(v.sub(p1, p0), t));
                if (fc.sdf(pt) - radii[s] <= 0.0) return true;
            }
        }
    }
    return false;
}

/// HL: Alyx style per-finger curl-to-contact solver using the exact 25-joint GLB skeleton.
pub fn solveGrip(side: usize, tool_from_hand: v.Pose, col: GripCollider, trigger: f32) HandPose {
    const a = ensureLoaded(side);
    var pose: HandPose = .{ .cup = if (col.style == .pencil) 0.06 else 0.14 };

    // Natural splay convergence toward palm center when gripping
    const base_splay = [4]f32{ 0.02, 0.0, -0.02, -0.05 };

    // 1. Solve the 4 fingers (index, middle, ring, pinky)
    for (0..4) |fi| {
        if (fi == 0 and col.style == .pistol and col.trigger_pos != null) {
            // Index finger aims onto the trigger and pulls smoothly back with `trigger`
            const t_pull = std.math.clamp(trigger, 0, 1);
            const trig_target = v.add(col.trigger_pos.?, .{ 0, 0, 0.010 * t_pull });
            var best_fp: FingerPose = .{ .mcp = 0.42, .pip = 0.55, .dip = 0.35, .splay = -0.04 };
            var best_err: f32 = 1e6;
            // Coarse-to-fine search over (mcp, pip) so the fingertip/distal pad lands right on the trigger
            var mcp_i: usize = 0;
            while (mcp_i <= 10) : (mcp_i += 1) {
                const mcp = 0.10 + 0.11 * @as(f32, @floatFromInt(mcp_i));
                var pip_i: usize = 0;
                while (pip_i <= 10) : (pip_i += 1) {
                    const pip = 0.15 + 0.13 * @as(f32, @floatFromInt(pip_i));
                    const fp: FingerPose = .{ .mcp = mcp, .pip = pip, .dip = pip * 0.62, .splay = -0.04 };
                    var cp = a.bind_pos;
                    var cr = a.bind_rot;
                    evalFinger(a, side, 0, fp, pose.cup, &cp, &cr);
                    // Contact pad on distal phalanx (70% from DIP to tip)
                    const pad_h = v.add(cp[8], v.scale(v.sub(cp[9], cp[8]), 0.65));
                    const pad_t = v.apply(tool_from_hand, pad_h);
                    const err = v.distance(pad_t, trig_target) + 0.08 * @abs(mcp - 0.50);
                    if (err < best_err) {
                        best_err = err;
                        best_fp = fp;
                    }
                }
            }
            pose.fingers[0] = best_fp;
            continue;
        }

        if (fi == 0 and col.style == .spray and col.trigger_pos != null) {
            // Index finger arches over the rim onto the top of the spray nozzle and depresses it
            const t_pull = std.math.clamp(trigger, 0, 1);
            const nozzle = v.add(col.trigger_pos.?, .{ 0, -0.004 * t_pull + 0.008, 0 });
            var best_fp: FingerPose = .{ .mcp = -0.15, .pip = 0.55, .dip = 0.45, .splay = -0.14 };
            var best_err: f32 = 1e6;
            var mcp_i: usize = 0;
            while (mcp_i <= 12) : (mcp_i += 1) {
                const mcp = -0.45 + 0.08 * @as(f32, @floatFromInt(mcp_i));
                var pip_i: usize = 0;
                while (pip_i <= 12) : (pip_i += 1) {
                    const pip = 0.10 + 0.11 * @as(f32, @floatFromInt(pip_i));
                    const fp: FingerPose = .{ .mcp = mcp, .pip = pip, .dip = pip * 0.70, .splay = -0.14 };
                    var cp = a.bind_pos;
                    var cr = a.bind_rot;
                    evalFinger(a, side, 0, fp, pose.cup, &cp, &cr);
                    const pad_h = v.add(cp[8], v.scale(v.sub(cp[9], cp[8]), 0.65));
                    const tip_t = v.apply(tool_from_hand, pad_h);
                    const err = v.distance(tip_t, nozzle);
                    if (err < best_err) {
                        best_err = err;
                        best_fp = fp;
                    }
                }
            }
            pose.fingers[0] = best_fp;
            continue;
        }

        if (col.style == .pencil and fi >= 2) {
            // Ring & pinky gently tuck into the palm during tripod writing grip
            pose.fingers[fi] = if (fi == 2)
                .{ .mcp = 1.05, .pip = 1.25, .dip = 0.68, .splay = -0.02 }
            else
                .{ .mcp = 1.15, .pip = 1.32, .dip = 0.72, .splay = -0.04 };
            continue;
        }

        // Sequential HL: Alyx curl-to-contact: MCP -> PIP -> DIP
        const splay = if (col.style == .pencil and fi == 0) @as(f32, -0.04) else base_splay[fi];
        const max_mcp: f32 = if (col.style == .pencil) 1.05 else 1.42;
        const max_pip: f32 = if (col.style == .pencil) 1.10 else 1.62;
        const max_dip: f32 = if (col.style == .pencil) 0.65 else 1.25;

        // Stage A: Curl MCP (with coupled PIP/DIP) until any phalanx contacts the handle
        var lo: f32 = 0.05;
        var hi: f32 = max_mcp;
        for (0..8) |_| {
            const mid = 0.5 * (lo + hi);
            const fp: FingerPose = .{ .mcp = mid, .pip = @min(mid * 0.85, max_pip), .dip = @min(mid * 0.55, max_dip), .splay = splay };
            if (fingerHits(a, side, fi, fp, pose.cup, tool_from_hand, col, 0)) hi = mid else lo = mid;
        }
        const mcp = lo;

        // Stage B: Lock MCP, curl PIP (with coupled DIP) until intermediate or distal phalanx contacts
        lo = @min(mcp * 0.65, max_pip);
        hi = max_pip;
        for (0..8) |_| {
            const mid = 0.5 * (lo + hi);
            const fp: FingerPose = .{ .mcp = mcp, .pip = mid, .dip = @min(mid * 0.62, max_dip), .splay = splay };
            if (fingerHits(a, side, fi, fp, pose.cup, tool_from_hand, col, 1)) hi = mid else lo = mid;
        }
        const pip = lo;

        // Stage C: Lock MCP & PIP, curl DIP until fingertip contacts
        lo = @min(pip * 0.45, max_dip);
        hi = max_dip;
        for (0..7) |_| {
            const mid = 0.5 * (lo + hi);
            const fp: FingerPose = .{ .mcp = mcp, .pip = pip, .dip = mid, .splay = splay };
            if (fingerHits(a, side, fi, fp, pose.cup, tool_from_hand, col, 2)) hi = mid else lo = mid;
        }
        pose.fingers[fi] = .{ .mcp = mcp, .pip = pip, .dip = lo, .splay = splay };
    }

    // 2. Build self-collision capsules for the solved index & middle fingers (so thumb wraps cleanly over them)
    const sk = evalSkeleton(side, pose);
    var f_caps: [4]GripShape = undefined;
    var f_cap_count: usize = 0;
    if (col.style != .pencil) {
        // Index intermediate+distal and middle intermediate+distal
        for ([_]usize{ 0, 1 }) |fi| {
            const base = 5 + fi * 5;
            f_caps[f_cap_count] = .{ .capsule = .{
                .a = v.apply(tool_from_hand, sk.pos[base + 2]),
                .b = v.apply(tool_from_hand, sk.pos[base + 3]),
                .r = 0.0085,
            } };
            f_cap_count += 1;
            f_caps[f_cap_count] = .{ .capsule = .{
                .a = v.apply(tool_from_hand, sk.pos[base + 3]),
                .b = v.apply(tool_from_hand, sk.pos[base + 4]),
                .r = 0.0072,
            } };
            f_cap_count += 1;
        }
    }

    // 3. Solve opposed thumb: palmar abduction + axial pronation, then curl CMC -> MCP -> IP cleanly to contact (no forced clip)
    switch (col.style) {
        .power => {
            pose.thumb_abduct = 0.22;
            pose.thumb_roll = 0.56;
        },
        .pistol => {
            pose.thumb_abduct = 0.28;
            pose.thumb_roll = 0.48;
        },
        .spray => {
            pose.thumb_abduct = 0.34;
            pose.thumb_roll = 0.46;
        },
        .pencil => {
            pose.thumb_abduct = 0.42;
            pose.thumb_roll = 0.64;
        },
    }

    const caps = f_caps[0..f_cap_count];
    // Thumb CMC curl (start at 0.0 so thumb never forces through the handle)
    var t_lo: f32 = 0.0;
    var t_hi: f32 = if (col.style == .pencil) 0.96 else 0.90;
    for (0..8) |_| {
        const mid = 0.5 * (t_lo + t_hi);
        pose.thumb_cmc = mid;
        pose.thumb_mcp = mid * 0.55;
        pose.thumb_ip = mid * 0.45;
        if (thumbHits(a, side, pose, tool_from_hand, col, caps, 0)) t_hi = mid else t_lo = mid;
    }
    pose.thumb_cmc = t_lo;

    // Thumb MCP curl
    t_lo = 0.0;
    t_hi = 1.00;
    for (0..8) |_| {
        const mid = 0.5 * (t_lo + t_hi);
        pose.thumb_mcp = mid;
        pose.thumb_ip = mid * 0.55;
        if (thumbHits(a, side, pose, tool_from_hand, col, caps, 0)) t_hi = mid else t_lo = mid;
    }
    pose.thumb_mcp = t_lo;

    // Thumb IP curl
    t_lo = 0.0;
    t_hi = 1.10;
    for (0..7) |_| {
        const mid = 0.5 * (t_lo + t_hi);
        pose.thumb_ip = mid;
        if (thumbHits(a, side, pose, tool_from_hand, col, caps, 1)) t_hi = mid else t_lo = mid;
    }
    pose.thumb_ip = t_lo;

    return pose;
}

/// Evaluates the 25-joint WebXR skeleton and writes linear-blend-skinned vertices into `out`.
/// `forearm_dir_local` is the unit direction from wrist to elbow in hand-local space;
/// wrist cuff vertices (y > 0.042) smoothly bend onto this axis so the wrist joins the forearm cleanly.
pub fn skin(side: usize, pose: HandPose, forearm_dir_local: Vec3, out: *[vertex_count]Vertex) void {
    const a = ensureLoaded(side);
    const sk = evalSkeleton(side, pose);

    // Compute per-joint delta transform: current * inverse(bind)
    var d_pos: [joint_count]Vec3 = undefined;
    var d_rot: [joint_count]Quat = undefined;
    for (0..joint_count) |ji| {
        const dr = v.unit(v.mul(sk.rot[ji], v.conj(a.bind_rot[ji])));
        d_rot[ji] = dr;
        d_pos[ji] = v.sub(sk.pos[ji], v.rotate(dr, a.bind_pos[ji]));
    }

    // Smooth wrist-to-forearm bend around the anatomical wrist pivot (eliminates chopped-off wrist rim)
    const pivot: Vec3 = .{ if (side == 0) -wrist_pos[0] else wrist_pos[0], wrist_pos[1], wrist_pos[2] };
    const wrist_bend = v.fromTo(.{ 0, 1, 0 }, forearm_dir_local);

    // 4-bone Linear Blend Skinning + smooth wrist-cuff bend into forearm
    for (a.verts, out) |sv, *dst| {
        var pos: Vec3 = .{ 0, 0, 0 };
        var norm: Vec3 = .{ 0, 0, 0 };
        for (0..4) |k| {
            const w = sv.weights[k];
            if (w <= 0) continue;
            const j = sv.joints[k];
            const p = v.add(d_pos[j], v.rotate(d_rot[j], sv.pos));
            const n = v.rotate(d_rot[j], sv.norm);
            pos = v.add(pos, v.scale(p, w));
            norm = v.add(norm, v.scale(n, w));
        }
        if (sv.pos[1] > 0.040) {
            const u = std.math.clamp((sv.pos[1] - 0.040) / 0.032, 0.0, 1.0);
            const s = u * u * (3.0 - 2.0 * u);
            const q = v.nlerp(v.identity, wrist_bend, s);
            const rel = v.sub(pos, pivot);
            // Slightly tuck the very rim (y > 0.062) inward by ~8% so it nests cleanly inside the forearm/band
            const tuck = 1.0 - 0.10 * std.math.clamp((sv.pos[1] - 0.060) / 0.018, 0.0, 1.0);
            const rel_tucked: Vec3 = .{ rel[0] * tuck, rel[1], rel[2] * tuck };
            pos = v.add(pivot, v.rotate(q, rel_tucked));
            norm = v.rotate(q, norm);
        }
        dst.* = .{ .position = pos, .normal = v.normalize(norm) };
    }
}

/// Smooth tapered forearm and wristband lofts (proportioned to match the GLB wrist oval rx=0.020, rz=0.027).
fn buildLoft(comptime n_rings: usize, comptime prof: [n_rings][3]f32) struct { v: [n_rings * 21]Vertex, i: [(n_rings - 1) * 20 * 6]u32 } {
    @setEvalBranchQuota(100_000);
    const seg = 20;
    var verts: [n_rings * (seg + 1)]Vertex = undefined;
    var inds: [(n_rings - 1) * seg * 6]u32 = undefined;
    for (0..n_rings) |r| {
        for (0..seg + 1) |c| {
            const u = @as(f32, @floatFromInt(c % seg)) / seg * std.math.tau;
            const cu = @cos(u);
            const su = @sin(u);
            const p: Vec3 = .{ prof[r][1] * cu, prof[r][0], prof[r][2] * su };
            const n = if (prof[r][1] == 0) Vec3{ 0, if (r == 0) -1 else 1, 0 } else v.normalize(.{ cu / prof[r][1], 0, su / prof[r][2] });
            verts[r * (seg + 1) + c] = .{ .position = p, .normal = n };
        }
    }
    var k: usize = 0;
    const w: u32 = seg + 1;
    for (0..n_rings - 1) |r| {
        for (0..seg) |c| {
            const a: u32 = @intCast(r * (seg + 1) + c);
            inds[k..][0..6].* = .{ a, a + 1, a + w + 1, a, a + w + 1, a + w };
            k += 6;
        }
    }
    return .{ .v = verts, .i = inds };
}

// Anatomical forearm profile: oval wrist (rx=0.020, rz=0.027) -> slender mid-forearm (0.032x0.036) -> elbow (0.035x0.037)
const forearm_data = buildLoft(7, .{
    .{ -0.54, 0.000, 0.000 },
    .{ -0.50, 0.033, 0.035 },
    .{ -0.22, 0.035, 0.038 },
    .{ 0.08, 0.030, 0.034 },
    .{ 0.34, 0.023, 0.029 },
    .{ 0.50, 0.020, 0.027 },
    .{ 0.54, 0.000, 0.000 },
});
const band_data = buildLoft(5, .{
    .{ -0.5, 0.020, 0.027 },
    .{ -0.35, 0.024, 0.031 },
    .{ 0.0, 0.025, 0.032 },
    .{ 0.35, 0.024, 0.031 },
    .{ 0.5, 0.020, 0.027 },
});

pub const forearm: scene_types.Shape = .{ .key = @as(u64, 0xF16) << 32 | 3, .vertices = &forearm_data.v, .indices = &forearm_data.i };
pub const band: scene_types.Shape = .{ .key = @as(u64, 0xF16) << 32 | 7, .vertices = &band_data.v, .indices = &band_data.i };
