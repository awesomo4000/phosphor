//! Surface-Anchored Fractal 3D Halftone Dithering & Tone Modes (`phosphor.gfx.dither`).
//!
//! Includes:
//! - Runevision's **Dither 3D** (surface-anchored, scale-invariant fractal halftone dithering):
//!   Copyright (c) 2025 Rune Skovbo Johansen, MPL-2.0 (https://mozilla.org/MPL/2.0/).
//!   CPU adaptation for Phosphor from QuickTUI (`dither3d/pattern.r8`, `dither3d/ramp.r8`).
//! - Classic 4×4 ordered **Bayer** dithering.
//! - Perceptual **Grayscale**.
//! - **Fractal Color** (peak-normalized hue tinting on lit fractal dots).
//! - **Fractal Wash** & **Fractal Ink** (3×3 chroma wash across covered surfaces).

const std = @import("std");
const Allocator = std.mem.Allocator;
const surface_mod = @import("surface.zig");
const gradient_mod = @import("../gradient.zig");

pub const Surface = surface_mod.Surface;
pub const Rgba = surface_mod.Rgba;
pub const Rgb = gradient_mod.Rgb;

const pattern = @embedFile("dither3d/pattern.r8");
const ramp = @embedFile("dither3d/ramp.r8");

pub const UV = @Vector(2, f32);
pub const PreciseUV = @Vector(2, f64);

/// Selectable tone / dithering rendering modes (matching the QuickTUI gallery).
pub const DitherMode = enum {
    /// Full 24-bit TrueColor shading (no dithering).
    none,
    /// Perceptual Rec.601 grayscale luminance.
    grayscale,
    /// 4×4 ordered Bayer screen-space 1-bit dithering.
    bayer,
    /// Surface-anchored fractal 3D halftone dithering (1-bit white/black dots).
    fractal_mono,
    /// Surface-anchored fractal 3D halftone dithering with peak-normalized color on lit dots.
    fractal_color,
    /// Fractal 3D halftone dithering with smooth 3×3 chroma wash on lit dots.
    fractal_wash,
    /// Fractal 3D halftone dithering with chroma wash + subtle dark-ink silhouette fill.
    fractal_ink,

    pub fn name(self: DitherMode) []const u8 {
        return switch (self) {
            .none => "Color",
            .grayscale => "Grayscale",
            .bayer => "Bayer 4x4",
            .fractal_mono => "Fractal 1-Bit",
            .fractal_color => "Fractal Color",
            .fractal_wash => "Fractal Wash",
            .fractal_ink => "Fractal Ink",
        };
    }

    pub fn next(self: DitherMode) DitherMode {
        return switch (self) {
            .none => .grayscale,
            .grayscale => .bayer,
            .bayer => .fractal_mono,
            .fractal_mono => .fractal_color,
            .fractal_color => .fractal_wash,
            .fractal_wash => .fractal_ink,
            .fractal_ink => .none,
        };
    }

    pub fn prev(self: DitherMode) DitherMode {
        return switch (self) {
            .none => .fractal_ink,
            .grayscale => .none,
            .bayer => .grayscale,
            .fractal_mono => .bayer,
            .fractal_color => .fractal_mono,
            .fractal_wash => .fractal_color,
            .fractal_ink => .fractal_wash,
        };
    }

    pub fn usesWash(self: DitherMode) bool {
        return self == .fractal_wash or self == .fractal_ink;
    }

    pub fn usesFractal(self: DitherMode) bool {
        return switch (self) {
            .fractal_mono, .fractal_color, .fractal_wash, .fractal_ink => true,
            else => false,
        };
    }
};

inline fn mix(a: f32, b: f32, t: f32) f32 {
    return a + (b - a) * t;
}

inline fn toByte(v: f32) u8 {
    return @intFromFloat(std.math.clamp(v, 0.0, 255.0));
}

inline fn texel(x: i32, y: i32, z: i32) f32 {
    const i: usize = @intCast(@mod(x, 64) + @mod(y, 64) * 64 + @mod(z, 16) * 4096);
    return @as(f32, @floatFromInt(pattern[i])) / 255.0;
}

