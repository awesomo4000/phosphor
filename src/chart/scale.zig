//! Pure chart scales, Heckbert nice-number tick generation, and zero-alloc formatting.
//!
//! All types are plain fixed-size values with zero heap allocations. Scales map between
//! data space and pixel space (`map` / `invert`), generate formatted `TickList`s, and
//! can auto-fit their domains from borrowed `Series` slices.

const std = @import("std");
const data = @import("data.zig");

/// Axis selector for `Scale.auto`.
pub const Axis = enum { x, y };

/// Byte formatting unit system.
pub const BytesUnit = enum {
    /// Decimal SI units (base 1000: B, kB, MB, GB, TB, PB).
    si,
    /// Binary IEC units (base 1024: B, KiB, MiB, GiB, TiB, PiB).
    iec,
};

/// Number/value formatter for axis ticks and data labels.
pub const Format = union(enum) {
    /// Automatic formatting; uses SI suffixes (`k`, `M`, `G`, `T`, `P`) when `|v| >= 10_000`.
    auto,
    /// Fixed number of decimal places.
    fixed: u8,
    /// Percentage value with given decimal places (e.g. `50.0` with `.percent = 0` -> `"50%"`).
    percent: u8,
    /// Byte count formatted in SI (`1.2 MB`) or IEC (`1.1 MiB`) units.
    bytes: BytesUnit,
    /// Duration in seconds formatted with adaptive units (`850µs`, `12ms`, `3.2s`, `4m10s`).
    duration,
    /// Custom user-supplied formatter writing into `buf`.
    custom: *const fn (f64, []u8) []const u8,

    /// Format `value` into `buf` and return the written slice. Never panics on small `buf`.
    pub fn formatValue(self: Format, value: f64, buf: []u8) []const u8 {
        if (self == .custom) {
            return self.custom(value, buf);
        }
        if (buf.len == 0) return buf[0..0];

        if (std.math.isNan(value)) return copyClamped("NaN", buf);
        if (std.math.isPositiveInf(value)) return copyClamped("inf", buf);
        if (std.math.isNegativeInf(value)) return copyClamped("-inf", buf);

        // Normalize -0.0 to 0.0 so we never emit "-0".
        const v: f64 = if (value == 0.0) 0.0 else value;

        var scratch: [64]u8 = undefined;
        const formatted: []const u8 = switch (self) {
            .auto => formatAuto(v, &scratch),
            .fixed => |prec| formatFixed(v, prec, &scratch),
            .percent => |prec| formatPercent(v, prec, &scratch),
            .bytes => |unit| formatBytes(v, unit, &scratch),
            .duration => formatDuration(v, &scratch),
            .custom => unreachable,
        };
        return copyClamped(formatted, buf);
    }
};

/// A single axis tick with an inline fixed-size label buffer.
pub const Tick = struct {
    value: f64 = 0.0,
    label_buf: [32]u8 = @splat(0),
    label_len: u8 = 0,
    major: bool = true,

    /// Return the formatted tick label slice.
    pub fn label(self: *const Tick) []const u8 {
        return self.label_buf[0..self.label_len];
    }

    fn init(value: f64, major: bool, fmt: Format) Tick {
        var tick: Tick = .{
            .value = value,
            .major = major,
        };
        const written = fmt.formatValue(value, &tick.label_buf);
        tick.label_len = @intCast(written.len);
        return tick;
    }
};

/// Fixed-capacity list of up to 32 formatted ticks (zero heap allocations).
pub const TickList = struct {
    items: [32]Tick = undefined,
    len: usize = 0,

    /// Return the populated slice of ticks.
    pub fn slice(self: *const TickList) []const Tick {
        return self.items[0..self.len];
    }

    fn append(self: *TickList, tick: Tick) void {
        if (self.len < self.items.len) {
            self.items[self.len] = tick;
            self.len += 1;
        }
    }
};

