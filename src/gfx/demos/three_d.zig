//! Interactive Rotating 3D Multi-Renderer widget (`ThreeDRenderer`).
//!
//! Renders procedural 3D meshes (cube, octahedron, torus) with perspective
//! projection, backface culling, Lambertian + specular lighting, z-buffered
//! flat shading, and depth-cued wireframes onto a reusable `Surface`, then
//! encodes the result through any of the 5 swappable terminal `Encoder`s.

const std = @import("std");
const Allocator = std.mem.Allocator;

const surface_mod = @import("../surface.zig");
const encoders_mod = @import("../encoders.zig");
const dither_mod = @import("../dither.zig");
const post_mod = @import("../post.zig");
const obj_mod = @import("../obj.zig");
const gradient_mod = @import("../../gradient.zig");

const STARFIGHTER_OBJ_BYTES = @embedFile("../meshes/starfighter.obj");
const TREFOIL_OBJ_BYTES = @embedFile("../meshes/trefoil.obj");
const ROCKET_OBJ_BYTES = @embedFile("../meshes/rocket.obj");
const CRYSTAL_OBJ_BYTES = @embedFile("../meshes/crystal.obj");
const layout = @import("../../layout.zig");
const render_commands = @import("../../render_commands.zig");

pub const Surface = surface_mod.Surface;
pub const Rgba = surface_mod.Rgba;
pub const DepthBuffer = surface_mod.DepthBuffer;
pub const Encoder = encoders_mod.Encoder;
pub const encodeToCommands = encoders_mod.encodeToCommands;
pub const Palette = gradient_mod.Palette;
pub const Gradient = gradient_mod.Gradient;
pub const Rgb = gradient_mod.Rgb;
pub const LayoutNode = layout.LayoutNode;
pub const LocalWidgetVTable = layout.LocalWidgetVTable;
pub const Size = layout.Size;
pub const Sizing = layout.Sizing;
pub const DrawCommand = render_commands.DrawCommand;

/// Selectable 3D mesh geometry (built-in comptime meshes + embedded/custom Wavefront `.obj`).
pub const MeshKind = enum {
    cube,
    octahedron,
    torus,
    starfighter,
    trefoil,
    rocket,
    crystal,
    custom,

    pub fn name(self: MeshKind) []const u8 {
        return switch (self) {
            .cube => "Cube",
            .octahedron => "Octahedron",
            .torus => "Torus",
            .starfighter => "Starfighter",
            .trefoil => "Trefoil",
            .rocket => "Rocket",
            .crystal => "Crystal",
            .custom => "Custom OBJ",
        };
    }

    pub fn next(self: MeshKind) MeshKind {
        return switch (self) {
            .cube => .octahedron,
            .octahedron => .torus,
            .torus => .starfighter,
            .starfighter => .trefoil,
            .trefoil => .rocket,
            .rocket => .crystal,
            .crystal => .cube,
            .custom => .cube,
        };
    }

    pub fn prev(self: MeshKind) MeshKind {
        return switch (self) {
            .cube => .crystal,
            .octahedron => .cube,
            .torus => .octahedron,
            .starfighter => .torus,
            .trefoil => .starfighter,
            .rocket => .trefoil,
            .crystal => .rocket,
            .custom => .crystal,
        };
    }
};

/// Animated procedural 3D surface & environment effects composable with any mesh/encoder.
pub const SurfaceFx = enum {
    none,
    palette_cycle,
    fire,
    water,

    pub fn name(self: SurfaceFx) []const u8 {
        return switch (self) {
            .none => "Off",
            .palette_cycle => "PaletteCycle",
            .fire => "Fire",
            .water => "Water",
        };
    }

    pub fn next(self: SurfaceFx) SurfaceFx {
        return switch (self) {
            .none => .palette_cycle,
            .palette_cycle => .fire,
            .fire => .water,
            .water => .none,
        };
    }

    pub fn prev(self: SurfaceFx) SurfaceFx {
        return switch (self) {
            .none => .water,
            .palette_cycle => .none,
            .fire => .palette_cycle,
            .water => .fire,
        };
    }
};

/// Selectable surface/edge shading style.
pub const ShadingMode = enum {
    shaded_wire,
    solid,
    wireframe,

    pub fn name(self: ShadingMode) []const u8 {
        return switch (self) {
            .shaded_wire => "Shaded+Wire",
            .solid => "Solid",
            .wireframe => "Wireframe",
        };
    }

    pub fn next(self: ShadingMode) ShadingMode {
        return switch (self) {
            .shaded_wire => .solid,
            .solid => .wireframe,
            .wireframe => .shaded_wire,
        };
    }

    pub fn prev(self: ShadingMode) ShadingMode {
        return switch (self) {
            .shaded_wire => .wireframe,
            .solid => .shaded_wire,
            .wireframe => .solid,
        };
    }
};

// ─────────────────────────────────────────────────────────────────────────────
// 3D Math & Comptime Mesh Geometry
// ─────────────────────────────────────────────────────────────────────────────

const Vec3 = struct {
    x: f32,
    y: f32,
    z: f32,

    inline fn sub(a: Vec3, b: Vec3) Vec3 {
        return .{ .x = a.x - b.x, .y = a.y - b.y, .z = a.z - b.z };
    }

    inline fn add(a: Vec3, b: Vec3) Vec3 {
        return .{ .x = a.x + b.x, .y = a.y + b.y, .z = a.z + b.z };
    }

    inline fn dot(a: Vec3, b: Vec3) f32 {
        return a.x * b.x + a.y * b.y + a.z * b.z;
    }

    inline fn cross(a: Vec3, b: Vec3) Vec3 {
        return .{
            .x = a.y * b.z - a.z * b.y,
            .y = a.z * b.x - a.x * b.z,
            .z = a.x * b.y - a.y * b.x,
        };
    }

    inline fn normalize(v: Vec3) Vec3 {
        const len_sq = dot(v, v);
        if (len_sq <= 1e-12) return .{ .x = 0, .y = 0, .z = 1 };
        const inv = 1.0 / @sqrt(len_sq);
        return .{ .x = v.x * inv, .y = v.y * inv, .z = v.z * inv };
    }
};

const Tri = [3]u16;
const Edge = [2]u16;

const MeshData = struct {
    verts: []const Vec3,
    uvs: []const dither_mod.UV,
    tris: []const Tri,
    edges: []const Edge,
    bound_radius: f32,
};

// Classic 12-triangle cube with crisp 12 outer edges.
const CUBE_S: f32 = 0.92;
const CUBE_VERTS = [_]Vec3{
    .{ .x = -CUBE_S, .y = -CUBE_S, .z = CUBE_S }, // 0: front-bottom-left
    .{ .x = CUBE_S, .y = -CUBE_S, .z = CUBE_S }, // 1: front-bottom-right
    .{ .x = CUBE_S, .y = CUBE_S, .z = CUBE_S }, // 2: front-top-right
    .{ .x = -CUBE_S, .y = CUBE_S, .z = CUBE_S }, // 3: front-top-left
    .{ .x = -CUBE_S, .y = -CUBE_S, .z = -CUBE_S }, // 4: back-bottom-left
    .{ .x = CUBE_S, .y = -CUBE_S, .z = -CUBE_S }, // 5: back-bottom-right
    .{ .x = CUBE_S, .y = CUBE_S, .z = -CUBE_S }, // 6: back-top-right
    .{ .x = -CUBE_S, .y = CUBE_S, .z = -CUBE_S }, // 7: back-top-left
};

const CUBE_UVS = [_]dither_mod.UV{
    .{ 0.0, 0.0 }, .{ 1.0, 0.0 }, .{ 1.0, 1.0 }, .{ 0.0, 1.0 },
    .{ 1.0, 0.0 }, .{ 0.0, 0.0 }, .{ 0.0, 1.0 }, .{ 1.0, 1.0 },
};

const CUBE_TRIS = [_]Tri{
    .{ 0, 1, 2 }, .{ 0, 2, 3 }, // Front (+Z)
    .{ 5, 4, 7 }, .{ 5, 7, 6 }, // Back (-Z)
    .{ 1, 5, 6 }, .{ 1, 6, 2 }, // Right (+X)
    .{ 4, 0, 3 }, .{ 4, 3, 7 }, // Left (-X)
    .{ 3, 2, 6 }, .{ 3, 6, 7 }, // Top (+Y)
    .{ 4, 5, 1 }, .{ 4, 1, 0 }, // Bottom (-Y)
};

