//! Interactive P-N Junction Diode Simulator widget (`DiodeSim`).
//!
//! Simulates a semiconductor P-N junction with Shockley-inspired forward/reverse/
//! breakdown I-V physics, dynamic depletion zone width, majority carrier drift
//! (holes `+` and electrons `-`), photon recombination flashes, and interactive
//! charge injection. Renders into a reusable `Surface` (zero per-frame
//! reallocations when dimensions are unchanged) and encodes via any of the 5
//! swappable terminal `Encoder`s.

const std = @import("std");
const Allocator = std.mem.Allocator;

const surface_mod = @import("../surface.zig");
const encoders_mod = @import("../encoders.zig");
const post_mod = @import("../post.zig");
const gradient_mod = @import("../../gradient.zig");
const layout = @import("../../layout.zig");
const render_commands = @import("../../render_commands.zig");

pub const Surface = surface_mod.Surface;
pub const Rgba = surface_mod.Rgba;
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

// ─────────────────────────────────────────────────────────────────────────────
// Physics Constants & Functions
// ─────────────────────────────────────────────────────────────────────────────

pub const MIN_VOLTAGE: f64 = -4.0;
pub const MAX_VOLTAGE: f64 = 1.2;
pub const KNEE_VOLTAGE: f64 = 0.7;
pub const BREAKDOWN_VOLTAGE: f64 = -3.2;

pub const MAX_PARTICLES: usize = 96;
pub const MAX_FLASHES: usize = 24;
pub const IV_SAMPLES: usize = 80;

/// Realistic Shockley-inspired diode current in milliamps (mA):
/// - Forward bias (`v >= 0`): smooth exponential knee around `0.7V`, reaching
///   ~`52.8 mA` at `1.2V` (clamped cleanly to `[-60, 60] mA`).
/// - Reverse bias (`-3.2 < v < 0`): tiny reverse saturation leakage (`~ -0.05 mA`).
/// - Reverse breakdown (`v <= -3.2`): steep avalanche/Zener current down to
///   ~`-45 mA` at `-4.0V`.
pub fn currentMa(v: f64) f64 {
    if (!std.math.isFinite(v)) return 0.0;

    if (v >= 0.0) {
        // Clamp exponent argument to avoid overflow on extreme inputs.
        const v_clamped = @min(v, 2.0);
        const raw = 0.01 * (@exp(v_clamped / 0.14) - 1.0);
        return std.math.clamp(raw, 0.0, 60.0);
    }

    // Reverse saturation leakage with tiny monotonic slope so I(v) is strictly
    // increasing across the entire reverse region and continuous at v = 0.
    const leakage = -0.05 * (1.0 - @exp(v / 0.15)) + 0.002 * v;

    if (v > BREAKDOWN_VOLTAGE) {
        return leakage;
    }

    // Steep avalanche / Zener breakdown below BREAKDOWN_VOLTAGE (-3.2V).
    const dv = @min(BREAKDOWN_VOLTAGE - v, 2.0);
    const avalanche = -0.45 * (@exp(dv / 0.1735) - 1.0);
    return std.math.clamp(leakage + avalanche, -60.0, 0.0);
}

/// Depletion zone width as a fraction of the diode body width:
/// - `~0.04` when strongly forward-biased past `0.7V`
/// - `~0.18` at `0.0V` thermal equilibrium
/// - Widening up to `~0.52` at `-4.0V` reverse bias
pub fn depletionFraction(v: f64) f32 {
    if (!std.math.isFinite(v)) return 0.18;

    const frac: f64 = if (v <= 0.0)
        0.18 * @sqrt(1.0 + (-v) / 0.544)
    else
        0.04 + 0.14 * @exp(-v / 0.30);

    return @floatCast(std.math.clamp(frac, 0.04, 0.56));
}

// ─────────────────────────────────────────────────────────────────────────────
// Particle & Flash Types (Fixed POD Pools)
// ─────────────────────────────────────────────────────────────────────────────

pub const CarrierKind = enum(u8) {
    hole, // Positive majority carrier (+) on P-side (magenta/coral)
    electron, // Negative majority carrier (-) on N-side (electric cyan)
};

pub const Particle = struct {
    kind: CarrierKind = .hole,
    x: f32 = 0.25,
    y: f32 = 0.5,
    vx: f32 = 0.0,
    vy: f32 = 0.0,
    boost: f32 = 0.0, // Extra glow energy (1.0 when freshly injected, decays to 0)
    active: bool = false,
};

pub const RecombFlash = struct {
    x: f32 = 0.5,
    y: f32 = 0.5,
    age: f32 = 0.0,
    max_age: f32 = 0.42,
    active: bool = false,
};

// ─────────────────────────────────────────────────────────────────────────────
// DiodeSim Widget
// ─────────────────────────────────────────────────────────────────────────────

const diode = @This();

