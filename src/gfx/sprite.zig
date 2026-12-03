//! 2D Sprite, Animation, Particle Emitter & Camera2D Kit for Terminal Games.
//!
//! Designed for zero-allocation hot loops on top of Phosphor's `Surface`.

const std = @import("std");
const surface_mod = @import("surface.zig");
const draw_mod = @import("draw.zig");
const gradient_mod = @import("../gradient.zig");

pub const Surface = surface_mod.Surface;
pub const Rgba = surface_mod.Rgba;
pub const Palette = gradient_mod.Palette;
pub const Gradient = gradient_mod.Gradient;
pub const Rgb = gradient_mod.Rgb;

/// 2D RGBA pixel sprite (borrowed or owned pixel slice) with normalized anchor.
pub const Sprite = struct {
    width: u16,
    height: u16,
    pixels: []const Rgba,
    anchor_x: f32 = 0.5,
    anchor_y: f32 = 0.5,

    pub const BlitOptions = struct {
        flip_x: bool = false,
        flip_y: bool = false,
        tint: Rgba = Rgba.rgb(255, 255, 255),
        alpha: u8 = 255,
        scale: u8 = 1,
    };

    /// Alpha-blended blit onto `dst` positioned at `(x, y)` using `anchor_x`/`anchor_y`,
    /// supporting flip, multiplicative tint, opacity, integer scaling, and full clipping.
    pub fn blit(self: Sprite, dst: *Surface, x: i32, y: i32, opts: BlitOptions) void {
        if (self.width == 0 or self.height == 0) return;
        if (dst.width == 0 or dst.height == 0) return;
        if (opts.scale == 0 or opts.alpha == 0 or opts.tint.a == 0) return;

        const required: usize = @as(usize, self.width) * @as(usize, self.height);
        if (self.pixels.len < required) return;

        const alpha_mul: u32 = (@as(u32, opts.alpha) * @as(u32, opts.tint.a) + 127) / 255;
        if (alpha_mul == 0) return;

        const scale: i64 = opts.scale;
        const scaled_w: i64 = @as(i64, self.width) * scale;
        const scaled_h: i64 = @as(i64, self.height) * scale;

        const ax: f32 = if (std.math.isFinite(self.anchor_x)) self.anchor_x else 0.5;
        const ay: f32 = if (std.math.isFinite(self.anchor_y)) self.anchor_y else 0.5;

        const off_x: i64 = @intFromFloat(@floor(@as(f64, @floatFromInt(scaled_w)) * @as(f64, ax)));
        const off_y: i64 = @intFromFloat(@floor(@as(f64, @floatFromInt(scaled_h)) * @as(f64, ay)));

        const origin_x: i64 = @as(i64, x) - off_x;
        const origin_y: i64 = @as(i64, y) - off_y;

        const clip_x0: i64 = @max(origin_x, 0);
        const clip_y0: i64 = @max(origin_y, 0);
        const clip_x1: i64 = @min(origin_x + scaled_w, @as(i64, dst.width));
        const clip_y1: i64 = @min(origin_y + scaled_h, @as(i64, dst.height));
        if (clip_x0 >= clip_x1 or clip_y0 >= clip_y1) return;

        const needs_tint = opts.tint.r != 255 or opts.tint.g != 255 or opts.tint.b != 255;
        const src_stride: usize = self.width;
        const dst_stride: usize = dst.width;
        const max_sx: i64 = @as(i64, self.width) - 1;
        const max_sy: i64 = @as(i64, self.height) - 1;

        var dy: i64 = clip_y0;
        while (dy < clip_y1) : (dy += 1) {
            const raw_sy = @divFloor(dy - origin_y, scale);
            const sy: usize = @intCast(if (opts.flip_y) max_sy - raw_sy else raw_sy);
            const src_row = sy * src_stride;
            const dst_row: usize = @as(usize, @intCast(dy)) * dst_stride;

            var dx: i64 = clip_x0;
            while (dx < clip_x1) : (dx += 1) {
                const raw_sx = @divFloor(dx - origin_x, scale);
                const sx: usize = @intCast(if (opts.flip_x) max_sx - raw_sx else raw_sx);

                var src_px = self.pixels[src_row + sx];
                if (src_px.a == 0) continue;

                if (needs_tint) {
                    src_px.r = @intCast((@as(u32, src_px.r) * @as(u32, opts.tint.r) + 127) / 255);
                    src_px.g = @intCast((@as(u32, src_px.g) * @as(u32, opts.tint.g) + 127) / 255);
                    src_px.b = @intCast((@as(u32, src_px.b) * @as(u32, opts.tint.b) + 127) / 255);
                }
                if (alpha_mul != 255) {
                    src_px.a = @intCast((@as(u32, src_px.a) * alpha_mul + 127) / 255);
                    if (src_px.a == 0) continue;
                }

                const dst_idx = dst_row + @as(usize, @intCast(dx));
                if (src_px.a == 255) {
                    dst.pixels[dst_idx] = src_px;
                } else {
                    dst.pixels[dst_idx] = Rgba.blendOver(src_px, dst.pixels[dst_idx]);
                }
            }
        }
    }
};