const CUBE_EDGES = [_]Edge{
    .{ 0, 1 }, .{ 1, 2 }, .{ 2, 3 }, .{ 3, 0 }, // Front face
    .{ 4, 5 }, .{ 5, 6 }, .{ 6, 7 }, .{ 7, 4 }, // Back face
    .{ 0, 4 }, .{ 1, 5 }, .{ 2, 6 }, .{ 3, 7 }, // Pillars
};

// 8-triangle diamond crystal octahedron.
const OCTA_R: f32 = 1.42;
const OCTA_VERTS = [_]Vec3{
    .{ .x = 0.0, .y = OCTA_R, .z = 0.0 }, // 0: top
    .{ .x = 0.0, .y = -OCTA_R, .z = 0.0 }, // 1: bottom
    .{ .x = OCTA_R, .y = 0.0, .z = 0.0 }, // 2: +X
    .{ .x = 0.0, .y = 0.0, .z = OCTA_R }, // 3: +Z
    .{ .x = -OCTA_R, .y = 0.0, .z = 0.0 }, // 4: -X
    .{ .x = 0.0, .y = 0.0, .z = -OCTA_R }, // 5: -Z
};

const OCTA_UVS = [_]dither_mod.UV{
    .{ 0.5, 1.0 }, .{ 0.5, 0.0 },
    .{ 0.0, 0.5 }, .{ 0.5, 0.5 }, .{ 1.0, 0.5 }, .{ 0.5, 0.5 },
};

const OCTA_TRIS = [_]Tri{
    .{ 0, 3, 2 }, .{ 0, 4, 3 }, .{ 0, 5, 4 }, .{ 0, 2, 5 }, // Upper pyramid
    .{ 1, 2, 3 }, .{ 1, 3, 4 }, .{ 1, 4, 5 }, .{ 1, 5, 2 }, // Lower pyramid
};

const OCTA_EDGES = [_]Edge{
    .{ 0, 2 }, .{ 0, 3 }, .{ 0, 4 }, .{ 0, 5 }, // Upper ribs
    .{ 1, 2 }, .{ 1, 3 }, .{ 1, 4 }, .{ 1, 5 }, // Lower ribs
    .{ 2, 3 }, .{ 3, 4 }, .{ 4, 5 }, .{ 5, 2 }, // Equator
};

// Procedurally generated torus detail tiers (from retro 12x8 low-poly up to silky-round 48x32).
const TORUS_MAJOR_R: f32 = 1.05;
const TORUS_MINOR_R: f32 = 0.44;

fn TorusMesh(comptime major_segs: usize, comptime minor_segs: usize) type {
    return struct {
        const vert_count: usize = major_segs * minor_segs;
        const tri_count: usize = major_segs * minor_segs * 2;
        const edge_count: usize = major_segs * minor_segs * 2;

        const verts: [vert_count]Vec3 = blk: {
            @setEvalBranchQuota(200_000);
            var out: [vert_count]Vec3 = undefined;
            const two_pi: f32 = std.math.tau;
            for (0..major_segs) |i| {
                const u = two_pi * @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(major_segs));
                const cu = @cos(u);
                const su = @sin(u);
                for (0..minor_segs) |j| {
                    const v = two_pi * @as(f32, @floatFromInt(j)) / @as(f32, @floatFromInt(minor_segs));
                    const cv = @cos(v);
                    const sv = @sin(v);
                    const ring_r = TORUS_MAJOR_R + TORUS_MINOR_R * cv;
                    out[i * minor_segs + j] = .{
                        .x = ring_r * cu,
                        .y = TORUS_MINOR_R * sv,
                        .z = ring_r * su,
                    };
                }
            }
            break :blk out;
        };

        const tris: [tri_count]Tri = blk: {
            @setEvalBranchQuota(200_000);
            var out: [tri_count]Tri = undefined;
            var idx: usize = 0;
            for (0..major_segs) |i| {
                const i_next = (i + 1) % major_segs;
                for (0..minor_segs) |j| {
                    const j_next = (j + 1) % minor_segs;
                    const a: u16 = @intCast(i * minor_segs + j);
                    const b: u16 = @intCast(i * minor_segs + j_next);
                    const c: u16 = @intCast(i_next * minor_segs + j_next);
                    const d: u16 = @intCast(i_next * minor_segs + j);
                    out[idx] = .{ a, b, c };
                    out[idx + 1] = .{ a, c, d };
                    idx += 2;
                }
            }
            break :blk out;
        };

        const edges: [edge_count]Edge = blk: {
            @setEvalBranchQuota(200_000);
            var out: [edge_count]Edge = undefined;
            var idx: usize = 0;
            for (0..major_segs) |i| {
                const i_next = (i + 1) % major_segs;
                for (0..minor_segs) |j| {
                    const j_next = (j + 1) % minor_segs;
                    const a: u16 = @intCast(i * minor_segs + j);
                    const b: u16 = @intCast(i * minor_segs + j_next);
                    const d: u16 = @intCast(i_next * minor_segs + j);
                    out[idx] = .{ a, b }; // Minor ring
                    out[idx + 1] = .{ a, d }; // Major ring
                    idx += 2;
                }
            }
            break :blk out;
        };

        const uvs: [vert_count]dither_mod.UV = blk: {
            @setEvalBranchQuota(200_000);
            var out: [vert_count]dither_mod.UV = undefined;
            for (0..major_segs) |i| {
                const u = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(major_segs)) * 2.5;
                for (0..minor_segs) |j| {
                    const v = @as(f32, @floatFromInt(j)) / @as(f32, @floatFromInt(minor_segs));
                    out[i * minor_segs + j] = .{ u, v };
                }
            }
            break :blk out;
        };

        const data = MeshData{
            .verts = &verts,
            .uvs = &uvs,
            .tris = &tris,
            .edges = &edges,
            .bound_radius = TORUS_MAJOR_R + TORUS_MINOR_R,
        };
    };
}

const TorusLow = TorusMesh(12, 8);
const TorusMed = TorusMesh(16, 10);
const TorusSmooth = TorusMesh(24, 16);
const TorusHigh = TorusMesh(36, 24);
const TorusUltra = TorusMesh(48, 32);

pub const TORUS_DETAIL_LEVELS: u8 = 5;
const TORUS_DETAIL_LABELS = [TORUS_DETAIL_LEVELS][]const u8{
    "12x8",
    "16x10",
    "24x16",
    "36x24",
    "48x32",
};

const MAX_VERTS: usize = TorusUltra.vert_count;
const MAX_EDGES: usize = TorusUltra.edge_count;

fn meshData(kind: MeshKind, torus_detail: u8) MeshData {
    return switch (kind) {
        .cube => .{
            .verts = &CUBE_VERTS,
            .uvs = &CUBE_UVS,
            .tris = &CUBE_TRIS,
            .edges = &CUBE_EDGES,
            .bound_radius = CUBE_S * 1.7320508,
        },
        .octahedron => .{
            .verts = &OCTA_VERTS,
            .uvs = &OCTA_UVS,
            .tris = &OCTA_TRIS,
            .edges = &OCTA_EDGES,
            .bound_radius = OCTA_R,
        },
        .torus, .starfighter, .trefoil, .rocket, .crystal, .custom => switch (@min(torus_detail, TORUS_DETAIL_LEVELS - 1)) {
            0 => TorusLow.data,
            1 => TorusMed.data,
            2 => TorusSmooth.data,
            3 => TorusHigh.data,
            else => TorusUltra.data,
        },
    };
}

const RotMatrix = struct {
    m00: f32,
    m01: f32,
    m02: f32,
    m10: f32,
    m11: f32,
    m12: f32,
    m20: f32,
    m21: f32,
    m22: f32,

    /// Combined Rz * Ry * Rx rotation matrix.
    fn fromEuler(rx: f32, ry: f32, rz: f32) RotMatrix {
        const cx = @cos(rx);
        const sx = @sin(rx);
        const cy = @cos(ry);
        const sy = @sin(ry);
        const cz = @cos(rz);
        const sz = @sin(rz);

        return .{
            .m00 = cz * cy,
            .m01 = cz * sy * sx - sz * cx,
            .m02 = cz * sy * cx + sz * sx,
            .m10 = sz * cy,
            .m11 = sz * sy * sx + cz * cx,
            .m12 = sz * sy * cx - cz * sx,
            .m20 = -sy,
            .m21 = cy * sx,
            .m22 = cy * cx,
        };
    }

    inline fn apply(self: RotMatrix, v: Vec3) Vec3 {
        return .{
            .x = self.m00 * v.x + self.m01 * v.y + self.m02 * v.z,
            .y = self.m10 * v.x + self.m11 * v.y + self.m12 * v.z,
            .z = self.m20 * v.x + self.m21 * v.y + self.m22 * v.z,
        };
    }
};