pub const DiodeSim = struct {
    pub const MIN_VOLTAGE: f64 = diode.MIN_VOLTAGE;
    pub const MAX_VOLTAGE: f64 = diode.MAX_VOLTAGE;
    pub const KNEE_VOLTAGE: f64 = diode.KNEE_VOLTAGE;
    pub const BREAKDOWN_VOLTAGE: f64 = diode.BREAKDOWN_VOLTAGE;
    pub const MAX_PARTICLES: usize = diode.MAX_PARTICLES;
    pub const MAX_FLASHES: usize = diode.MAX_FLASHES;
    pub const IV_SAMPLES: usize = diode.IV_SAMPLES;

    pub const HOLE_COLOR: Rgba = Rgba.fromHex(0xFF6688);
    pub const ELECTRON_COLOR: Rgba = Rgba.fromHex(0x44EEFF);
    pub const FLASH_COLOR: Rgba = Rgba.fromHex(0xFFEE88);

    const INITIAL_HOLES: usize = 32;
    const INITIAL_ELECTRONS: usize = 32;
    const INJECT_BURST_COUNT: usize = 8;
    const CELL_ASPECT: f32 = 2.0;

    surface: Surface,
    post_buffer: post_mod.PostBuffer,
    post_preset: post_mod.Preset = .none,
    encoder: Encoder = .half_block,
    bias_v: f64 = 0.0,
    running: bool = false,
    sim_time: f32 = 0.0,
    recomb_count: u32 = 0,

    particles: [diode.MAX_PARTICLES]Particle = @splat(.{}),
    flashes: [diode.MAX_FLASHES]RecombFlash = @splat(.{}),

    iv_v: [diode.IV_SAMPLES]f64 = @splat(0.0),
    iv_i: [diode.IV_SAMPLES]f64 = @splat(0.0),
    op_v: [1]f64 = .{0.0},
    op_i: [1]f64 = .{0.0},

    rng_state: u64 = 0x9E3779B97F4A7C15,
    next_inject_cursor: usize = 0,
    next_flash_cursor: usize = 0,

    pub fn init(allocator: Allocator) DiodeSim {
        var sim = DiodeSim{
            .surface = Surface.init(allocator),
            .post_buffer = post_mod.PostBuffer.init(allocator),
        };
        sim.precomputeIvCurve();
        sim.updateOperatingPoint();
        sim.seedParticles();
        return sim;
    }

    pub fn deinit(self: *DiodeSim) void {
        self.post_buffer.deinit();
        self.surface.deinit();
    }

    pub fn nextPostPreset(self: *DiodeSim) void {
        self.post_preset = self.post_preset.next();
    }

    pub fn currentMa(v: f64) f64 {
        return diode.currentMa(v);
    }

    pub fn depletionFraction(v: f64) f32 {
        return diode.depletionFraction(v);
    }

    /// Set the applied bias voltage, clamped to `[MIN_VOLTAGE, MAX_VOLTAGE]`,
    /// and update the live operating point `(op_v, op_i)`.
    pub fn setVoltage(self: *DiodeSim, v: f64) void {
        if (!std.math.isFinite(v)) return;
        self.bias_v = std.math.clamp(v, diode.MIN_VOLTAGE, diode.MAX_VOLTAGE);
        self.updateOperatingPoint();
    }

    pub fn nextEncoder(self: *DiodeSim) void {
        self.encoder = self.encoder.next();
    }

    pub fn prevEncoder(self: *DiodeSim) void {
        self.encoder = self.encoder.prev();
    }

    pub fn toggleRunning(self: *DiodeSim) void {
        self.running = !self.running;
    }

    /// Reset bias voltage, simulation clock, recombination counter, flashes,
    /// and carrier positions back to thermal equilibrium (`0.0V`, paused).
    pub fn reset(self: *DiodeSim) void {
        self.bias_v = 0.0;
        self.running = false;
        self.sim_time = 0.0;
        self.recomb_count = 0;
        self.rng_state = 0x9E3779B97F4A7C15;
        self.next_inject_cursor = 0;
        self.next_flash_cursor = 0;
        self.flashes = @splat(.{});
        self.updateOperatingPoint();
        self.seedParticles();
    }

    /// Inject a burst of holes (`+`) if clicked on the P-type left half, or
    /// electrons (`-`) if clicked on the N-type right half, at `(local_x, local_y)`
    /// with outward radial velocity.
    pub fn injectChargeAtCell(
        self: *DiodeSim,
        local_x: u16,
        local_y: u16,
        cell_w: u16,
        cell_h: u16,
    ) void {
        if (cell_w == 0 or cell_h == 0) return;

        const nx = std.math.clamp(
            (@as(f32, @floatFromInt(local_x)) + 0.5) / @as(f32, @floatFromInt(cell_w)),
            0.06,
            0.94,
        );
        const ny = std.math.clamp(
            (@as(f32, @floatFromInt(local_y)) + 0.5) / @as(f32, @floatFromInt(cell_h)),
            0.08,
            0.92,
        );

        const kind: CarrierKind = if (nx < 0.5) .hole else .electron;
        const base_angle = self.randFloat() * std.math.tau;
        // Immediate bright flash ring at the click point so charge injection is unmistakable.
        self.spawnFlash(nx, ny);
        const junction_kick: f32 = if (kind == .hole) 0.42 else -0.42;

        for (0..INJECT_BURST_COUNT) |i| {
            const slot = self.allocParticleSlot();
            const frac = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(INJECT_BURST_COUNT));
            const angle = base_angle + frac * std.math.tau + (self.randFloat() - 0.5) * 0.25;
            const speed: f32 = 0.24 + self.randFloat() * 0.26;
            const jitter_x = (self.randFloat() - 0.5) * 0.02;
            const jitter_y = (self.randFloat() - 0.5) * 0.03;

            self.particles[slot] = .{
                .kind = kind,
                .x = std.math.clamp(nx + jitter_x, 0.05, 0.95),
                .y = std.math.clamp(ny + jitter_y, 0.08, 0.92),
                .vx = @cos(angle) * speed + junction_kick,
                .vy = @sin(angle) * speed,
                .boost = 1.0,
                .active = true,
            };
        }
    }

    /// Advance carrier drift, thermal motion, junction recombination, and photon
    /// flashes by `dt` seconds. Does nothing when `running == false`.
    pub fn tick(self: *DiodeSim, dt: f32) void {
        if (!self.running) return;
        if (!std.math.isFinite(dt) or dt <= 0.0) return;

        const step = @min(dt, 0.1);
        self.sim_time += step;

        const dep = diode.depletionFraction(self.bias_v);
        const dep_left: f32 = 0.5 - dep * 0.5;
        const dep_right: f32 = 0.5 + dep * 0.5;
        const current = diode.currentMa(self.bias_v);
        const forward_drive: f32 = if (self.bias_v > 0.0)
            @floatCast(std.math.clamp(current / 50.0, 0.0, 1.2))
        else
            0.0;
        const breakdown_drive: f32 = if (self.bias_v <= diode.BREAKDOWN_VOLTAGE)
            @floatCast(std.math.clamp(-current / 45.0, 0.0, 1.2))
        else
            0.0;

        // Advance existing photon flashes.
        for (&self.flashes) |*f| {
            if (!f.active) continue;
            f.age += step;
            if (f.age >= f.max_age) {
                f.active = false;
            }
        }

        // Advance active charge carriers.
        const thermal_amp: f32 = 0.35;
        const damping: f32 = @exp(-step * 3.8);

        for (&self.particles) |*p| {
            if (!p.active) continue;

            // Decay injection glow boost.
            if (p.boost > 0.0) {
                p.boost = @max(0.0, p.boost - step * 0.75);
            }

            // Thermal jitter.
            const jx = (self.randFloat() - 0.5) * 2.0 * thermal_amp;
            const jy = (self.randFloat() - 0.5) * 2.0 * thermal_amp;

            // Compute horizontal electrostatic + bias drift target velocity.
            // Below the ~0.55V silicon turn-on threshold, the built-in barrier still blocks
            // majority carriers so I ≈ 0 mA and no spontaneous recombination flashes occur.
            var target_vx: f32 = 0.0;
            if (self.bias_v >= 0.55 and forward_drive > 0.005) {
                // Forward conduction past the knee: holes drift right (+x), electrons drift left (-x).
                const base_speed: f32 = 0.05 + 0.62 * @sqrt(forward_drive);
                target_vx = if (p.kind == .hole) base_speed else -base_speed;
            } else if (self.bias_v <= diode.BREAKDOWN_VOLTAGE) {
                // Reverse breakdown: avalanche sweep across the junction.
                const av_speed: f32 = 0.20 + 0.55 * @sqrt(breakdown_drive);
                target_vx = if (p.kind == .hole) -av_speed else av_speed;
            } else {
                // Sub-threshold (< 0.55V) or reverse bias: depletion barrier repels
                // ordinary majority carriers out of the depletion zone (barrier weakens as V -> 0.55V).
                const barrier_v: f32 = @floatCast(@max(0.05, 0.70 - self.bias_v));
                const repel_strength: f32 = 0.14 + barrier_v * 0.14;
                if (p.kind == .hole and p.x > dep_left - 0.015) {
                    target_vx = -repel_strength;
                } else if (p.kind == .electron and p.x < dep_right + 0.015) {
                    target_vx = repel_strength;
                }
            }

            p.vx = p.vx * damping + (target_vx + jx) * (1.0 - damping);
            p.vy = p.vy * damping + jy * (1.0 - damping);

            p.x += p.vx * step;
            p.y += p.vy * step;

            // Vertical reflection within diode body.
            if (p.y < 0.08) {
                p.y = 0.08;
                p.vy = @abs(p.vy) * 0.6;
            } else if (p.y > 0.92) {
                p.y = 0.92;
                p.vy = -@abs(p.vy) * 0.6;
            }

            // Junction recombination / avalanche / terminal boundary handling.
            if (self.bias_v >= 0.55 and forward_drive > 0.005) {
                const recomb_band: f32 = @max(0.025, dep * 0.45);
                const reached_junction = switch (p.kind) {
                    .hole => p.x >= 0.5 - recomb_band,
                    .electron => p.x <= 0.5 + recomb_band,
                };
                if (reached_junction) {
                    // Probability of recombination scales with actual Shockley forward current.
                    const prob: f32 = std.math.clamp(0.15 + forward_drive * 0.85, 0.15, 1.0);
                    if (self.randFloat() <= prob or p.boost > 0.1 or
                        (p.kind == .hole and p.x >= 0.54) or
                        (p.kind == .electron and p.x <= 0.46))
                    {
                        self.spawnFlash(0.5 + (self.randFloat() - 0.5) * 0.04, p.y);
                        self.recomb_count +|= 1;
                        self.respawnAtTerminal(p);
                        continue;
                    }
                }
            } else if (self.bias_v <= diode.BREAKDOWN_VOLTAGE) {
                // During breakdown, carriers reaching terminals recycle from the
                // opposite side of the junction with avalanche flashes.
                if (p.kind == .hole and p.x <= 0.06) {
                    self.spawnFlash(0.5 + (self.randFloat() - 0.5) * dep * 0.7, p.y);
                    self.recomb_count +|= 1;
                    p.x = dep_right - self.randFloat() * 0.05;
                    p.y = 0.10 + self.randFloat() * 0.80;
                    p.vx = -0.35;
                    p.boost = 0.8;
                    continue;
                } else if (p.kind == .electron and p.x >= 0.94) {
                    self.spawnFlash(0.5 + (self.randFloat() - 0.5) * dep * 0.7, p.y);
                    self.recomb_count +|= 1;
                    p.x = dep_left + self.randFloat() * 0.05;
                    p.y = 0.10 + self.randFloat() * 0.80;
                    p.vx = 0.35;
                    p.boost = 0.8;
                    continue;
                }
            } else {
                // Injected minority/boosted carriers that cross x = 0.5 recombine too!
                if (p.boost > 0.05) {
                    const crossed = switch (p.kind) {
                        .hole => p.x >= 0.5,
                        .electron => p.x <= 0.5,
                    };
                    if (crossed) {
                        self.spawnFlash(0.5, p.y);
                        self.recomb_count +|= 1;
                        self.respawnAtTerminal(p);
                        continue;
                    }
                }
            }

            // Keep particles inside horizontal diode bounds.
            if (p.x < 0.05) {
                p.x = 0.05;
                p.vx = @abs(p.vx) * 0.5;
            } else if (p.x > 0.95) {
                p.x = 0.95;
                p.vx = -@abs(p.vx) * 0.5;
            }
        }
    }

    /// Rasterize the P-N junction cross-section, depletion zone, terminals,
    /// charge carriers, and photon flashes into `self.surface`.
    /// Performs zero reallocation when pixel dimensions are unchanged.
    pub fn renderToSurface(self: *DiodeSim, cell_w: u16, cell_h: u16) !void {
        const ppc = self.encoder.pixelsPerCell();
        const px_w_u32 = @as(u32, cell_w) * @as(u32, ppc.x);
        const px_h_u32 = @as(u32, cell_h) * @as(u32, ppc.y);
        const px_w: u16 = @intCast(@min(px_w_u32, std.math.maxInt(u16)));
        const px_h: u16 = @intCast(@min(px_h_u32, std.math.maxInt(u16)));

        try self.surface.resize(px_w, px_h);
        if (px_w == 0 or px_h == 0) return;

        const w_f = @as(f32, @floatFromInt(px_w));
        const h_f = @as(f32, @floatFromInt(px_h));
        const contact_w: i32 = if (px_w >= 8) @max(1, @divTrunc(@as(i32, px_w), 24)) else 0;
        const body_x0: i32 = contact_w;
        const body_x1: i32 = @max(body_x0, @as(i32, px_w) - contact_w);
        const body_w: i32 = body_x1 - body_x0;

        const dep = diode.depletionFraction(self.bias_v);
        const dep_px_w: i32 = @max(1, @as(i32, @intFromFloat(@round(@as(f32, @floatFromInt(body_w)) * dep))));
        const mid_x: i32 = @divTrunc(@as(i32, px_w), 2);
        const dep_x0: i32 = std.math.clamp(mid_x - @divTrunc(dep_px_w, 2), body_x0, body_x1);
        const dep_x1: i32 = std.math.clamp(dep_x0 + dep_px_w, dep_x0, body_x1);

        const current = diode.currentMa(self.bias_v);
        const fwd_glow: f32 = if (current > 0.0) @floatCast(std.math.clamp(current / 50.0, 0.0, 1.0)) else 0.0;
        const brk_glow: f32 = if (self.bias_v <= diode.BREAKDOWN_VOLTAGE) @floatCast(std.math.clamp(-current / 45.0, 0.0, 1.0)) else 0.0;

        // 1. P-type left region & N-type right region subtle tinted backgrounds.
        const p_bg = Rgba.rgb(
            @intFromFloat(std.math.clamp(34.0 + fwd_glow * 14.0, 0.0, 255.0)),
            16,
            26,
        );
        const n_bg = Rgba.rgb(
            14,
            @intFromFloat(std.math.clamp(28.0 + fwd_glow * 12.0, 0.0, 255.0)),
            @intFromFloat(std.math.clamp(42.0 + fwd_glow * 14.0, 0.0, 255.0)),
        );
        self.surface.fillRect(body_x0, 0, dep_x0 - body_x0, px_h, p_bg);
        self.surface.fillRect(dep_x1, 0, body_x1 - dep_x1, px_h, n_bg);

        // 2. Central depletion zone band with forward/breakdown glow.
        const dep_r: u8 = @intFromFloat(std.math.clamp(11.0 + fwd_glow * 55.0 + brk_glow * 62.0, 0.0, 255.0));
        const dep_g: u8 = @intFromFloat(std.math.clamp(13.0 + fwd_glow * 42.0 + brk_glow * 12.0, 0.0, 255.0));
        const dep_b: u8 = @intFromFloat(std.math.clamp(24.0 + fwd_glow * 10.0 + brk_glow * 52.0, 0.0, 255.0));
        self.surface.fillRect(dep_x0, 0, dep_x1 - dep_x0, px_h, Rgba.rgb(dep_r, dep_g, dep_b));

        // Subtle fixed-ion lattice dots inside wide depletion zone.
        if (dep_x1 - dep_x0 >= 6 and px_h >= 6) {
            const step_x: i32 = @max(3, @as(i32, ppc.x) * 3);
            const step_y: i32 = @max(3, @as(i32, ppc.y) * 2);
            const acceptor_dot = Rgba.rgba(160, 72, 100, 90);
            const donor_dot = Rgba.rgba(72, 155, 195, 90);

            var iy: i32 = @divTrunc(step_y, 2);
            while (iy < @as(i32, px_h)) : (iy += step_y) {
                var ix: i32 = dep_x0 + 2;
                while (ix < dep_x1 - 1) : (ix += step_x) {
                    const col = if (ix < mid_x) acceptor_dot else donor_dot;
                    self.surface.setPixel(ix, iy, col);
                }
            }
        }

        // Faint dashed P-N junction centerline when depletion zone is wide enough.
        if (dep_x1 - dep_x0 >= 4) {
            const center_col = if (fwd_glow > 0.15)
                Rgba.rgba(255, 224, 130, 140)
            else if (brk_glow > 0.15)
                Rgba.rgba(255, 96, 170, 160)
            else
                Rgba.rgba(120, 135, 170, 100);
            var cy: i32 = 0;
            while (cy < @as(i32, px_h)) : (cy += 2) {
                self.surface.setPixel(mid_x, cy, center_col);
            }
        }

        // Crisp vertical depletion zone boundary lines.
        const left_bound_col = Rgba.rgb(
            @intFromFloat(std.math.clamp(200.0 + fwd_glow * 55.0, 0.0, 255.0)),
            @intFromFloat(std.math.clamp(96.0 + fwd_glow * 60.0, 0.0, 255.0)),
            136,
        );
        const right_bound_col = Rgba.rgb(
            84,
            @intFromFloat(std.math.clamp(192.0 + fwd_glow * 55.0, 0.0, 255.0)),
            @intFromFloat(std.math.clamp(224.0 + fwd_glow * 31.0, 0.0, 255.0)),
        );
        self.surface.drawLine(dep_x0, 0, dep_x0, @as(i32, px_h) - 1, left_bound_col);
        if (dep_x1 > dep_x0) {
            self.surface.drawLine(dep_x1 - 1, 0, dep_x1 - 1, @as(i32, px_h) - 1, right_bound_col);
        }

        // 3. Terminal contact bars on far left (+ anode) and far right (- cathode).
        if (contact_w > 0) {
            const anode_col = Rgba.rgb(
                @intFromFloat(std.math.clamp(165.0 + fwd_glow * 75.0, 0.0, 255.0)),
                @intFromFloat(std.math.clamp(92.0 + fwd_glow * 45.0, 0.0, 255.0)),
                114,
            );
            const cathode_col = Rgba.rgb(
                86,
                @intFromFloat(std.math.clamp(155.0 + fwd_glow * 70.0, 0.0, 255.0)),
                @intFromFloat(std.math.clamp(185.0 + fwd_glow * 60.0, 0.0, 255.0)),
            );
            self.surface.fillRect(0, 0, contact_w, px_h, anode_col);
            self.surface.fillRect(@as(i32, px_w) - contact_w, 0, contact_w, px_h, cathode_col);
        }

        // Aspect-corrected pixel radii for physically round carriers & photon rings.
        const rx_unit: f32 = @floatFromInt(ppc.x);
        const ry_unit: f32 = @as(f32, @floatFromInt(ppc.y)) / CELL_ASPECT;

        // 4. Glowing charge carriers (holes & electrons).
        for (self.particles) |p| {
            if (!p.active) continue;
            const cx = p.x * (w_f - 1.0);
            const cy = p.y * (h_f - 1.0);
            const base_col = if (p.kind == .hole) HOLE_COLOR else ELECTRON_COLOR;

            // Outer soft halo.
            const halo_r: f32 = 1.15 + p.boost * 0.55;
            const halo_alpha: u8 = @intFromFloat(std.math.clamp(95.0 + p.boost * 75.0, 0.0, 200.0));
            self.drawSoftDisc(cx, cy, halo_r * rx_unit, halo_r * ry_unit, Rgba.rgba(base_col.r, base_col.g, base_col.b, halo_alpha));

            // Bright solid core.
            const core_r: f32 = 0.52 + p.boost * 0.22;
            const core_col = if (p.boost > 0.35)
                Rgba.rgb(
                    @intCast(@min(255, @as(u32, base_col.r) + 60)),
                    @intCast(@min(255, @as(u32, base_col.g) + 60)),
                    @intCast(@min(255, @as(u32, base_col.b) + 60)),
                )
            else
                base_col;
            self.drawSoftDisc(cx, cy, @max(0.5, core_r * rx_unit), @max(0.5, core_r * ry_unit), core_col);
            self.surface.setPixel(@intFromFloat(@round(cx)), @intFromFloat(@round(cy)), core_col);
        }

        // 5. Recombination photon flashes (golden/white expanding rings).
        for (self.flashes) |f| {
            if (!f.active) continue;
            const progress = std.math.clamp(f.age / @max(f.max_age, 0.001), 0.0, 1.0);
            const fade = 1.0 - progress;
            const cx = f.x * (w_f - 1.0);
            const cy = f.y * (h_f - 1.0);

            // Brief bright white-gold center flash on ignition.
            if (progress < 0.38) {
                const core_fade = 1.0 - progress / 0.38;
                const core_alpha: u8 = @intFromFloat(std.math.clamp(core_fade * 255.0, 0.0, 255.0));
                const core_col = Rgba.rgba(255, 250, 210, core_alpha);
                self.drawSoftDisc(cx, cy, @max(0.75, 0.85 * rx_unit), @max(0.75, 0.85 * ry_unit), core_col);
            }

            // Expanding golden photon ring.
            const ring_r: f32 = 0.65 + progress * 2.4;
            const ring_alpha: u8 = @intFromFloat(std.math.clamp(fade * fade * 235.0, 0.0, 255.0));
            const ring_col = Rgba.rgba(FLASH_COLOR.r, FLASH_COLOR.g, FLASH_COLOR.b, ring_alpha);
            self.drawPhotonRing(cx, cy, ring_r * rx_unit, ring_r * ry_unit, ring_col);
        }
    }

    pub fn localWidget(self: *const DiodeSim) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
        };
    }

    pub fn node(self: *const DiodeSim) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn nodeSized(self: *const DiodeSim, sizing: Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    fn getPreferredWidth(_: *anyopaque) u16 {
        return 40;
    }

    fn getPreferredHeight(_: *anyopaque, _: u16) u16 {
        return 12;
    }

    fn render(ptr: *anyopaque, size: Size, allocator: Allocator) ![]DrawCommand {
        const self: *DiodeSim = @ptrCast(@alignCast(ptr));
        try self.renderToSurface(size.w, size.h);
        if (self.post_preset != .none) {
            try self.post_buffer.apply(&self.surface, self.post_preset.config());
        }
        return encodeToCommands(&self.surface, self.encoder, size.w, size.h, allocator);
    }

    // ─────────────────────────────────────────────────────────────────────────
    // Internal Helpers
    // ─────────────────────────────────────────────────────────────────────────

    fn precomputeIvCurve(self: *DiodeSim) void {
        const denom: f64 = @floatFromInt(diode.IV_SAMPLES - 1);
        for (0..diode.IV_SAMPLES) |i| {
            const t = @as(f64, @floatFromInt(i)) / denom;
            const v = diode.MIN_VOLTAGE + t * (diode.MAX_VOLTAGE - diode.MIN_VOLTAGE);
            self.iv_v[i] = v;
            self.iv_i[i] = diode.currentMa(v);
        }
    }

    fn updateOperatingPoint(self: *DiodeSim) void {
        self.op_v[0] = self.bias_v;
        self.op_i[0] = diode.currentMa(self.bias_v);
    }

    fn seedParticles(self: *DiodeSim) void {
        self.particles = @splat(.{});
        const dep = diode.depletionFraction(self.bias_v);
        const dep_left: f32 = 0.5 - dep * 0.5;
        const dep_right: f32 = 0.5 + dep * 0.5;

        var idx: usize = 0;
        for (0..INITIAL_HOLES) |_| {
            const x_span = @max(0.05, dep_left - 0.08);
            self.particles[idx] = .{
                .kind = .hole,
                .x = 0.06 + self.randFloat() * x_span,
                .y = 0.10 + self.randFloat() * 0.80,
                .vx = (self.randFloat() - 0.5) * 0.08,
                .vy = (self.randFloat() - 0.5) * 0.08,
                .boost = 0.0,
                .active = true,
            };
            idx += 1;
        }
        for (0..INITIAL_ELECTRONS) |_| {
            const x_span = @max(0.05, 0.94 - (dep_right + 0.02));
            self.particles[idx] = .{
                .kind = .electron,
                .x = dep_right + 0.02 + self.randFloat() * x_span,
                .y = 0.10 + self.randFloat() * 0.80,
                .vx = (self.randFloat() - 0.5) * 0.08,
                .vy = (self.randFloat() - 0.5) * 0.08,
                .boost = 0.0,
                .active = true,
            };
            idx += 1;
        }
    }

    fn allocParticleSlot(self: *DiodeSim) usize {
        for (self.particles, 0..) |p, i| {
            if (!p.active) return i;
        }
        const slot = self.next_inject_cursor % diode.MAX_PARTICLES;
        self.next_inject_cursor = (slot + 1) % diode.MAX_PARTICLES;
        return slot;
    }

    fn respawnAtTerminal(self: *DiodeSim, p: *Particle) void {
        p.x = if (p.kind == .hole)
            0.05 + self.randFloat() * 0.05
        else
            0.90 + self.randFloat() * 0.05;
        p.y = 0.10 + self.randFloat() * 0.80;
        p.vx = 0.0;
        p.vy = (self.randFloat() - 0.5) * 0.08;
        p.boost = 0.0;
        p.active = true;
    }

    fn spawnFlash(self: *DiodeSim, x: f32, y: f32) void {
        var slot: ?usize = null;
        for (self.flashes, 0..) |f, i| {
            if (!f.active) {
                slot = i;
                break;
            }
        }
        const idx = slot orelse blk: {
            const s = self.next_flash_cursor % diode.MAX_FLASHES;
            self.next_flash_cursor = (s + 1) % diode.MAX_FLASHES;
            break :blk s;
        };
        self.flashes[idx] = .{
            .x = std.math.clamp(x, 0.05, 0.95),
            .y = std.math.clamp(y, 0.05, 0.95),
            .age = 0.0,
            .max_age = 0.36 + self.randFloat() * 0.14,
            .active = true,
        };
    }

    fn drawSoftDisc(self: *DiodeSim, cx: f32, cy: f32, rx: f32, ry: f32, color: Rgba) void {
        if (color.a == 0 or rx <= 0.0 or ry <= 0.0) return;

        const sw: i32 = self.surface.width;
        const sh: i32 = self.surface.height;
        const x0: i32 = @max(0, @as(i32, @intFromFloat(@floor(cx - rx))));
        const x1: i32 = @min(sw - 1, @as(i32, @intFromFloat(@ceil(cx + rx))));
        const y0: i32 = @max(0, @as(i32, @intFromFloat(@floor(cy - ry))));
        const y1: i32 = @min(sh - 1, @as(i32, @intFromFloat(@ceil(cy + ry))));
        if (x0 > x1 or y0 > y1) return;

        const inv_rx = 1.0 / rx;
        const inv_ry = 1.0 / ry;

        var py: i32 = y0;
        while (py <= y1) : (py += 1) {
            const dy = (@as(f32, @floatFromInt(py)) - cy) * inv_ry;
            const dy2 = dy * dy;
            var px: i32 = x0;
            while (px <= x1) : (px += 1) {
                const dx = (@as(f32, @floatFromInt(px)) - cx) * inv_rx;
                const d2 = dx * dx + dy2;
                if (d2 <= 1.0) {
                    const falloff = 1.0 - @sqrt(d2) * 0.65;
                    const a: u8 = @intFromFloat(std.math.clamp(@as(f32, @floatFromInt(color.a)) * falloff, 0.0, 255.0));
                    if (a > 0) {
                        self.surface.setPixel(px, py, Rgba.rgba(color.r, color.g, color.b, a));
                    }
                }
            }
        }
    }

    fn drawPhotonRing(self: *DiodeSim, cx: f32, cy: f32, rx: f32, ry: f32, color: Rgba) void {
        if (color.a == 0 or rx <= 0.0 or ry <= 0.0) return;

        const steps: usize = @max(12, @min(48, @as(usize, @intFromFloat(@ceil((rx + ry) * 4.0)))));
        const inv_steps = 1.0 / @as(f32, @floatFromInt(steps));
        for (0..steps) |s| {
            const angle = @as(f32, @floatFromInt(s)) * inv_steps * std.math.tau;
            const px: i32 = @intFromFloat(@round(cx + @cos(angle) * rx));
            const py: i32 = @intFromFloat(@round(cy + @sin(angle) * ry));
            self.surface.setPixel(px, py, color);
        }
    }

    /// Deterministic xorshift64* PRNG returning a float in `[0.0, 1.0)`.
    fn randFloat(self: *DiodeSim) f32 {
        var x = self.rng_state;
        x ^= x >> 12;
        x ^= x << 25;
        x ^= x >> 27;
        self.rng_state = x;
        const val = x *% 0x2545F4914F6CDD1D;
        return @as(f32, @floatFromInt(val >> 40)) * (1.0 / 16777216.0);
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

test "Shockley currentMa monotonicity and forward/reverse/breakdown regimes" {
    // Strictly monotonic across [MIN_VOLTAGE, MAX_VOLTAGE]
    var prev_i = currentMa(MIN_VOLTAGE);
    var step_idx: usize = 1;
    while (step_idx <= 200) : (step_idx += 1) {
        const t = @as(f64, @floatFromInt(step_idx)) / 200.0;
        const v = MIN_VOLTAGE + t * (MAX_VOLTAGE - MIN_VOLTAGE);
        const cur_i = currentMa(v);
        try std.testing.expect(cur_i > prev_i);
        prev_i = cur_i;
    }

    // Equilibrium at 0V is 0 mA
    try std.testing.expectApproxEqAbs(@as(f64, 0.0), currentMa(0.0), 1e-9);

    // Forward bias: smooth exponential knee around 0.7V, ~45-60 mA at 1.2V
    const i_05 = currentMa(0.5);
    const i_07 = currentMa(KNEE_VOLTAGE);
    const i_12 = currentMa(MAX_VOLTAGE);
    try std.testing.expect(i_05 > 0.0 and i_05 < 1.0);
    try std.testing.expect(i_07 > 1.0 and i_07 < 5.0);
    try std.testing.expect(i_12 >= 45.0 and i_12 <= 60.0);

    // Reverse bias (-3.2 < v < 0): tiny negative leakage around -0.05 mA
    const i_rev = currentMa(-1.5);
    try std.testing.expect(i_rev < 0.0 and i_rev > -0.15);

    // Reverse breakdown (v <= -3.2): steep avalanche current down to ~-45 mA at -4.0V
    const i_brk_edge = currentMa(BREAKDOWN_VOLTAGE);
    const i_brk_min = currentMa(MIN_VOLTAGE);
    try std.testing.expect(i_brk_edge < 0.0 and i_brk_edge > -0.2);
    try std.testing.expect(i_brk_min <= -35.0 and i_brk_min >= -60.0);

    // NaN safety
    try std.testing.expectEqual(@as(f64, 0.0), currentMa(std.math.nan(f64)));
}

test "depletionFraction widens in reverse bias and narrows in forward bias" {
    const dep_rev = depletionFraction(MIN_VOLTAGE);
    const dep_mid_rev = depletionFraction(-1.5);
    const dep_eq = depletionFraction(0.0);
    const dep_knee = depletionFraction(KNEE_VOLTAGE);
    const dep_fwd = depletionFraction(MAX_VOLTAGE);

    try std.testing.expect(dep_rev > dep_mid_rev);
    try std.testing.expect(dep_mid_rev > dep_eq);
    try std.testing.expect(dep_eq > dep_knee);
    try std.testing.expect(dep_knee > dep_fwd);

    try std.testing.expectApproxEqAbs(@as(f32, 0.18), dep_eq, 0.01);
    try std.testing.expect(dep_fwd >= 0.03 and dep_fwd <= 0.06);
    try std.testing.expect(dep_rev >= 0.48 and dep_rev <= 0.56);

    // NaN safety
    try std.testing.expectApproxEqAbs(@as(f32, 0.18), depletionFraction(std.math.nan(f64)), 1e-6);
}

test "DiodeSim defaults, I-V curve data, operating point, encoder cycling, and reset" {
    var sim = DiodeSim.init(std.testing.allocator);
    defer sim.deinit();

    try std.testing.expectEqual(Encoder.half_block, sim.encoder);
    try std.testing.expectApproxEqAbs(@as(f64, 0.0), sim.bias_v, 1e-9);
    try std.testing.expect(!sim.running);
    try std.testing.expectEqual(@as(f32, 0.0), sim.sim_time);
    try std.testing.expectEqual(@as(u32, 0), sim.recomb_count);

    // Precomputed I-V curve spans MIN_VOLTAGE..MAX_VOLTAGE
    try std.testing.expectApproxEqAbs(MIN_VOLTAGE, sim.iv_v[0], 1e-9);
    try std.testing.expectApproxEqAbs(MAX_VOLTAGE, sim.iv_v[IV_SAMPLES - 1], 1e-9);
    for (0..IV_SAMPLES) |i| {
        try std.testing.expectApproxEqAbs(currentMa(sim.iv_v[i]), sim.iv_i[i], 1e-9);
    }

    // setVoltage clamps and updates op_v/op_i
    sim.setVoltage(0.85);
    try std.testing.expectApproxEqAbs(@as(f64, 0.85), sim.bias_v, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 0.85), sim.op_v[0], 1e-9);
    try std.testing.expectApproxEqAbs(currentMa(0.85), sim.op_i[0], 1e-9);

    sim.setVoltage(99.0);
    try std.testing.expectApproxEqAbs(MAX_VOLTAGE, sim.bias_v, 1e-9);
    sim.setVoltage(-99.0);
    try std.testing.expectApproxEqAbs(MIN_VOLTAGE, sim.bias_v, 1e-9);

    // Encoder cycling
    sim.nextEncoder();
    try std.testing.expectEqual(Encoder.quadrant, sim.encoder);
    sim.prevEncoder();
    try std.testing.expectEqual(Encoder.half_block, sim.encoder);

    // Reset restores equilibrium
    sim.toggleRunning();
    try std.testing.expect(sim.running);
    sim.tick(0.05);
    try std.testing.expect(sim.sim_time > 0.0);

    sim.reset();
    try std.testing.expectApproxEqAbs(@as(f64, 0.0), sim.bias_v, 1e-9);
    try std.testing.expect(!sim.running);
    try std.testing.expectEqual(@as(f32, 0.0), sim.sim_time);
    try std.testing.expectEqual(@as(u32, 0), sim.recomb_count);
    try std.testing.expectApproxEqAbs(@as(f64, 0.0), sim.op_v[0], 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 0.0), sim.op_i[0], 1e-9);
}

