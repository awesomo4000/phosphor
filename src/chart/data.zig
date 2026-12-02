//! Core charting data primitives: `Series`, `Ring`, `Bar`, `Group`, and M4 decimation.
//!
//! `Series` is a value-safe borrowed view over `(x, y)` data with zero copies and no
//! dangling stack pointers. `Ring` is a POD fixed-capacity circular buffer that survives
//! hot reload with zero heap allocations. `decimateM4` performs visually lossless M4
//! min/max/first/last per-pixel-column aggregation while preserving chronological order.

const std = @import("std");
const StyleColor = @import("../render_commands.zig").StyleColor;

/// Categorical bar datum for bar charts.
pub const Bar = struct {
    label: []const u8,
    value: f64,
    color: ?StyleColor = null,
};

/// Grouped categorical bar datum for grouped/stacked bar charts.
pub const Group = struct {
    label: []const u8,
    bars: []const Bar,
};

/// Decimated data point retaining its original index in the source `Series`.
pub const Point = struct {
    x: f64,
    y: f64,
    index: usize,
};

/// Value-safe borrowed view over `(x, y)` chart data. No ownership, no copies.
pub const Series = struct {
    /// Tagged union backing the borrowed data without dangling stack pointers.
    pub const Source = union(enum) {
        values_f64: []const f64,
        values_f32: []const f32,
        xy_f64: struct {
            xs: []const f64,
            ys: []const f64,
        },
        custom: struct {
            ctx: *const anyopaque,
            xAt: *const fn (*const anyopaque, usize) f64,
            yAt: *const fn (*const anyopaque, usize) f64,
        },
    };

    name: []const u8 = "",
    len: usize = 0,
    source: Source = .{ .values_f64 = &.{} },
    sorted_x: bool = true,

    /// Construct a series from parallel `xs` and `ys` `f64` slices.
    /// If lengths differ, uses `@min(xs.len, ys.len)`.
    pub fn xy(name: []const u8, xs: []const f64, ys: []const f64) Series {
        const n = @min(xs.len, ys.len);
        return .{
            .name = name,
            .len = n,
            .source = .{ .xy_f64 = .{
                .xs = xs[0..n],
                .ys = ys[0..n],
            } },
            .sorted_x = true,
        };
    }

    /// Construct a series from `f64` y-values at implicit x = 0, 1, 2, ...
    pub fn values(name: []const u8, ys: []const f64) Series {
        return .{
            .name = name,
            .len = ys.len,
            .source = .{ .values_f64 = ys },
            .sorted_x = true,
        };
    }

    /// Construct a series from `f32` y-values at implicit x = 0, 1, 2, ...
    pub fn valuesF32(name: []const u8, ys: []const f32) Series {
        return .{
            .name = name,
            .len = ys.len,
            .source = .{ .values_f32 = ys },
            .sorted_x = true,
        };
    }

    /// Construct a series from a slice (or pointer-to-array) of structs using comptime
    /// field names for `x` and `y`. Numeric fields (int or float) are converted to `f64`.
    /// Value-safe: stores the slice's underlying element pointer, never a stack slice header.
    pub fn fields(
        name: []const u8,
        items: anytype,
        comptime x_field: []const u8,
        comptime y_field: []const u8,
    ) Series {
        const slice = toConstSlice(items);
        const Child = @typeInfo(@TypeOf(slice)).pointer.child;

        comptime {
            if (!@hasField(Child, x_field)) {
                @compileError("Series.fields: struct has no field '" ++ x_field ++ "'");
            }
            if (!@hasField(Child, y_field)) {
                @compileError("Series.fields: struct has no field '" ++ y_field ++ "'");
            }
        }

        if (slice.len == 0) {
            return .{
                .name = name,
                .len = 0,
                .source = .{ .values_f64 = &.{} },
                .sorted_x = true,
            };
        }

        const Accessor = struct {
            fn xAtFn(ctx: *const anyopaque, idx: usize) f64 {
                const ptr: [*]const Child = @ptrCast(@alignCast(ctx));
                return toF64(@field(ptr[idx], x_field));
            }
            fn yAtFn(ctx: *const anyopaque, idx: usize) f64 {
                const ptr: [*]const Child = @ptrCast(@alignCast(ctx));
                return toF64(@field(ptr[idx], y_field));
            }
        };

        return .{
            .name = name,
            .len = slice.len,
            .source = .{ .custom = .{
                .ctx = @ptrCast(slice.ptr),
                .xAt = &Accessor.xAtFn,
                .yAt = &Accessor.yAtFn,
            } },
            .sorted_x = true,
        };
    }

    /// Return the x coordinate at `idx` (`idx < self.len`).
    pub fn xAt(self: Series, idx: usize) f64 {
        std.debug.assert(idx < self.len);
        return switch (self.source) {
            .values_f64, .values_f32 => @floatFromInt(idx),
            .xy_f64 => |s| s.xs[idx],
            .custom => |c| c.xAt(c.ctx, idx),
        };
    }

    /// Return the y coordinate at `idx` (`idx < self.len`).
    pub fn yAt(self: Series, idx: usize) f64 {
        std.debug.assert(idx < self.len);
        return switch (self.source) {
            .values_f64 => |ys| ys[idx],
            .values_f32 => |ys| @floatCast(ys[idx]),
            .xy_f64 => |s| s.ys[idx],
            .custom => |c| c.yAt(c.ctx, idx),
        };
    }

    /// Return `[min_x, max_x]` over all finite x values, or `null` if none are finite.
    pub fn xExtent(self: Series) ?[2]f64 {
        var found = false;
        var lo: f64 = 0.0;
        var hi: f64 = 0.0;
        for (0..self.len) |i| {
            const x = self.xAt(i);
            if (!std.math.isFinite(x)) continue;
            if (!found) {
                lo = x;
                hi = x;
                found = true;
            } else {
                if (x < lo) lo = x;
                if (x > hi) hi = x;
            }
        }
        return if (found) .{ lo, hi } else null;
    }

    /// Return `[min_y, max_y]` over all finite y values, or `null` if none are finite.
    pub fn yExtent(self: Series) ?[2]f64 {
        var found = false;
        var lo: f64 = 0.0;
        var hi: f64 = 0.0;
        for (0..self.len) |i| {
            const y = self.yAt(i);
            if (!std.math.isFinite(y)) continue;
            if (!found) {
                lo = y;
                hi = y;
                found = true;
            } else {
                if (y < lo) lo = y;
                if (y > hi) hi = y;
            }
        }
        return if (found) .{ lo, hi } else null;
    }
};

