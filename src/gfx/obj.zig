//! Pure-Zig Wavefront `.obj` mesh loader (`phosphor.gfx.obj`).
//!
//! Designed for loading low-poly Blender `.obj` exports (via `@embedFile` or
//! runtime file reads) directly into `ThreeDRenderer`:
//! - Parses `v` (positions), `vt` (optional UVs), and `f` (triangles, quads,
//!   and n-gons via fan triangulation; supports `v`, `v/vt`, `v//vn`, `v/vt/vn`,
//!   and negative relative indices).
//! - Auto-centers around the bounding-box midpoint and normalizes scale to
//!   `target_radius` (`1.45`) so any Blender export fits the 3D viewport cleanly.
//! - Generates spherical fallback UVs when `vt` is omitted so Dither 3D works
//!   on every mesh.
//! - Extracts deduplicated wireframe `edges` from faces.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Vec3 = struct {
    x: f32,
    y: f32,
    z: f32,
};

pub const UV = @Vector(2, f32);
pub const Tri = [3]u16;
pub const Edge = [2]u16;

pub const ObjMesh = struct {
    verts: []Vec3,
    uvs: []UV,
    tris: []Tri,
    edges: []Edge,
    bound_radius: f32,

    pub fn deinit(self: *ObjMesh, allocator: Allocator) void {
        allocator.free(self.verts);
        allocator.free(self.uvs);
        allocator.free(self.tris);
        allocator.free(self.edges);
        self.* = .{
            .verts = &.{},
            .uvs = &.{},
            .tris = &.{},
            .edges = &.{},
            .bound_radius = 1.0,
        };
    }

    /// Parse Wavefront `.obj` text into a centered, normalized `ObjMesh`.
    pub fn parse(allocator: Allocator, source: []const u8) !ObjMesh {
        return parseWithRadius(allocator, source, 1.45);
    }

    /// Parse Wavefront `.obj` text and normalize its bounding radius to `target_radius`.
    pub fn parseWithRadius(allocator: Allocator, source: []const u8, target_radius: f32) !ObjMesh {
        var verts: std.ArrayListUnmanaged(Vec3) = .empty;
        defer verts.deinit(allocator);

        var texcoords: std.ArrayListUnmanaged(UV) = .empty;
        defer texcoords.deinit(allocator);

        var tris: std.ArrayListUnmanaged(Tri) = .empty;
        defer tris.deinit(allocator);

        var vert_uvs: std.ArrayListUnmanaged(?UV) = .empty;
        defer vert_uvs.deinit(allocator);

        var face_verts: std.ArrayListUnmanaged(u16) = .empty;
        defer face_verts.deinit(allocator);

        var edge_set: std.AutoHashMapUnmanaged(u32, void) = .empty;
        defer edge_set.deinit(allocator);

        var edges: std.ArrayListUnmanaged(Edge) = .empty;
        defer edges.deinit(allocator);

        var lines = std.mem.splitScalar(u8, source, '\n');
        while (lines.next()) |raw_line| {
            const line = std.mem.trim(u8, raw_line, " \t\r");
            if (line.len == 0 or line[0] == '#') continue;

            var toks = std.mem.tokenizeAny(u8, line, " \t");
            const head = toks.next() orelse continue;

            if (std.mem.eql(u8, head, "v")) {
                const xs = toks.next() orelse continue;
                const ys = toks.next() orelse continue;
                const zs = toks.next() orelse continue;
                const x = std.fmt.parseFloat(f32, xs) catch continue;
                const y = std.fmt.parseFloat(f32, ys) catch continue;
                const z = std.fmt.parseFloat(f32, zs) catch continue;
                if (!std.math.isFinite(x) or !std.math.isFinite(y) or !std.math.isFinite(z)) continue;
                if (verts.items.len >= 65535) return error.MeshTooLarge;
                try verts.append(allocator, .{ .x = x, .y = y, .z = z });
                try vert_uvs.append(allocator, null);
            } else if (std.mem.eql(u8, head, "vt")) {
                const us = toks.next() orelse continue;
                const vs = toks.next() orelse continue;
                const u = std.fmt.parseFloat(f32, us) catch continue;
                const v = std.fmt.parseFloat(f32, vs) catch continue;
                if (!std.math.isFinite(u) or !std.math.isFinite(v)) continue;
                try texcoords.append(allocator, .{ u, v });
            } else if (std.mem.eql(u8, head, "f")) {
                face_verts.clearRetainingCapacity();
                while (toks.next()) |tok| {
                    const parsed = parseFaceToken(tok, verts.items.len, texcoords.items.len) orelse continue;
                    try face_verts.append(allocator, parsed.v_idx);
                    if (parsed.vt_idx) |vt_i| {
                        if (vert_uvs.items[parsed.v_idx] == null) {
                            vert_uvs.items[parsed.v_idx] = texcoords.items[vt_i];
                        }
                    }
                }
                const n = face_verts.items.len;
                if (n < 3) continue;

                // Fan triangulation: (0, i, i+1)
                const v0 = face_verts.items[0];
                for (1..n - 1) |i| {
                    const v1 = face_verts.items[i];
                    const v2 = face_verts.items[i + 1];
                    if (v0 != v1 and v1 != v2 and v2 != v0) {
                        try tris.append(allocator, .{ v0, v1, v2 });
                    }
                }

                // Extract perimeter edges of the polygon for clean wireframe rendering
                for (0..n) |i| {
                    const a = face_verts.items[i];
                    const b = face_verts.items[(i + 1) % n];
                    if (a == b) continue;
                    const lo: u16 = @min(a, b);
                    const hi: u16 = @max(a, b);
                    const key: u32 = (@as(u32, lo) << 16) | @as(u32, hi);
                    const gop = try edge_set.getOrPut(allocator, key);
                    if (!gop.found_existing) {
                        try edges.append(allocator, .{ lo, hi });
                    }
                }
            }
        }

        if (verts.items.len == 0 or tris.items.len == 0) {
            return error.EmptyMesh;
        }

        // Center around bounding-box midpoint & normalize bounding radius
        var min_v = verts.items[0];
        var max_v = verts.items[0];
        for (verts.items[1..]) |v| {
            min_v.x = @min(min_v.x, v.x);
            min_v.y = @min(min_v.y, v.y);
            min_v.z = @min(min_v.z, v.z);
            max_v.x = @max(max_v.x, v.x);
            max_v.y = @max(max_v.y, v.y);
            max_v.z = @max(max_v.z, v.z);
        }
        const cx = (min_v.x + max_v.x) * 0.5;
        const cy = (min_v.y + max_v.y) * 0.5;
        const cz = (min_v.z + max_v.z) * 0.5;

        var max_r2: f32 = 0.0;
        for (verts.items) |*v| {
            v.x -= cx;
            v.y -= cy;
            v.z -= cz;
            const r2 = v.x * v.x + v.y * v.y + v.z * v.z;
            if (r2 > max_r2) max_r2 = r2;
        }

        const raw_r = @sqrt(max_r2);
        const norm_r = if (target_radius > 0.0) target_radius else 1.45;
        if (raw_r > 1e-6) {
            const scale = norm_r / raw_r;
            for (verts.items) |*v| {
                v.x *= scale;
                v.y *= scale;
                v.z *= scale;
            }
        }

        // Build final UVs (use parsed `vt` when available, otherwise spherical projection)
        const out_uvs = try allocator.alloc(UV, verts.items.len);
        errdefer allocator.free(out_uvs);
        for (verts.items, 0..) |v, i| {
            if (vert_uvs.items[i]) |uv| {
                out_uvs[i] = uv;
            } else {
                const len = @max(@sqrt(v.x * v.x + v.y * v.y + v.z * v.z), 1e-6);
                const u = 0.5 + std.math.atan2(v.z, v.x) / std.math.tau;
                const w = 0.5 - std.math.asin(std.math.clamp(v.y / len, -1.0, 1.0)) / std.math.pi;
                out_uvs[i] = .{ u, w };
            }
        }

        const out_verts = try verts.toOwnedSlice(allocator);
        errdefer allocator.free(out_verts);
        const out_tris = try tris.toOwnedSlice(allocator);
        errdefer allocator.free(out_tris);
        const out_edges = try edges.toOwnedSlice(allocator);
        errdefer allocator.free(out_edges);

        return .{
            .verts = out_verts,
            .uvs = out_uvs,
            .tris = out_tris,
            .edges = out_edges,
            .bound_radius = if (raw_r > 1e-6) norm_r else 1.0,
        };
    }
};

