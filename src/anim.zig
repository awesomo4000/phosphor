//! Pure Elm-style time-as-data animation primitives.
//!
//! All types are plain fixed-size values with zero heap allocations.
//! Animated values are pure functions of `(spec, now)` (plus a stepped
//! `Spring` helper for interactive physics simulations).

const std = @import("std");

/// Monotonic nanosecond timestamp from the runtime clock.
pub const Time = struct {
    ns: i64,

    pub const zero: Time = .{ .ns = 0 };

    /// Construct a `Time` from milliseconds.
    pub fn fromMs(ms: i64) Time {
        return .{ .ns = ms *| std.time.ns_per_ms };
    }

    /// Construct a `Time` from seconds.
    pub fn fromSeconds(sec: f64) Time {
        if (!std.math.isFinite(sec)) return zero;
        const scaled = @round(sec * @as(f64, @floatFromInt(std.time.ns_per_s)));
        return .{ .ns = clampFloatToI64(scaled) };
    }

    /// Return a new timestamp offset by `d`.
    pub fn add(self: Time, d: Duration) Time {
        return .{ .ns = self.ns +| d.ns };
    }

    /// Return the signed duration elapsed since `earlier` (`self - earlier`).
    pub fn since(self: Time, earlier: Time) Duration {
        return .{ .ns = self.ns -| earlier.ns };
    }
};

/// Signed nanosecond span with readable constructors.
pub const Duration = struct {
    ns: i64,

    pub const zero: Duration = .{ .ns = 0 };

    /// Construct a `Duration` from milliseconds.
    pub fn ms(v: i64) Duration {
        return .{ .ns = v *| std.time.ns_per_ms };
    }

    /// Construct a `Duration` from seconds.
    pub fn s(v: f32) Duration {
        if (!std.math.isFinite(v)) return zero;
        const scaled = @round(@as(f64, v) * @as(f64, @floatFromInt(std.time.ns_per_s)));
        return .{ .ns = clampFloatToI64(scaled) };
    }

    /// Convert the duration to seconds as `f32`.
    pub fn seconds(self: Duration) f32 {
        return @floatCast(@as(f64, @floatFromInt(self.ns)) / @as(f64, @floatFromInt(std.time.ns_per_s)));
    }
};

/// Standard easing curves. Input `t` is clamped to `[0, 1]`.
/// Note that `out_back` intentionally overshoots above `1.0` in the middle of the curve.
pub const Easing = enum {
    linear,
    in_quad,
    out_quad,
    in_out_quad,
    in_cubic,
    out_cubic,
    in_out_cubic,
    in_out_sine,
    out_back,

    /// Evaluate the easing curve at normalized time `t` (clamped to `[0, 1]`).
    pub fn apply(self: Easing, t: f32) f32 {
        if (std.math.isNan(t)) return 0.0;
        const x = std.math.clamp(t, 0.0, 1.0);
        return switch (self) {
            .linear => x,
            .in_quad => x * x,
            .out_quad => 1.0 - (1.0 - x) * (1.0 - x),
            .in_out_quad => if (x < 0.5)
                2.0 * x * x
            else blk: {
                const u = -2.0 * x + 2.0;
                break :blk 1.0 - (u * u) / 2.0;
            },
            .in_cubic => x * x * x,
            .out_cubic => blk: {
                const u = 1.0 - x;
                break :blk 1.0 - u * u * u;
            },
            .in_out_cubic => if (x < 0.5)
                4.0 * x * x * x
            else blk: {
                const u = -2.0 * x + 2.0;
                break :blk 1.0 - (u * u * u) / 2.0;
            },
            .in_out_sine => 0.5 * (1.0 - @cos(std.math.pi * x)),
            .out_back => blk: {
                const c1: f32 = 1.70158;
                const c3: f32 = c1 + 1.0;
                const u = x - 1.0;
                break :blk 1.0 + c3 * u * u * u + c1 * u * u;
            },
        };
    }
};