const ProjectedVertex = struct {
    world: Vec3,
    sx: f32,
    sy: f32,
    depth: f32,
    uv: dither_mod.UV,
    inv_w: f32,
};

const DepthEdge = struct {
    a: u16,
    b: u16,
    avg_depth: f32,
};

inline fn wrapAngle(angle: f32) f32 {
    if (!std.math.isFinite(angle)) return 0.0;
    const tau: f32 = std.math.tau;
    var a = @mod(angle, tau);
    if (a < 0.0) a += tau;
    return a;
}

inline fn rgbToRgba(c: Rgb) Rgba {
    return Rgba.rgb(c.r, c.g, c.b);
}

// ─────────────────────────────────────────────────────────────────────────────
// ThreeDRenderer Widget
// ─────────────────────────────────────────────────────────────────────────────

pub const ThreeDRenderer = struct {
    pub const DEFAULT_ROT_X: f32 = 0.55;
    pub const DEFAULT_ROT_Y: f32 = 0.0;
    pub const DEFAULT_ROT_Z: f32 = 0.25;

    /// Terminal cell height-to-width physical aspect ratio (~2:1 in standard terminals).
    const CELL_ASPECT: f32 = 2.0;
    const CAMERA_DIST: f32 = 4.2;
    const FOV_SCALE: f32 = 2.25;

    surface: Surface,
    depth: DepthBuffer,
    wash: dither_mod.WashBuffer,
    post_buffer: post_mod.PostBuffer,
    post_preset: post_mod.Preset = .none,
    allocator: Allocator,
    starfighter_mesh: ?obj_mod.ObjMesh = null,
    trefoil_mesh: ?obj_mod.ObjMesh = null,
    rocket_mesh: ?obj_mod.ObjMesh = null,
    crystal_mesh: ?obj_mod.ObjMesh = null,
    custom_mesh: ?obj_mod.ObjMesh = null,
    proj_scratch: std.ArrayListUnmanaged(ProjectedVertex) = .empty,
    edge_scratch: std.ArrayListUnmanaged(DepthEdge) = .empty,
    surface_fx: SurfaceFx = .none,
    fx_time: f32 = 0.0,
    fire_heat: std.ArrayListUnmanaged(f32) = .empty,
    fire_heat_next: std.ArrayListUnmanaged(f32) = .empty,
    fire_w: u16 = 0,
    fire_h: u16 = 0,
    fx_rng: u64 = 0x517cc1b727220a95,
    encoder: Encoder = .quadrant,
    mesh: MeshKind = .torus,
    torus_detail: u8 = 1,
    shading: ShadingMode = .solid,
    palette: Palette = .plasma,
    dither_mode: dither_mod.DitherMode = .none,
    dot_scale: f32 = 4.0,
    rot_x: f32 = DEFAULT_ROT_X,
    rot_y: f32 = DEFAULT_ROT_Y,
    rot_z: f32 = DEFAULT_ROT_Z,
    zoom: f32 = 1.0,
    brightness: f32 = 0.0,
    contrast: f32 = 1.0,
    auto_rotate: bool = false,
    dragging: bool = false,
    last_drag_x: u16 = 0,
    last_drag_y: u16 = 0,

    pub fn init(allocator: Allocator) ThreeDRenderer {
        return .{
            .surface = Surface.init(allocator),
            .depth = DepthBuffer.init(allocator),
            .wash = dither_mod.WashBuffer.init(allocator),
            .post_buffer = post_mod.PostBuffer.init(allocator),
            .allocator = allocator,
            .starfighter_mesh = obj_mod.ObjMesh.parse(allocator, STARFIGHTER_OBJ_BYTES) catch null,
            .trefoil_mesh = obj_mod.ObjMesh.parse(allocator, TREFOIL_OBJ_BYTES) catch null,
            .rocket_mesh = obj_mod.ObjMesh.parse(allocator, ROCKET_OBJ_BYTES) catch null,
            .crystal_mesh = obj_mod.ObjMesh.parse(allocator, CRYSTAL_OBJ_BYTES) catch null,
        };
    }

    pub fn deinit(self: *ThreeDRenderer) void {
        if (self.custom_mesh) |*m| m.deinit(self.allocator);
        if (self.crystal_mesh) |*m| m.deinit(self.allocator);
        if (self.rocket_mesh) |*m| m.deinit(self.allocator);
        if (self.trefoil_mesh) |*m| m.deinit(self.allocator);
        if (self.starfighter_mesh) |*m| m.deinit(self.allocator);
        self.fire_heat.deinit(self.allocator);
        self.fire_heat_next.deinit(self.allocator);
        self.proj_scratch.deinit(self.allocator);
        self.edge_scratch.deinit(self.allocator);
        self.post_buffer.deinit();
        self.wash.deinit();
        self.surface.deinit();
        self.depth.deinit();
    }

    pub fn nextSurfaceFx(self: *ThreeDRenderer) void {
        self.surface_fx = self.surface_fx.next();
        if (self.surface_fx == .fire) {
            @memset(self.fire_heat.items, 0.0);
        }
    }

    pub fn prevSurfaceFx(self: *ThreeDRenderer) void {
        self.surface_fx = self.surface_fx.prev();
        if (self.surface_fx == .fire) {
            @memset(self.fire_heat.items, 0.0);
        }
    }

    /// Parse and attach any Wavefront `.obj` mesh (e.g. exported from Blender) and switch to `.custom`.
    pub fn loadObj(self: *ThreeDRenderer, obj_source: []const u8) !void {
        const parsed = try obj_mod.ObjMesh.parse(self.allocator, obj_source);
        if (self.custom_mesh) |*old| old.deinit(self.allocator);
        self.custom_mesh = parsed;
        self.mesh = .custom;
    }

    fn resolveMeshData(self: *const ThreeDRenderer) MeshData {
        const obj_ptr: ?*const obj_mod.ObjMesh = switch (self.mesh) {
            .starfighter => if (self.starfighter_mesh) |*m| m else null,
            .trefoil => if (self.trefoil_mesh) |*m| m else null,
            .rocket => if (self.rocket_mesh) |*m| m else null,
            .crystal => if (self.crystal_mesh) |*m| m else null,
            .custom => if (self.custom_mesh) |*m| m else null,
            else => null,
        };
        if (obj_ptr) |m| {
            return .{
                .verts = @ptrCast(m.verts),
                .uvs = m.uvs,
                .tris = m.tris,
                .edges = m.edges,
                .bound_radius = m.bound_radius,
            };
        }
        return meshData(if (self.mesh == .cube or self.mesh == .octahedron) self.mesh else .torus, self.torus_detail);
    }

    pub fn nextPostPreset(self: *ThreeDRenderer) void {
        self.post_preset = self.post_preset.next();
    }

    /// Smoothly advance rotation angles when `auto_rotate` is enabled and not dragging,
    /// and advance `fx_time` for animated `SurfaceFx` (`palette_cycle`, `fire`, `water`).
    pub fn tick(self: *ThreeDRenderer, dt: f32) void {
        if (!std.math.isFinite(dt) or dt <= 0.0) return;
        const step = @min(dt, 0.25);
        if (self.surface_fx != .none) {
            self.fx_time += step;
        }
        if (!self.auto_rotate or self.dragging) return;
        self.rot_y = wrapAngle(self.rot_y + step * 1.15);
        self.rot_x = wrapAngle(self.rot_x + step * 0.42);
        self.rot_z = wrapAngle(self.rot_z + step * 0.18);
    }

    /// Interactively orbit the 3D object by `(dx, dy)` radians (mouse drag or arrow keys).
    pub fn orbitBy(self: *ThreeDRenderer, dx: f32, dy: f32) void {
        if (std.math.isFinite(dx)) {
            self.rot_y = wrapAngle(self.rot_y + dx);
        }
        if (std.math.isFinite(dy)) {
            self.rot_x = wrapAngle(self.rot_x + dy);
        }
    }

    pub fn nextMesh(self: *ThreeDRenderer) void {
        self.mesh = self.mesh.next();
    }

    pub fn prevMesh(self: *ThreeDRenderer) void {
        self.mesh = self.mesh.prev();
    }

    /// Cycle torus mesh resolution upward (12x8 -> 16x10 -> 24x16 -> 36x24 -> 48x32 -> 12x8).
    pub fn nextTorusDetail(self: *ThreeDRenderer) void {
        self.torus_detail = (self.torus_detail + 1) % TORUS_DETAIL_LEVELS;
    }

    /// Cycle torus mesh resolution downward.
    pub fn prevTorusDetail(self: *ThreeDRenderer) void {
        self.torus_detail = if (self.torus_detail == 0) TORUS_DETAIL_LEVELS - 1 else self.torus_detail - 1;
    }

    pub fn torusDetailLabel(self: *const ThreeDRenderer) []const u8 {
        return TORUS_DETAIL_LABELS[@min(self.torus_detail, TORUS_DETAIL_LEVELS - 1)];
    }

    pub fn nextEncoder(self: *ThreeDRenderer) void {
        self.encoder = self.encoder.next();
    }

    pub fn prevEncoder(self: *ThreeDRenderer) void {
        self.encoder = self.encoder.prev();
    }

    pub fn nextShading(self: *ThreeDRenderer) void {
        self.shading = self.shading.next();
    }

    pub fn prevShading(self: *ThreeDRenderer) void {
        self.shading = self.shading.prev();
    }

    pub fn nextPalette(self: *ThreeDRenderer) void {
        self.palette = self.palette.next();
    }

    pub fn prevPalette(self: *ThreeDRenderer) void {
        self.palette = self.palette.prev();
    }

    pub fn nextDither(self: *ThreeDRenderer) void {
        self.dither_mode = self.dither_mode.next();
    }

    pub fn prevDither(self: *ThreeDRenderer) void {
        self.dither_mode = self.dither_mode.prev();
    }

    pub fn adjustDotScale(self: *ThreeDRenderer, delta: f32) void {
        if (!std.math.isFinite(delta)) return;
        self.dot_scale = std.math.clamp(self.dot_scale + delta, 1.5, 10.0);
    }

    pub fn toggleAutoRotate(self: *ThreeDRenderer) void {
        self.auto_rotate = !self.auto_rotate;
    }

    pub fn zoomBy(self: *ThreeDRenderer, factor: f32) void {
        if (!std.math.isFinite(factor) or factor <= 0.0) return;
        self.zoom = std.math.clamp(self.zoom * factor, 0.25, 6.0);
    }

    pub fn adjustBrightness(self: *ThreeDRenderer, delta: f32) void {
        if (!std.math.isFinite(delta)) return;
        self.brightness = std.math.clamp(self.brightness + delta, -0.5, 0.5);
    }

    pub fn adjustContrast(self: *ThreeDRenderer, delta: f32) void {
        if (!std.math.isFinite(delta)) return;
        self.contrast = std.math.clamp(self.contrast + delta, 0.4, 2.5);
    }

    /// Reset orientation, zoom, brightness/contrast, and interaction flags back to defaults.
    pub fn reset(self: *ThreeDRenderer) void {
        self.rot_x = DEFAULT_ROT_X;
        self.rot_y = DEFAULT_ROT_Y;
        self.rot_z = DEFAULT_ROT_Z;
        self.zoom = 1.0;
        self.brightness = 0.0;
        self.contrast = 1.0;
        self.auto_rotate = false;
        self.dragging = false;
        self.last_drag_x = 0;
        self.last_drag_y = 0;
    }

    /// Rasterize the active 3D mesh into `self.surface` sized for `(cell_w, cell_h)`.
    /// Performs zero reallocation when surface pixel dimensions are unchanged.
    pub fn renderToSurface(self: *ThreeDRenderer, cell_w: u16, cell_h: u16) !void {
        const ppc = self.encoder.pixelsPerCell();
        const px_w_u32 = @as(u32, cell_w) * @as(u32, ppc.x);
        const px_h_u32 = @as(u32, cell_h) * @as(u32, ppc.y);
        const px_w: u16 = @intCast(@min(px_w_u32, std.math.maxInt(u16)));
        const px_h: u16 = @intCast(@min(px_h_u32, std.math.maxInt(u16)));

        try self.surface.resize(px_w, px_h);
        try self.depth.resize(px_w, px_h);

        if (px_w == 0 or px_h == 0) return;

        self.surface.clear(Rgba.transparent);
        self.depth.clear(std.math.inf(f32));
        const uses_wash = self.dither_mode.usesWash();
        if (uses_wash) {
            try self.wash.resize(px_w, px_h);
            self.wash.clear();
        }

        const data = self.resolveMeshData();
        const rot = RotMatrix.fromEuler(self.rot_x, self.rot_y, self.rot_z);

        // Compute aspect-corrected projection scale in physical cell units (1 cell = 1.0w x 2.0h).
        const phys_w = @as(f32, @floatFromInt(cell_w));
        const phys_h = @as(f32, @floatFromInt(cell_h)) * CELL_ASPECT;
        const min_phys = @min(phys_w, phys_h);
        const half_w = @as(f32, @floatFromInt(px_w)) * 0.5;
        // In Water Reflection mode, lift the mesh slightly above the reflective water plane
        const half_h = @as(f32, @floatFromInt(px_h)) * (if (self.surface_fx == .water) @as(f32, 0.37) else @as(f32, 0.5));

        const base_scale = min_phys * (if (self.surface_fx == .water) @as(f32, 0.34) else @as(f32, 0.44)) * self.zoom;
        const scale_x = base_scale * @as(f32, @floatFromInt(ppc.x));
        const scale_y = base_scale * (@as(f32, @floatFromInt(ppc.y)) / CELL_ASPECT);

        // Transform and perspective-project all vertices into reusable scratch storage (zero per-frame allocs).
        try self.proj_scratch.resize(self.allocator, data.verts.len);
        const projected = self.proj_scratch.items;
        for (data.verts, 0..) |v, idx| {
            const world = rot.apply(v);
            const z_cam = @max(CAMERA_DIST - world.z, 0.25);
            const persp = FOV_SCALE / z_cam;
            projected[idx] = .{
                .world = world,
                .sx = half_w + world.x * persp * scale_x,
                .sy = half_h - world.y * persp * scale_y,
                .depth = z_cam,
                .uv = data.uvs[idx],
                .inv_w = 1.0 / z_cam,
            };
        }

        const grad = self.palette.gradient();
        const cam_pos = Vec3{ .x = 0.0, .y = 0.0, .z = CAMERA_DIST };
        const light_dir = comptime Vec3.normalize(.{ .x = 0.45, .y = 0.72, .z = 0.53 });

        // 1. Z-buffered flat-shaded triangles (for `.solid` and `.shaded_wire`).
        if (self.shading == .solid or self.shading == .shaded_wire) {
            for (data.tris) |tri| {
                const p0 = projected[tri[0]];
                const p1 = projected[tri[1]];
                const p2 = projected[tri[2]];

                const e1 = Vec3.sub(p1.world, p0.world);
                const e2 = Vec3.sub(p2.world, p0.world);
                const normal = Vec3.normalize(Vec3.cross(e1, e2));

                // Backface culling in view space (camera at +Z looking toward origin).
                const view_vec = Vec3.sub(cam_pos, p0.world);
                if (Vec3.dot(normal, view_vec) <= 0.0) continue;

                // Directional Lambertian diffuse + subtle Blinn-Phong highlight.
                const diffuse = @max(@as(f32, 0.0), Vec3.dot(normal, light_dir));
                const view_dir = Vec3.normalize(view_vec);
                const half_vec = Vec3.normalize(Vec3.add(light_dir, view_dir));
                const spec_base = @max(@as(f32, 0.0), Vec3.dot(normal, half_vec));
                const spec_sq = spec_base * spec_base;
                const spec = spec_sq * spec_sq * spec_sq * spec_sq;

                // Slightly reserve top highlight headroom in `shaded_wire` so wireframe edges pop.
                const raw_intensity = if (self.shading == .shaded_wire)
                    std.math.clamp(0.14 + 0.66 * diffuse + 0.10 * spec, 0.0, 0.90)
                else
                    std.math.clamp(0.18 + 0.72 * diffuse + 0.10 * spec, 0.0, 1.0);
                const intensity = std.math.clamp((raw_intensity - 0.5) * self.contrast + 0.5 + self.brightness, 0.0, 1.0);
                const sample_t = if (self.surface_fx == .palette_cycle) blk_pc: {
                    const avg_y = (p0.world.y + p1.world.y + p2.world.y) * (1.0 / 3.0);
                    var cyc = @mod(intensity * 0.65 + self.fx_time * 0.48 + avg_y * 0.24, 1.0);
                    if (cyc < 0.0) cyc += 1.0;
                    break :blk_pc cyc;
                } else intensity;

                const fill_rgb = grad.sample(sample_t);
                if (self.dither_mode == .none) {
                    const fill_color = rgbToRgba(fill_rgb);
                    self.surface.fillTriangleZ(
                        self.depth.values,
                        p0.sx,
                        p0.sy,
                        p0.depth,
                        p1.sx,
                        p1.sy,
                        p1.depth,
                        p2.sx,
                        p2.sy,
                        p2.depth,
                        fill_color,
                    );
                } else {
                    self.fillTriangleDithered(p0, p1, p2, fill_rgb, uses_wash);
                }
            }
            if (uses_wash) {
                const dark_ink: f32 = if (self.dither_mode == .fractal_ink) 0.16 else 0.0;
                self.wash.applyToSurface(&self.surface, 0.35, dark_ink);
            }
        }

        // 2. Wireframe edges (depth-tested bright edges for `shaded_wire`, depth-cued lines for `wireframe`).
        switch (self.shading) {
            .solid => {},
            .shaded_wire => {
                const wire_color = rgbToRgba(grad.sample(1.0));
                for (data.edges) |edge| {
                    const pa = projected[edge[0]];
                    const pb = projected[edge[1]];
                    self.drawLineZ(pa.sx, pa.sy, pa.depth, pb.sx, pb.sy, pb.depth, wire_color);
                }
            },
            .wireframe => {
                const edge_count = data.edges.len;
                try self.edge_scratch.resize(self.allocator, edge_count);
                const sorted = self.edge_scratch.items;
                for (data.edges, 0..) |edge, i| {
                    const pa = projected[edge[0]];
                    const pb = projected[edge[1]];
                    sorted[i] = .{
                        .a = edge[0],
                        .b = edge[1],
                        .avg_depth = 0.5 * (pa.depth + pb.depth),
                    };
                }

                // Painter's order: draw farthest edges first so closer bright edges stay on top.
                std.mem.sort(DepthEdge, sorted[0..edge_count], {}, struct {
                    fn lessThan(_: void, lhs: DepthEdge, rhs: DepthEdge) bool {
                        return lhs.avg_depth > rhs.avg_depth;
                    }
                }.lessThan);

                const near_z = CAMERA_DIST - data.bound_radius;
                const far_z = CAMERA_DIST + data.bound_radius;
                const inv_span = 1.0 / @max(far_z - near_z, 0.001);

                for (sorted[0..edge_count]) |de| {
                    const pa = projected[de.a];
                    const pb = projected[de.b];
                    const closeness = 1.0 - std.math.clamp((de.avg_depth - near_z) * inv_span, 0.0, 1.0);
                    const t = 0.28 + 0.72 * closeness;
                    const edge_color = rgbToRgba(grad.sample(t));

                    self.surface.drawLine(
                        @intFromFloat(@round(pa.sx)),
                        @intFromFloat(@round(pa.sy)),
                        @intFromFloat(@round(pb.sx)),
                        @intFromFloat(@round(pb.sy)),
                        edge_color,
                    );
                }
            },
        }

        // 3. Animated environmental surface FX (Fire / Water Reflection)
        switch (self.surface_fx) {
            .fire => try self.applyFireFx(),
            .water => self.applyWaterFx(),
            else => {},
        }
    }

    inline fn nextFxRand(self: *ThreeDRenderer) u32 {
        var x = self.fx_rng;
        x ^= x << 13;
        x ^= x >> 7;
        x ^= x << 17;
        self.fx_rng = x;
        return @truncate(x >> 32);
    }

    fn fireColor(heat: f32) Rgba {
        const h = std.math.clamp(heat, 0.0, 1.0);
        if (h < 0.06) return Rgba.transparent;
        if (h < 0.35) {
            const t = (h - 0.06) / 0.29;
            return Rgba.rgb(@intFromFloat(180.0 * t + 35.0), @intFromFloat(25.0 * t), 4);
        } else if (h < 0.72) {
            const t = (h - 0.35) / 0.37;
            return Rgba.rgb(@intFromFloat(215.0 + 40.0 * t), @intFromFloat(25.0 + 165.0 * t), @intFromFloat(4.0 + 16.0 * t));
        } else {
            const t = (h - 0.72) / 0.28;
            return Rgba.rgb(255, @intFromFloat(190.0 + 65.0 * t), @intFromFloat(20.0 + 215.0 * t));
        }
    }

    /// Cellular Doom-style fire rising directly off the rendered 3D mesh silhouette!
    fn applyFireFx(self: *ThreeDRenderer) !void {
        const w: usize = self.surface.width;
        const h: usize = self.surface.height;
        if (w < 3 or h < 3) return;
        const total = w * h;
        if (self.fire_w != self.surface.width or self.fire_h != self.surface.height) {
            try self.fire_heat.resize(self.allocator, total);
            try self.fire_heat_next.resize(self.allocator, total);
            @memset(self.fire_heat.items, 0.0);
            self.fire_w = self.surface.width;
            self.fire_h = self.surface.height;
        }
        const heat = self.fire_heat.items;
        const next = self.fire_heat_next.items;

        // Seed blazing heat from every opaque pixel of the 3D mesh (hottest on lower half & silhouette)
        for (0..h) |y| {
            const row_off = y * w;
            const y_bias: f32 = 0.72 + 0.28 * (@as(f32, @floatFromInt(y)) / @as(f32, @floatFromInt(h)));
            for (0..w) |x| {
                const p = self.surface.pixels[row_off + x];
                if (p.a > 0) {
                    const jitter = @as(f32, @floatFromInt(self.nextFxRand() & 255)) / 255.0;
                    const seed_h = std.math.clamp(y_bias * (0.72 + 0.35 * jitter), 0.0, 1.0);
                    if (seed_h > heat[row_off + x]) heat[row_off + x] = seed_h;
                }
            }
        }

        // Propagate heat upward with turbulent sideways drift & cooling (2 substeps for tall lively flames)
        for (0..2) |_| {
            @memset(next, 0.0);
            for (0..h - 1) |y| {
                const dst_row = y * w;
                const src_row = (y + 1) * w;
                const src_row2 = if (y + 2 < h) (y + 2) * w else src_row;
                for (0..w) |x| {
                    const r = self.nextFxRand();
                    const wind: isize = @as(isize, @intCast(r % 3)) - 1;
                    const sx: usize = @intCast(std.math.clamp(@as(isize, @intCast(x)) + wind, 0, @as(isize, @intCast(w - 1))));
                    const xl = if (x > 0) x - 1 else 0;
                    const xr = if (x + 1 < w) x + 1 else w - 1;
                    const avg = (heat[src_row + sx] * 2.1 + heat[src_row + xl] + heat[src_row + xr] + heat[src_row2 + sx] * 0.9) * 0.2;
                    const cool = 0.032 + 0.048 * (@as(f32, @floatFromInt((r >> 8) & 255)) / 255.0);
                    next[dst_row + x] = @max(0.0, avg - cool);
                }
            }
            @memcpy(heat, next);
        }

        // Composite glowing flames behind/around the 3D mesh (and add subtle warm rim glow onto dark mesh pixels)
        for (0..total) |i| {
            const fh = heat[i];
            if (fh <= 0.06) continue;
            const fc = fireColor(fh);
            const cur = self.surface.pixels[i];
            if (cur.a == 0) {
                self.surface.pixels[i] = fc;
            } else if (fh > 0.45) {
                // Subtle additive heat bloom on the mesh silhouette
                const blend: f32 = (fh - 0.45) * 0.35;
                self.surface.pixels[i] = Rgba.rgb(
                    @intFromFloat(@min(255.0, @as(f32, @floatFromInt(cur.r)) + @as(f32, @floatFromInt(fc.r)) * blend)),
                    @intFromFloat(@min(255.0, @as(f32, @floatFromInt(cur.g)) + @as(f32, @floatFromInt(fc.g)) * blend)),
                    @intFromFloat(@min(255.0, @as(f32, @floatFromInt(cur.b)) + @as(f32, @floatFromInt(fc.b)) * blend)),
                );
            }
        }
    }

    /// Animated reflective water plane in the lower third with sinusoidal ripples & cyan caustics.
    fn applyWaterFx(self: *ThreeDRenderer) void {
        const w: usize = self.surface.width;
        const h: usize = self.surface.height;
        if (w < 4 or h < 8) return;
        const water_y: usize = (h * 64) / 100;
        const water_h: f32 = @floatFromInt(@max(h - water_y, 1));

        for (water_y..h) |y| {
            const dy = y - water_y;
            const fdy: f32 = @floatFromInt(dy);
            const depth_t = fdy / water_h;
            const src_y_i: isize = @as(isize, @intCast(water_y)) - @as(isize, @intCast(dy)) - 1;
            const wave_amp = 1.0 + depth_t * 4.5;
            const phase = fdy * 0.45 - self.fx_time * 5.2;

            for (0..w) |x| {
                const fx: f32 = @floatFromInt(x);
                const ripple = @sin(phase + fx * 0.12) * wave_amp + @cos(fdy * 0.72 + self.fx_time * 3.8 - fx * 0.08) * (wave_amp * 0.35);
                const sx: usize = @intCast(std.math.clamp(@as(isize, @intCast(x)) + @as(isize, @intFromFloat(@round(ripple))), 0, @as(isize, @intCast(w - 1))));

                // Base deep-water gradient + animated caustic shimmer
                const caustic = @max(0.0, @sin(fx * 0.22 + self.fx_time * 3.1 + fdy * 0.35) * @cos(fx * 0.17 - self.fx_time * 2.4 - fdy * 0.28));
                const shimmer = caustic * caustic * (1.0 - depth_t * 0.55);
                var r: f32 = 6.0 + 18.0 * shimmer;
                var g: f32 = 24.0 + 52.0 * shimmer + (1.0 - depth_t) * 16.0;
                var b: f32 = 42.0 + 78.0 * shimmer + (1.0 - depth_t) * 28.0;

                // Horizon waterline sparkle on top row
                if (dy == 0) {
                    const hl = 0.4 + 0.6 * (0.5 + 0.5 * @sin(fx * 0.28 + self.fx_time * 4.0));
                    r += 45.0 * hl;
                    g += 110.0 * hl;
                    b += 135.0 * hl;
                }

                // Reflected 3D mesh pixel from above the waterline
                if (src_y_i >= 0 and src_y_i < @as(isize, @intCast(water_y))) {
                    const ref = self.surface.pixels[@as(usize, @intCast(src_y_i)) * w + sx];
                    if (ref.a > 0) {
                        const atten = (0.72 - 0.42 * depth_t);
                        r = r * 0.38 + @as(f32, @floatFromInt(ref.r)) * atten * 0.78;
                        g = g * 0.38 + @as(f32, @floatFromInt(ref.g)) * atten * 0.94;
                        b = b * 0.38 + @as(f32, @floatFromInt(ref.b)) * atten * 1.05;
                    }
                }

                self.surface.pixels[y * w + x] = Rgba.rgb(
                    @intFromFloat(std.math.clamp(r, 0.0, 255.0)),
                    @intFromFloat(std.math.clamp(g, 0.0, 255.0)),
                    @intFromFloat(std.math.clamp(b, 0.0, 255.0)),
                );
            }
        }
    }

    inline fn uvAt(a: ProjectedVertex, b: ProjectedVertex, c: ProjectedVertex, w1: f32, w2: f32) dither_mod.UV {
        const w3 = 1.0 - w1 - w2;
        const denom = @max(1e-12, w1 * a.inv_w + w2 * b.inv_w + w3 * c.inv_w);
        const num = a.uv * @as(dither_mod.UV, @splat(w1 * a.inv_w)) +
            b.uv * @as(dither_mod.UV, @splat(w2 * b.inv_w)) +
            c.uv * @as(dither_mod.UV, @splat(w3 * c.inv_w));
        return num / @as(dither_mod.UV, @splat(denom));
    }

    /// Perspective-correct UV + screen-space Jacobian triangle rasterizer for
    /// surface-anchored fractal 3D halftone dithering, Bayer, and Wash/Ink modes.
    fn fillTriangleDithered(
        self: *ThreeDRenderer,
        a: ProjectedVertex,
        b: ProjectedVertex,
        c: ProjectedVertex,
        fill_rgb: Rgb,
        uses_wash: bool,
    ) void {
        if (self.surface.width == 0 or self.surface.height == 0) return;
        const den = (b.sy - c.sy) * (a.sx - c.sx) + (c.sx - b.sx) * (a.sy - c.sy);
        if (@abs(den) < 0.01) return;
        const inv_den = 1.0 / den;

        const sw: i32 = self.surface.width;
        const sh: i32 = self.surface.height;
        const min_x: i32 = @intFromFloat(@max(@as(f32, 0.0), @floor(@min(a.sx, @min(b.sx, c.sx)))));
        const max_x: i32 = @intFromFloat(@min(@as(f32, @floatFromInt(sw - 1)), @ceil(@max(a.sx, @max(b.sx, c.sx)))));
        const min_y: i32 = @intFromFloat(@max(@as(f32, 0.0), @floor(@min(a.sy, @min(b.sy, c.sy)))));
        const max_y: i32 = @intFromFloat(@min(@as(f32, @floatFromInt(sh - 1)), @ceil(@max(a.sy, @max(b.sy, c.sy)))));
        if (min_x > max_x or min_y > max_y) return;

        const dw1_dx = (b.sy - c.sy) * inv_den;
        const dw2_dx = (c.sy - a.sy) * inv_den;
        const dw1_dy = (c.sx - b.sx) * inv_den;
        const dw2_dy = (a.sx - c.sx) * inv_den;
        const stride: usize = self.surface.width;

        var py: i32 = min_y;
        while (py <= max_y) : (py += 1) {
            const fy: f32 = @floatFromInt(py);
            var px: i32 = min_x;
            while (px <= max_x) : (px += 1) {
                const fx: f32 = @floatFromInt(px);
                const w1 = ((b.sy - c.sy) * (fx - c.sx) + (c.sx - b.sx) * (fy - c.sy)) * inv_den;
                const w2 = ((c.sy - a.sy) * (fx - c.sx) + (a.sx - c.sx) * (fy - c.sy)) * inv_den;
                const w3 = 1.0 - w1 - w2;
                if (w1 >= 0.0 and w2 >= 0.0 and w3 >= 0.0) {
                    const z = w1 * a.depth + w2 * b.depth + w3 * c.depth;
                    const idx = @as(usize, @intCast(py)) * stride + @as(usize, @intCast(px));
                    if (uses_wash) {
                        self.wash.add(@intCast(px), @intCast(py), fill_rgb, CAMERA_DIST - z);
                    }
                    if (z < self.depth.values[idx]) {
                        self.depth.values[idx] = z;
                        const uv = uvAt(a, b, c, w1, w2);
                        const d_uv_x = uvAt(a, b, c, w1 + dw1_dx, w2 + dw2_dx) - uv;
                        const d_uv_y = uvAt(a, b, c, w1 + dw1_dy, w2 + dw2_dy) - uv;
                        const toned = dither_mod.applyTone(
                            self.dither_mode,
                            fill_rgb,
                            px,
                            py,
                            .{ @as(f64, uv[0]), @as(f64, uv[1]) },
                            d_uv_x,
                            d_uv_y,
                            self.dot_scale,
                        );
                        self.surface.pixels[idx] = Rgba.rgb(toned.r, toned.g, toned.b);
                    }
                }
            }
        }
    }

    /// Depth-tested line rasterizer used in `shaded_wire` so occluded back edges
    /// stay hidden behind closer triangles while visible edges render cleanly on top.
    fn drawLineZ(
        self: *ThreeDRenderer,
        x0: f32,
        y0: f32,
        z0: f32,
        x1: f32,
        y1: f32,
        z1: f32,
        color: Rgba,
    ) void {
        if (color.a == 0 or self.surface.width == 0 or self.surface.height == 0) return;

        const dx = x1 - x0;
        const dy = y1 - y0;
        const max_delta = @max(@abs(dx), @abs(dy));
        const max_steps: usize = @as(usize, @max(self.surface.width, self.surface.height)) * 2 + 4;
        const steps: usize = @min(@as(usize, @intFromFloat(@ceil(max_delta))), max_steps);

        const sw: i32 = self.surface.width;
        const sh: i32 = self.surface.height;
        const stride: usize = self.surface.width;
        const depth_bias: f32 = 0.08;

        if (steps == 0) {
            const px: i32 = @intFromFloat(@round(x0));
            const py: i32 = @intFromFloat(@round(y0));
            if (px >= 0 and py >= 0 and px < sw and py < sh) {
                const idx: usize = @as(usize, @intCast(py)) * stride + @as(usize, @intCast(px));
                if (z0 - depth_bias <= self.depth.values[idx]) {
                    self.surface.setPixel(px, py, color);
                }
            }
            return;
        }

        const inv_steps = 1.0 / @as(f32, @floatFromInt(steps));
        for (0..steps + 1) |s| {
            const t = @as(f32, @floatFromInt(s)) * inv_steps;
            const px: i32 = @intFromFloat(@round(x0 + dx * t));
            const py: i32 = @intFromFloat(@round(y0 + dy * t));
            if (px < 0 or py < 0 or px >= sw or py >= sh) continue;

            const z = z0 + (z1 - z0) * t;
            const idx: usize = @as(usize, @intCast(py)) * stride + @as(usize, @intCast(px));
            if (z - depth_bias <= self.depth.values[idx]) {
                self.surface.setPixel(px, py, color);
            }
        }
    }

    pub fn localWidget(self: *const ThreeDRenderer) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = null,
            .getPreferredHeightFn = null,
            .viewFn = render,
        };
    }

    pub fn node(self: *const ThreeDRenderer) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn nodeSized(self: *const ThreeDRenderer, sizing: Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    fn render(ptr: *anyopaque, size: Size, allocator: Allocator) ![]DrawCommand {
        const self: *ThreeDRenderer = @ptrCast(@alignCast(ptr));
        try self.renderToSurface(size.w, size.h);
        if (self.post_preset != .none) {
            try self.post_buffer.apply(&self.surface, self.post_preset.config());
        }
        return encodeToCommands(&self.surface, self.encoder, size.w, size.h, allocator);
    }
};