/// Playback looping behavior for `SpriteAnim`.
pub const LoopMode = enum {
    loop,
    once,
    ping_pong,
};

/// Frame-based sprite animation evaluated purely from elapsed seconds.
pub const SpriteAnim = struct {
    frames: []const Sprite,
    fps: f32 = 8.0,
    mode: LoopMode = .loop,

    /// Compute the active frame index at `elapsed_s` seconds.
    /// Safe on empty frames, non-positive fps, negative time, or NaN/Inf.
    pub fn frameIndex(self: SpriteAnim, elapsed_s: f32) usize {
        const n = self.frames.len;
        if (n <= 1) return 0;
        if (!std.math.isFinite(elapsed_s) or !std.math.isFinite(self.fps)) return 0;
        if (elapsed_s <= 0.0 or self.fps <= 0.0) return 0;

        const raw_f = @floor(@as(f64, elapsed_s) * @as(f64, self.fps));
        if (raw_f <= 0.0) return 0;

        return switch (self.mode) {
            .once => blk: {
                const last_f: f64 = @floatFromInt(n - 1);
                if (raw_f >= last_f) break :blk n - 1;
                break :blk @intFromFloat(raw_f);
            },
            .loop => blk: {
                const n_f: f64 = @floatFromInt(n);
                const idx: usize = @intFromFloat(@mod(raw_f, n_f));
                break :blk @min(idx, n - 1);
            },
            .ping_pong => blk: {
                const period: usize = (n - 1) * 2;
                const period_f: f64 = @floatFromInt(period);
                const pos: usize = @intFromFloat(@mod(raw_f, period_f));
                if (pos < n) break :blk pos;
                break :blk period - pos;
            },
        };
    }

    /// Return the active `Sprite` frame at `elapsed_s`, or `null` if `frames` is empty.
    pub fn frameAt(self: SpriteAnim, elapsed_s: f32) ?Sprite {
        if (self.frames.len == 0) return null;
        return self.frames[self.frameIndex(elapsed_s)];
    }
};