fn sample3D(uv: UV, layer: f32) f32 {
    const x = (uv[0] - @floor(uv[0])) * 64.0 - 0.5;
    const y = (uv[1] - @floor(uv[1])) * 64.0 - 0.5;
    const z = layer - 1.0;
    const ix: i32 = @intFromFloat(@floor(x));
    const iy: i32 = @intFromFloat(@floor(y));
    const iz: i32 = @intFromFloat(@floor(z));
    const fx = x - @floor(x);
    const fy = y - @floor(y);
    const fz = z - @floor(z);
    return mix(
        mix(
            mix(texel(ix, iy, iz), texel(ix + 1, iy, iz), fx),
            mix(texel(ix, iy + 1, iz), texel(ix + 1, iy + 1, iz), fx),
            fy,
        ),
        mix(
            mix(texel(ix, iy, iz + 1), texel(ix + 1, iy, iz + 1), fx),
            mix(texel(ix, iy + 1, iz + 1), texel(ix + 1, iy + 1, iz + 1), fx),
            fy,
        ),
        fz,
    );
}

/// Runevision's Dither 3D: surface-anchored, scale-invariant fractal halftone shading.
///
/// `uv` is the surface (or complex-plane) coordinate, `dx`/`dy` are its screen-space
/// partial derivatives per pixel, `brightness` is in `0..1`, and `dot_scale` controls
/// dot density (typical range `1.5..6.5`, default `4.0`). Returns `0` or `255`.
pub fn shadeFractal(uv: PreciseUV, dx: UV, dy: UV, brightness: f32, dot_scale: f32) u8 {
    if (brightness <= 0.0) return 0;
    if (brightness >= 1.0) return 255;

    const rpos = brightness * 63.0;
    const ri: usize = @intFromFloat(rpos);
    const curve = mix(
        @floatFromInt(ramp[ri]),
        @floatFromInt(ramp[@min(63, ri + 1)]),
        rpos - @floor(rpos),
    ) / 255.0;

    // Singular value decomposition of the 2x2 UV Jacobian (dx, dy)
    // r / maximum singular value avoids cancellation at grazing angles.
    const q = @reduce(.Add, dx * dx + dy * dy);
    const r = dx[0] * dy[1] - dx[1] * dy[0];
    const disc = @sqrt(@max(@as(f32, 0.0), q * q - 4.0 * r * r));
    const maximum = @sqrt(@max(@as(f32, 1e-38), (q + disc) * 0.5));
    const minimum = @max(@as(f32, 1e-20), @abs(r) / maximum);

    const spacing = minimum * @exp2(dot_scale) * 0.5 / (curve * 2.0 + 0.001);
    const level = @floor(@log2(spacing));
    const fraction = @log2(spacing) - level;
    const scaled = uv / @as(PreciseUV, @splat(@exp2(@as(f64, level))));
    const uv_scaled: UV = @floatCast(scaled - @floor(scaled));
    const value = sample3D(uv_scaled, mix(4.0, 16.0, 1.0 - fraction));

    return if (value >= 1.0 - curve) 255 else 0;
}

const BAYER_4X4 = [16]u8{
    0,  8,  2,  10,
    12, 4,  14, 6,
    3,  11, 1,  9,
    15, 7,  13, 5,
};

/// 4×4 ordered Bayer screen-space dithering. Returns `0` or `255`.
pub fn shadeBayer(x: i32, y: i32, brightness: f32) u8 {
    const idx: usize = @intCast(@mod(y, 4) * 4 + @mod(x, 4));
    const threshold = (@as(f32, @floatFromInt(BAYER_4X4[idx])) + 0.5) / 16.0;
    return if (brightness > threshold) 255 else 0;
}