/// Fixed-capacity POD circular buffer for live streaming data.
/// Hot-reload safe with zero heap allocations.
pub fn Ring(comptime T: type, comptime capacity: usize) type {
    return struct {
        const Self = @This();

        buf: [capacity]T = @splat(0),
        head: usize = 0,
        len: usize = 0,

        /// Append a value in O(1), overwriting the oldest element once full.
        pub fn push(self: *Self, v: T) void {
            if (capacity == 0) return;
            self.buf[self.head] = v;
            self.head = (self.head + 1) % capacity;
            if (self.len < capacity) {
                self.len += 1;
            }
        }

        /// Return the element at `idx` in oldest-first order (`0` is oldest, `len - 1` is newest).
        pub fn get(self: *const Self, idx: usize) T {
            std.debug.assert(idx < self.len);
            const start = (self.head + capacity - self.len) % capacity;
            return self.buf[(start + idx) % capacity];
        }

        /// Return the most recently pushed element, or `null` if empty.
        pub fn last(self: *const Self) ?T {
            if (self.len == 0 or capacity == 0) return null;
            return self.buf[(self.head + capacity - 1) % capacity];
        }

        /// Return the minimum finite element currently stored, or `null` if none.
        pub fn min(self: *const Self) ?T {
            if (self.len == 0) return null;
            var found = false;
            var best: T = 0;
            for (0..self.len) |i| {
                const v = self.get(i);
                if (!isFiniteValue(T, v)) continue;
                if (!found or v < best) {
                    best = v;
                    found = true;
                }
            }
            return if (found) best else null;
        }

        /// Return the maximum finite element currently stored, or `null` if none.
        pub fn max(self: *const Self) ?T {
            if (self.len == 0) return null;
            var found = false;
            var best: T = 0;
            for (0..self.len) |i| {
                const v = self.get(i);
                if (!isFiniteValue(T, v)) continue;
                if (!found or v > best) {
                    best = v;
                    found = true;
                }
            }
            return if (found) best else null;
        }

        /// Reset the buffer to empty without reallocating.
        pub fn clear(self: *Self) void {
            self.head = 0;
            self.len = 0;
        }

        /// Borrow this ring buffer as a `Series` reading oldest-first with implicit x = 0..len-1.
        pub fn series(self: *const Self, name: []const u8) Series {
            const Accessor = struct {
                fn xAtFn(_: *const anyopaque, idx: usize) f64 {
                    return @floatFromInt(idx);
                }
                fn yAtFn(ctx: *const anyopaque, idx: usize) f64 {
                    const ring: *const Self = @ptrCast(@alignCast(ctx));
                    return toF64(ring.get(idx));
                }
            };
            return .{
                .name = name,
                .len = self.len,
                .source = .{ .custom = .{
                    .ctx = @ptrCast(self),
                    .xAt = &Accessor.xAtFn,
                    .yAt = &Accessor.yAtFn,
                } },
                .sorted_x = true,
            };
        }
    };
}