/// Pure time-parameterized scalar tween from `start_val` to `end_val`.
pub const Tween = struct {
    start_val: f32,
    end_val: f32,
    start_time: Time,
    duration: Duration,
    easing: Easing = .linear,

    /// Normalized linear progress in `[0, 1]` at timestamp `now`.
    pub fn progress(self: Tween, now: Time) f32 {
        const elapsed = now.since(self.start_time).ns;
        if (self.duration.ns <= 0) {
            return if (elapsed >= 0) 1.0 else 0.0;
        }
        if (elapsed <= 0) return 0.0;
        if (elapsed >= self.duration.ns) return 1.0;
        const p: f32 = @floatCast(@as(f64, @floatFromInt(elapsed)) / @as(f64, @floatFromInt(self.duration.ns)));
        return std.math.clamp(p, 0.0, 1.0);
    }

    /// Sample the eased interpolated value at timestamp `now`.
    pub fn sample(self: Tween, now: Time) f32 {
        const eased = self.easing.apply(self.progress(now));
        return self.start_val + (self.end_val - self.start_val) * eased;
    }

    /// Returns `true` when `now` has reached or passed `start_time + duration`.
    pub fn isDone(self: Tween, now: Time) bool {
        const elapsed = now.since(self.start_time).ns;
        if (self.duration.ns <= 0) return elapsed >= 0;
        return elapsed >= self.duration.ns;
    }
};

/// Damped harmonic oscillator spring (critically-, under-, or over-damped).
///
/// Uses closed-form analytical integration per `step(dt)` so it is
/// unconditionally stable for any positive `dt` and independent of step size.
pub const Spring = struct {
    value: f32 = 0.0,
    velocity: f32 = 0.0,
    target: f32 = 0.0,
    stiffness: f32 = 180.0,
    damping: f32 = 22.0,

    /// Advance the spring state by `dt` seconds.
    pub fn step(self: *Spring, dt: f32) void {
        if (dt <= 0.0 or !std.math.isFinite(dt)) return;

        const x0: f64 = @as(f64, self.value) - @as(f64, self.target);
        const v0: f64 = @as(f64, self.velocity);
        const k: f64 = @max(0.0, @as(f64, self.stiffness));
        const c: f64 = @max(0.0, @as(f64, self.damping));
        const h: f64 = @as(f64, dt);

        if (k == 0.0) {
            if (c == 0.0) {
                self.value = @floatCast(@as(f64, self.target) + x0 + v0 * h);
            } else {
                const e = @exp(-c * h);
                const new_x = x0 + (v0 / c) * (1.0 - e);
                const new_v = v0 * e;
                self.value = @floatCast(@as(f64, self.target) + new_x);
                self.velocity = @floatCast(new_v);
            }
            return;
        }

        // Solve x'' + c*x' + k*x = 0 analytically.
        const disc = c * c - 4.0 * k;
        const eps = 1e-6 * @max(1.0, k);

        var new_x: f64 = undefined;
        var new_v: f64 = undefined;

        if (@abs(disc) <= eps) {
            // Critically damped
            const gamma = c * 0.5;
            const e = @exp(-gamma * h);
            const a = x0;
            const b = v0 + gamma * x0;
            new_x = e * (a + b * h);
            new_v = e * (b - gamma * (a + b * h));
        } else if (disc < 0.0) {
            // Under-damped
            const gamma = c * 0.5;
            const omega_d = @sqrt(-disc) * 0.5;
            const e = @exp(-gamma * h);
            const cos_t = @cos(omega_d * h);
            const sin_t = @sin(omega_d * h);
            const a = x0;
            const b = (v0 + gamma * x0) / omega_d;
            new_x = e * (a * cos_t + b * sin_t);
            new_v = e * ((b * omega_d - a * gamma) * cos_t - (a * omega_d + b * gamma) * sin_t);
        } else {
            // Over-damped
            const sqrt_disc = @sqrt(disc);
            const r1 = (-c + sqrt_disc) * 0.5;
            const r2 = (-c - sqrt_disc) * 0.5;
            const c1 = (v0 - r2 * x0) / (r1 - r2);
            const c2 = x0 - c1;
            const e1 = @exp(r1 * h);
            const e2 = @exp(r2 * h);
            new_x = c1 * e1 + c2 * e2;
            new_v = c1 * r1 * e1 + c2 * r2 * e2;
        }

        self.value = @floatCast(@as(f64, self.target) + new_x);
        self.velocity = @floatCast(new_v);
    }

    /// Returns `true` when both position error and velocity magnitude are within `eps`.
    pub fn isSettled(self: Spring, eps: f32) bool {
        return @abs(self.value - self.target) <= eps and @abs(self.velocity) <= eps;
    }
};