/// 2D game camera with zoom and decaying screen-shake.
pub const Camera2D = struct {
    x: f32 = 0,
    y: f32 = 0,
    zoom: f32 = 1.0,
    shake_mag: f32 = 0.0,
    shake_time: f32 = 0.0,
    rng: u64 = 0x9e3779b97f4a7c15,
    shake_duration: f32 = 0.0,
    shake_offset_x: f32 = 0.0,
    shake_offset_y: f32 = 0.0,

    /// Trigger a screen shake of `magnitude` pixels decaying over `duration_s` seconds.
    pub fn triggerShake(self: *Camera2D, magnitude: f32, duration_s: f32) void {
        if (!std.math.isFinite(magnitude) or !std.math.isFinite(duration_s)) return;
        if (magnitude <= 0.0 or duration_s <= 0.0) return;

        self.shake_mag = magnitude;
        self.shake_time = duration_s;
        self.shake_duration = duration_s;
        self.sampleShakeOffset(magnitude);
    }

    /// Advance camera shake decay by `dt` seconds.
    pub fn tick(self: *Camera2D, dt: f32) void {
        if (!std.math.isFinite(dt) or dt <= 0.0) return;
        if (self.shake_time <= 0.0) return;

        self.shake_time = @max(0.0, self.shake_time - dt);
        if (self.shake_time <= 0.0) {
            self.shake_mag = 0.0;
            self.shake_duration = 0.0;
            self.shake_offset_x = 0.0;
            self.shake_offset_y = 0.0;
            return;
        }

        const decay = if (self.shake_duration > 0.0)
            std.math.clamp(self.shake_time / self.shake_duration, 0.0, 1.0)
        else
            1.0;
        self.sampleShakeOffset(self.shake_mag * decay);
    }

    /// Project world coordinates `(wx, wy)` into screen pixel coordinates for a `view_w x view_h` viewport.
    pub fn worldToScreen(self: *const Camera2D, wx: f32, wy: f32, view_w: u16, view_h: u16) struct { x: i32, y: i32 } {
        const z: f32 = if (std.math.isFinite(self.zoom) and self.zoom > 0.0) self.zoom else 1.0;
        const cx: f32 = @as(f32, @floatFromInt(view_w)) * 0.5;
        const cy: f32 = @as(f32, @floatFromInt(view_h)) * 0.5;
        const sx = (wx - self.x) * z + cx + self.shake_offset_x;
        const sy = (wy - self.y) * z + cy + self.shake_offset_y;
        return .{
            .x = clampFloatToI32(@round(sx)),
            .y = clampFloatToI32(@round(sy)),
        };
    }

    fn sampleShakeOffset(self: *Camera2D, amp: f32) void {
        const rx = nextFloatSigned(&self.rng);
        const ry = nextFloatSigned(&self.rng);
        self.shake_offset_x = rx * amp;
        self.shake_offset_y = ry * amp;
    }
};

/// Single fixed-size particle entry inside `ParticleEmitter`.
pub const Particle = struct {
    x: f32 = 0,
    y: f32 = 0,
    vx: f32 = 0,
    vy: f32 = 0,
    age: f32 = 0,
    lifetime: f32 = 1,
    size: u8 = 1,
    active: bool = false,
};

/// Tuning parameters for `ParticleEmitter`.
pub const EmitterConfig = struct {
    gravity: f32 = 42.0,
    drag: f32 = 0.96,
    min_speed: f32 = 14.0,
    max_speed: f32 = 52.0,
    min_life: f32 = 0.35,
    max_life: f32 = 0.95,
    palette: Palette = .inferno,
    size: u8 = 1,
};