// ─────────────────────────────────────────────────────────────────────────────
// Unit Tests
// ─────────────────────────────────────────────────────────────────────────────

fn verifyCommandsInBounds(commands: []const DrawCommand, cell_w: u16, cell_h: u16) !void {
    if (cell_w == 0 or cell_h == 0) {
        try std.testing.expectEqual(@as(usize, 0), commands.len);
        return;
    }

    var cur_x: u16 = 0;
    var cur_y: u16 = 0;
    var drawn_cells: usize = 0;
    var saw_reset = false;

    for (commands) |cmd| {
        switch (cmd) {
            .move_cursor => |pos| {
                try std.testing.expect(pos.x < cell_w);
                try std.testing.expect(pos.y < cell_h);
                cur_x = pos.x;
                cur_y = pos.y;
            },
            .draw_text => |t| {
                const cols = layout.utf8ColumnCount(t.text);
                try std.testing.expect(cols > 0);
                try std.testing.expect(cur_x + cols <= cell_w);
                try std.testing.expect(cur_y < cell_h);
                cur_x += cols;
                drawn_cells += cols;
            },
            .set_style => {},
            .reset_attributes => {
                saw_reset = true;
            },
            else => return error.UnexpectedDrawCommand,
        }
    }

    try std.testing.expectEqual(@as(usize, cell_w) * @as(usize, cell_h), drawn_cells);
    try std.testing.expect(saw_reset);
}