/// Pure periodic loop parameterized by `period`.
pub const Cycle = struct {
    period: Duration,

    /// Normalized phase in `[0, 1)` at timestamp `now`.
    /// Returns `0.0` if `period.ns <= 0`.
    pub fn phase(self: Cycle, now: Time) f32 {
        if (self.period.ns <= 0) return 0.0;
        const rem = @mod(now.ns, self.period.ns);
        const p: f32 = @floatCast(@as(f64, @floatFromInt(rem)) / @as(f64, @floatFromInt(self.period.ns)));
        if (p >= 1.0) return 0.0;
        return p;
    }

    /// Frame index in `[0, count)` corresponding to `now`.
    /// Returns `0` if `count == 0` or `period.ns <= 0`.
    pub fn frameIndex(self: Cycle, now: Time, count: usize) usize {
        if (count == 0 or self.period.ns <= 0) return 0;
        const p = self.phase(now);
        const idx: usize = @intFromFloat(@floor(@as(f64, p) * @as(f64, @floatFromInt(count))));
        return @min(idx, count - 1);
    }
};

fn clampFloatToI64(v: f64) i64 {
    const min_f: f64 = @floatFromInt(std.math.minInt(i64));
    // Largest exact f64 strictly below maxInt(i64) to avoid UB on @intFromFloat.
    const max_f: f64 = 9223372036854774784.0;
    if (v <= min_f) return std.math.minInt(i64);
    if (v >= max_f) return std.math.maxInt(i64);
    return @intFromFloat(v);
}

fn lerpChannel(a: u8, b: u8, t: f32) u8 {
    const fa: f32 = @floatFromInt(a);
    const fb: f32 = @floatFromInt(b);
    const v = fa + (fb - fa) * t;
    if (!std.math.isFinite(v)) return a;
    const clamped = std.math.clamp(@round(v), 0.0, 255.0);
    return @intFromFloat(clamped);
}

/// Zero-allocation POD RGB (`0xRRGGBB`) color interpolator.
pub const ColorTween = struct {
    from: u32,
    to: u32,
    duration_s: f32,
    easing: Easing = .in_out_cubic,

    /// Interpolate R, G, and B channels at `elapsed_s` using `self.easing`.
    /// Clamps cleanly on `NaN`, negative timestamps, non-positive durations,
    /// overshooting easings (such as `out_back`), and `elapsed_s >= duration_s`.
    pub fn valueAt(self: ColorTween, elapsed_s: f32) u32 {
        if (std.math.isNan(elapsed_s)) return self.from;
        if (std.math.isNan(self.duration_s) or self.duration_s <= 0.0) {
            return if (elapsed_s >= 0.0) self.to else self.from;
        }
        if (elapsed_s <= 0.0) return self.from;
        if (elapsed_s >= self.duration_s) return self.to;

        const t = std.math.clamp(elapsed_s / self.duration_s, 0.0, 1.0);
        const eased = self.easing.apply(t);

        const r = lerpChannel(@truncate(self.from >> 16), @truncate(self.to >> 16), eased);
        const g = lerpChannel(@truncate(self.from >> 8), @truncate(self.to >> 8), eased);
        const b = lerpChannel(@truncate(self.from), @truncate(self.to), eased);
        return (@as(u32, r) << 16) | (@as(u32, g) << 8) | @as(u32, b);
    }

    /// Returns `true` when `elapsed_s` has reached or passed `duration_s`.
    /// Returns `false` for `NaN`.
    pub fn isFinished(self: ColorTween, elapsed_s: f32) bool {
        if (std.math.isNan(elapsed_s)) return false;
        if (std.math.isNan(self.duration_s) or self.duration_s <= 0.0) {
            return elapsed_s >= 0.0;
        }
        return elapsed_s >= self.duration_s;
    }
};

/// Single keyframe stop in a `Keyframes` timeline.
/// `easing` governs the transition from this stop to the following stop.
pub const Keyframe = struct {
    time_s: f32,
    value: f32,
    easing: Easing = .in_out_quad,
};

