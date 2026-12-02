//! Tier-1 cell chart widget: Histogram over raw `[]const f64` samples.
//!
//! Automatically bins raw data via the Freedman–Diaconis rule (with Sturges'
//! formula fallback when IQR == 0 or `n < 4`) or an explicit bin count,
//! supports cumulative distributions, renders vertical eighth-block bars
//! (`▁▂▃▄▅▆▇█`) with optional `gradient.Palette` value ramp and range axis
//! labels (`min` / `mid` / `max`), and handles empty/constant/NaN/Inf data
//! and `0x0..3x3` degenerate sizes cleanly.

const std = @import("std");
const Allocator = std.mem.Allocator;
const layout = @import("../layout.zig");
const render_commands = @import("../render_commands.zig");
const gradient = @import("../gradient.zig");

const LayoutNode = layout.LayoutNode;
const LocalWidgetVTable = layout.LocalWidgetVTable;
const LayoutSize = layout.Size;
const Sizing = layout.Sizing;
const DrawCommand = render_commands.DrawCommand;
const Style = render_commands.Style;
const StyleColor = render_commands.StyleColor;

/// Lower eighth-block glyphs representing 1/8 through 8/8 vertical fill.
const LOWER_BLOCKS = [8][]const u8{
    "▁", "▂", "▃", "▄", "▅", "▆", "▇", "█",
};

pub const Bins = union(enum) {
    auto,
    count: u16,
};

/// Computed histogram binning result. Caller owns `counts` and must free it with `allocator`.
pub const BinResult = struct {
    counts: []u64,
    min_val: f64,
    max_val: f64,
    max_count: u64,
    finite_count: usize,

    pub fn deinit(self: *BinResult, allocator: Allocator) void {
        allocator.free(self.counts);
        self.counts = &.{};
    }
};