const FaceVertex = struct {
    v_idx: u16,
    vt_idx: ?usize,
};

fn resolveObjIndex(raw: i64, count: usize) ?usize {
    if (raw == 0 or count == 0) return null;
    if (raw > 0) {
        const idx: usize = @intCast(raw - 1);
        return if (idx < count) idx else null;
    }
    const back: usize = @intCast(-raw);
    return if (back <= count) count - back else null;
}

fn parseFaceToken(tok: []const u8, vert_count: usize, vt_count: usize) ?FaceVertex {
    var parts = std.mem.splitScalar(u8, tok, '/');
    const v_str = parts.next() orelse return null;
    const v_raw = std.fmt.parseInt(i64, v_str, 10) catch return null;
    const v_idx = resolveObjIndex(v_raw, vert_count) orelse return null;

    var vt_idx: ?usize = null;
    if (parts.next()) |vt_str| {
        if (vt_str.len > 0) {
            if (std.fmt.parseInt(i64, vt_str, 10)) |vt_raw| {
                vt_idx = resolveObjIndex(vt_raw, vt_count);
            } else |_| {}
        }
    }
    return .{
        .v_idx = @intCast(v_idx),
        .vt_idx = vt_idx,
    };
}

// ─────────────────────────────────────────────────────────────────────────────
// Tests
// ─────────────────────────────────────────────────────────────────────────────

