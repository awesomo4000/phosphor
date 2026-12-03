//! Surface post-processing passes (`phosphor.gfx.post`).
//!
//! Pure, reusable, allocation-minimal CRT & glow post-processing operating
//! directly on `gfx.Surface`:
//! - Chromatic aberration (`chroma_shift`)
//! - Separable 5-tap Gaussian bloom (`bloom`, `bloom_threshold`)
//! - Luminance-preserving CRT phosphor tint (`phosphor_tint`)
//! - Alternating horizontal scanlines (`scanlines`)
//! - Smooth radial corner vignette (`vignette`)

const std = @import("std");
const Allocator = std.mem.Allocator;
const surface_mod = @import("surface.zig");

pub const Surface = surface_mod.Surface;
pub const Rgba = surface_mod.Rgba;

/// Optional CRT phosphor color grading modes.
pub const Tint = enum {
    none,
    green_phosphor,
    amber_phosphor,
    cyan_crt,
};

/// Configuration for surface post-processing passes.
pub const PostConfig = struct {
    /// Additive bloom intensity in `[0.0, 1.0]`.
    bloom: f32 = 0.0,
    /// Luminance threshold in `[0.0, 1.0]` above which pixels contribute to bloom.
    bloom_threshold: f32 = 0.65,
    /// Alternating horizontal row darkening intensity in `[0.0, 1.0]`.
    scanlines: f32 = 0.0,
    /// Smooth radial corner darkening intensity in `[0.0, 1.0]`.
    vignette: f32 = 0.0,
    /// Subtle horizontal R/B channel offset in pixels (clamped safely to bounds).
    chroma_shift: i8 = 0,
    /// Optional CRT phosphor color grading preserving luminance.
    phosphor_tint: Tint = .none,

    pub const none: PostConfig = .{};
    pub const phosphor_crt: PostConfig = .{
        .bloom = 0.35,
        .scanlines = 0.28,
        .vignette = 0.32,
        .chroma_shift = 1,
        .phosphor_tint = .none,
    };
    pub const amber_crt: PostConfig = .{
        .bloom = 0.40,
        .scanlines = 0.30,
        .vignette = 0.35,
        .chroma_shift = 0,
        .phosphor_tint = .amber_phosphor,
    };
    pub const arcade_scanlines: PostConfig = .{
        .bloom = 0.25,
        .scanlines = 0.45,
        .vignette = 0.20,
        .chroma_shift = 1,
        .phosphor_tint = .none,
    };

    /// Named presets for clean UI cycling.
    pub const Preset = enum {
        none,
        phosphor_crt,
        amber_crt,
        arcade_scanlines,

        pub fn config(self: @This()) PostConfig {
            return switch (self) {
                .none => PostConfig.none,
                .phosphor_crt => PostConfig.phosphor_crt,
                .amber_crt => PostConfig.amber_crt,
                .arcade_scanlines => PostConfig.arcade_scanlines,
            };
        }

        pub fn label(self: @This()) []const u8 {
            return switch (self) {
                .none => "Off",
                .phosphor_crt => "Phosphor CRT",
                .amber_crt => "Amber CRT",
                .arcade_scanlines => "Arcade Scanlines",
            };
        }

        pub fn next(self: @This()) @This() {
            return switch (self) {
                .none => .phosphor_crt,
                .phosphor_crt => .amber_crt,
                .amber_crt => .arcade_scanlines,
                .arcade_scanlines => .none,
            };
        }
    };

    /// Returns true if applying this configuration performs no visible change.
    pub fn isIdentity(self: PostConfig) bool {
        return sanitizeUnit(self.bloom) == 0.0 and
            sanitizeUnit(self.scanlines) == 0.0 and
            sanitizeUnit(self.vignette) == 0.0 and
            self.chroma_shift == 0 and
            self.phosphor_tint == .none;
    }
};

pub const Preset = PostConfig.Preset;