/// Pure coordinate scale mapping between data domain and pixel range.
pub const Scale = union(enum) {
    linear: Linear,
    log: Log,
    symlog: Symlog,
    band: Band,

    pub const Linear = struct {
        domain: [2]f64 = .{ 0.0, 1.0 },
        nice: bool = true,
        zero: bool = false,
    };

    pub const Log = struct {
        domain: [2]f64 = .{ 1.0, 10.0 },
        base: f64 = 10.0,
    };

    pub const Symlog = struct {
        domain: [2]f64 = .{ -10.0, 10.0 },
        constant: f64 = 1.0,
    };

    pub const Band = struct {
        categories: usize = 1,
        padding: f32 = 0.2,

        /// Width of a single category band in pixels.
        pub fn bandWidth(self: Band, range: [2]f32) f32 {
            if (self.categories == 0) return 0.0;
            const span = @abs(@as(f64, range[1]) - @as(f64, range[0]));
            const step = span / @as(f64, @floatFromInt(self.categories));
            const pad: f64 = std.math.clamp(@as(f64, self.padding), 0.0, 0.99);
            return @floatCast(step * (1.0 - pad));
        }
    };

    /// Return the effective `[d0, d1]` domain of the scale (including `zero` and `nice`
    /// adjustments for linear scales).
    pub fn domain(self: Scale) [2]f64 {
        return switch (self) {
            .linear => |lin| effectiveLinearDomain(lin),
            .log => |lg| lg.domain,
            .symlog => |sl| sl.domain,
            .band => |b| .{ 0.0, @floatFromInt(b.categories) },
        };
    }

    /// Return whether the scale's domain and parameters are mathematically valid.
    /// For `.log`, both domain endpoints must be strictly positive and `base > 1`.
    pub fn isValid(self: Scale) bool {
        return switch (self) {
            .linear => |lin| std.math.isFinite(lin.domain[0]) and std.math.isFinite(lin.domain[1]),
            .log => |lg| std.math.isFinite(lg.domain[0]) and
                std.math.isFinite(lg.domain[1]) and
                std.math.isFinite(lg.base) and
                lg.domain[0] > 0.0 and
                lg.domain[1] > 0.0 and
                lg.base > 1.0,
            .symlog => |sl| std.math.isFinite(sl.domain[0]) and
                std.math.isFinite(sl.domain[1]) and
                std.math.isFinite(sl.constant) and
                sl.constant > 0.0,
            .band => |b| b.categories > 0,
        };
    }

    /// Map a data value `v` to a pixel coordinate in `range = .{ r0, r1 }`.
    /// Supports both increasing and inverted ranges (e.g. screen Y `[height, 0]`).
    /// Returns `NaN` for invalid log inputs (`v <= 0` or invalid log domain).
    pub fn map(self: Scale, v: f64, range: [2]f32) f32 {
        if (!std.math.isFinite(v)) return std.math.nan(f32);
        const r0: f64 = range[0];
        const r1: f64 = range[1];

        return switch (self) {
            .linear => {
                const d = self.domain();
                if (!std.math.isFinite(d[0]) or !std.math.isFinite(d[1])) return std.math.nan(f32);
                const span = d[1] - d[0];
                if (span == 0.0) return @floatCast((r0 + r1) * 0.5);
                const t = (v - d[0]) / span;
                return @floatCast(r0 + t * (r1 - r0));
            },
            .log => |lg| {
                if (!self.isValid() or v <= 0.0) return std.math.nan(f32);
                const inv_ln_base = 1.0 / @log(lg.base);
                const l0 = @log(lg.domain[0]) * inv_ln_base;
                const l1 = @log(lg.domain[1]) * inv_ln_base;
                const span = l1 - l0;
                if (span == 0.0) return @floatCast((r0 + r1) * 0.5);
                const lv = @log(v) * inv_ln_base;
                const t = (lv - l0) / span;
                return @floatCast(r0 + t * (r1 - r0));
            },
            .symlog => |sl| {
                if (!self.isValid()) return std.math.nan(f32);
                const s0 = symlogForward(sl.domain[0], sl.constant);
                const s1 = symlogForward(sl.domain[1], sl.constant);
                const span = s1 - s0;
                if (span == 0.0) return @floatCast((r0 + r1) * 0.5);
                const sv = symlogForward(v, sl.constant);
                const t = (sv - s0) / span;
                return @floatCast(r0 + t * (r1 - r0));
            },
            .band => |b| {
                if (b.categories == 0) return @floatCast((r0 + r1) * 0.5);
                const step = (r1 - r0) / @as(f64, @floatFromInt(b.categories));
                return @floatCast(r0 + (v + 0.5) * step);
            },
        };
    }

    /// Invert a pixel coordinate `px` in `range = .{ r0, r1 }` back to data space.
    pub fn invert(self: Scale, px: f32, range: [2]f32) f64 {
        if (!std.math.isFinite(px)) return std.math.nan(f64);
        const r0: f64 = range[0];
        const r1: f64 = range[1];
        const r_span = r1 - r0;

        return switch (self) {
            .linear => {
                const d = self.domain();
                if (r_span == 0.0) return d[0];
                const t = (@as(f64, px) - r0) / r_span;
                return d[0] + t * (d[1] - d[0]);
            },
            .log => |lg| {
                if (!self.isValid()) return std.math.nan(f64);
                if (r_span == 0.0) return lg.domain[0];
                const inv_ln_base = 1.0 / @log(lg.base);
                const l0 = @log(lg.domain[0]) * inv_ln_base;
                const l1 = @log(lg.domain[1]) * inv_ln_base;
                const t = (@as(f64, px) - r0) / r_span;
                return std.math.pow(f64, lg.base, l0 + t * (l1 - l0));
            },
            .symlog => |sl| {
                if (!self.isValid()) return std.math.nan(f64);
                if (r_span == 0.0) return sl.domain[0];
                const s0 = symlogForward(sl.domain[0], sl.constant);
                const s1 = symlogForward(sl.domain[1], sl.constant);
                const t = (@as(f64, px) - r0) / r_span;
                return symlogInverse(s0 + t * (s1 - s0), sl.constant);
            },
            .band => |b| {
                if (b.categories == 0 or r_span == 0.0) return 0.0;
                const t = (@as(f64, px) - r0) / r_span;
                return t * @as(f64, @floatFromInt(b.categories)) - 0.5;
            },
        };
    }

    /// Generate up to `max_ticks` (clamped to 32) formatted ticks for this scale.
    pub fn ticks(self: Scale, max_ticks: u8, fmt: Format) TickList {
        var list: TickList = .{};
        if (max_ticks == 0) return list;
        const limit: usize = @min(@as(usize, max_ticks), list.items.len);

        switch (self) {
            .linear => {
                if (!self.isValid()) return list;
                const d = self.domain();
                generateLinearTicks(d[0], d[1], limit, fmt, &list);
            },
            .log => |lg| {
                if (!self.isValid()) return list;
                generateLogTicks(lg.domain[0], lg.domain[1], lg.base, limit, fmt, &list);
            },
            .symlog => |sl| {
                if (!self.isValid()) return list;
                generateSymlogTicks(sl.domain[0], sl.domain[1], sl.constant, limit, fmt, &list);
            },
            .band => |b| {
                if (b.categories == 0) return list;
                const stride = (b.categories + limit - 1) / limit;
                var i: usize = 0;
                while (i < b.categories and list.len < limit) : (i += stride) {
                    list.append(Tick.init(@floatFromInt(i), true, fmt));
                }
            },
        }
        return list;
    }

    /// Auto-fit a linear `Scale` to the combined finite extent of `series_list` on `axis`.
    /// When `zero` is true, ensures `0.0` is included in the domain.
    pub fn auto(series_list: []const data.Series, axis: Axis, zero: bool) Scale {
        var found = false;
        var lo: f64 = 0.0;
        var hi: f64 = 0.0;

        for (series_list) |s| {
            const ext = switch (axis) {
                .x => s.xExtent(),
                .y => s.yExtent(),
            } orelse continue;
            if (!found) {
                lo = ext[0];
                hi = ext[1];
                found = true;
            } else {
                if (ext[0] < lo) lo = ext[0];
                if (ext[1] > hi) hi = ext[1];
            }
        }

        if (!found) {
            return .{ .linear = .{ .domain = .{ 0.0, 1.0 }, .nice = true, .zero = zero } };
        }

        if (zero) {
            if (lo > 0.0) lo = 0.0;
            if (hi < 0.0) hi = 0.0;
        }

        if (lo == hi) {
            if (lo == 0.0) {
                hi = 1.0;
            } else {
                const pad = @max(@abs(lo) * 0.1, 1.0);
                lo -= pad;
                hi += pad;
                if (zero) {
                    if (lo > 0.0) lo = 0.0;
                    if (hi < 0.0) hi = 0.0;
                }
            }
        }

        return .{ .linear = .{
            .domain = .{ lo, hi },
            .nice = true,
            .zero = zero,
        } };
    }
};