/// Zero-allocation fixed-size multi-stop scalar animation sequence.
/// Expects `stops` ordered by non-decreasing `time_s`.
pub fn Keyframes(comptime N: usize) type {
    return struct {
        const Self = @This();

        stops: [N]Keyframe,

        /// Sample the keyframe timeline at `elapsed_s`.
        /// Handles `N == 0`, `N == 1`, timestamps before the first stop or after the
        /// last stop, `NaN`, and zero-duration segments safely without division by zero.
        pub fn valueAt(self: Self, elapsed_s: f32) f32 {
            if (N == 0) return 0.0;
            if (N == 1) return self.stops[0].value;
            if (std.math.isNan(elapsed_s)) return self.stops[0].value;
            if (elapsed_s <= self.stops[0].time_s) return self.stops[0].value;
            if (elapsed_s >= self.stops[N - 1].time_s) return self.stops[N - 1].value;

            var i: usize = 0;
            while (i + 1 < N) : (i += 1) {
                const a = self.stops[i];
                const b = self.stops[i + 1];
                if (elapsed_s <= b.time_s) {
                    const span = b.time_s - a.time_s;
                    if (!std.math.isFinite(span) or span <= 0.0) {
                        return b.value;
                    }
                    const t = std.math.clamp((elapsed_s - a.time_s) / span, 0.0, 1.0);
                    const eased = a.easing.apply(t);
                    return a.value + (b.value - a.value) * eased;
                }
            }
            return self.stops[N - 1].value;
        }

        /// Returns `true` when `elapsed_s` has reached or passed the final stop's `time_s`
        /// (or immediately for `N == 0`). Returns `false` for `NaN`.
        pub fn isFinished(self: Self, elapsed_s: f32) bool {
            if (N == 0) return true;
            if (std.math.isNan(elapsed_s)) return false;
            return elapsed_s >= self.stops[N - 1].time_s;
        }
    };
}

// =============================================================================
// Unit Tests
// =============================================================================

test "Time and Duration conversions and arithmetic" {
    const t0 = Time.fromMs(1000);
    try std.testing.expectEqual(@as(i64, 1_000_000_000), t0.ns);

    const t1 = Time.fromSeconds(1.5);
    try std.testing.expectEqual(@as(i64, 1_500_000_000), t1.ns);

    // f32 widens implicitly to f64
    const sec_f32: f32 = 2.25;
    try std.testing.expectEqual(@as(i64, 2_250_000_000), Time.fromSeconds(sec_f32).ns);

    const d_ms = Duration.ms(500);
    try std.testing.expectEqual(@as(i64, 500_000_000), d_ms.ns);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), d_ms.seconds(), 1e-6);

    const d_s = Duration.s(0.25);
    try std.testing.expectEqual(@as(i64, 250_000_000), d_s.ns);
    try std.testing.expectApproxEqAbs(@as(f32, 0.25), d_s.seconds(), 1e-6);

    const t2 = t0.add(d_ms);
    try std.testing.expectEqual(t1.ns, t2.ns);
    try std.testing.expectEqual(d_ms.ns, t2.since(t0).ns);
    try std.testing.expectEqual(-d_ms.ns, t0.since(t2).ns);
}

test "Easing endpoints, clamping, monotonicity, and overshoot" {
    const all_easings = [_]Easing{
        .linear,
        .in_quad,
        .out_quad,
        .in_out_quad,
        .in_cubic,
        .out_cubic,
        .in_out_cubic,
        .in_out_sine,
        .out_back,
    };

    for (all_easings) |e| {
        // Exact endpoints and clamping
        try std.testing.expectApproxEqAbs(@as(f32, 0.0), e.apply(0.0), 1e-5);
        try std.testing.expectApproxEqAbs(@as(f32, 0.0), e.apply(-1.5), 1e-5);
        try std.testing.expectApproxEqAbs(@as(f32, 1.0), e.apply(1.0), 1e-5);
        try std.testing.expectApproxEqAbs(@as(f32, 1.0), e.apply(2.5), 1e-5);
        try std.testing.expectApproxEqAbs(@as(f32, 0.0), e.apply(std.math.nan(f32)), 1e-5);
    }

    // Specific midpoint checks
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), Easing.linear.apply(0.5), 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.25), Easing.in_quad.apply(0.5), 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.75), Easing.out_quad.apply(0.5), 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), Easing.in_out_quad.apply(0.5), 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.125), Easing.in_cubic.apply(0.5), 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.875), Easing.out_cubic.apply(0.5), 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), Easing.in_out_cubic.apply(0.5), 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), Easing.in_out_sine.apply(0.5), 1e-6);

    // out_back overshoots above 1.0 around t = 0.6
    try std.testing.expect(Easing.out_back.apply(0.6) > 1.0);
}