test "injectChargeAtCell spawns holes on P-side and electrons on N-side" {
    var sim = DiodeSim.init(std.testing.allocator);
    defer sim.deinit();

    var holes_before: usize = 0;
    var electrons_before: usize = 0;
    for (sim.particles) |p| {
        if (!p.active) continue;
        if (p.kind == .hole) holes_before += 1 else electrons_before += 1;
    }

    // Click on left half (P-type) injects holes
    sim.injectChargeAtCell(5, 5, 40, 20);
    var holes_after: usize = 0;
    var boosted_holes: usize = 0;
    for (sim.particles) |p| {
        if (!p.active) continue;
        if (p.kind == .hole) {
            holes_after += 1;
            if (p.boost > 0.5) boosted_holes += 1;
        }
    }
    try std.testing.expect(holes_after > holes_before);
    try std.testing.expect(boosted_holes > 0);

    // Click on right half (N-type) injects electrons
    sim.injectChargeAtCell(35, 10, 40, 20);
    var electrons_after: usize = 0;
    var boosted_electrons: usize = 0;
    for (sim.particles) |p| {
        if (!p.active) continue;
        if (p.kind == .electron) {
            electrons_after += 1;
            if (p.boost > 0.5) boosted_electrons += 1;
        }
    }
    try std.testing.expect(electrons_after > electrons_before);
    try std.testing.expect(boosted_electrons > 0);

    // Degenerate zero cell dimensions are ignored safely
    sim.injectChargeAtCell(0, 0, 0, 0);

    // Repeated injections wrap cleanly around fixed MAX_PARTICLES pool without panic
    for (0..20) |i| {
        const lx: u16 = @intCast((i * 7) % 40);
        const ly: u16 = @intCast((i * 3) % 20);
        sim.injectChargeAtCell(lx, ly, 40, 20);
    }
    var active_count: usize = 0;
    for (sim.particles) |p| {
        if (p.active) active_count += 1;
    }
    try std.testing.expectEqual(MAX_PARTICLES, active_count);
}