/// Apply `mode` to an input `rgb` color at screen pixel `(x, y)` with surface `uv` and Jacobian `(dx, dy)`.
pub fn applyTone(
    mode: DitherMode,
    rgb: Rgb,
    x: i32,
    y: i32,
    uv: PreciseUV,
    dx: UV,
    dy: UV,
    dot_scale: f32,
) Rgb {
    if (mode == .none) return rgb;

    const light = (@as(f32, @floatFromInt(rgb.r)) * 0.299 +
        @as(f32, @floatFromInt(rgb.g)) * 0.587 +
        @as(f32, @floatFromInt(rgb.b)) * 0.114) / 255.0;

    switch (mode) {
        .none => unreachable,
        .grayscale => {
            const g = toByte(light * 255.0);
            return .{ .r = g, .g = g, .b = g };
        },
        .bayer => {
            const ink = shadeBayer(x, y, light);
            if (ink == 0) return .{ .r = 0, .g = 0, .b = 0 };
            // Fill lit Bayer dots with peak-normalized hue from the active color palette.
            const peak: f32 = @floatFromInt(@max(rgb.r, @max(rgb.g, @max(rgb.b, 1))));
            return .{
                .r = toByte(@as(f32, @floatFromInt(rgb.r)) * 255.0 / peak),
                .g = toByte(@as(f32, @floatFromInt(rgb.g)) * 255.0 / peak),
                .b = toByte(@as(f32, @floatFromInt(rgb.b)) * 255.0 / peak),
            };
        },
        .fractal_mono, .fractal_wash, .fractal_ink => {
            const ink = shadeFractal(uv, dx, dy, light, dot_scale);
            return .{ .r = ink, .g = ink, .b = ink };
        },
        .fractal_color => {
            const ink = shadeFractal(uv, dx, dy, light, dot_scale);
            if (ink == 0) return .{ .r = 0, .g = 0, .b = 0 };
            // Preserve luminance-driven coverage, tinting only lit dots with peak-normalized hue.
            const peak: f32 = @floatFromInt(@max(rgb.r, @max(rgb.g, @max(rgb.b, 1))));
            return .{
                .r = toByte(@as(f32, @floatFromInt(rgb.r)) * 255.0 / peak),
                .g = toByte(@as(f32, @floatFromInt(rgb.g)) * 255.0 / peak),
                .b = toByte(@as(f32, @floatFromInt(rgb.b)) * 255.0 / peak),
            };
        },
    }
}

/// Reusable per-pixel chroma accumulation buffer for `fractal_wash` and `fractal_ink`.
/// Performs zero reallocation when dimensions stay unchanged.
pub const WashBuffer = struct {
    allocator: Allocator,
    width: u16 = 0,
    height: u16 = 0,
    entries: [][4]f32 = &.{},

    pub fn init(allocator: Allocator) WashBuffer {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *WashBuffer) void {
        if (self.entries.len > 0) {
            self.allocator.free(self.entries);
        }
        self.entries = &.{};
        self.width = 0;
        self.height = 0;
    }

    pub fn resize(self: *WashBuffer, w: u16, h: u16) !void {
        if (self.width == w and self.height == h) return;
        const total = @as(usize, w) * @as(usize, h);
        if (self.entries.len > 0) {
            self.allocator.free(self.entries);
            self.entries = &.{};
        }
        if (total > 0) {
            self.entries = try self.allocator.alloc([4]f32, total);
        }
        self.width = w;
        self.height = h;
    }

    pub fn clear(self: *WashBuffer) void {
        @memset(self.entries, @splat(0.0));
    }

    /// Accumulate chroma weight for pixel `(x, y)` (depth-weighted so closer faces dominate).
    pub inline fn add(self: *WashBuffer, x: u16, y: u16, rgb: Rgb, depth_weight_z: f32) void {
        if (x >= self.width or y >= self.height) return;
        const weight = @exp(std.math.clamp(depth_weight_z * 0.2, -8.0, 8.0));
        const peak: f32 = @floatFromInt(@max(rgb.r, @max(rgb.g, @max(rgb.b, 1))));
        const idx = @as(usize, y) * @as(usize, self.width) + @as(usize, x);
        const entry = &self.entries[idx];
        entry[0] += weight * @as(f32, @floatFromInt(rgb.r)) / peak;
        entry[1] += weight * @as(f32, @floatFromInt(rgb.g)) / peak;
        entry[2] += weight * @as(f32, @floatFromInt(rgb.b)) / peak;
        entry[3] += weight;
    }

    /// Smooth 3×3 chroma wash across `surface`, leaving crisp halftone dots and edges untouched.
    pub fn applyToSurface(self: *const WashBuffer, surface: *Surface, strength: f32, dark_ink: f32) void {
        if (strength == 0.0 and dark_ink == 0.0) return;
        const w = @min(self.width, surface.width);
        const h = @min(self.height, surface.height);
        if (w == 0 or h == 0) return;

        for (0..h) |y| {
            const y0 = y -| 1;
            const y1 = @min(@as(usize, h), y + 2);
            for (0..w) |x| {
                const idx = y * @as(usize, self.width) + x;
                const covered = self.entries[idx][3] > 0.0;
                const px = surface.getPixel(@intCast(x), @intCast(y));
                if (px.a == 0 and !covered) continue;

                const light_ink = px.r;
                if (light_ink == 0 and (!covered or dark_ink == 0.0)) continue;

                const ink: f32 = if (light_ink > 0) @floatFromInt(light_ink) else 255.0 * dark_ink;
                var sum: [4]f32 = @splat(0.0);
                const x0 = x -| 1;
                const x1 = @min(@as(usize, w), x + 2);
                for (y0..y1) |sy| {
                    const row_base = sy * @as(usize, self.width);
                    for (x0..x1) |sx| {
                        const e = self.entries[row_base + sx];
                        sum[0] += e[0];
                        sum[1] += e[1];
                        sum[2] += e[2];
                        sum[3] += e[3];
                    }
                }
                if (sum[3] == 0.0) continue;
                const peak = @max(sum[0], @max(sum[1], @max(sum[2], 1e-8)));
                surface.setPixel(@intCast(x), @intCast(y), Rgba.rgb(
                    toByte(ink * (1.0 - strength + strength * sum[0] / peak)),
                    toByte(ink * (1.0 - strength + strength * sum[1] / peak)),
                    toByte(ink * (1.0 - strength + strength * sum[2] / peak)),
                ));
            }
        }
    }
};