/// Reusable scratch buffer state for zero-per-frame-allocation post-processing.
pub const PostBuffer = struct {
    allocator: Allocator,
    scratch_a: []Rgba = &.{},
    scratch_b: []Rgba = &.{},

    pub fn init(allocator: Allocator) PostBuffer {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *PostBuffer) void {
        if (self.scratch_a.len > 0) {
            self.allocator.free(self.scratch_a);
        }
        if (self.scratch_b.len > 0) {
            self.allocator.free(self.scratch_b);
        }
        self.scratch_a = &.{};
        self.scratch_b = &.{};
    }

    fn ensureScratch(self: *PostBuffer, buf: *[]Rgba, needed: usize) ![]Rgba {
        if (buf.*.len < needed) {
            const new_buf = try self.allocator.alloc(Rgba, needed);
            if (buf.*.len > 0) {
                self.allocator.free(buf.*);
            }
            buf.* = new_buf;
        }
        return buf.*[0..needed];
    }

    /// Apply configured post-processing passes in-place on `surface`.
    /// Performs zero heap allocations when `surface` dimensions do not exceed
    /// previously allocated scratch capacity, and returns immediately on
    /// identity configs or zero-area surfaces.
    pub fn apply(self: *PostBuffer, surface: *Surface, cfg: PostConfig) !void {
        if (cfg.isIdentity() or surface.width == 0 or surface.height == 0) return;

        const w: usize = surface.width;
        const h: usize = surface.height;
        const count: usize = w * h;
        if (surface.pixels.len < count) return;

        const pixels = surface.pixels[0..count];

        const bloom = sanitizeUnit(cfg.bloom);
        const bloom_threshold = sanitizeThreshold(cfg.bloom_threshold);
        const scanlines = sanitizeUnit(cfg.scanlines);
        const vignette = sanitizeUnit(cfg.vignette);

        // 1. Chromatic aberration (horizontal R/B channel offset)
        if (cfg.chroma_shift != 0) {
            const src = try self.ensureScratch(&self.scratch_a, count);
            applyChromaShift(pixels, src, w, h, cfg.chroma_shift);
        }

        // 2. Bloom (bright-pass threshold -> separable 5-tap Gaussian blur -> additive blend)
        if (bloom > 0.0) {
            const buf_a = try self.ensureScratch(&self.scratch_a, count);
            const buf_b = try self.ensureScratch(&self.scratch_b, count);
            applyBloom(pixels, buf_a, buf_b, w, h, bloom, bloom_threshold);
        }

        // 3. CRT phosphor tint (luminance-preserving color grading)
        if (cfg.phosphor_tint != .none) {
            applyPhosphorTint(pixels, cfg.phosphor_tint);
        }

        // 4. Scanlines (alternating horizontal row darkening)
        if (scanlines > 0.0) {
            applyScanlines(pixels, w, h, scanlines);
        }

        // 5. Vignette (smooth radial corner darkening)
        if (vignette > 0.0) {
            applyVignette(pixels, w, h, vignette);
        }
    }
};

inline fn sanitizeUnit(v: f32) f32 {
    if (std.math.isNan(v)) return 0.0;
    return std.math.clamp(v, 0.0, 1.0);
}

inline fn sanitizeThreshold(v: f32) f32 {
    if (std.math.isNan(v)) return 0.65;
    return std.math.clamp(v, 0.0, 1.0);
}

inline fn floatToByte(v: f32) u8 {
    return @intFromFloat(std.math.clamp(@round(v), 0.0, 255.0));
}

fn applyChromaShift(pixels: []Rgba, src: []Rgba, w: usize, h: usize, shift_i8: i8) void {
    @memcpy(src, pixels);

    const max_x: i32 = @intCast(w - 1);
    const shift: i32 = shift_i8;

    for (0..h) |y| {
        const row = y * w;
        for (0..w) |x| {
            const ix: i32 = @intCast(x);
            const rx: usize = @intCast(std.math.clamp(ix - shift, 0, max_x));
            const bx: usize = @intCast(std.math.clamp(ix + shift, 0, max_x));
            const center = src[row + x];
            pixels[row + x] = .{
                .r = src[row + rx].r,
                .g = center.g,
                .b = src[row + bx].b,
                .a = center.a,
            };
        }
    }
}