fn countOpaquePixels(surf: *const Surface) usize {
    var count: usize = 0;
    for (surf.pixels) |p| {
        if (p.a > 0) count += 1;
    }
    return count;
}

test "ThreeDRenderer defaults, cycling helpers, tick, orbitBy, and reset" {
    var r = ThreeDRenderer.init(std.testing.allocator);
    defer r.deinit();

    // Defaults
    try std.testing.expectEqual(Encoder.quadrant, r.encoder);
    try std.testing.expectEqual(MeshKind.torus, r.mesh);
    try std.testing.expectEqual(ShadingMode.solid, r.shading);
    try std.testing.expectEqual(Palette.plasma, r.palette);
    try std.testing.expectApproxEqAbs(ThreeDRenderer.DEFAULT_ROT_X, r.rot_x, 1e-6);
    try std.testing.expectApproxEqAbs(ThreeDRenderer.DEFAULT_ROT_Y, r.rot_y, 1e-6);
    try std.testing.expectApproxEqAbs(ThreeDRenderer.DEFAULT_ROT_Z, r.rot_z, 1e-6);
    try std.testing.expect(!r.auto_rotate);
    try std.testing.expect(!r.dragging);

    // Mesh cycling: torus -> starfighter -> trefoil -> rocket -> crystal -> cube -> octahedron -> torus
    r.nextMesh();
    try std.testing.expectEqual(MeshKind.starfighter, r.mesh);
    r.nextMesh();
    try std.testing.expectEqual(MeshKind.trefoil, r.mesh);
    r.nextMesh();
    try std.testing.expectEqual(MeshKind.rocket, r.mesh);
    r.nextMesh();
    try std.testing.expectEqual(MeshKind.crystal, r.mesh);
    r.nextMesh();
    try std.testing.expectEqual(MeshKind.cube, r.mesh);
    r.nextMesh();
    try std.testing.expectEqual(MeshKind.octahedron, r.mesh);
    r.prevMesh();
    try std.testing.expectEqual(MeshKind.cube, r.mesh);
    r.prevMesh();
    try std.testing.expectEqual(MeshKind.crystal, r.mesh);
    r.prevMesh();
    try std.testing.expectEqual(MeshKind.rocket, r.mesh);
    r.prevMesh();
    try std.testing.expectEqual(MeshKind.trefoil, r.mesh);
    r.prevMesh();
    try std.testing.expectEqual(MeshKind.starfighter, r.mesh);
    r.prevMesh();
    try std.testing.expectEqual(MeshKind.torus, r.mesh);

    // SurfaceFx cycling + zero-leak rendering across Fire, Water, PaletteCycle
    for ([_]SurfaceFx{ .palette_cycle, .fire, .water, .none }) |fx| {
        r.nextSurfaceFx();
        try std.testing.expectEqual(fx, r.surface_fx);
        r.tick(0.05);
        try r.renderToSurface(24, 12);
    }

    // Encoder cycling
    r.nextEncoder();
    try std.testing.expectEqual(Encoder.sextant, r.encoder);
    r.prevEncoder();
    try std.testing.expectEqual(Encoder.quadrant, r.encoder);

    // Shading cycling
    r.nextShading();
    try std.testing.expectEqual(ShadingMode.wireframe, r.shading);
    r.nextShading();
    try std.testing.expectEqual(ShadingMode.shaded_wire, r.shading);
    r.nextShading();
    try std.testing.expectEqual(ShadingMode.solid, r.shading);

    // Palette cycling
    r.nextPalette();
    try std.testing.expectEqual(Palette.cyberpunk, r.palette);
    r.prevPalette();
    try std.testing.expectEqual(Palette.plasma, r.palette);

    // tick does not advance rotation when auto_rotate is false (default)
    const rx0 = r.rot_x;
    const ry0 = r.rot_y;
    const rz0 = r.rot_z;
    r.tick(0.1);
    try std.testing.expectEqual(rx0, r.rot_x);
    try std.testing.expectEqual(ry0, r.rot_y);
    try std.testing.expectEqual(rz0, r.rot_z);

    // toggleAutoRotate enables auto_rotate; tick advances rotation when auto_rotate and !dragging
    r.toggleAutoRotate();
    try std.testing.expect(r.auto_rotate);
    r.tick(0.1);
    try std.testing.expect(r.rot_x != rx0);
    try std.testing.expect(r.rot_y != ry0);
    try std.testing.expect(r.rot_z != rz0);

    // tick ignores non-positive or NaN dt
    const rx1 = r.rot_x;
    r.tick(0.0);
    r.tick(-0.5);
    r.tick(std.math.nan(f32));
    try std.testing.expectEqual(rx1, r.rot_x);

    // tick pauses while dragging
    r.dragging = true;
    r.tick(0.2);
    try std.testing.expectEqual(rx1, r.rot_x);
    r.dragging = false;

    // toggleAutoRotate pauses tick
    r.toggleAutoRotate();
    try std.testing.expect(!r.auto_rotate);
    r.tick(0.2);
    try std.testing.expectEqual(rx1, r.rot_x);

    // orbitBy adjusts rot_y and rot_x even when paused
    const ry_before = r.rot_y;
    const rx_before = r.rot_x;
    r.orbitBy(0.35, -0.20);
    try std.testing.expectApproxEqAbs(wrapAngle(ry_before + 0.35), r.rot_y, 1e-5);
    try std.testing.expectApproxEqAbs(wrapAngle(rx_before - 0.20), r.rot_x, 1e-5);

    // reset restores orientation and flags
    r.dragging = true;
    r.last_drag_x = 12;
    r.last_drag_y = 7;
    r.reset();
    try std.testing.expectApproxEqAbs(ThreeDRenderer.DEFAULT_ROT_X, r.rot_x, 1e-6);
    try std.testing.expectApproxEqAbs(ThreeDRenderer.DEFAULT_ROT_Y, r.rot_y, 1e-6);
    try std.testing.expectApproxEqAbs(ThreeDRenderer.DEFAULT_ROT_Z, r.rot_z, 1e-6);
    try std.testing.expect(!r.auto_rotate);
    try std.testing.expect(!r.dragging);
    try std.testing.expectEqual(@as(u16, 0), r.last_drag_x);
    try std.testing.expectEqual(@as(u16, 0), r.last_drag_y);
}