test "Tween progress, sample, isDone, and zero duration" {
    const tw: Tween = .{
        .start_val = 10.0,
        .end_val = 110.0,
        .start_time = Time.fromMs(1000),
        .duration = Duration.ms(1000),
        .easing = .in_quad,
    };

    // Before start
    const t_before = Time.fromMs(500);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), tw.progress(t_before), 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 10.0), tw.sample(t_before), 1e-5);
    try std.testing.expect(!tw.isDone(t_before));

    // Halfway: linear progress 0.5, in_quad eased 0.25 => 10 + 100 * 0.25 = 35
    const t_mid = Time.fromMs(1500);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), tw.progress(t_mid), 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 35.0), tw.sample(t_mid), 1e-5);
    try std.testing.expect(!tw.isDone(t_mid));

    // At end
    const t_end = Time.fromMs(2000);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), tw.progress(t_end), 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 110.0), tw.sample(t_end), 1e-5);
    try std.testing.expect(tw.isDone(t_end));

    // Past end
    const t_after = Time.fromMs(5000);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), tw.progress(t_after), 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 110.0), tw.sample(t_after), 1e-5);
    try std.testing.expect(tw.isDone(t_after));

    // Zero duration snaps immediately at start_time
    const instant: Tween = .{
        .start_val = 0.0,
        .end_val = 42.0,
        .start_time = Time.fromMs(100),
        .duration = Duration.zero,
        .easing = .linear,
    };
    try std.testing.expect(!instant.isDone(Time.fromMs(99)));
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), instant.sample(Time.fromMs(99)), 1e-5);
    try std.testing.expect(instant.isDone(Time.fromMs(100)));
    try std.testing.expectApproxEqAbs(@as(f32, 42.0), instant.sample(Time.fromMs(100)), 1e-5);
}

test "Spring converges across under-damped, critically-damped, and over-damped regimes" {
    // Default (under-damped: stiffness=180, damping=22)
    var under: Spring = .{ .value = 0.0, .target = 100.0 };
    try std.testing.expect(!under.isSettled(0.01));
    var i: usize = 0;
    while (i < 120) : (i += 1) {
        under.step(1.0 / 60.0);
    }
    try std.testing.expect(under.isSettled(0.05));
    try std.testing.expectApproxEqAbs(@as(f32, 100.0), under.value, 0.05);

    // Critically damped: damping = 2 * sqrt(stiffness) = 2 * 10 = 20
    var crit: Spring = .{ .value = 0.0, .target = 50.0, .stiffness = 100.0, .damping = 20.0 };
    var max_val: f32 = 0.0;
    i = 0;
    while (i < 180) : (i += 1) {
        crit.step(1.0 / 60.0);
        if (crit.value > max_val) max_val = crit.value;
    }
    // Critically damped from rest should not overshoot target
    try std.testing.expect(max_val <= 50.001);
    try std.testing.expect(crit.isSettled(0.01));

    // Over-damped: damping > 2 * sqrt(stiffness)
    var over: Spring = .{ .value = 0.0, .target = 50.0, .stiffness = 100.0, .damping = 40.0 };
    i = 0;
    while (i < 300) : (i += 1) {
        over.step(1.0 / 60.0);
    }
    try std.testing.expect(over.isSettled(0.05));

    // Analytical step invariance: 1 step of 0.5s == 30 steps of 1/60s
    var one_shot: Spring = .{ .value = 0.0, .target = 100.0 };
    one_shot.step(0.5);
    var stepped: Spring = .{ .value = 0.0, .target = 100.0 };
    i = 0;
    while (i < 30) : (i += 1) {
        stepped.step(1.0 / 60.0);
    }
    try std.testing.expectApproxEqAbs(one_shot.value, stepped.value, 1e-3);
    try std.testing.expectApproxEqAbs(one_shot.velocity, stepped.velocity, 1e-2);

    // Non-positive dt is a no-op
    const saved = stepped.value;
    stepped.step(0.0);
    stepped.step(-0.1);
    try std.testing.expectEqual(saved, stepped.value);
}

