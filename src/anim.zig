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