/// Visually lossless M4 decimation (Jugel et al., VLDB 2014).
///
/// For each pixel column covering `[x_min, x_max]` across `pixel_cols` columns, retains
/// up to 4 distinct points: `first`, `last`, `min(y)`, and `max(y)` in chronological
/// (`index`) order. Non-finite `(x, y)` points (NaN/inf) are skipped.
///
/// Caller owns the returned slice and must free it with `allocator.free`.
pub fn decimateM4(
    series: Series,
    x_min: f64,
    x_max: f64,
    pixel_cols: usize,
    allocator: std.mem.Allocator,
) ![]Point {
    if (series.len == 0 or pixel_cols == 0 or
        !std.math.isFinite(x_min) or !std.math.isFinite(x_max) or
        x_max <= x_min)
    {
        return allocator.alloc(Point, 0);
    }

    const span = x_max - x_min;
    const cols_f: f64 = @floatFromInt(pixel_cols);

    if (series.sorted_x) {
        return decimateM4Sorted(series, x_min, x_max, span, pixel_cols, cols_f, allocator);
    }
    return decimateM4Unsorted(series, x_min, x_max, span, pixel_cols, cols_f, allocator);
}

const ColBucket = struct {
    occupied: bool = false,
    first: Point = undefined,
    last: Point = undefined,
    min: Point = undefined,
    max: Point = undefined,

    fn update(self: *ColBucket, pt: Point) void {
        if (!self.occupied) {
            self.occupied = true;
            self.first = pt;
            self.last = pt;
            self.min = pt;
            self.max = pt;
            return;
        }
        if (pt.index < self.first.index) self.first = pt;
        if (pt.index > self.last.index) self.last = pt;
        if (pt.y < self.min.y or (pt.y == self.min.y and pt.index < self.min.index)) {
            self.min = pt;
        }
        if (pt.y > self.max.y or (pt.y == self.max.y and pt.index < self.max.index)) {
            self.max = pt;
        }
    }

    fn emitOrdered(self: *const ColBucket, out: *std.ArrayListUnmanaged(Point), allocator: std.mem.Allocator) !void {
        if (!self.occupied) return;

        // Collect the 4 candidates and sort by `index` (chronological), deduplicating by `index`.
        var pts = [4]Point{ self.first, self.min, self.max, self.last };
        // 4-element insertion sort by index.
        var i: usize = 1;
        while (i < 4) : (i += 1) {
            const key = pts[i];
            var j = i;
            while (j > 0 and pts[j - 1].index > key.index) : (j -= 1) {
                pts[j] = pts[j - 1];
            }
            pts[j] = key;
        }

        var prev_idx: ?usize = null;
        for (pts) |pt| {
            if (prev_idx) |prev| {
                if (pt.index == prev) continue;
            }
            try out.append(allocator, pt);
            prev_idx = pt.index;
        }
    }
};