// ============================================================================
// Heckbert nice numbers & tick generation internals
// ============================================================================

/// Heckbert's "Nice Numbers for Graph Labels" (Graphics Gems, 1990).
/// Rounds `range` to a nice number of the form `{1, 2, 5} * 10^n`.
pub fn niceNum(range: f64, round: bool) f64 {
    if (!std.math.isFinite(range) or range <= 0.0) return 1.0;
    const exp = @floor(@log10(range));
    const pow10 = std.math.pow(f64, 10.0, exp);
    const f = range / pow10;
    const nf: f64 = if (round) blk: {
        if (f < 1.5) break :blk 1.0;
        if (f < 3.0) break :blk 2.0;
        if (f < 7.0) break :blk 5.0;
        break :blk 10.0;
    } else blk: {
        if (f <= 1.0) break :blk 1.0;
        if (f <= 2.0) break :blk 2.0;
        if (f <= 5.0) break :blk 5.0;
        break :blk 10.0;
    };
    return nf * pow10;
}

fn nextNiceStep(step: f64) f64 {
    if (!std.math.isFinite(step) or step <= 0.0) return 1.0;
    const exp = @floor(@log10(step));
    const pow10 = std.math.pow(f64, 10.0, exp);
    const f = step / pow10;
    if (f < 1.5) return 2.0 * pow10;
    if (f < 3.5) return 5.0 * pow10;
    return 10.0 * pow10;
}

fn effectiveLinearDomain(lin: Scale.Linear) [2]f64 {
    var d0 = lin.domain[0];
    var d1 = lin.domain[1];
    if (!std.math.isFinite(d0) or !std.math.isFinite(d1)) return .{ d0, d1 };

    const inverted = d0 > d1;
    var lo = if (inverted) d1 else d0;
    var hi = if (inverted) d0 else d1;

    if (lin.zero) {
        if (lo > 0.0) lo = 0.0;
        if (hi < 0.0) hi = 0.0;
    }

    if (lin.nice and hi > lo) {
        const nice_range = niceNum(hi - lo, false);
        const step = niceNum(nice_range / 4.0, true);
        if (step > 0.0 and std.math.isFinite(step)) {
            const eps = step * 1e-10;
            lo = @floor((lo + eps) / step) * step;
            hi = @ceil((hi - eps) / step) * step;
            if (@abs(lo) < eps) lo = 0.0;
            if (@abs(hi) < eps) hi = 0.0;
        }
    }

    if (inverted) {
        d0 = hi;
        d1 = lo;
    } else {
        d0 = lo;
        d1 = hi;
    }
    return .{ d0, d1 };
}

fn generateLinearTicks(d0: f64, d1: f64, limit: usize, fmt: Format, out: *TickList) void {
    const lo = @min(d0, d1);
    const hi = @max(d0, d1);
    const span = hi - lo;

    if (span == 0.0 or limit == 1) {
        const v = if (@abs(lo) < 1e-15) 0.0 else lo;
        out.append(Tick.init(v, true, fmt));
        return;
    }

    const nice_range = niceNum(span, false);
    var step = niceNum(nice_range / @as(f64, @floatFromInt(limit - 1)), true);
    if (step <= 0.0 or !std.math.isFinite(step)) {
        out.append(Tick.init(lo, true, fmt));
        return;
    }

    // Increase step to next nice value until the tick count fits within `limit`.
    var guard: usize = 0;
    while (guard < 32) : (guard += 1) {
        const eps = step * 1e-9;
        const start_k = @ceil((lo - eps) / step);
        const end_k = @floor((hi + eps) / step);
        if (end_k < start_k) break;
        const count_f = end_k - start_k + 1.0;
        if (count_f <= @as(f64, @floatFromInt(limit))) {
            var k = start_k;
            while (k <= end_k and out.len < limit) : (k += 1.0) {
                var v = k * step;
                if (@abs(v) < eps) v = 0.0;
                out.append(Tick.init(v, true, fmt));
            }
            return;
        }
        step = nextNiceStep(step);
    }

    // Fallback: emit endpoints.
    out.append(Tick.init(lo, true, fmt));
    if (limit >= 2) out.append(Tick.init(hi, true, fmt));
}