/// Zero-allocation fixed-pool 2D particle emitter (`MAX_PARTICLES = 256`).
pub const ParticleEmitter = struct {
    pub const MAX_PARTICLES: usize = 256;

    config: EmitterConfig,
    particles: [MAX_PARTICLES]Particle = @splat(.{}),
    rng: u64 = 0x243f6a8885a308d3,

    /// Initialize an empty particle emitter with `cfg` (zero heap allocations).
    pub fn init(cfg: EmitterConfig) ParticleEmitter {
        return .{ .config = cfg };
    }

    /// Spawn up to `count` radial burst particles at `(x, y)` into inactive pool slots.
    pub fn burst(self: *ParticleEmitter, x: f32, y: f32, count: usize) void {
        if (count == 0 or !std.math.isFinite(x) or !std.math.isFinite(y)) return;

        const lo_speed = @min(self.config.min_speed, self.config.max_speed);
        const hi_speed = @max(self.config.min_speed, self.config.max_speed);
        const lo_life = @max(@as(f32, 0.01), @min(self.config.min_life, self.config.max_life));
        const hi_life = @max(lo_life, @max(self.config.min_life, self.config.max_life));
        const p_size: u8 = @max(@as(u8, 1), self.config.size);

        var spawned: usize = 0;
        for (&self.particles) |*p| {
            if (spawned >= count) break;
            if (p.active) continue;

            const angle = nextFloat01(&self.rng) * (2.0 * std.math.pi);
            const speed = lo_speed + nextFloat01(&self.rng) * (hi_speed - lo_speed);
            const life = lo_life + nextFloat01(&self.rng) * (hi_life - lo_life);

            p.* = .{
                .x = x,
                .y = y,
                .vx = @cos(angle) * speed,
                .vy = @sin(angle) * speed,
                .age = 0.0,
                .lifetime = life,
                .size = p_size,
                .active = true,
            };
            spawned += 1;
        }
    }

    /// Advance all active particles by `dt` seconds (gravity, drag, aging, expiration).
    pub fn tick(self: *ParticleEmitter, dt: f32) void {
        if (!std.math.isFinite(dt) or dt <= 0.0) return;

        const drag_clamped = std.math.clamp(self.config.drag, 0.0, 1.0);
        const drag_factor = std.math.pow(f32, drag_clamped, dt * 60.0);

        for (&self.particles) |*p| {
            if (!p.active) continue;

            p.age += dt;
            if (p.age >= p.lifetime) {
                p.active = false;
                continue;
            }

            p.vy += self.config.gravity * dt;
            p.vx *= drag_factor;
            p.vy *= drag_factor;
            p.x += p.vx * dt;
            p.y += p.vy * dt;
        }
    }

    /// Return the number of currently active particles.
    pub fn activeCount(self: *const ParticleEmitter) usize {
        var n: usize = 0;
        for (&self.particles) |*p| {
            if (p.active) n += 1;
        }
        return n;
    }

    /// Render all active particles onto `surface`, optionally projected through `cam`.
    pub fn draw(self: *const ParticleEmitter, surface: *Surface, cam: ?Camera2D) void {
        if (surface.width == 0 or surface.height == 0) return;

        const grad = self.config.palette.gradient();
        for (&self.particles) |*p| {
            if (!p.active) continue;

            const life_t = std.math.clamp(p.age / @max(p.lifetime, 1e-4), 0.0, 1.0);
            const rgb = grad.sample(1.0 - life_t);
            const alpha: u8 = @intFromFloat(std.math.clamp(@round((1.0 - life_t) * 255.0), 0.0, 255.0));
            if (alpha == 0) continue;

            const color = Rgba.rgba(rgb.r, rgb.g, rgb.b, alpha);
            var sx: i32 = undefined;
            var sy: i32 = undefined;
            if (cam) |c| {
                const pos = c.worldToScreen(p.x, p.y, surface.width, surface.height);
                sx = pos.x;
                sy = pos.y;
            } else {
                sx = clampFloatToI32(@round(p.x));
                sy = clampFloatToI32(@round(p.y));
            }

            if (p.size <= 1) {
                draw_mod.blendPixel(surface, sx, sy, color);
            } else {
                const sz: i32 = p.size;
                const half: i32 = @divTrunc(sz, 2);
                draw_mod.fillRect(surface, sx - half, sy - half, sz, sz, color);
            }
        }
    }
};

fn nextU64(state: *u64) u64 {
    state.* +%= 0x9e3779b97f4a7c15;
    var z = state.*;
    z = (z ^ (z >> 30)) *% 0xbf58476d1ce4e5b9;
    z = (z ^ (z >> 27)) *% 0x94d049bb133111eb;
    return z ^ (z >> 31);
}

fn nextFloat01(state: *u64) f32 {
    const bits: u32 = @truncate(nextU64(state) >> 40);
    return @as(f32, @floatFromInt(bits)) / @as(f32, @floatFromInt(@as(u32, 1) << 24));
}

fn nextFloatSigned(state: *u64) f32 {
    return nextFloat01(state) * 2.0 - 1.0;
}

fn clampFloatToI32(v: f32) i32 {
    if (!std.math.isFinite(v)) return 0;
    const min_f: f32 = @floatFromInt(std.math.minInt(i32));
    const max_f: f32 = 2147483520.0;
    if (v <= min_f) return std.math.minInt(i32);
    if (v >= max_f) return std.math.maxInt(i32);
    return @intFromFloat(v);
}

// ─────────────────────────────────────────────────────────────────────────────
// Unit Tests
// ─────────────────────────────────────────────────────────────────────────────