fn computeColumn(x: f64, x_min: f64, span: f64, pixel_cols: usize, cols_f: f64) usize {
    const t = (x - x_min) / span;
    if (t <= 0.0) return 0;
    if (t >= 1.0) return pixel_cols - 1;
    const raw: usize = @intFromFloat(@floor(t * cols_f));
    return @min(raw, pixel_cols - 1);
}

fn findStartIndexSorted(series: Series, x_min: f64) usize {
    var lo: usize = 0;
    var hi: usize = series.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        const x = series.xAt(mid);
        if (!std.math.isFinite(x)) {
            // Non-finite x breaks binary search ordering invariant; fall back to linear start.
            return 0;
        }
        if (x < x_min) {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }
    return lo;
}

fn decimateM4Sorted(
    series: Series,
    x_min: f64,
    x_max: f64,
    span: f64,
    pixel_cols: usize,
    cols_f: f64,
    allocator: std.mem.Allocator,
) ![]Point {
    var out: std.ArrayListUnmanaged(Point) = .empty;
    errdefer out.deinit(allocator);

    const start_idx = findStartIndexSorted(series, x_min);

    var cur_col: ?usize = null;
    var bucket: ColBucket = .{};

    var i = start_idx;
    while (i < series.len) : (i += 1) {
        const x = series.xAt(i);
        if (!std.math.isFinite(x)) continue;
        if (x < x_min) continue;
        if (x > x_max) break;

        const y = series.yAt(i);
        if (!std.math.isFinite(y)) continue;

        const col = computeColumn(x, x_min, span, pixel_cols, cols_f);
        const pt: Point = .{ .x = x, .y = y, .index = i };

        if (cur_col) |cc| {
            if (col != cc) {
                try bucket.emitOrdered(&out, allocator);
                bucket = .{};
                cur_col = col;
            }
        } else {
            cur_col = col;
        }
        bucket.update(pt);
    }

    if (bucket.occupied) {
        try bucket.emitOrdered(&out, allocator);
    }

    return out.toOwnedSlice(allocator);
}

fn decimateM4Unsorted(
    series: Series,
    x_min: f64,
    x_max: f64,
    span: f64,
    pixel_cols: usize,
    cols_f: f64,
    allocator: std.mem.Allocator,
) ![]Point {
    const buckets = try allocator.alloc(ColBucket, pixel_cols);
    defer allocator.free(buckets);
    @memset(buckets, .{});

    for (0..series.len) |i| {
        const x = series.xAt(i);
        if (!std.math.isFinite(x)) continue;
        if (x < x_min or x > x_max) continue;

        const y = series.yAt(i);
        if (!std.math.isFinite(y)) continue;

        const col = computeColumn(x, x_min, span, pixel_cols, cols_f);
        buckets[col].update(.{ .x = x, .y = y, .index = i });
    }

    var out: std.ArrayListUnmanaged(Point) = .empty;
    errdefer out.deinit(allocator);

    for (buckets) |*b| {
        if (b.occupied) {
            try b.emitOrdered(&out, allocator);
        }
    }

    // Preserve chronological order across all emitted points.
    std.mem.sort(Point, out.items, {}, struct {
        fn lessThan(_: void, a: Point, b: Point) bool {
            return a.index < b.index;
        }
    }.lessThan);

    // Deduplicate in case any index appeared twice (defensive).
    if (out.items.len > 1) {
        var write: usize = 1;
        for (out.items[1..]) |pt| {
            if (pt.index != out.items[write - 1].index) {
                out.items[write] = pt;
                write += 1;
            }
        }
        out.items.len = write;
    }

    return out.toOwnedSlice(allocator);
}