fn generateLogTicks(d0: f64, d1: f64, base: f64, limit: usize, fmt: Format, out: *TickList) void {
    const lo = @min(d0, d1);
    const hi = @max(d0, d1);
    if (lo <= 0.0 or hi <= 0.0 or base <= 1.0) return;

    const inv_ln_base = 1.0 / @log(base);
    const log_lo = @log(lo) * inv_ln_base;
    const log_hi = @log(hi) * inv_ln_base;

    var k_min: i64 = @intFromFloat(@ceil(log_lo - 1e-9));
    var k_max: i64 = @intFromFloat(@floor(log_hi + 1e-9));

    if (k_min > k_max) {
        // Domain lies strictly between two consecutive powers of `base`.
        k_min = @intFromFloat(@floor(log_lo));
        k_max = @intFromFloat(@ceil(log_hi));
    }

    const total_powers: usize = @intCast(@max(@as(i64, 1), k_max - k_min + 1));
    const k_step: i64 = @intCast((total_powers + limit - 1) / limit);

    const include_minors = (@abs(base - 10.0) < 1e-9) and
        (k_step == 1) and
        (total_powers * 3 <= limit);

    var k = k_min;
    while (k <= k_max and out.len < limit) : (k += k_step) {
        const major_val = std.math.pow(f64, base, @floatFromInt(k));
        if (std.math.isFinite(major_val)) {
            out.append(Tick.init(major_val, true, fmt));
        }
        if (include_minors and k < k_max) {
            const m2 = 2.0 * major_val;
            if (m2 <= hi * (1.0 + 1e-9) and out.len < limit) {
                out.append(Tick.init(m2, false, fmt));
            }
            const m5 = 5.0 * major_val;
            if (m5 <= hi * (1.0 + 1e-9) and out.len < limit) {
                out.append(Tick.init(m5, false, fmt));
            }
        }
    }
}

fn symlogForward(x: f64, c: f64) f64 {
    const sign: f64 = if (x < 0.0) -1.0 else if (x > 0.0) 1.0 else 0.0;
    return sign * @log(1.0 + @abs(x) / c);
}

fn symlogInverse(y: f64, c: f64) f64 {
    const sign: f64 = if (y < 0.0) -1.0 else if (y > 0.0) 1.0 else 0.0;
    return sign * c * (@exp(@abs(y)) - 1.0);
}

fn generateSymlogTicks(d0: f64, d1: f64, c: f64, limit: usize, fmt: Format, out: *TickList) void {
    const lo = @min(d0, d1);
    const hi = @max(d0, d1);
    const max_abs = @max(@abs(lo), @abs(hi));

    if (max_abs <= c * 2.0) {
        generateLinearTicks(lo, hi, limit, fmt, out);
        return;
    }

    var candidates: [64]f64 = undefined;
    var n: usize = 0;

    // Negative powers: -c * 10^k (descending magnitude -> ascending value)
    if (lo < 0.0) {
        const max_neg_exp: i32 = @intFromFloat(@floor(@log10(@abs(lo) / c) + 1e-9));
        var k: i32 = max_neg_exp;
        while (k >= 0 and n < candidates.len) : (k -= 1) {
            const v = -c * std.math.pow(f64, 10.0, @floatFromInt(k));
            if (v >= lo * (1.0 + 1e-9) and v <= hi) {
                candidates[n] = v;
                n += 1;
            }
        }
    }

    // Zero if inside domain
    if (lo <= 0.0 and hi >= 0.0 and n < candidates.len) {
        candidates[n] = 0.0;
        n += 1;
    }

    // Positive powers: +c * 10^k
    if (hi > 0.0) {
        const max_pos_exp: i32 = @intFromFloat(@floor(@log10(hi / c) + 1e-9));
        var k: i32 = 0;
        while (k <= max_pos_exp and n < candidates.len) : (k += 1) {
            const v = c * std.math.pow(f64, 10.0, @floatFromInt(k));
            if (v >= lo and v <= hi * (1.0 + 1e-9)) {
                candidates[n] = v;
                n += 1;
            }
        }
    }

    if (n == 0) {
        generateLinearTicks(lo, hi, limit, fmt, out);
        return;
    }

    const stride = (n + limit - 1) / limit;
    var i: usize = 0;
    while (i < n and out.len < limit) : (i += stride) {
        out.append(Tick.init(candidates[i], true, fmt));
    }
}

// ============================================================================
// Formatting internals
// ============================================================================

fn copyClamped(src: []const u8, dst: []u8) []const u8 {
    const n = @min(src.len, dst.len);
    @memcpy(dst[0..n], src[0..n]);
    return dst[0..n];
}