test "Sprite.blit normal, flip_x, flip_y, tint, scale, and out-of-bounds" {
    const r = Rgba.rgb(255, 0, 0);
    const g = Rgba.rgb(0, 255, 0);
    const b = Rgba.rgb(0, 0, 255);
    const t = Rgba.transparent;

    // 2x2 asymmetric sprite:
    // [ R, G ]
    // [ B, T ]
    const pixels = [_]Rgba{ r, g, b, t };
    const spr: Sprite = .{
        .width = 2,
        .height = 2,
        .pixels = &pixels,
        .anchor_x = 0.0,
        .anchor_y = 0.0,
    };

    var surf = Surface.init(std.testing.allocator);
    defer surf.deinit();
    try surf.resize(8, 8);
    surf.clear(Rgba.black);

    // Normal blit at (1, 1)
    spr.blit(&surf, 1, 1, .{});
    try std.testing.expectEqual(r, surf.getPixel(1, 1));
    try std.testing.expectEqual(g, surf.getPixel(2, 1));
    try std.testing.expectEqual(b, surf.getPixel(1, 2));
    try std.testing.expectEqual(Rgba.black, surf.getPixel(2, 2)); // transparent pixel skipped

    // flip_x at (4, 1)
    spr.blit(&surf, 4, 1, .{ .flip_x = true });
    try std.testing.expectEqual(g, surf.getPixel(4, 1));
    try std.testing.expectEqual(r, surf.getPixel(5, 1));
    try std.testing.expectEqual(Rgba.black, surf.getPixel(4, 2));
    try std.testing.expectEqual(b, surf.getPixel(5, 2));

    // flip_y at (1, 4)
    spr.blit(&surf, 1, 4, .{ .flip_y = true });
    try std.testing.expectEqual(b, surf.getPixel(1, 4));
    try std.testing.expectEqual(Rgba.black, surf.getPixel(2, 4));
    try std.testing.expectEqual(r, surf.getPixel(1, 5));
    try std.testing.expectEqual(g, surf.getPixel(2, 5));

    // Tint + scale = 2
    surf.clear(Rgba.black);
    spr.blit(&surf, 0, 0, .{
        .tint = Rgba.rgb(128, 255, 255),
        .scale = 2,
    });
    // Top-left 2x2 block is tinted red (~128, 0, 0)
    try std.testing.expectEqual(@as(u8, 128), surf.getPixel(0, 0).r);
    try std.testing.expectEqual(@as(u8, 128), surf.getPixel(1, 1).r);
    try std.testing.expectEqual(g, surf.getPixel(2, 0));
    try std.testing.expectEqual(g, surf.getPixel(3, 1));

    // Out-of-bounds and partial clipping must not panic
    spr.blit(&surf, -100, -100, .{});
    spr.blit(&surf, 100, 100, .{});
    spr.blit(&surf, -1, -1, .{ .scale = 2 });
    spr.blit(&surf, 7, 7, .{ .scale = 3 });
    spr.blit(&surf, 0, 0, .{ .scale = 0 });
    spr.blit(&surf, 0, 0, .{ .alpha = 0 });
}

test "SpriteAnim loop, once, ping_pong, empty frames, and NaN elapsed" {
    const px = [_]Rgba{Rgba.white};
    const f0: Sprite = .{ .width = 1, .height = 1, .pixels = &px };
    const f1: Sprite = .{ .width = 1, .height = 1, .pixels = &px };
    const f2: Sprite = .{ .width = 1, .height = 1, .pixels = &px };
    const f3: Sprite = .{ .width = 1, .height = 1, .pixels = &px };
    const frames = [_]Sprite{ f0, f1, f2, f3 };

    // Loop mode at 4 fps (0.25s per frame)
    const loop_anim: SpriteAnim = .{ .frames = &frames, .fps = 4.0, .mode = .loop };
    try std.testing.expectEqual(@as(usize, 0), loop_anim.frameIndex(0.0));
    try std.testing.expectEqual(@as(usize, 1), loop_anim.frameIndex(0.25));
    try std.testing.expectEqual(@as(usize, 3), loop_anim.frameIndex(0.75));
    try std.testing.expectEqual(@as(usize, 0), loop_anim.frameIndex(1.0));
    try std.testing.expectEqual(@as(usize, 2), loop_anim.frameIndex(1.5));
    try std.testing.expect(loop_anim.frameAt(0.5) != null);

    // Once mode clamps at last frame
    const once_anim: SpriteAnim = .{ .frames = &frames, .fps = 4.0, .mode = .once };
    try std.testing.expectEqual(@as(usize, 0), once_anim.frameIndex(0.0));
    try std.testing.expectEqual(@as(usize, 2), once_anim.frameIndex(0.5));
    try std.testing.expectEqual(@as(usize, 3), once_anim.frameIndex(10.0));

    // Ping-pong mode: 0, 1, 2, 3, 2, 1, 0, 1...
    const pp_anim: SpriteAnim = .{ .frames = &frames, .fps = 1.0, .mode = .ping_pong };
    const expected = [_]usize{ 0, 1, 2, 3, 2, 1, 0, 1 };
    for (expected, 0..) |exp, i| {
        try std.testing.expectEqual(exp, pp_anim.frameIndex(@floatFromInt(i)));
    }

    // NaN / negative elapsed
    try std.testing.expectEqual(@as(usize, 0), loop_anim.frameIndex(std.math.nan(f32)));
    try std.testing.expectEqual(@as(usize, 0), loop_anim.frameIndex(-5.0));

    // Empty frames
    const empty_anim: SpriteAnim = .{ .frames = &.{} };
    try std.testing.expectEqual(@as(usize, 0), empty_anim.frameIndex(1.0));
    try std.testing.expect(empty_anim.frameAt(1.0) == null);
}