fn applyBloom(
    pixels: []Rgba,
    buf_a: []Rgba,
    buf_b: []Rgba,
    w: usize,
    h: usize,
    bloom: f32,
    threshold: f32,
) void {
    const inv_range: f32 = if (threshold < 1.0) 1.0 / @max(1.0 - threshold, 1e-4) else 0.0;

    // Bright-pixel extraction into buf_a
    for (pixels, 0..) |p, i| {
        const lum = p.luminance();
        if (lum > threshold and inv_range > 0.0) {
            const weight = std.math.clamp((lum - threshold) * inv_range, 0.0, 1.0);
            buf_a[i] = .{
                .r = floatToByte(@as(f32, @floatFromInt(p.r)) * weight),
                .g = floatToByte(@as(f32, @floatFromInt(p.g)) * weight),
                .b = floatToByte(@as(f32, @floatFromInt(p.b)) * weight),
                .a = 0,
            };
        } else {
            buf_a[i] = Rgba.transparent;
        }
    }

    // Separable 5-tap Gaussian blur [1, 4, 6, 4, 1] / 16
    // Horizontal pass: buf_a -> buf_b
    const max_x: isize = @intCast(w - 1);
    for (0..h) |y| {
        const row = y * w;
        for (0..w) |x| {
            const ix: isize = @intCast(x);
            const x_m2: usize = @intCast(std.math.clamp(ix - 2, 0, max_x));
            const x_m1: usize = @intCast(std.math.clamp(ix - 1, 0, max_x));
            const x_p1: usize = @intCast(std.math.clamp(ix + 1, 0, max_x));
            const x_p2: usize = @intCast(std.math.clamp(ix + 2, 0, max_x));

            const c0 = buf_a[row + x_m2];
            const c1 = buf_a[row + x_m1];
            const c2 = buf_a[row + x];
            const c3 = buf_a[row + x_p1];
            const c4 = buf_a[row + x_p2];

            const r: u32 = @as(u32, c0.r) + @as(u32, c1.r) * 4 + @as(u32, c2.r) * 6 + @as(u32, c3.r) * 4 + @as(u32, c4.r);
            const g: u32 = @as(u32, c0.g) + @as(u32, c1.g) * 4 + @as(u32, c2.g) * 6 + @as(u32, c3.g) * 4 + @as(u32, c4.g);
            const b: u32 = @as(u32, c0.b) + @as(u32, c1.b) * 4 + @as(u32, c2.b) * 6 + @as(u32, c3.b) * 4 + @as(u32, c4.b);

            buf_b[row + x] = .{
                .r = @intCast((r + 8) >> 4),
                .g = @intCast((g + 8) >> 4),
                .b = @intCast((b + 8) >> 4),
                .a = 0,
            };
        }
    }

    // Vertical pass: buf_b -> buf_a
    const max_y: isize = @intCast(h - 1);
    for (0..h) |y| {
        const iy: isize = @intCast(y);
        const y_m2: usize = @intCast(std.math.clamp(iy - 2, 0, max_y));
        const y_m1: usize = @intCast(std.math.clamp(iy - 1, 0, max_y));
        const y_p1: usize = @intCast(std.math.clamp(iy + 1, 0, max_y));
        const y_p2: usize = @intCast(std.math.clamp(iy + 2, 0, max_y));

        const r0 = y_m2 * w;
        const r1 = y_m1 * w;
        const r2 = y * w;
        const r3 = y_p1 * w;
        const r4 = y_p2 * w;

        for (0..w) |x| {
            const c0 = buf_b[r0 + x];
            const c1 = buf_b[r1 + x];
            const c2 = buf_b[r2 + x];
            const c3 = buf_b[r3 + x];
            const c4 = buf_b[r4 + x];

            const r: u32 = @as(u32, c0.r) + @as(u32, c1.r) * 4 + @as(u32, c2.r) * 6 + @as(u32, c3.r) * 4 + @as(u32, c4.r);
            const g: u32 = @as(u32, c0.g) + @as(u32, c1.g) * 4 + @as(u32, c2.g) * 6 + @as(u32, c3.g) * 4 + @as(u32, c4.g);
            const b: u32 = @as(u32, c0.b) + @as(u32, c1.b) * 4 + @as(u32, c2.b) * 6 + @as(u32, c3.b) * 4 + @as(u32, c4.b);

            buf_a[r2 + x] = .{
                .r = @intCast((r + 8) >> 4),
                .g = @intCast((g + 8) >> 4),
                .b = @intCast((b + 8) >> 4),
                .a = 0,
            };
        }
    }

    // Additive blend back into surface with saturating u8 clamp (preserving alpha)
    const scale: u32 = @intFromFloat(@round(bloom * 256.0));
    for (pixels, buf_a) |*p, glow| {
        const add_r: u32 = (@as(u32, glow.r) * scale + 128) >> 8;
        const add_g: u32 = (@as(u32, glow.g) * scale + 128) >> 8;
        const add_b: u32 = (@as(u32, glow.b) * scale + 128) >> 8;
        p.r = @intCast(@min(@as(u32, p.r) + add_r, 255));
        p.g = @intCast(@min(@as(u32, p.g) + add_g, 255));
        p.b = @intCast(@min(@as(u32, p.b) + add_b, 255));
    }
}