fn formatFixed(v: f64, prec: u8, scratch: []u8) []const u8 {
    const nv: f64 = if (v == 0.0) 0.0 else v;
    const res = switch (prec) {
        0 => std.fmt.bufPrint(scratch, "{d:.0}", .{nv}),
        1 => std.fmt.bufPrint(scratch, "{d:.1}", .{nv}),
        2 => std.fmt.bufPrint(scratch, "{d:.2}", .{nv}),
        3 => std.fmt.bufPrint(scratch, "{d:.3}", .{nv}),
        4 => std.fmt.bufPrint(scratch, "{d:.4}", .{nv}),
        5 => std.fmt.bufPrint(scratch, "{d:.5}", .{nv}),
        6 => std.fmt.bufPrint(scratch, "{d:.6}", .{nv}),
        7 => std.fmt.bufPrint(scratch, "{d:.7}", .{nv}),
        else => std.fmt.bufPrint(scratch, "{d:.8}", .{nv}),
    } catch return "";

    // Guard against "-0" or "-0.00" from rounding tiny negative numbers.
    if (isNegativeZeroText(res)) return res[1..];
    return res;
}

fn isNegativeZeroText(s: []const u8) bool {
    if (s.len < 2 or s[0] != '-') return false;
    for (s[1..]) |ch| {
        if (ch != '0' and ch != '.') return false;
    }
    return true;
}

fn formatPercent(v: f64, prec: u8, scratch: []u8) []const u8 {
    var tmp: [48]u8 = undefined;
    const num = formatFixed(v, prec, &tmp);
    return std.fmt.bufPrint(scratch, "{s}%", .{num}) catch "";
}

fn formatAuto(v: f64, scratch: []u8) []const u8 {
    const abs_v = @abs(v);
    const sign: []const u8 = if (v < 0.0) "-" else "";

    if (abs_v >= 10_000.0) {
        const Tier = struct { div: f64, suffix: []const u8 };
        const tiers = [_]Tier{
            .{ .div = 1e3, .suffix = "k" },
            .{ .div = 1e6, .suffix = "M" },
            .{ .div = 1e9, .suffix = "G" },
            .{ .div = 1e12, .suffix = "T" },
            .{ .div = 1e15, .suffix = "P" },
        };
        var idx: usize = 0;
        for (tiers, 0..) |t, i| {
            if (abs_v >= t.div) idx = i;
        }
        var scaled = abs_v / tiers[idx].div;
        var rounded = @round(scaled * 10.0) / 10.0;
        if (rounded >= 1000.0 and idx + 1 < tiers.len) {
            idx += 1;
            scaled = abs_v / tiers[idx].div;
            rounded = @round(scaled * 10.0) / 10.0;
        }
        return std.fmt.bufPrint(scratch, "{s}{d:.1}{s}", .{ sign, rounded, tiers[idx].suffix }) catch "";
    }

    if (abs_v == 0.0) return "0";
    if (@abs(v - @round(v)) < 1e-9) {
        return formatFixed(@round(v), 0, scratch);
    }

    const prec: u8 = if (abs_v >= 100.0)
        1
    else if (abs_v >= 1.0)
        2
    else if (abs_v >= 0.01)
        3
    else
        4;

    const raw = formatFixed(v, prec, scratch);
    return trimTrailingZeros(raw);
}

fn trimTrailingZeros(s: []const u8) []const u8 {
    const has_dot = std.mem.indexOfScalar(u8, s, '.') != null;
    if (!has_dot) return s;
    var end = s.len;
    while (end > 0 and s[end - 1] == '0') : (end -= 1) {}
    if (end > 0 and s[end - 1] == '.') end -= 1;
    const trimmed = s[0..end];
    if (std.mem.eql(u8, trimmed, "-0")) return "0";
    return trimmed;
}

fn formatBytes(v: f64, unit: BytesUnit, scratch: []u8) []const u8 {
    const base: f64 = switch (unit) {
        .si => 1000.0,
        .iec => 1024.0,
    };
    const suffixes: [6][]const u8 = switch (unit) {
        .si => .{ "B", "kB", "MB", "GB", "TB", "PB" },
        .iec => .{ "B", "KiB", "MiB", "GiB", "TiB", "PiB" },
    };

    const abs_v = @abs(v);
    const sign: []const u8 = if (v < 0.0) "-" else "";

    if (abs_v < base) {
        const rounded = @round(abs_v);
        if (rounded >= base) {
            return std.fmt.bufPrint(scratch, "{s}1.0 {s}", .{ sign, suffixes[1] }) catch "";
        }
        const s_out = if (rounded == 0.0) "" else sign;
        return std.fmt.bufPrint(scratch, "{s}{d:.0} B", .{ s_out, rounded }) catch "";
    }

    var tier: usize = 0;
    var scaled = abs_v;
    while (scaled >= base and tier + 1 < suffixes.len) {
        scaled /= base;
        tier += 1;
    }

    var rounded = @round(scaled * 10.0) / 10.0;
    if (rounded >= base and tier + 1 < suffixes.len) {
        tier += 1;
        rounded = @round((scaled / base) * 10.0) / 10.0;
    }

    return std.fmt.bufPrint(scratch, "{s}{d:.1} {s}", .{ sign, rounded, suffixes[tier] }) catch "";
}