test "ParticleEmitter burst, tick, decay to 0 active, and draw" {
    var emitter = ParticleEmitter.init(.{
        .min_life = 0.2,
        .max_life = 0.4,
        .size = 2,
    });
    try std.testing.expectEqual(@as(usize, 0), emitter.activeCount());

    emitter.burst(16.0, 16.0, 32);
    try std.testing.expectEqual(@as(usize, 32), emitter.activeCount());

    // Draw onto surface (both with and without camera)
    var surf = Surface.init(std.testing.allocator);
    defer surf.deinit();
    try surf.resize(32, 32);
    surf.clear(Rgba.black);

    emitter.draw(&surf, null);
    var lit_pixels: usize = 0;
    for (surf.pixels) |px| {
        if (px.r != 0 or px.g != 0 or px.b != 0) lit_pixels += 1;
    }
    try std.testing.expect(lit_pixels > 0);

    // Draw with Camera2D
    const cam: Camera2D = .{ .x = 16.0, .y = 16.0, .zoom = 1.0 };
    surf.clear(Rgba.black);
    emitter.draw(&surf, cam);

    // Tick past max_life so all particles expire
    var i: usize = 0;
    while (i < 40) : (i += 1) {
        emitter.tick(1.0 / 60.0);
    }
    try std.testing.expectEqual(@as(usize, 0), emitter.activeCount());

    // Capacity cap: requesting more than MAX_PARTICLES never overflows
    emitter.burst(0.0, 0.0, ParticleEmitter.MAX_PARTICLES + 100);
    try std.testing.expectEqual(ParticleEmitter.MAX_PARTICLES, emitter.activeCount());
}

test "Camera2D worldToScreen, triggerShake, and decay" {
    var cam: Camera2D = .{ .x = 10.0, .y = 20.0, .zoom = 2.0 };

    // World point at camera center maps to viewport center
    const center = cam.worldToScreen(10.0, 20.0, 100, 80);
    try std.testing.expectEqual(@as(i32, 50), center.x);
    try std.testing.expectEqual(@as(i32, 40), center.y);

    // Offset world point scaled by zoom
    const offset = cam.worldToScreen(15.0, 17.0, 100, 80);
    try std.testing.expectEqual(@as(i32, 60), offset.x);
    try std.testing.expectEqual(@as(i32, 34), offset.y);

    // Trigger shake and verify it offsets and then decays cleanly to zero
    cam.triggerShake(8.0, 0.5);
    try std.testing.expect(cam.shake_time > 0.0);
    try std.testing.expect(cam.shake_mag == 8.0);

    cam.tick(0.25);
    try std.testing.expectApproxEqAbs(@as(f32, 0.25), cam.shake_time, 1e-5);
    try std.testing.expect(@abs(cam.shake_offset_x) <= 4.01);
    try std.testing.expect(@abs(cam.shake_offset_y) <= 4.01);

    cam.tick(0.5);
    try std.testing.expectEqual(@as(f32, 0.0), cam.shake_time);
    try std.testing.expectEqual(@as(f32, 0.0), cam.shake_mag);
    try std.testing.expectEqual(@as(f32, 0.0), cam.shake_offset_x);
    try std.testing.expectEqual(@as(f32, 0.0), cam.shake_offset_y);

    const settled = cam.worldToScreen(10.0, 20.0, 100, 80);
    try std.testing.expectEqual(@as(i32, 50), settled.x);
    try std.testing.expectEqual(@as(i32, 40), settled.y);
}