fn applyPhosphorTint(pixels: []Rgba, tint: Tint) void {
    const coeffs: struct { r: f32, g: f32, b: f32 } = switch (tint) {
        .none => return,
        .green_phosphor => .{ .r = 0.20, .g = 1.00, .b = 0.32 },
        .amber_phosphor => .{ .r = 1.00, .g = 0.68, .b = 0.14 },
        .cyan_crt => .{ .r = 0.22, .g = 0.90, .b = 1.00 },
    };

    // Normalize by the tint's Rec. 709 luminance so mid-tone luminance is preserved.
    const tint_lum: f32 = 0.2126 * coeffs.r + 0.7152 * coeffs.g + 0.0722 * coeffs.b;
    const norm_r: f32 = (coeffs.r / tint_lum) * 255.0;
    const norm_g: f32 = (coeffs.g / tint_lum) * 255.0;
    const norm_b: f32 = (coeffs.b / tint_lum) * 255.0;

    for (pixels) |*p| {
        if (p.r == 0 and p.g == 0 and p.b == 0) continue;
        const lum = p.luminance();
        p.r = floatToByte(lum * norm_r);
        p.g = floatToByte(lum * norm_g);
        p.b = floatToByte(lum * norm_b);
    }
}

fn applyScanlines(pixels: []Rgba, w: usize, h: usize, intensity: f32) void {
    const scale: u32 = @intFromFloat(@round((1.0 - intensity) * 256.0));

    var y: usize = 1;
    while (y < h) : (y += 2) {
        const row = y * w;
        for (pixels[row .. row + w]) |*p| {
            p.r = @intCast((@as(u32, p.r) * scale + 128) >> 8);
            p.g = @intCast((@as(u32, p.g) * scale + 128) >> 8);
            p.b = @intCast((@as(u32, p.b) * scale + 128) >> 8);
        }
    }
}