fn formatDuration(v: f64, scratch: []u8) []const u8 {
    if (v == 0.0) return "0s";
    const sign: []const u8 = if (v < 0.0) "-" else "";
    const abs_v = @abs(v);

    if (abs_v < 1e-6) {
        const ns = @round(abs_v * 1e9);
        if (ns < 1000.0) {
            return std.fmt.bufPrint(scratch, "{s}{d:.0}ns", .{ sign, ns }) catch "";
        }
    }

    if (abs_v < 1e-3) {
        const us = @round(abs_v * 1e6);
        if (us < 1000.0) {
            return std.fmt.bufPrint(scratch, "{s}{d:.0}µs", .{ sign, us }) catch "";
        }
    }

    if (abs_v < 1.0) {
        const ms = abs_v * 1e3;
        if (@round(ms) < 1000.0) {
            if (ms >= 10.0 or @abs(ms - @round(ms)) < 1e-6) {
                return std.fmt.bufPrint(scratch, "{s}{d:.0}ms", .{ sign, @round(ms) }) catch "";
            }
            return std.fmt.bufPrint(scratch, "{s}{d:.1}ms", .{ sign, @round(ms * 10.0) / 10.0 }) catch "";
        }
    }

    if (abs_v < 60.0) {
        const secs = @round(abs_v * 10.0) / 10.0;
        if (secs < 60.0) {
            return std.fmt.bufPrint(scratch, "{s}{d:.1}s", .{ sign, secs }) catch "";
        }
    }

    const total_secs: u64 = @intFromFloat(@round(abs_v));
    if (total_secs < 3600) {
        const mins = total_secs / 60;
        const rem_s = total_secs % 60;
        if (rem_s == 0) {
            return std.fmt.bufPrint(scratch, "{s}{d}m", .{ sign, mins }) catch "";
        }
        return std.fmt.bufPrint(scratch, "{s}{d}m{d}s", .{ sign, mins, rem_s }) catch "";
    }

    const total_mins = (total_secs + 30) / 60;
    const hrs = total_mins / 60;
    const rem_m = total_mins % 60;
    if (rem_m == 0) {
        return std.fmt.bufPrint(scratch, "{s}{d}h", .{ sign, hrs }) catch "";
    }
    return std.fmt.bufPrint(scratch, "{s}{d}h{d}m", .{ sign, hrs, rem_m }) catch "";
}

// ============================================================================
// Tests
// ============================================================================

test "Format.auto SI suffixes and rounding boundaries" {
    var buf: [32]u8 = undefined;
    const fmt: Format = .auto;

    try std.testing.expectEqualStrings("0", fmt.formatValue(0.0, &buf));
    try std.testing.expectEqualStrings("0", fmt.formatValue(-0.0, &buf));
    try std.testing.expectEqualStrings("42", fmt.formatValue(42.0, &buf));
    try std.testing.expectEqualStrings("9999", fmt.formatValue(9999.0, &buf));
    try std.testing.expectEqualStrings("1.5", fmt.formatValue(1.5, &buf));
    try std.testing.expectEqualStrings("12.4k", fmt.formatValue(12_400.0, &buf));
    try std.testing.expectEqualStrings("3.1M", fmt.formatValue(3_100_000.0, &buf));
    try std.testing.expectEqualStrings("2.0G", fmt.formatValue(2_000_000_000.0, &buf));
    // Boundary promotion: 999.95k rounds to 1000.0k -> promoted to 1.0M
    try std.testing.expectEqualStrings("1.0M", fmt.formatValue(999_950.0, &buf));
    try std.testing.expectEqualStrings("-15.2k", fmt.formatValue(-15_200.0, &buf));
    try std.testing.expectEqualStrings("NaN", fmt.formatValue(std.math.nan(f64), &buf));
    try std.testing.expectEqualStrings("inf", fmt.formatValue(std.math.inf(f64), &buf));
    try std.testing.expectEqualStrings("-inf", fmt.formatValue(-std.math.inf(f64), &buf));
}

test "Format.fixed, percent, bytes, duration, and custom" {
    var buf: [32]u8 = undefined;

    try std.testing.expectEqualStrings("3.14", (Format{ .fixed = 2 }).formatValue(3.14159, &buf));
    try std.testing.expectEqualStrings("0.00", (Format{ .fixed = 2 }).formatValue(-0.0001, &buf));
    try std.testing.expectEqualStrings("50%", (Format{ .percent = 0 }).formatValue(50.0, &buf));
    try std.testing.expectEqualStrings("12.5%", (Format{ .percent = 1 }).formatValue(12.5, &buf));

    try std.testing.expectEqualStrings("500 B", (Format{ .bytes = .si }).formatValue(500.0, &buf));
    try std.testing.expectEqualStrings("1.2 MB", (Format{ .bytes = .si }).formatValue(1_200_000.0, &buf));
    try std.testing.expectEqualStrings("1.1 MiB", (Format{ .bytes = .iec }).formatValue(1_153_433.6, &buf));

    const dur: Format = .duration;
    try std.testing.expectEqualStrings("0s", dur.formatValue(0.0, &buf));
    try std.testing.expectEqualStrings("850µs", dur.formatValue(0.00085, &buf));
    try std.testing.expectEqualStrings("12ms", dur.formatValue(0.012, &buf));
    try std.testing.expectEqualStrings("3.2s", dur.formatValue(3.2, &buf));
    try std.testing.expectEqualStrings("4m10s", dur.formatValue(250.0, &buf));
    try std.testing.expectEqualStrings("2h", dur.formatValue(7200.0, &buf));

    const custom_fmt: Format = .{ .custom = struct {
        fn f(val: f64, out: []u8) []const u8 {
            return std.fmt.bufPrint(out, "${d:.0}", .{val}) catch "";
        }
    }.f };
    try std.testing.expectEqualStrings("$42", custom_fmt.formatValue(42.0, &buf));

    // Tiny buffer never panics
    var tiny: [2]u8 = undefined;
    try std.testing.expectEqualStrings("12", (@as(Format, .auto)).formatValue(12_400.0, &tiny));
}