test "All 3 meshes x 5 encoders x 3 shading modes render deterministically with zero leaks" {
    const meshes = [_]MeshKind{ .cube, .octahedron, .torus };
    const encoders = [_]Encoder{ .half_block, .quadrant, .braille, .shade, .ascii };
    const shadings = [_]ShadingMode{ .shaded_wire, .solid, .wireframe };

    var r = ThreeDRenderer.init(std.testing.allocator);
    defer r.deinit();

    for (meshes) |mesh| {
        r.mesh = mesh;
        for (encoders) |enc| {
            r.encoder = enc;
            for (shadings) |shading| {
                r.shading = shading;
                try r.renderToSurface(24, 12);

                // Every combination must actually draw visible pixels on a 24x12 viewport.
                const opaque_px = countOpaquePixels(&r.surface);
                try std.testing.expect(opaque_px > 0);
                // Minimalist transparent background: corners remain transparent.
                try std.testing.expectEqual(@as(u8, 0), r.surface.getPixel(0, 0).a);

                const cmds = try encodeToCommands(&r.surface, r.encoder, 24, 12, std.testing.allocator);
                defer std.testing.allocator.free(cmds);
                try verifyCommandsInBounds(cmds, 24, 12);
            }
        }
    }
}

test "Degenerate and standard sizes (0x0, 1x1, 3x3, 40x20) via LocalWidgetVTable and LayoutNode" {
    const sizes = [_]Size{
        .{ .w = 0, .h = 0 },
        .{ .w = 1, .h = 1 },
        .{ .w = 3, .h = 3 },
        .{ .w = 40, .h = 20 },
    };

    var r = ThreeDRenderer.init(std.testing.allocator);
    defer r.deinit();

    const encoders = [_]Encoder{ .half_block, .quadrant, .braille, .shade, .ascii };

    for (encoders) |enc| {
        r.encoder = enc;
        const widget = r.localWidget();

        for (sizes) |sz| {
            const cmds = try widget.view(sz, std.testing.allocator);
            defer std.testing.allocator.free(cmds);
            try verifyCommandsInBounds(cmds, sz.w, sz.h);
        }
    }

    // Verify surface reuse with zero realloc when size stays constant
    r.encoder = .half_block;
    try r.renderToSurface(40, 20);
    const surf_ptr = r.surface.pixels.ptr;
    const depth_ptr = r.depth.values.ptr;
    r.tick(0.05);
    try r.renderToSurface(40, 20);
    try std.testing.expectEqual(surf_ptr, r.surface.pixels.ptr);
    try std.testing.expectEqual(depth_ptr, r.depth.values.ptr);

    // Verify LayoutNode integration with node() and nodeSized()
    const grow_node = r.node();
    const grow_cmds = try layout.renderTree(&grow_node, .{ .x = 2, .y = 1, .w = 16, .h = 8 }, std.testing.allocator);
    defer std.testing.allocator.free(grow_cmds);
    var grow_rows: usize = 0;
    for (grow_cmds) |cmd| {
        if (cmd == .move_cursor) {
            try std.testing.expect(cmd.move_cursor.x >= 2 and cmd.move_cursor.x < 18);
            try std.testing.expect(cmd.move_cursor.y >= 1 and cmd.move_cursor.y < 9);
            grow_rows += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 8), grow_rows);

    const fixed_children = [_]LayoutNode{
        r.nodeSized(.{ .w = .{ .fixed = 10 }, .h = .{ .fixed = 5 } }),
    };
    const root_node = LayoutNode.vbox(&fixed_children);
    const fixed_cmds = try layout.renderTree(&root_node, .{ .x = 3, .y = 4, .w = 30, .h = 20 }, std.testing.allocator);
    defer std.testing.allocator.free(fixed_cmds);
    var fixed_rows: usize = 0;
    for (fixed_cmds) |cmd| {
        if (cmd == .move_cursor) {
            try std.testing.expect(cmd.move_cursor.x >= 3 and cmd.move_cursor.x < 13);
            try std.testing.expect(cmd.move_cursor.y >= 4 and cmd.move_cursor.y < 9);
            fixed_rows += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 5), fixed_rows);
}