/// Distribution histogram widget operating on a borrowed `[]const f64` slice.
pub const Histogram = struct {
    values: []const f64 = &.{},
    bins: Bins = .auto,
    cumulative: bool = false,
    show_axis: bool = true,
    color: StyleColor = .{ .rgb = 0x33FF88 },
    palette: ?gradient.Palette = null,
    axis_style: Style = .{ .dim = true },

    pub const Options = struct {
        values: []const f64 = &.{},
        bins: Bins = .auto,
        cumulative: bool = false,
        show_axis: bool = true,
        color: StyleColor = .{ .rgb = 0x33FF88 },
        palette: ?gradient.Palette = null,
        axis_style: Style = .{ .dim = true },
    };

    pub fn init(opts: Options) Histogram {
        return .{
            .values = opts.values,
            .bins = opts.bins,
            .cumulative = opts.cumulative,
            .show_axis = opts.show_axis,
            .color = opts.color,
            .palette = opts.palette,
            .axis_style = opts.axis_style,
        };
    }

    pub fn localWidget(self: *const Histogram) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
        };
    }

    pub fn node(self: *const Histogram) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn nodeSized(self: *const Histogram, sizing: Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    fn getPreferredWidth(ptr: *anyopaque) u16 {
        const self: *const Histogram = @ptrCast(@alignCast(ptr));
        return switch (self.bins) {
            .auto => 24,
            .count => |c| @max(c, 1),
        };
    }

    fn getPreferredHeight(_: *anyopaque, _: u16) u16 {
        return 8;
    }

    fn quantileSorted(sorted: []const f64, q: f64) f64 {
        if (sorted.len == 0) return 0.0;
        if (sorted.len == 1) return sorted[0];
        const pos = q * @as(f64, @floatFromInt(sorted.len - 1));
        const lo: usize = @intFromFloat(@floor(pos));
        const hi: usize = @min(lo + 1, sorted.len - 1);
        const frac = pos - @as(f64, @floatFromInt(lo));
        return sorted[lo] + (sorted[hi] - sorted[lo]) * frac;
    }

    /// Compute bin counts using Freedman–Diaconis (with Sturges fallback) or explicit `.count`.
    /// Non-finite values (NaN / ±Inf) are ignored. Returns `null` if no finite values exist.
    pub fn computeBins(
        values: []const f64,
        bins_opt: Bins,
        cumulative: bool,
        max_auto_bins: usize,
        allocator: Allocator,
    ) !?BinResult {
        // Collect finite values
        var finite_count: usize = 0;
        for (values) |v| {
            if (std.math.isFinite(v)) finite_count += 1;
        }
        if (finite_count == 0) return null;

        const sorted = try allocator.alloc(f64, finite_count);
        defer allocator.free(sorted);
        var idx: usize = 0;
        for (values) |v| {
            if (std.math.isFinite(v)) {
                sorted[idx] = v;
                idx += 1;
            }
        }
        std.mem.sort(f64, sorted, {}, std.sort.asc(f64));

        const min_val = sorted[0];
        const max_val = sorted[sorted.len - 1];
        const range = max_val - min_val;

        const cap = @max(max_auto_bins, 1);
        var num_bins: usize = switch (bins_opt) {
            .count => |c| @max(@as(usize, c), 1),
            .auto => blk: {
                if (range <= 0.0 or sorted.len <= 1) break :blk 1;
                const n_f: f64 = @floatFromInt(sorted.len);
                const q1 = quantileSorted(sorted, 0.25);
                const q3 = quantileSorted(sorted, 0.75);
                const iqr = q3 - q1;

                var k_f: f64 = 0.0;
                if (sorted.len >= 4 and iqr > 0.0) {
                    // Freedman–Diaconis: h = 2 * IQR / n^(1/3)
                    const h = 2.0 * iqr / std.math.cbrt(n_f);
                    if (h > 0.0 and std.math.isFinite(h)) {
                        k_f = @ceil(range / h);
                    }
                }
                if (k_f < 1.0 or !std.math.isFinite(k_f)) {
                    // Sturges fallback: k = ceil(log2(n) + 1)
                    k_f = @ceil(@log2(n_f) + 1.0);
                }
                const k_clamped = std.math.clamp(k_f, 1.0, @as(f64, @floatFromInt(cap)));
                break :blk @max(@as(usize, @intFromFloat(k_clamped)), 1);
            },
        };

        if (range <= 0.0) {
            // Constant data: collapse into 1 bin if auto, or put all count in bin 0 if explicit.
            if (bins_opt == .auto) num_bins = 1;
        }

        const counts = try allocator.alloc(u64, num_bins);
        errdefer allocator.free(counts);
        @memset(counts, 0);

        if (range <= 0.0) {
            counts[0] = @intCast(finite_count);
        } else {
            const nb_f: f64 = @floatFromInt(num_bins);
            for (sorted) |v| {
                const norm = (v - min_val) / range;
                const raw = @floor(norm * nb_f);
                const bin_idx: usize = if (raw < 0.0)
                    0
                else
                    @min(@as(usize, @intFromFloat(raw)), num_bins - 1);
                counts[bin_idx] += 1;
            }
        }

        if (cumulative) {
            var running: u64 = 0;
            for (counts) |*c| {
                running += c.*;
                c.* = running;
            }
        }

        var max_count: u64 = 0;
        for (counts) |c| {
            if (c > max_count) max_count = c;
        }

        return .{
            .counts = counts,
            .min_val = min_val,
            .max_val = max_val,
            .max_count = max_count,
            .finite_count = finite_count,
        };
    }

    fn colorFor(self: *const Histogram, t: f64) StyleColor {
        if (self.palette) |pal| {
            const tf: f32 = @floatCast(std.math.clamp(t, 0.0, 1.0));
            return pal.gradient().sample(tf).toStyleColor();
        }
        return self.color;
    }

    fn formatAxisValue(allocator: Allocator, v: f64) ![]u8 {
        if (!std.math.isFinite(v)) return allocator.dupe(u8, "-");
        const abs_v = @abs(v);
        if (abs_v >= 1_000_000.0) {
            return std.fmt.allocPrint(allocator, "{d:.1}M", .{v / 1_000_000.0});
        }
        if (abs_v >= 10_000.0) {
            return std.fmt.allocPrint(allocator, "{d:.1}k", .{v / 1_000.0});
        }
        const rounded = @round(v);
        if (@abs(v - rounded) < 1e-6 and abs_v < 1e12) {
            const iv: i64 = @intFromFloat(rounded);
            return std.fmt.allocPrint(allocator, "{d}", .{iv});
        }
        return std.fmt.allocPrint(allocator, "{d:.1}", .{v});
    }

    fn repeatGlyph(allocator: Allocator, glyph: []const u8, count: usize) ![]u8 {
        const buf = try allocator.alloc(u8, glyph.len * count);
        var idx: usize = 0;
        for (0..count) |_| {
            @memcpy(buf[idx .. idx + glyph.len], glyph);
            idx += glyph.len;
        }
        return buf;
    }

    fn emitStyledText(
        commands: *std.ArrayListUnmanaged(DrawCommand),
        allocator: Allocator,
        x: u16,
        y: u16,
        text: []const u8,
        style: Style,
    ) !void {
        if (text.len == 0) return;
        try commands.append(allocator, .{ .move_cursor = .{ .x = x, .y = y } });
        const has_style = !style.isEmpty();
        if (has_style) try commands.append(allocator, .{ .set_style = style });
        try commands.append(allocator, .{ .draw_text = .{ .text = text } });
        if (has_style) try commands.append(allocator, .reset_attributes);
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const self: *const Histogram = @ptrCast(@alignCast(ptr));
        var commands: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer commands.deinit(allocator);

        if (size.w == 0 or size.h == 0 or self.values.len == 0) {
            return commands.toOwnedSlice(allocator);
        }

        const w: usize = size.w;
        const h: usize = size.h;
        const max_auto = @min(w, 64);

        var bin_res = (try computeBins(self.values, self.bins, self.cumulative, max_auto, allocator)) orelse {
            return commands.toOwnedSlice(allocator);
        };
        defer bin_res.deinit(allocator);

        const has_axis = self.show_axis and h >= 2 and w >= 3;
        const chart_h: usize = if (has_axis) h - 1 else h;
        const total_eighths: usize = chart_h * 8;

        // Map bins onto columns [0..w). If there are more bins than columns, merge adjacent bins.
        const col_counts = try allocator.alloc(u64, w);
        defer allocator.free(col_counts);
        @memset(col_counts, 0);

        const num_bins = bin_res.counts.len;
        var max_col_count: u64 = 0;

        if (num_bins <= w) {
            for (0..num_bins) |b| {
                const x0 = (b * w) / num_bins;
                const x1 = @max(x0 + 1, ((b + 1) * w) / num_bins);
                const c = bin_res.counts[b];
                if (c > max_col_count) max_col_count = c;
                for (x0..@min(x1, w)) |col| {
                    col_counts[col] = c;
                }
            }
        } else {
            // Merge bins into w columns (take max for cumulative or sum for frequency)
            for (0..w) |col| {
                const b0 = (col * num_bins) / w;
                const b1 = @max(b0 + 1, ((col + 1) * num_bins) / w);
                var agg: u64 = 0;
                for (b0..@min(b1, num_bins)) |b| {
                    if (self.cumulative) {
                        if (bin_res.counts[b] > agg) agg = bin_res.counts[b];
                    } else {
                        agg += bin_res.counts[b];
                    }
                }
                col_counts[col] = agg;
                if (agg > max_col_count) max_col_count = agg;
            }
        }

        // Render vertical eighth-block bars across [0..chart_h)
        if (max_col_count > 0) {
            const max_c_f: f64 = @floatFromInt(max_col_count);
            const total_e_f: f64 = @floatFromInt(total_eighths);

            for (0..chart_h) |row| {
                const row_from_bottom = chart_h - 1 - row;
                const row_base = row_from_bottom * 8;

                var col: usize = 0;
                while (col < w) {
                    const c = col_counts[col];
                    if (c == 0) {
                        col += 1;
                        continue;
                    }
                    const ratio = @as(f64, @floatFromInt(c)) / max_c_f;
                    const filled: usize = @min(
                        @as(usize, @intFromFloat(@round(ratio * total_e_f))),
                        total_eighths,
                    );
                    if (filled <= row_base) {
                        col += 1;
                        continue;
                    }

                    const rem = @min(filled - row_base, 8);
                    const glyph = LOWER_BLOCKS[rem - 1];
                    const fg = self.colorFor(ratio);

                    // Group contiguous columns with identical count (same glyph & color)
                    var run_end = col + 1;
                    while (run_end < w and col_counts[run_end] == c) : (run_end += 1) {}
                    const run_len = run_end - col;

                    const text = if (run_len == 1)
                        glyph
                    else
                        try repeatGlyph(allocator, glyph, run_len);

                    try emitStyledText(
                        &commands,
                        allocator,
                        @intCast(col),
                        @intCast(row),
                        text,
                        .{ .fg = fg },
                    );
                    col = run_end;
                }
            }
        }

        // Render optional bottom range axis labels: min (left), mid (center), max (right)
        if (has_axis) {
            const axis_y: u16 = @intCast(h - 1);
            const min_str = try formatAxisValue(allocator, bin_res.min_val);
            const max_str = try formatAxisValue(allocator, bin_res.max_val);

            const min_shown = min_str[0..@min(min_str.len, w)];
            try emitStyledText(&commands, allocator, 0, axis_y, min_shown, self.axis_style);

            const min_end = min_shown.len;
            var max_start: usize = w;
            if (max_str.len + 1 + min_end <= w) {
                max_start = w - max_str.len;
                try emitStyledText(&commands, allocator, @intCast(max_start), axis_y, max_str, self.axis_style);
            }

            // Mid label only if range > 0 and it fits cleanly between min and max with 1-col padding
            if (bin_res.max_val > bin_res.min_val and max_start < w) {
                const mid_val = (bin_res.min_val + bin_res.max_val) * 0.5;
                const mid_str = try formatAxisValue(allocator, mid_val);
                if (w >= mid_str.len) {
                    const mid_x = (w - mid_str.len) / 2;
                    if (mid_x >= min_end + 1 and mid_x + mid_str.len + 1 <= max_start) {
                        try emitStyledText(&commands, allocator, @intCast(mid_x), axis_y, mid_str, self.axis_style);
                    }
                }
            }
        }

        return commands.toOwnedSlice(allocator);
    }
};