test "niceNum boundaries" {
    try std.testing.expectEqual(@as(f64, 1.0), niceNum(1.0, false));
    try std.testing.expectEqual(@as(f64, 2.0), niceNum(1.5, false));
    try std.testing.expectEqual(@as(f64, 5.0), niceNum(3.0, false));
    try std.testing.expectEqual(@as(f64, 10.0), niceNum(7.0, false));

    try std.testing.expectEqual(@as(f64, 1.0), niceNum(1.4, true));
    try std.testing.expectEqual(@as(f64, 2.0), niceNum(1.6, true));
    try std.testing.expectEqual(@as(f64, 5.0), niceNum(4.0, true));
    try std.testing.expectEqual(@as(f64, 10.0), niceNum(8.0, true));
    try std.testing.expectApproxEqAbs(@as(f64, 20.0), niceNum(18.0, true), 1e-9);
}

test "Scale.linear map/invert round-trip, nice domain, zero-crossing, and ticks" {
    const s: Scale = .{ .linear = .{ .domain = .{ 3.0, 97.0 }, .nice = true, .zero = false } };
    const dom = s.domain();
    try std.testing.expect(dom[0] <= 3.0);
    try std.testing.expect(dom[1] >= 97.0);

    const range = [2]f32{ 10.0, 210.0 };
    const test_vals = [_]f64{ dom[0], 25.0, 50.0, 75.0, dom[1] };
    for (test_vals) |v| {
        const px = s.map(v, range);
        const inv = s.invert(px, range);
        try std.testing.expectApproxEqAbs(v, inv, 1e-4);
    }

    // Inverted screen Y range [100, 0]
    const y_range = [2]f32{ 100.0, 0.0 };
    try std.testing.expectApproxEqAbs(@as(f32, 100.0), s.map(dom[0], y_range), 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), s.map(dom[1], y_range), 1e-4);
    try std.testing.expectApproxEqAbs((dom[0] + dom[1]) * 0.5, s.invert(50.0, y_range), 1e-4);

    // Negative / zero-crossing domain
    const neg: Scale = .{ .linear = .{ .domain = .{ -35.0, 45.0 }, .nice = true } };
    const tl = neg.ticks(6, .auto);
    const ts = tl.slice();
    try std.testing.expect(ts.len >= 2 and ts.len <= 6);
    var has_zero = false;
    for (ts, 0..) |t, i| {
        if (i > 0) try std.testing.expect(t.value > ts[i - 1].value);
        if (t.value == 0.0) has_zero = true;
        try std.testing.expect(t.label().len > 0);
    }
    try std.testing.expect(has_zero);

    // zero=true forces 0 into domain
    const pos_zero: Scale = .{ .linear = .{ .domain = .{ 20.0, 80.0 }, .nice = false, .zero = true } };
    try std.testing.expectEqual([2]f64{ 0.0, 80.0 }, pos_zero.domain());
}

test "Scale.log map/invert round-trip, <=0 rejection, and power ticks" {
    const lg: Scale = .{ .log = .{ .domain = .{ 1.0, 1000.0 }, .base = 10.0 } };
    try std.testing.expect(lg.isValid());

    const range = [2]f32{ 0.0, 300.0 };
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), lg.map(1.0, range), 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 100.0), lg.map(10.0, range), 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 200.0), lg.map(100.0, range), 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 300.0), lg.map(1000.0, range), 1e-4);

    for ([_]f64{ 1.0, 3.16227766, 10.0, 42.0, 100.0, 1000.0 }) |v| {
        const px = lg.map(v, range);
        const inv = lg.invert(px, range);
        try std.testing.expectApproxEqRel(v, inv, 1e-4);
    }

    // Values <= 0 are rejected cleanly with NaN
    try std.testing.expect(std.math.isNan(lg.map(0.0, range)));
    try std.testing.expect(std.math.isNan(lg.map(-5.0, range)));

    // Invalid log domain (<= 0) is rejected cleanly
    const bad_lg: Scale = .{ .log = .{ .domain = .{ -10.0, 100.0 }, .base = 10.0 } };
    try std.testing.expect(!bad_lg.isValid());
    try std.testing.expect(std.math.isNan(bad_lg.map(10.0, range)));
    try std.testing.expect(std.math.isNan(bad_lg.invert(50.0, range)));
    try std.testing.expectEqual(@as(usize, 0), bad_lg.ticks(5, .auto).len);

    // Powers of base ticks
    const tl = lg.ticks(5, .auto);
    const ts = tl.slice();
    try std.testing.expectEqual(@as(usize, 4), ts.len);
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), ts[0].value, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 10.0), ts[1].value, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 100.0), ts[2].value, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 1000.0), ts[3].value, 1e-9);
}

test "Scale.symlog round-trip through zero and ticks" {
    const sl: Scale = .{ .symlog = .{ .domain = .{ -1000.0, 1000.0 }, .constant = 1.0 } };
    const range = [2]f32{ 0.0, 200.0 };

    // Zero maps to exact center
    try std.testing.expectApproxEqAbs(@as(f32, 100.0), sl.map(0.0, range), 1e-4);

    for ([_]f64{ -1000.0, -50.0, -1.0, 0.0, 1.0, 50.0, 1000.0 }) |v| {
        const px = sl.map(v, range);
        const inv = sl.invert(px, range);
        try std.testing.expectApproxEqAbs(v, inv, 1e-3);
    }

    const tl = sl.ticks(9, .auto);
    try std.testing.expect(tl.len >= 3 and tl.len <= 9);
    var saw_zero = false;
    for (tl.slice()) |t| {
        if (t.value == 0.0) saw_zero = true;
    }
    try std.testing.expect(saw_zero);
}