test "MeshKind/ShadingMode metadata, shading variation, and aspect-ratio preservation" {
    // Metadata & round-trip cycling
    for ([_]MeshKind{ .cube, .octahedron, .torus }) |m| {
        try std.testing.expect(m.name().len > 0);
        try std.testing.expectEqual(m, m.next().prev());
        try std.testing.expectEqual(m, m.prev().next());
    }
    for ([_]ShadingMode{ .shaded_wire, .solid, .wireframe }) |s| {
        try std.testing.expect(s.name().len > 0);
        try std.testing.expectEqual(s, s.next().prev());
        try std.testing.expectEqual(s, s.prev().next());
    }

    var r = ThreeDRenderer.init(std.testing.allocator);
    defer r.deinit();

    // Solid torus should produce multiple distinct shaded colors from directional lighting.
    r.mesh = .torus;
    r.shading = .solid;
    r.encoder = .half_block;
    try r.renderToSurface(40, 20);

    var first_color: ?u32 = null;
    var distinct_colors: usize = 0;
    for (r.surface.pixels) |p| {
        if (p.a == 0) continue;
        const hex = p.toHex();
        if (first_color == null) {
            first_color = hex;
            distinct_colors = 1;
        } else if (hex != first_color.?) {
            distinct_colors += 1;
            break;
        }
    }
    try std.testing.expect(distinct_colors >= 2);

    // Aspect-ratio check: on a physically square 40x20 cell viewport, a cube at
    // neutral rotation (0, 0, 0) should have roughly equal physical width and height
    // across all 5 encoders.
    r.mesh = .cube;
    r.shading = .solid;
    r.rot_x = 0.0;
    r.rot_y = 0.0;
    r.rot_z = 0.0;

    for ([_]Encoder{ .half_block, .quadrant, .braille, .shade, .ascii }) |enc| {
        r.encoder = enc;
        try r.renderToSurface(40, 20);
        const ppc = enc.pixelsPerCell();

        var min_x: u16 = r.surface.width;
        var max_x: u16 = 0;
        var min_y: u16 = r.surface.height;
        var max_y: u16 = 0;
        for (0..r.surface.height) |py| {
            for (0..r.surface.width) |px| {
                if (r.surface.getPixel(@intCast(px), @intCast(py)).a > 0) {
                    min_x = @min(min_x, @as(u16, @intCast(px)));
                    max_x = @max(max_x, @as(u16, @intCast(px)));
                    min_y = @min(min_y, @as(u16, @intCast(py)));
                    max_y = @max(max_y, @as(u16, @intCast(py)));
                }
            }
        }
        try std.testing.expect(max_x > min_x and max_y > min_y);

        const phys_span_x = @as(f32, @floatFromInt(max_x - min_x + 1)) / @as(f32, @floatFromInt(ppc.x));
        const phys_span_y = (@as(f32, @floatFromInt(max_y - min_y + 1)) / @as(f32, @floatFromInt(ppc.y))) * 2.0;
        const ratio = phys_span_x / phys_span_y;
        try std.testing.expect(ratio > 0.85 and ratio < 1.15);
    }
}