// ─────────────────────────────────────────────────────────────
// Unit Tests
// ─────────────────────────────────────────────────────────────

test "Histogram computeBins: Freedman-Diaconis, Sturges, explicit count, cumulative, constant, NaN" {
    const alloc = std.testing.allocator;

    // Empty and all-NaN
    try std.testing.expectEqual(@as(?BinResult, null), try Histogram.computeBins(&.{}, .auto, false, 64, alloc));
    const only_bad = [_]f64{ std.math.nan(f64), std.math.inf(f64), -std.math.inf(f64) };
    try std.testing.expectEqual(@as(?BinResult, null), try Histogram.computeBins(&only_bad, .auto, false, 64, alloc));

    // Constant values -> 1 bin containing all finite samples
    const constant = [_]f64{ 7.0, 7.0, 7.0, std.math.nan(f64), 7.0 };
    var const_res = (try Histogram.computeBins(&constant, .auto, false, 64, alloc)).?;
    defer const_res.deinit(alloc);
    try std.testing.expectEqual(@as(usize, 1), const_res.counts.len);
    try std.testing.expectEqual(@as(u64, 4), const_res.counts[0]);
    try std.testing.expectEqual(@as(f64, 7.0), const_res.min_val);
    try std.testing.expectEqual(@as(f64, 7.0), const_res.max_val);

    // Explicit bin count + cumulative
    const sample = [_]f64{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10 };
    var exp_res = (try Histogram.computeBins(&sample, .{ .count = 5 }, false, 64, alloc)).?;
    defer exp_res.deinit(alloc);
    try std.testing.expectEqual(@as(usize, 5), exp_res.counts.len);
    var total: u64 = 0;
    for (exp_res.counts) |c| total += c;
    try std.testing.expectEqual(@as(u64, 11), total);

    var cum_res = (try Histogram.computeBins(&sample, .{ .count = 5 }, true, 64, alloc)).?;
    defer cum_res.deinit(alloc);
    try std.testing.expectEqual(@as(u64, 11), cum_res.counts[cum_res.counts.len - 1]);
    for (1..cum_res.counts.len) |i| {
        try std.testing.expect(cum_res.counts[i] >= cum_res.counts[i - 1]);
    }

    // Auto (Freedman-Diaconis) on spread data
    var auto_res = (try Histogram.computeBins(&sample, .auto, false, 64, alloc)).?;
    defer auto_res.deinit(alloc);
    try std.testing.expect(auto_res.counts.len >= 2);
}