test "Scale.band map/invert round-trip, bandWidth, and ticks" {
    const b: Scale = .{ .band = .{ .categories = 4, .padding = 0.2 } };
    const range = [2]f32{ 0.0, 80.0 };

    try std.testing.expectApproxEqAbs(@as(f32, 16.0), b.band.bandWidth(range), 1e-4);
    for (0..4) |i| {
        const v: f64 = @floatFromInt(i);
        const px = b.map(v, range);
        const inv = b.invert(px, range);
        try std.testing.expectApproxEqAbs(v, inv, 1e-4);
    }

    const tl = b.ticks(8, .auto);
    try std.testing.expectEqual(@as(usize, 4), tl.len);
}

test "Scale.auto across multiple series with NaN and zero flag" {
    const a = [_]f64{ 10.0, std.math.nan(f64), 45.0 };
    const b = [_]f64{ 25.0, 90.0, std.math.inf(f64) };
    const list = [_]data.Series{
        data.Series.values("a", &a),
        data.Series.values("b", &b),
    };

    const sy = Scale.auto(&list, .y, false);
    try std.testing.expect(sy.domain()[0] <= 10.0);
    try std.testing.expect(sy.domain()[1] >= 90.0);

    const sy_zero = Scale.auto(&list, .y, true);
    try std.testing.expectEqual(@as(f64, 0.0), sy_zero.domain()[0]);
    try std.testing.expect(sy_zero.domain()[1] >= 90.0);

    const sx = Scale.auto(&list, .x, false);
    try std.testing.expect(sx.domain()[0] <= 0.0);
    try std.testing.expect(sx.domain()[1] >= 2.0);

    const empty_auto = Scale.auto(&.{}, .y, true);
    try std.testing.expectEqual([2]f64{ 0.0, 1.0 }, empty_auto.domain());
}

test "Scale.linear degenerate flat domain and randomized invert(map(v)) property" {
    const flat: Scale = .{ .linear = .{ .domain = .{ 5.0, 5.0 }, .nice = true } };
    const range = [2]f32{ 10.0, 110.0 };
    try std.testing.expectApproxEqAbs(@as(f32, 60.0), flat.map(5.0, range), 1e-4);
    const tl = flat.ticks(5, .auto);
    try std.testing.expectEqual(@as(usize, 1), tl.len);
    try std.testing.expectEqual(@as(f64, 5.0), tl.slice()[0].value);

    // Property test across diverse domains and normal/inverted ranges
    const domains = [_][2]f64{
        .{ 0.0, 100.0 },
        .{ -50.0, 50.0 },
        .{ -1000.0, -10.0 },
        .{ 1e-5, 9e-5 },
        .{ 1e6, 5e6 },
    };
    const ranges = [_][2]f32{
        .{ 0.0, 400.0 },
        .{ 400.0, 0.0 },
        .{ 25.0, 225.0 },
    };

    for (domains) |d| {
        const s: Scale = .{ .linear = .{ .domain = d, .nice = false } };
        const span = d[1] - d[0];
        for (ranges) |r| {
            var k: usize = 0;
            while (k <= 10) : (k += 1) {
                const frac = @as(f64, @floatFromInt(k)) / 10.0;
                const v = d[0] + frac * span;
                const px = s.map(v, r);
                const inv = s.invert(px, r);
                try std.testing.expectApproxEqAbs(v, inv, @max(@abs(span) * 1e-5, 1e-7));
            }
        }
    }
}

test "Scale.log base-2 ticks and base-10 minor ticks" {
    const lg2: Scale = .{ .log = .{ .domain = .{ 1.0, 16.0 }, .base = 2.0 } };
    const tl2 = lg2.ticks(8, .auto);
    try std.testing.expectEqual(@as(usize, 5), tl2.len);
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), tl2.slice()[0].value, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 16.0), tl2.slice()[4].value, 1e-9);

    const lg10: Scale = .{ .log = .{ .domain = .{ 1.0, 100.0 }, .base = 10.0 } };
    const tl10 = lg10.ticks(12, .auto);
    var majors: usize = 0;
    var minors: usize = 0;
    for (tl10.slice()) |t| {
        if (t.major) majors += 1 else minors += 1;
    }
    try std.testing.expectEqual(@as(usize, 3), majors);
    try std.testing.expect(minors >= 2);
}

test "Format boundary promotions for bytes and negative durations" {
    var buf: [32]u8 = undefined;
    try std.testing.expectEqualStrings("1.0 MB", (Format{ .bytes = .si }).formatValue(999_950.0, &buf));
    try std.testing.expectEqualStrings("1.0 MiB", (Format{ .bytes = .iec }).formatValue(1024.0 * 1023.96, &buf));

    const dur: Format = .duration;
    try std.testing.expectEqualStrings("-3.2s", dur.formatValue(-3.2, &buf));
    try std.testing.expectEqualStrings("-4m10s", dur.formatValue(-250.0, &buf));
    try std.testing.expectEqualStrings("1.0s", dur.formatValue(0.9999, &buf));
    try std.testing.expectEqualStrings("1m", dur.formatValue(59.99, &buf));
}