// ─────────────────────────────────────────────────────────────────────────────
// Tests
// ─────────────────────────────────────────────────────────────────────────────

test "Dither3D fractal texture repeats cleanly and shades endpoint brightness" {
    try std.testing.expectApproxEqAbs(sample3D(.{ 0.12, 0.34 }, 7.5), sample3D(.{ 1.12, 0.34 }, 7.5), 1e-5);
    try std.testing.expectEqual(@as(u8, 0), shadeFractal(.{ 0, 0 }, .{ 0.01, 0 }, .{ 0, 0.01 }, 0.0, 4.0));
    try std.testing.expectEqual(@as(u8, 255), shadeFractal(.{ 0, 0 }, .{ 0.01, 0 }, .{ 0, 0.01 }, 1.0, 4.0));

    // Mid-gray across a 16x16 grid produces a balanced mix of lit and unlit dots
    var lit: usize = 0;
    for (0..16) |y| {
        for (0..16) |x| {
            const uv: PreciseUV = .{ @as(f64, @floatFromInt(x)) * 0.05, @as(f64, @floatFromInt(y)) * 0.05 };
            const ink = shadeFractal(uv, .{ 0.05, 0 }, .{ 0, 0.05 }, 0.5, 4.0);
            try std.testing.expect(ink == 0 or ink == 255);
            if (ink == 255) lit += 1;
        }
    }
    try std.testing.expect(lit > 30 and lit < 225);
}

test "Bayer 4x4 and DitherMode cycling + WashBuffer zero leaks" {
    try std.testing.expectEqual(@as(u8, 0), shadeBayer(0, 0, 0.0));
    try std.testing.expectEqual(@as(u8, 255), shadeBayer(0, 0, 1.0));
    const bayer_tinted = applyTone(.bayer, .{ .r = 200, .g = 100, .b = 20 }, 0, 0, .{ 0, 0 }, .{ 0.01, 0 }, .{ 0, 0.01 }, 4.0);
    try std.testing.expectEqual(@as(u8, 255), bayer_tinted.r);
    try std.testing.expect(bayer_tinted.r > bayer_tinted.g and bayer_tinted.g > bayer_tinted.b);

    var m = DitherMode.none;
    for (0..7) |_| m = m.next();
    try std.testing.expectEqual(DitherMode.none, m);
    for (0..7) |_| m = m.prev();
    try std.testing.expectEqual(DitherMode.none, m);

    // WashBuffer applies chroma tint to lit and dark-ink pixels with zero leaks
    var surf = Surface.init(std.testing.allocator);
    defer surf.deinit();
    try surf.resize(4, 4);
    surf.clear(Rgba.rgb(0, 0, 0));
    surf.setPixel(1, 1, Rgba.rgb(255, 255, 255));

    var wash = WashBuffer.init(std.testing.allocator);
    defer wash.deinit();
    try wash.resize(4, 4);
    wash.clear();
    wash.add(1, 1, .{ .r = 255, .g = 80, .b = 40 }, 0.0);
    wash.add(2, 2, .{ .r = 40, .g = 220, .b = 120 }, 0.0);

    wash.applyToSurface(&surf, 0.45, 0.18);
    const lit_px = surf.getPixel(1, 1);
    try std.testing.expect(lit_px.r > lit_px.b);
    const dark_px = surf.getPixel(2, 2);
    try std.testing.expect(dark_px.g > 0);
}