test "Cycle phase and frameIndex" {
    const c: Cycle = .{ .period = Duration.ms(1000) };

    try std.testing.expectApproxEqAbs(@as(f32, 0.0), c.phase(Time.fromMs(0)), 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.25), c.phase(Time.fromMs(250)), 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), c.phase(Time.fromMs(1500)), 1e-6);
    // Negative timestamps wrap cleanly into [0, 1)
    try std.testing.expectApproxEqAbs(@as(f32, 0.75), c.phase(Time.fromMs(-250)), 1e-6);

    try std.testing.expectEqual(@as(usize, 0), c.frameIndex(Time.fromMs(0), 4));
    try std.testing.expectEqual(@as(usize, 1), c.frameIndex(Time.fromMs(250), 4));
    try std.testing.expectEqual(@as(usize, 2), c.frameIndex(Time.fromMs(500), 4));
    try std.testing.expectEqual(@as(usize, 3), c.frameIndex(Time.fromMs(999), 4));
    try std.testing.expectEqual(@as(usize, 0), c.frameIndex(Time.fromMs(1000), 4));
    try std.testing.expectEqual(@as(usize, 0), c.frameIndex(Time.fromMs(500), 0));

    // Degenerate zero/negative period
    const zero_c: Cycle = .{ .period = Duration.zero };
    try std.testing.expectEqual(@as(f32, 0.0), zero_c.phase(Time.fromMs(500)));
    try std.testing.expectEqual(@as(usize, 0), zero_c.frameIndex(Time.fromMs(500), 4));
}

test "ColorTween interpolates RGB channels, clamps NaN/negative/overshoot, and checks isFinished" {
    const linear_ct: ColorTween = .{
        .from = 0x00_40_80,
        .to = 0xFF_80_00,
        .duration_s = 2.0,
        .easing = .linear,
    };

    // Start, negative, and NaN
    try std.testing.expectEqual(@as(u32, 0x00_40_80), linear_ct.valueAt(0.0));
    try std.testing.expectEqual(@as(u32, 0x00_40_80), linear_ct.valueAt(-1.5));
    try std.testing.expectEqual(@as(u32, 0x00_40_80), linear_ct.valueAt(std.math.nan(f32)));
    try std.testing.expect(!linear_ct.isFinished(0.0));
    try std.testing.expect(!linear_ct.isFinished(-1.0));
    try std.testing.expect(!linear_ct.isFinished(std.math.nan(f32)));

    // Midpoint (t = 0.5): R=round(127.5)=128=0x80, G=round(96)=0x60, B=round(64)=0x40
    try std.testing.expectEqual(@as(u32, 0x80_60_40), linear_ct.valueAt(1.0));
    try std.testing.expect(!linear_ct.isFinished(1.0));

    // End and past end
    try std.testing.expectEqual(@as(u32, 0xFF_80_00), linear_ct.valueAt(2.0));
    try std.testing.expectEqual(@as(u32, 0xFF_80_00), linear_ct.valueAt(9.5));
    try std.testing.expect(linear_ct.isFinished(2.0));
    try std.testing.expect(linear_ct.isFinished(9.5));

    // Default easing (.in_out_cubic) midpoint is also 0.5
    const cubic_ct: ColorTween = .{
        .from = 0x00_00_00,
        .to = 0xFE_FE_FE,
        .duration_s = 1.0,
    };
    try std.testing.expectEqual(Easing.in_out_cubic, cubic_ct.easing);
    try std.testing.expectEqual(@as(u32, 0x7F_7F_7F), cubic_ct.valueAt(0.5));

    // Overshooting easing (out_back) must clamp channels cleanly into 0..255 without UB
    const overshoot_ct: ColorTween = .{
        .from = 0x00_FF_00,
        .to = 0xFF_00_FF,
        .duration_s = 1.0,
        .easing = .out_back,
    };
    const overshot = overshoot_ct.valueAt(0.6);
    try std.testing.expectEqual(@as(u32, 0xFF_00_FF), overshot);

    // Zero or negative duration snaps cleanly at elapsed_s >= 0
    const instant_ct: ColorTween = .{
        .from = 0x11_22_33,
        .to = 0xAA_BB_CC,
        .duration_s = 0.0,
    };
    try std.testing.expectEqual(@as(u32, 0x11_22_33), instant_ct.valueAt(-0.1));
    try std.testing.expect(!instant_ct.isFinished(-0.1));
    try std.testing.expectEqual(@as(u32, 0xAA_BB_CC), instant_ct.valueAt(0.0));
    try std.testing.expect(instant_ct.isFinished(0.0));
}