test "ObjMesh parses quads, triangulates, normalizes, and deduplicates edges" {
    const cube_obj =
        \\# Simple unit cube exported from Blender
        \\v 0 0 0
        \\v 2 0 0
        \\v 2 2 0
        \\v 0 2 0
        \\v 0 0 2
        \\v 2 0 2
        \\v 2 2 2
        \\v 0 2 2
        \\vt 0.0 0.0
        \\vt 1.0 0.0
        \\vt 1.0 1.0
        \\vt 0.0 1.0
        \\f 1/1 2/2 3/3 4/4
        \\f 5/1 8/4 7/3 6/2
        \\f 1/1 5/2 6/3 2/4
        \\f 2/1 6/2 7/3 3/4
        \\f 3/1 7/2 8/3 4/4
        \\f 4/1 8/2 5/3 1/4
    ;

    var mesh = try ObjMesh.parse(std.testing.allocator, cube_obj);
    defer mesh.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(usize, 8), mesh.verts.len);
    try std.testing.expectEqual(@as(usize, 8), mesh.uvs.len);
    try std.testing.expectEqual(@as(usize, 12), mesh.tris.len);
    try std.testing.expectEqual(@as(usize, 12), mesh.edges.len);
    try std.testing.expectApproxEqAbs(@as(f32, 1.45), mesh.bound_radius, 0.01);
}

test "ObjMesh supports negative relative indices and spherical fallback UVs" {
    const tri_obj =
        \\v -1 0 0
        \\v  1 0 0
        \\v  0 2 0
        \\f -3 -2 -1
    ;
    var mesh = try ObjMesh.parse(std.testing.allocator, tri_obj);
    defer mesh.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(usize, 3), mesh.verts.len);
    try std.testing.expectEqual(@as(usize, 1), mesh.tris.len);
    try std.testing.expectEqual(@as(usize, 3), mesh.edges.len);
    for (mesh.uvs) |uv| {
        try std.testing.expect(std.math.isFinite(uv[0]));
        try std.testing.expect(std.math.isFinite(uv[1]));
    }
}

test "ObjMesh rejects empty input cleanly" {
    try std.testing.expectError(error.EmptyMesh, ObjMesh.parse(std.testing.allocator, "# only comments\n"));
}