test "reverse breakdown regime ticks and renders cleanly" {
    var sim = DiodeSim.init(std.testing.allocator);
    defer sim.deinit();

    sim.setVoltage(-3.8);
    sim.toggleRunning();
    for (0..30) |_| {
        sim.tick(0.05);
    }

    try sim.renderToSurface(32, 12);
    const cmds = try encodeToCommands(&sim.surface, sim.encoder, 32, 12, std.testing.allocator);
    defer std.testing.allocator.free(cmds);
    try verifyCommandsInBounds(cmds, 32, 12);

    // Verify DiodeSim namespace aliases match top-level constants and physics functions
    try std.testing.expectEqual(MIN_VOLTAGE, DiodeSim.MIN_VOLTAGE);
    try std.testing.expectEqual(MAX_VOLTAGE, DiodeSim.MAX_VOLTAGE);
    try std.testing.expectEqual(KNEE_VOLTAGE, DiodeSim.KNEE_VOLTAGE);
    try std.testing.expectEqual(BREAKDOWN_VOLTAGE, DiodeSim.BREAKDOWN_VOLTAGE);
    try std.testing.expectEqual(currentMa(0.8), DiodeSim.currentMa(0.8));
    try std.testing.expectEqual(depletionFraction(-2.0), DiodeSim.depletionFraction(-2.0));
}