fn applyVignette(pixels: []Rgba, w: usize, h: usize, intensity: f32) void {
    const inv_w: f32 = if (w > 1) 2.0 / @as(f32, @floatFromInt(w)) else 0.0;
    const inv_h: f32 = if (h > 1) 2.0 / @as(f32, @floatFromInt(h)) else 0.0;

    for (0..h) |y| {
        const ny: f32 = if (h > 1) (@as(f32, @floatFromInt(y)) + 0.5) * inv_h - 1.0 else 0.0;
        const ny2 = ny * ny;
        const row = y * w;

        for (0..w) |x| {
            const nx: f32 = if (w > 1) (@as(f32, @floatFromInt(x)) + 0.5) * inv_w - 1.0 else 0.0;
            const dist2 = nx * nx + ny2;
            const t = std.math.clamp(dist2 * 0.5, 0.0, 1.0);
            const smooth = t * t * (3.0 - 2.0 * t);
            const factor = 1.0 - intensity * smooth;
            const scale: u32 = @intFromFloat(@round(factor * 256.0));

            const p = &pixels[row + x];
            p.r = @intCast((@as(u32, p.r) * scale + 128) >> 8);
            p.g = @intCast((@as(u32, p.g) * scale + 128) >> 8);
            p.b = @intCast((@as(u32, p.b) * scale + 128) >> 8);
        }
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// Unit Tests
// ─────────────────────────────────────────────────────────────────────────────

test "PostConfig presets, labels, cycling, and isIdentity" {
    try std.testing.expect(PostConfig.none.isIdentity());
    try std.testing.expect(!PostConfig.phosphor_crt.isIdentity());
    try std.testing.expect(!PostConfig.amber_crt.isIdentity());
    try std.testing.expect(!PostConfig.arcade_scanlines.isIdentity());

    // NaN / negative values clamp safely to identity
    const nan = std.math.nan(f32);
    const bad: PostConfig = .{
        .bloom = nan,
        .bloom_threshold = nan,
        .scanlines = -0.5,
        .vignette = nan,
        .chroma_shift = 0,
        .phosphor_tint = .none,
    };
    try std.testing.expect(bad.isIdentity());

    // Preset cycling wraps cleanly and matches built-in configs
    var preset: Preset = .none;
    try std.testing.expectEqual(PostConfig.none, preset.config());
    try std.testing.expect(preset.label().len > 0);

    preset = preset.next();
    try std.testing.expectEqual(Preset.phosphor_crt, preset);
    try std.testing.expectEqual(PostConfig.phosphor_crt, preset.config());

    preset = preset.next();
    try std.testing.expectEqual(Preset.amber_crt, preset);
    try std.testing.expectEqual(PostConfig.amber_crt, preset.config());

    preset = preset.next();
    try std.testing.expectEqual(Preset.arcade_scanlines, preset);
    try std.testing.expectEqual(PostConfig.arcade_scanlines, preset.config());

    preset = preset.next();
    try std.testing.expectEqual(Preset.none, preset);
}

test "PostConfig.none is exact pixel-for-pixel identity" {
    var surf = Surface.init(std.testing.allocator);
    defer surf.deinit();
    try surf.resize(6, 5);

    for (0..surf.height) |y| {
        for (0..surf.width) |x| {
            const r: u8 = @intCast((x * 41 + y * 13) % 256);
            const g: u8 = @intCast((x * 17 + y * 53) % 256);
            const b: u8 = @intCast((x * 29 + y * 31) % 256);
            const a: u8 = @intCast(100 + ((x + y) * 19) % 156);
            surf.pixels[y * surf.width + x] = Rgba.rgba(r, g, b, a);
        }
    }

    const before = try std.testing.allocator.dupe(Rgba, surf.pixels);
    defer std.testing.allocator.free(before);

    var post = PostBuffer.init(std.testing.allocator);
    defer post.deinit();

    try post.apply(&surf, PostConfig.none);
    try std.testing.expectEqualSlices(Rgba, before, surf.pixels);
    // Identity fast-path allocates nothing
    try std.testing.expectEqual(@as(usize, 0), post.scratch_a.len);
    try std.testing.expectEqual(@as(usize, 0), post.scratch_b.len);
}

test "bloom brightens neighbors of a hot pixel without overflowing u8" {
    var surf = Surface.init(std.testing.allocator);
    defer surf.deinit();
    try surf.resize(9, 9);
    surf.clear(Rgba.rgba(0, 0, 0, 200));

    // Single hot white pixel in center
    surf.pixels[4 * 9 + 4] = Rgba.rgba(255, 255, 255, 222);

    var post = PostBuffer.init(std.testing.allocator);
    defer post.deinit();

    try post.apply(&surf, .{ .bloom = 1.0, .bloom_threshold = 0.5 });

    // Center pixel stays clamped at 255 and keeps its alpha
    const center = surf.getPixel(4, 4);
    try std.testing.expectEqual(@as(u8, 255), center.r);
    try std.testing.expectEqual(@as(u8, 255), center.g);
    try std.testing.expectEqual(@as(u8, 255), center.b);
    try std.testing.expectEqual(@as(u8, 222), center.a);

    // Immediate neighbors brighten and preserve their original alpha
    const right = surf.getPixel(5, 4);
    const left = surf.getPixel(3, 4);
    const down = surf.getPixel(4, 5);
    const up = surf.getPixel(4, 3);
    try std.testing.expect(right.r > 0 and right.g > 0 and right.b > 0);
    try std.testing.expectEqual(right, left);
    try std.testing.expectEqual(right, down);
    try std.testing.expectEqual(right, up);
    try std.testing.expectEqual(@as(u8, 200), right.a);

    // Far corner remains dark
    const corner = surf.getPixel(0, 0);
    try std.testing.expectEqual(@as(u8, 0), corner.r);
    try std.testing.expectEqual(@as(u8, 0), corner.g);
    try std.testing.expectEqual(@as(u8, 0), corner.b);
}

test "scanlines darkens alternating rows deterministically" {
    var surf = Surface.init(std.testing.allocator);
    defer surf.deinit();
    try surf.resize(4, 6);
    const base = Rgba.rgba(200, 100, 50, 180);
    surf.clear(base);

    var post = PostBuffer.init(std.testing.allocator);
    defer post.deinit();

    try post.apply(&surf, .{ .scanlines = 0.5 });

    for (0..6) |y| {
        for (0..4) |x| {
            const p = surf.getPixel(@intCast(x), @intCast(y));
            try std.testing.expectEqual(@as(u8, 180), p.a);
            if (y % 2 == 0) {
                try std.testing.expectEqual(base, p);
            } else {
                try std.testing.expectEqual(@as(u8, 100), p.r);
                try std.testing.expectEqual(@as(u8, 50), p.g);
                try std.testing.expectEqual(@as(u8, 25), p.b);
            }
        }
    }
}

test "vignette darkens corners relative to center" {
    var surf = Surface.init(std.testing.allocator);
    defer surf.deinit();
    try surf.resize(16, 16);
    surf.clear(Rgba.rgba(200, 200, 200, 240));

    var post = PostBuffer.init(std.testing.allocator);
    defer post.deinit();

    try post.apply(&surf, .{ .vignette = 0.6 });

    const center = surf.getPixel(8, 8);
    const tl = surf.getPixel(0, 0);
    const tr = surf.getPixel(15, 0);
    const bl = surf.getPixel(0, 15);
    const br = surf.getPixel(15, 15);

    try std.testing.expect(center.r > tl.r);
    try std.testing.expect(center.g > tl.g);
    try std.testing.expect(center.b > tl.b);
    // Symmetric corners
    try std.testing.expectEqual(tl, tr);
    try std.testing.expectEqual(tl, bl);
    try std.testing.expectEqual(tl, br);
    // Alpha preserved
    try std.testing.expectEqual(@as(u8, 240), center.a);
    try std.testing.expectEqual(@as(u8, 240), tl.a);
}

test "chroma_shift shifts R/B channels safely at left and right edges" {
    var surf = Surface.init(std.testing.allocator);
    defer surf.deinit();
    try surf.resize(5, 1);
    surf.clear(Rgba.rgba(0, 0, 0, 255));
    surf.pixels[0] = Rgba.rgba(10, 20, 30, 111);
    surf.pixels[2] = Rgba.rgba(200, 150, 100, 222);
    surf.pixels[4] = Rgba.rgba(40, 50, 60, 133);

    var post = PostBuffer.init(std.testing.allocator);
    defer post.deinit();

    try post.apply(&surf, .{ .chroma_shift = 1 });

    // x=0 clamps R to x=0, reads B from x=1 (0)
    try std.testing.expectEqual(@as(u8, 10), surf.getPixel(0, 0).r);
    try std.testing.expectEqual(@as(u8, 20), surf.getPixel(0, 0).g);
    try std.testing.expectEqual(@as(u8, 0), surf.getPixel(0, 0).b);
    try std.testing.expectEqual(@as(u8, 111), surf.getPixel(0, 0).a);

    // x=1 gets B from x=2 (100) and R from x=0 (10)
    try std.testing.expectEqual(@as(u8, 10), surf.getPixel(1, 0).r);
    try std.testing.expectEqual(@as(u8, 100), surf.getPixel(1, 0).b);

    // x=3 gets R from x=2 (200) and B from x=4 (60)
    try std.testing.expectEqual(@as(u8, 200), surf.getPixel(3, 0).r);
    try std.testing.expectEqual(@as(u8, 60), surf.getPixel(3, 0).b);

    // x=4 clamps B to x=4 (60), keeps G=50 and A=133
    try std.testing.expectEqual(@as(u8, 0), surf.getPixel(4, 0).r);
    try std.testing.expectEqual(@as(u8, 50), surf.getPixel(4, 0).g);
    try std.testing.expectEqual(@as(u8, 60), surf.getPixel(4, 0).b);
    try std.testing.expectEqual(@as(u8, 133), surf.getPixel(4, 0).a);

    // Extreme negative/positive i8 shifts must not panic
    try post.apply(&surf, .{ .chroma_shift = -128 });
    try post.apply(&surf, .{ .chroma_shift = 127 });
}

test "phosphor_tint preserves black pixels and tints bright pixels" {
    const tints = [_]Tint{ .green_phosphor, .amber_phosphor, .cyan_crt };

    var post = PostBuffer.init(std.testing.allocator);
    defer post.deinit();

    for (tints) |tint| {
        var surf = Surface.init(std.testing.allocator);
        defer surf.deinit();
        try surf.resize(3, 1);
        surf.pixels[0] = Rgba.rgba(0, 0, 0, 255);
        surf.pixels[1] = Rgba.rgba(128, 128, 128, 200);
        surf.pixels[2] = Rgba.rgba(255, 255, 255, 255);

        const mid_lum_before = surf.pixels[1].luminance();

        try post.apply(&surf, .{ .phosphor_tint = tint });

        // Black stays pure black
        try std.testing.expectEqual(Rgba.black, surf.pixels[0]);

        // Mid-gray preserves luminance closely and preserves alpha
        try std.testing.expectEqual(@as(u8, 200), surf.pixels[1].a);
        try std.testing.expectApproxEqAbs(mid_lum_before, surf.pixels[1].luminance(), 0.02);

        // Dominant channel matches the chosen phosphor tint
        const bright = surf.pixels[2];
        switch (tint) {
            .green_phosphor => try std.testing.expect(bright.g > bright.r and bright.g > bright.b),
            .amber_phosphor => try std.testing.expect(bright.r >= bright.g and bright.g > bright.b),
            .cyan_crt => try std.testing.expect(bright.b >= bright.r and bright.g > bright.r),
            .none => unreachable,
        }
    }
}

test "degenerate surface sizes 0x0, 1x1, 2x2, 3x3 do not panic" {
    const sizes = [_][2]u16{
        .{ 0, 0 },
        .{ 1, 1 },
        .{ 2, 2 },
        .{ 3, 3 },
    };

    var post = PostBuffer.init(std.testing.allocator);
    defer post.deinit();

    var surf = Surface.init(std.testing.allocator);
    defer surf.deinit();

    const full_cfg: PostConfig = .{
        .bloom = 0.5,
        .bloom_threshold = 0.3,
        .scanlines = 0.4,
        .vignette = 0.5,
        .chroma_shift = 2,
        .phosphor_tint = .amber_phosphor,
    };

    for (sizes) |sz| {
        try surf.resize(sz[0], sz[1]);
        surf.clear(Rgba.white);
        try post.apply(&surf, full_cfg);
    }
}

test "repeated apply at same size reuses scratch buffers and resizes cleanly with zero leaks" {
    var surf = Surface.init(std.testing.allocator);
    defer surf.deinit();
    try surf.resize(8, 6);
    surf.clear(Rgba.fromHex(0xE0F0FF));

    var post = PostBuffer.init(std.testing.allocator);
    defer post.deinit();

    // First apply allocates scratch buffers
    try post.apply(&surf, PostConfig.phosphor_crt);
    const ptr_a = post.scratch_a.ptr;
    const ptr_b = post.scratch_b.ptr;
    try std.testing.expectEqual(@as(usize, 48), post.scratch_a.len);
    try std.testing.expectEqual(@as(usize, 48), post.scratch_b.len);

    // Repeated applies at same size perform zero reallocations (pointers unchanged)
    for (0..5) |_| {
        surf.clear(Rgba.fromHex(0xC0D0E0));
        try post.apply(&surf, PostConfig.phosphor_crt);
        try std.testing.expectEqual(ptr_a, post.scratch_a.ptr);
        try std.testing.expectEqual(ptr_b, post.scratch_b.ptr);
    }

    // Shrinking does not reallocate
    try surf.resize(4, 4);
    surf.clear(Rgba.white);
    try post.apply(&surf, PostConfig.amber_crt);
    try std.testing.expectEqual(ptr_a, post.scratch_a.ptr);
    try std.testing.expectEqual(ptr_b, post.scratch_b.ptr);

    // Growing reallocates cleanly without leaking old buffers
    try surf.resize(16, 12);
    surf.clear(Rgba.white);
    try post.apply(&surf, PostConfig.arcade_scanlines);
    try std.testing.expectEqual(@as(usize, 192), post.scratch_a.len);
    try std.testing.expectEqual(@as(usize, 192), post.scratch_b.len);
}

test "out-of-range and NaN/Inf config values clamp safely" {
    var surf = Surface.init(std.testing.allocator);
    defer surf.deinit();
    try surf.resize(5, 5);
    surf.clear(Rgba.rgba(180, 140, 100, 210));

    var post = PostBuffer.init(std.testing.allocator);
    defer post.deinit();

    const nan = std.math.nan(f32);
    const pos_inf = std.math.inf(f32);
    const neg_inf = -std.math.inf(f32);

    try post.apply(&surf, .{
        .bloom = pos_inf,
        .bloom_threshold = nan,
        .scanlines = 99.0,
        .vignette = neg_inf,
        .chroma_shift = 1,
        .phosphor_tint = .cyan_crt,
    });

    // Alpha preserved, no panic, valid RGBA
    for (surf.pixels) |p| {
        try std.testing.expectEqual(@as(u8, 210), p.a);
    }
}