test "Histogram degenerate sizes 0x0..3x3, empty, constant, and NaN rendering" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const empty = Histogram.init(.{ .values = &.{} });
    const empty_cmds = try empty.localWidget().view(.{ .w = 20, .h = 6 }, alloc);
    try std.testing.expectEqual(@as(usize, 0), empty_cmds.len);

    const mixed = [_]f64{ 1.0, 2.0, std.math.nan(f64), 3.0, std.math.inf(f64), 2.5, 4.0, 10.0 };
    const hist = Histogram.init(.{
        .values = &mixed,
        .bins = .auto,
        .palette = .plasma,
        .show_axis = true,
    });

    const sizes = [_]LayoutSize{
        .{ .w = 0, .h = 0 },
        .{ .w = 0, .h = 5 },
        .{ .w = 5, .h = 0 },
        .{ .w = 1, .h = 1 },
        .{ .w = 2, .h = 2 },
        .{ .w = 3, .h = 3 },
        .{ .w = 30, .h = 8 },
    };

    for (sizes) |sz| {
        const cmds = try hist.localWidget().view(sz, alloc);
        if (sz.w == 0 or sz.h == 0) {
            try std.testing.expectEqual(@as(usize, 0), cmds.len);
        } else {
            for (cmds) |cmd| {
                if (cmd == .move_cursor) {
                    try std.testing.expect(cmd.move_cursor.x < sz.w);
                    try std.testing.expect(cmd.move_cursor.y < sz.h);
                }
            }
        }
    }

    // More bins than columns (e.g. 20 bins in width 5) must not panic or overflow
    const dense = Histogram.init(.{ .values = &mixed, .bins = .{ .count = 20 } });
    const dense_cmds = try dense.localWidget().view(.{ .w = 5, .h = 4 }, alloc);
    try std.testing.expect(dense_cmds.len > 0);
}