fn toF64(v: anytype) f64 {
    return switch (@typeInfo(@TypeOf(v))) {
        .float, .comptime_float => @floatCast(v),
        .int, .comptime_int => @floatFromInt(v),
        else => @compileError("expected numeric type convertible to f64"),
    };
}

fn isFiniteValue(comptime T: type, v: T) bool {
    return switch (@typeInfo(T)) {
        .float => std.math.isFinite(v),
        .int => true,
        else => @compileError("Ring element type must be numeric"),
    };
}

fn toConstSlice(items: anytype) []const SliceChild(@TypeOf(items)) {
    const T = @TypeOf(items);
    const info = @typeInfo(T);
    if (info != .pointer) @compileError("Series.fields expects a slice or pointer-to-array");
    return switch (info.pointer.size) {
        .slice => items,
        .one => switch (@typeInfo(info.pointer.child)) {
            .array => items[0..],
            else => @compileError("Series.fields expects a slice or pointer-to-array"),
        },
        else => @compileError("Series.fields expects a slice or pointer-to-array"),
    };
}

fn SliceChild(comptime T: type) type {
    const info = @typeInfo(T);
    if (info != .pointer) @compileError("Series.fields expects a slice or pointer-to-array");
    return switch (info.pointer.size) {
        .slice => info.pointer.child,
        .one => switch (@typeInfo(info.pointer.child)) {
            .array => |arr| arr.child,
            else => @compileError("Series.fields expects a slice or pointer-to-array"),
        },
        else => @compileError("Series.fields expects a slice or pointer-to-array"),
    };
}

// ============================================================================
// Tests
// ============================================================================

test "Series.values and Series.valuesF32" {
    const ys64 = [_]f64{ 10.0, 20.5, -5.0 };
    const s64 = Series.values("cpu", &ys64);
    try std.testing.expectEqualStrings("cpu", s64.name);
    try std.testing.expectEqual(@as(usize, 3), s64.len);
    try std.testing.expectEqual(@as(f64, 0.0), s64.xAt(0));
    try std.testing.expectEqual(@as(f64, 2.0), s64.xAt(2));
    try std.testing.expectEqual(@as(f64, 20.5), s64.yAt(1));
    try std.testing.expectEqual([2]f64{ 0.0, 2.0 }, s64.xExtent().?);
    try std.testing.expectEqual([2]f64{ -5.0, 20.5 }, s64.yExtent().?);

    const ys32 = [_]f32{ 1.5, 4.25, -2.0 };
    const s32 = Series.valuesF32("mem", &ys32);
    try std.testing.expectEqual(@as(usize, 3), s32.len);
    try std.testing.expectApproxEqAbs(@as(f64, 4.25), s32.yAt(1), 1e-6);
    try std.testing.expectEqual([2]f64{ -2.0, 4.25 }, s32.yExtent().?);
}

test "Series.xy handles mismatched lengths and non-finite extents" {
    const xs = [_]f64{ 1.0, std.math.nan(f64), 5.0, 10.0 };
    const ys = [_]f64{ std.math.inf(f64), 2.0, -3.5 };
    const s = Series.xy("pair", &xs, &ys);
    try std.testing.expectEqual(@as(usize, 3), s.len);
    try std.testing.expectEqual([2]f64{ 1.0, 5.0 }, s.xExtent().?);
    try std.testing.expectEqual([2]f64{ -3.5, 2.0 }, s.yExtent().?);

    const all_nan = [_]f64{ std.math.nan(f64), -std.math.inf(f64) };
    const s_nan = Series.values("bad", &all_nan);
    try std.testing.expect(s_nan.yExtent() == null);
    try std.testing.expectEqual([2]f64{ 0.0, 1.0 }, s_nan.xExtent().?);

    const empty = Series.values("empty", &.{});
    try std.testing.expect(empty.xExtent() == null);
    try std.testing.expect(empty.yExtent() == null);
}