test "Keyframes handles N=0, N=1, multi-stop interpolation, zero-duration segments, NaN, and overshoot" {
    // N == 0
    const empty_kf: Keyframes(0) = .{ .stops = .{} };
    try std.testing.expectEqual(@as(f32, 0.0), empty_kf.valueAt(0.0));
    try std.testing.expectEqual(@as(f32, 0.0), empty_kf.valueAt(std.math.nan(f32)));
    try std.testing.expect(empty_kf.isFinished(0.0));

    // N == 1
    const single_kf: Keyframes(1) = .{ .stops = .{
        .{ .time_s = 0.5, .value = 42.0 },
    } };
    try std.testing.expectEqual(@as(f32, 42.0), single_kf.valueAt(0.0));
    try std.testing.expectEqual(@as(f32, 42.0), single_kf.valueAt(1.0));
    try std.testing.expectEqual(@as(f32, 42.0), single_kf.valueAt(std.math.nan(f32)));
    try std.testing.expect(!single_kf.isFinished(0.25));
    try std.testing.expect(!single_kf.isFinished(std.math.nan(f32)));
    try std.testing.expect(single_kf.isFinished(0.5));
    try std.testing.expect(single_kf.isFinished(2.0));

    // Multi-stop timeline with distinct easings and a zero-duration step
    const multi: Keyframes(4) = .{ .stops = .{
        .{ .time_s = 1.0, .value = 0.0, .easing = .linear },
        .{ .time_s = 2.0, .value = 100.0, .easing = .in_quad },
        .{ .time_s = 2.0, .value = 200.0, .easing = .linear },
        .{ .time_s = 4.0, .value = 400.0, .easing = .linear },
    } };

    // Before first stop & NaN & negative
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), multi.valueAt(-5.0), 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), multi.valueAt(0.5), 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), multi.valueAt(std.math.nan(f32)), 1e-6);
    try std.testing.expect(!multi.isFinished(0.5));
    try std.testing.expect(!multi.isFinished(std.math.nan(f32)));

    // Segment 0 -> 1 (1.0..2.0, linear 0 -> 100)
    try std.testing.expectApproxEqAbs(@as(f32, 50.0), multi.valueAt(1.5), 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 100.0), multi.valueAt(2.0), 1e-5);

    // Past zero-duration step into segment 2 -> 3 (2.0..4.0, linear 200 -> 400)
    try std.testing.expectApproxEqAbs(@as(f32, 300.0), multi.valueAt(3.0), 1e-5);
    try std.testing.expect(!multi.isFinished(3.0));

    // At and past final stop
    try std.testing.expectApproxEqAbs(@as(f32, 400.0), multi.valueAt(4.0), 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 400.0), multi.valueAt(10.0), 1e-5);
    try std.testing.expect(multi.isFinished(4.0));
    try std.testing.expect(multi.isFinished(10.0));

    // Zero-duration only timeline (all stops at same timestamp)
    const zero_span: Keyframes(2) = .{ .stops = .{
        .{ .time_s = 1.0, .value = 10.0 },
        .{ .time_s = 1.0, .value = 20.0 },
    } };
    try std.testing.expectApproxEqAbs(@as(f32, 10.0), zero_span.valueAt(0.5), 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 10.0), zero_span.valueAt(1.0), 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 20.0), zero_span.valueAt(1.5), 1e-6);

    // Overshooting easing (out_back) produces finite values
    const bouncy: Keyframes(2) = .{ .stops = .{
        .{ .time_s = 0.0, .value = 0.0, .easing = .out_back },
        .{ .time_s = 1.0, .value = 10.0 },
    } };
    const mid_bounce = bouncy.valueAt(0.6);
    try std.testing.expect(std.math.isFinite(mid_bounce));
    try std.testing.expect(mid_bounce > 10.0);
}