test "Histogram renders axis labels (min/mid/max), palette colors, and nodeSized" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const vals = [_]f64{ 0, 10, 20, 20, 30, 40, 50, 50, 50, 60, 80, 100 };
    const hist = Histogram.init(.{
        .values = &vals,
        .bins = .{ .count = 5 },
        .show_axis = true,
        .palette = .phosphor,
    });

    const cmds = try hist.localWidget().view(.{ .w = 30, .h = 6 }, alloc);

    var saw_min = false;
    var saw_mid = false;
    var saw_max = false;
    var saw_block = false;
    var saw_rgb = false;

    for (cmds) |cmd| {
        switch (cmd) {
            .draw_text => |dt| {
                if (std.mem.eql(u8, dt.text, "0")) saw_min = true;
                if (std.mem.eql(u8, dt.text, "50")) saw_mid = true;
                if (std.mem.eql(u8, dt.text, "100")) saw_max = true;
                if (std.mem.indexOf(u8, dt.text, "█") != null) saw_block = true;
            },
            .set_style => |st| {
                if (st.fg) |fg| {
                    if (fg == .rgb) saw_rgb = true;
                }
            },
            else => {},
        }
    }

    try std.testing.expect(saw_min);
    try std.testing.expect(saw_mid);
    try std.testing.expect(saw_max);
    try std.testing.expect(saw_block);
    try std.testing.expect(saw_rgb);

    const n = hist.node();
    try std.testing.expect(n.content == .local_widget);
    const ns = hist.nodeSized(.{ .w = .{ .fixed = 30 }, .h = .{ .fixed = 6 } });
    try std.testing.expectEqual(@as(u16, 30), ns.sizing.w.fixed);
    try std.testing.expectEqual(@as(u16, 6), ns.sizing.h.fixed);
}