test "Series.fields is value-safe across function return" {
    const Sample = struct {
        ts: i64,
        val: f32,
    };
    const Helper = struct {
        fn makeSeries(items: []const Sample) Series {
            // Returning Series by value must not dangle on the `items` parameter stack slot.
            return Series.fields("samples", items, "ts", "val");
        }
    };

    const data = [_]Sample{
        .{ .ts = 100, .val = 1.5 },
        .{ .ts = 200, .val = 3.25 },
        .{ .ts = 300, .val = -0.5 },
    };
    const s = Helper.makeSeries(&data);
    try std.testing.expectEqual(@as(usize, 3), s.len);
    try std.testing.expectEqual(@as(f64, 100.0), s.xAt(0));
    try std.testing.expectEqual(@as(f64, 300.0), s.xAt(2));
    try std.testing.expectApproxEqAbs(@as(f64, 3.25), s.yAt(1), 1e-6);
    try std.testing.expectEqual([2]f64{ 100.0, 300.0 }, s.xExtent().?);
    try std.testing.expectEqual([2]f64{ -0.5, 3.25 }, s.yExtent().?);

    const empty_samples: []const Sample = &.{};
    const s_empty = Series.fields("empty", empty_samples, "ts", "val");
    try std.testing.expectEqual(@as(usize, 0), s_empty.len);
    try std.testing.expect(s_empty.yExtent() == null);
}

test "Ring push, wraparound, oldest-first get, min/max, clear, series" {
    var ring: Ring(f32, 4) = .{};
    try std.testing.expectEqual(@as(usize, 0), ring.len);
    try std.testing.expect(ring.last() == null);
    try std.testing.expect(ring.min() == null);
    try std.testing.expect(ring.max() == null);

    ring.push(10.0);
    ring.push(20.0);
    try std.testing.expectEqual(@as(usize, 2), ring.len);
    try std.testing.expectEqual(@as(f32, 10.0), ring.get(0));
    try std.testing.expectEqual(@as(f32, 20.0), ring.get(1));
    try std.testing.expectEqual(@as(f32, 20.0), ring.last().?);
    try std.testing.expectEqual(@as(f32, 10.0), ring.min().?);
    try std.testing.expectEqual(@as(f32, 20.0), ring.max().?);

    // Fill and wrap around twice
    ring.push(5.0);
    ring.push(30.0);
    ring.push(15.0); // overwrites 10.0 -> [20, 5, 30, 15]
    ring.push(25.0); // overwrites 20.0 -> [5, 30, 15, 25]

    try std.testing.expectEqual(@as(usize, 4), ring.len);
    try std.testing.expectEqual(@as(f32, 5.0), ring.get(0));
    try std.testing.expectEqual(@as(f32, 30.0), ring.get(1));
    try std.testing.expectEqual(@as(f32, 15.0), ring.get(2));
    try std.testing.expectEqual(@as(f32, 25.0), ring.get(3));
    try std.testing.expectEqual(@as(f32, 25.0), ring.last().?);
    try std.testing.expectEqual(@as(f32, 5.0), ring.min().?);
    try std.testing.expectEqual(@as(f32, 30.0), ring.max().?);

    const s = ring.series("live");
    try std.testing.expectEqual(@as(usize, 4), s.len);
    try std.testing.expectEqual(@as(f64, 0.0), s.xAt(0));
    try std.testing.expectEqual(@as(f64, 5.0), s.yAt(0));
    try std.testing.expectEqual(@as(f64, 25.0), s.yAt(3));
    try std.testing.expectEqual([2]f64{ 5.0, 30.0 }, s.yExtent().?);

    ring.clear();
    try std.testing.expectEqual(@as(usize, 0), ring.len);
    try std.testing.expect(ring.last() == null);
    try std.testing.expect(ring.min() == null);
    try std.testing.expect(ring.max() == null);
}