test "tick freezes when paused and advances particles + recombinations when running" {
    var sim = DiodeSim.init(std.testing.allocator);
    defer sim.deinit();

    sim.setVoltage(1.0); // Strong forward bias
    const p0_before = sim.particles[0];

    // Paused by default: tick must not move particles or advance sim_time
    sim.tick(0.05);
    try std.testing.expectEqual(@as(f32, 0.0), sim.sim_time);
    try std.testing.expectEqual(p0_before.x, sim.particles[0].x);
    try std.testing.expectEqual(p0_before.y, sim.particles[0].y);

    // Running: tick advances sim_time, moves particles, and triggers recombinations
    sim.toggleRunning();
    try std.testing.expect(sim.running);

    for (0..40) |_| {
        sim.tick(0.05);
    }
    try std.testing.expect(sim.sim_time > 1.5);
    try std.testing.expect(sim.particles[0].x != p0_before.x or sim.particles[0].y != p0_before.y);
    try std.testing.expect(sim.recomb_count > 0);

    // Non-positive and NaN dt are ignored
    const t_snap = sim.sim_time;
    sim.tick(0.0);
    sim.tick(-0.2);
    sim.tick(std.math.nan(f32));
    try std.testing.expectEqual(t_snap, sim.sim_time);
}

test "All 5 encoders and degenerate sizes (0x0..3x3, 40x16) render cleanly with zero leaks" {
    const encoders = [_]Encoder{ .half_block, .quadrant, .braille, .shade, .ascii };
    const sizes = [_]Size{
        .{ .w = 0, .h = 0 },
        .{ .w = 1, .h = 1 },
        .{ .w = 2, .h = 2 },
        .{ .w = 3, .h = 3 },
        .{ .w = 40, .h = 16 },
    };

    var sim = DiodeSim.init(std.testing.allocator);
    defer sim.deinit();

    // Exercise forward bias with active flashes & injected charges
    sim.setVoltage(1.1);
    sim.injectChargeAtCell(10, 8, 40, 16);
    sim.injectChargeAtCell(30, 8, 40, 16);
    sim.toggleRunning();
    for (0..10) |_| sim.tick(0.05);

    for (encoders) |enc| {
        sim.encoder = enc;
        const widget = sim.localWidget();
        try std.testing.expect(widget.getPreferredWidth() > 0);
        try std.testing.expect(widget.getPreferredHeight(80) > 0);

        for (sizes) |sz| {
            const cmds = try widget.view(sz, std.testing.allocator);
            defer std.testing.allocator.free(cmds);
            try verifyCommandsInBounds(cmds, sz.w, sz.h);
        }
    }

    // Verify surface reuse with zero realloc when dimensions stay constant
    sim.encoder = .half_block;
    try sim.renderToSurface(40, 16);
    const surf_ptr = sim.surface.pixels.ptr;
    sim.tick(0.05);
    try sim.renderToSurface(40, 16);
    try std.testing.expectEqual(surf_ptr, sim.surface.pixels.ptr);

    // Verify LayoutNode integration with node() and nodeSized()
    const grow_node = sim.node();
    const grow_cmds = try layout.renderTree(&grow_node, .{ .x = 2, .y = 1, .w = 20, .h = 8 }, std.testing.allocator);
    defer std.testing.allocator.free(grow_cmds);
    var grow_rows: usize = 0;
    for (grow_cmds) |cmd| {
        if (cmd == .move_cursor) {
            try std.testing.expect(cmd.move_cursor.x >= 2 and cmd.move_cursor.x < 22);
            try std.testing.expect(cmd.move_cursor.y >= 1 and cmd.move_cursor.y < 9);
            grow_rows += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 8), grow_rows);

    const fixed_children = [_]LayoutNode{
        sim.nodeSized(.{ .w = .{ .fixed = 12 }, .h = .{ .fixed = 6 } }),
    };
    const root_node = LayoutNode.vbox(&fixed_children);
    const fixed_cmds = try layout.renderTree(&root_node, .{ .x = 3, .y = 2, .w = 30, .h = 20 }, std.testing.allocator);
    defer std.testing.allocator.free(fixed_cmds);
    var fixed_rows: usize = 0;
    for (fixed_cmds) |cmd| {
        if (cmd == .move_cursor) {
            try std.testing.expect(cmd.move_cursor.x >= 3 and cmd.move_cursor.x < 15);
            try std.testing.expect(cmd.move_cursor.y >= 2 and cmd.move_cursor.y < 8);
            fixed_rows += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 6), fixed_rows);
}