test "Bar and Group structs" {
    const bars = [_]Bar{
        .{ .label = "Zig", .value = 95.0, .color = StyleColor.fromRgb(0xF7, 0xA4, 0x1D) },
        .{ .label = "Rust", .value = 80.0 },
    };
    const grp: Group = .{ .label = "2026", .bars = &bars };
    try std.testing.expectEqual(@as(usize, 2), grp.bars.len);
    try std.testing.expect(grp.bars[1].color == null);
}

test "decimateM4 edge cases and NaN/inf skipping" {
    const alloc = std.testing.allocator;

    const empty = Series.values("empty", &.{});
    const r0 = try decimateM4(empty, 0.0, 10.0, 10, alloc);
    defer alloc.free(r0);
    try std.testing.expectEqual(@as(usize, 0), r0.len);

    const ys = [_]f64{ 1.0, std.math.nan(f64), std.math.inf(f64), 5.0, -2.0, 3.0 };
    const s = Series.values("gaps", &ys);

    const r_zero_cols = try decimateM4(s, 0.0, 5.0, 0, alloc);
    defer alloc.free(r_zero_cols);
    try std.testing.expectEqual(@as(usize, 0), r_zero_cols.len);

    const r_inv = try decimateM4(s, 5.0, 0.0, 10, alloc);
    defer alloc.free(r_inv);
    try std.testing.expectEqual(@as(usize, 0), r_inv.len);

    const pts = try decimateM4(s, 0.0, 5.0, 2, alloc);
    defer alloc.free(pts);
    for (pts) |pt| {
        try std.testing.expect(std.math.isFinite(pt.x));
        try std.testing.expect(std.math.isFinite(pt.y));
    }
    try std.testing.expectEqual(@as(usize, 4), pts.len);
    try std.testing.expectEqual(@as(usize, 0), pts[0].index);
    try std.testing.expectEqual(@as(usize, 3), pts[1].index);
    try std.testing.expectEqual(@as(usize, 4), pts[2].index);
    try std.testing.expectEqual(@as(usize, 5), pts[3].index);
}

test "decimateM4 property: preserves global min/max, first/last, and chronological order" {
    const alloc = std.testing.allocator;
    var prng = std.Random.DefaultPrng.init(0xC0FFEE_1234);
    const rand = prng.random();

    const n: usize = 2000;
    var ys: [n]f64 = undefined;
    var global_min: f64 = std.math.inf(f64);
    var global_max: f64 = -std.math.inf(f64);
    for (0..n) |i| {
        const v = (rand.float(f64) - 0.5) * 1000.0;
        ys[i] = v;
        if (v < global_min) global_min = v;
        if (v > global_max) global_max = v;
    }
    // Inject sharp spikes
    ys[777] = 99999.0;
    ys[1337] = -88888.0;
    global_max = 99999.0;
    global_min = -88888.0;

    const s = Series.values("rand", &ys);
    const cols: usize = 64;
    const pts = try decimateM4(s, 0.0, @floatFromInt(n - 1), cols, alloc);
    defer alloc.free(pts);

    try std.testing.expect(pts.len > 0);
    try std.testing.expect(pts.len <= cols * 4);

    // First and last preserved
    try std.testing.expectEqual(@as(usize, 0), pts[0].index);
    try std.testing.expectEqual(n - 1, pts[pts.len - 1].index);

    // Strictly chronological and preserves global min/max
    var out_min: f64 = std.math.inf(f64);
    var out_max: f64 = -std.math.inf(f64);
    for (pts, 0..) |pt, k| {
        if (k > 0) {
            try std.testing.expect(pt.index > pts[k - 1].index);
        }
        if (pt.y < out_min) out_min = pt.y;
        if (pt.y > out_max) out_max = pt.y;
    }
    try std.testing.expectEqual(global_min, out_min);
    try std.testing.expectEqual(global_max, out_max);
}

test "decimateM4 unsorted series preserves chronological order and extrema" {
    const alloc = std.testing.allocator;
    const xs = [_]f64{ 9.0, 1.0, 5.0, 2.0, 8.0, 3.0, 4.0, 6.0 };
    const ys = [_]f64{ 10.0, -50.0, 20.0, 100.0, 5.0, 3.0, 4.0, 6.0 };
    var s = Series.xy("unsorted", &xs, &ys);
    s.sorted_x = false;

    const pts = try decimateM4(s, 0.0, 10.0, 2, alloc);
    defer alloc.free(pts);

    try std.testing.expect(pts.len > 0);
    var found_min = false;
    var found_max = false;
    for (pts, 0..) |pt, k| {
        if (k > 0) try std.testing.expect(pt.index > pts[k - 1].index);
        if (pt.y == -50.0) found_min = true;
        if (pt.y == 100.0) found_max = true;
    }
    try std.testing.expect(found_min);
    try std.testing.expect(found_max);
}

test "Ring handles NaN/inf floats and integer element types" {
    var rf: Ring(f64, 3) = .{};
    rf.push(std.math.nan(f64));
    rf.push(std.math.inf(f64));
    try std.testing.expect(rf.min() == null);
    try std.testing.expect(rf.max() == null);
    rf.push(4.5);
    try std.testing.expectEqual(@as(f64, 4.5), rf.min().?);
    try std.testing.expectEqual(@as(f64, 4.5), rf.max().?);

    var ri: Ring(i32, 3) = .{};
    ri.push(-10);
    ri.push(20);
    ri.push(5);
    ri.push(-3); // overwrites -10 -> [20, 5, -3]
    try std.testing.expectEqual(@as(i32, -3), ri.min().?);
    try std.testing.expectEqual(@as(i32, 20), ri.max().?);
    try std.testing.expectEqual(@as(i32, 20), ri.get(0));
    try std.testing.expectEqual(@as(i32, -3), ri.last().?);
}

test "decimateM4 zoomed window and per-column min/max/first/last invariant" {
    const alloc = std.testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x5EED_CAFE);
    const rand = prng.random();

    const n: usize = 1000;
    var ys: [n]f64 = undefined;
    for (0..n) |i| {
        ys[i] = (rand.float(f64) - 0.5) * 500.0;
    }
    const s = Series.values("window", &ys);

    const x_min: f64 = 200.0;
    const x_max: f64 = 799.0;
    const cols: usize = 30;
    const pts = try decimateM4(s, x_min, x_max, cols, alloc);
    defer alloc.free(pts);

    // Every emitted point lies within [x_min, x_max] and is strictly chronological
    for (pts, 0..) |pt, k| {
        try std.testing.expect(pt.x >= x_min and pt.x <= x_max);
        if (k > 0) try std.testing.expect(pt.index > pts[k - 1].index);
    }

    // Verify per-column min/max/first/last match ground truth
    const span = x_max - x_min;
    const cols_f: f64 = @floatFromInt(cols);
    var ref_buckets: [cols]ColBucket = @splat(.{});
    for (200..800) |i| {
        const x: f64 = @floatFromInt(i);
        const col = computeColumn(x, x_min, span, cols, cols_f);
        ref_buckets[col].update(.{ .x = x, .y = ys[i], .index = i });
    }

    var out_buckets: [cols]ColBucket = @splat(.{});
    for (pts) |pt| {
        const col = computeColumn(pt.x, x_min, span, cols, cols_f);
        out_buckets[col].update(pt);
    }

    for (0..cols) |c| {
        try std.testing.expectEqual(ref_buckets[c].occupied, out_buckets[c].occupied);
        if (ref_buckets[c].occupied) {
            try std.testing.expectEqual(ref_buckets[c].first.index, out_buckets[c].first.index);
            try std.testing.expectEqual(ref_buckets[c].last.index, out_buckets[c].last.index);
            try std.testing.expectEqual(ref_buckets[c].min.y, out_buckets[c].min.y);
            try std.testing.expectEqual(ref_buckets[c].max.y, out_buckets[c].max.y);
        }
    }
}

