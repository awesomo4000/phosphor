//! Tier-1 cell chart widget: Statistical Box-and-Whisker Plot (`BoxPlot`).
//!
//! Computes quartiles (Q1, median, Q3) via linear interpolation, Tukey 1.5×IQR
//! fences with whiskers clamped to actual in-fence data points, and outlier
//! detection. Renders crisp minimalist transparent-background box plots in
//! `.horizontal` (`├────██┃██────┤`, `●`) or `.vertical` (`┬`, `│`, `█`, `─`,
//! `┴`, `●`) orientation with optional title, group labels, and Heckbert-nice
//! value axis (`scale.zig`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const layout = @import("../layout.zig");
const render_commands = @import("../render_commands.zig");
const scale_mod = @import("scale.zig");

const LayoutNode = layout.LayoutNode;
const LocalWidgetVTable = layout.LocalWidgetVTable;
const LayoutSize = layout.Size;
const Sizing = layout.Sizing;
const DrawCommand = render_commands.DrawCommand;
const Style = render_commands.Style;
const StyleColor = render_commands.StyleColor;
const Scale = scale_mod.Scale;

/// Default high-contrast group palette matching Phosphor's chart theme.
const DEFAULT_PALETTE = [_]StyleColor{
    .{ .rgb = 0x33FF88 }, // phosphor green
    .{ .rgb = 0x38BDF8 }, // sky cyan
    .{ .rgb = 0xF59E0B }, // amber
    .{ .rgb = 0xC084FC }, // violet
    .{ .rgb = 0xFB7185 }, // rose
    .{ .rgb = 0x2DD4BF }, // teal
};

/// A single named distribution group for `BoxPlot`.
pub const BoxGroup = struct {
    label: []const u8,
    values: []const f64,
    color: ?StyleColor = null,
};

/// Five-number summary plus Tukey 1.5×IQR whisker endpoints.
pub const BoxStats = struct {
    min: f64,
    q1: f64,
    median: f64,
    q3: f64,
    max: f64,
    whisker_low: f64,
    whisker_high: f64,
    valid_count: usize,

    /// Return true if `v` is a finite outlier outside `[whisker_low, whisker_high]`.
    pub fn isOutlier(self: BoxStats, v: f64) bool {
        return std.math.isFinite(v) and (v < self.whisker_low or v > self.whisker_high);
    }
};

/// BoxPlot layout orientation.
pub const Orientation = enum {
    horizontal,
    vertical,
};

/// Compute `BoxStats` over `values`, ignoring NaN and ±Inf.
///
/// Sorts a temporary copy of finite values, computes Q1/median/Q3 via linear
/// interpolation, computes Tukey fences `[Q1 - 1.5*IQR, Q3 + 1.5*IQR]`, and
/// clamps whisker endpoints to actual in-fence data points.
/// Returns `null` if `values` contains no finite numbers.
pub fn computeStats(allocator: Allocator, values: []const f64) !?BoxStats {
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

    const min_v = sorted[0];
    const max_v = sorted[sorted.len - 1];
    const q1 = quantileSorted(sorted, 0.25);
    const med = quantileSorted(sorted, 0.50);
    const q3 = quantileSorted(sorted, 0.75);
    const iqr = q3 - q1;

    const low_fence = q1 - 1.5 * iqr;
    const high_fence = q3 + 1.5 * iqr;

    // Smallest actual value >= low_fence
    var w_low = q1;
    for (sorted) |v| {
        if (v >= low_fence) {
            w_low = v;
            break;
        }
    }

    // Largest actual value <= high_fence
    var w_high = q3;
    var r: usize = sorted.len;
    while (r > 0) {
        r -= 1;
        if (sorted[r] <= high_fence) {
            w_high = sorted[r];
            break;
        }
    }

    return .{
        .min = min_v,
        .q1 = q1,
        .median = med,
        .q3 = q3,
        .max = max_v,
        .whisker_low = w_low,
        .whisker_high = w_high,
        .valid_count = finite_count,
    };
}

fn quantileSorted(sorted: []const f64, q: f64) f64 {
    if (sorted.len == 0) return 0.0;
    if (sorted.len == 1) return sorted[0];
    const pos = q * @as(f64, @floatFromInt(sorted.len - 1));
    const lo: usize = @intFromFloat(@floor(pos));
    const hi: usize = @min(lo + 1, sorted.len - 1);
    const frac = pos - @as(f64, @floatFromInt(lo));
    return sorted[lo] + frac * (sorted[hi] - sorted[lo]);
}

/// Statistical box-and-whisker plot widget (horizontal or vertical).
pub const BoxPlot = struct {
    groups: []const BoxGroup = &.{},
    title: ?[]const u8 = null,
    orientation: Orientation = .horizontal,
    show_axis: bool = true,
    show_outliers: bool = true,
    show_labels: bool = true,
    min_val: ?f64 = null,
    max_val: ?f64 = null,
    axis_label: ?[]const u8 = null,
    preferred_height: u16 = 10,

    // Optional minimalist styling overrides
    title_style: Style = .{ .bold = true },
    label_style: Style = .{},
    axis_style: Style = .{ .dim = true },
    whisker_style: Style = .{ .dim = true },
    outlier_style: Style = .{ .fg = .{ .rgb = 0xFF6B6B } },
    median_style: Style = .{ .fg = .{ .rgb = 0x0D1117 }, .bold = true },

    pub fn init(opts: BoxPlot) BoxPlot {
        return opts;
    }

    pub fn localWidget(self: *const BoxPlot) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
        };
    }

    pub fn node(self: *const BoxPlot) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn nodeSized(self: *const BoxPlot, sizing: Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    fn getPreferredWidth(ptr: *anyopaque) u16 {
        const self: *const BoxPlot = @ptrCast(@alignCast(ptr));
        if (self.groups.len == 0) return 24;
        return switch (self.orientation) {
            .horizontal => blk: {
                var max_lbl: usize = 0;
                if (self.show_labels) {
                    for (self.groups) |g| {
                        const cols: usize = layout.utf8ColumnCount(g.label);
                        if (cols > max_lbl) max_lbl = cols;
                    }
                }
                const gutter: usize = if (max_lbl > 0) max_lbl + 1 else 0;
                break :blk @intCast(@min(@max(gutter + 24, 12), 65535));
            },
            .vertical => blk: {
                const gutter: usize = if (self.show_axis) 7 else 0;
                const body: usize = self.groups.len * 6;
                break :blk @intCast(@min(@max(gutter + body, 16), 65535));
            },
        };
    }

    fn getPreferredHeight(ptr: *anyopaque, _: u16) u16 {
        const self: *const BoxPlot = @ptrCast(@alignCast(ptr));
        return self.preferred_height;
    }

    fn groupColor(group: BoxGroup, idx: usize) StyleColor {
        return group.color orelse DEFAULT_PALETTE[idx % DEFAULT_PALETTE.len];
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

    fn repeatGlyph(allocator: Allocator, glyph: []const u8, count: usize) ![]u8 {
        const buf = try allocator.alloc(u8, glyph.len * count);
        var off: usize = 0;
        for (0..count) |_| {
            @memcpy(buf[off .. off + glyph.len], glyph);
            off += glyph.len;
        }
        return buf;
    }

    fn resolveDomain(self: *const BoxPlot, stats_list: []const ?BoxStats) ?[2]f64 {
        var found = false;
        var lo: f64 = 0.0;
        var hi: f64 = 0.0;

        for (stats_list) |maybe_s| {
            const s = maybe_s orelse continue;
            const g_lo = if (self.show_outliers) s.min else s.whisker_low;
            const g_hi = if (self.show_outliers) s.max else s.whisker_high;
            if (!found) {
                lo = g_lo;
                hi = g_hi;
                found = true;
            } else {
                if (g_lo < lo) lo = g_lo;
                if (g_hi > hi) hi = g_hi;
            }
        }

        if (!found) return null;

        if (self.min_val) |mv| {
            if (std.math.isFinite(mv)) lo = mv;
        }
        if (self.max_val) |mv| {
            if (std.math.isFinite(mv)) hi = mv;
        }

        if (lo > hi) {
            const tmp = lo;
            lo = hi;
            hi = tmp;
        }

        if (hi - lo <= 1e-12) {
            const pad = @max(@abs(lo) * 0.1, 1.0);
            lo -= pad;
            hi += pad;
        }

        return .{ lo, hi };
    }

    fn mapClamped(val_scale: Scale, v: f64, lo_coord: usize, hi_coord: usize, invert: bool) usize {
        if (lo_coord >= hi_coord) return lo_coord;
        const r0: f32 = if (invert) @floatFromInt(hi_coord) else @floatFromInt(lo_coord);
        const r1: f32 = if (invert) @floatFromInt(lo_coord) else @floatFromInt(hi_coord);
        const mapped = val_scale.map(v, .{ r0, r1 });
        if (!std.math.isFinite(mapped)) return lo_coord;
        const rounded = @round(mapped);
        const lo_f: f32 = @floatFromInt(lo_coord);
        const hi_f: f32 = @floatFromInt(hi_coord);
        const clamped = std.math.clamp(rounded, lo_f, hi_f);
        return @intFromFloat(clamped);
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const self: *const BoxPlot = @ptrCast(@alignCast(ptr));
        var commands: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer commands.deinit(allocator);

        if (size.w == 0 or size.h == 0 or self.groups.len == 0) {
            return commands.toOwnedSlice(allocator);
        }

        const stats_list = try allocator.alloc(?BoxStats, self.groups.len);
        defer allocator.free(stats_list);

        for (self.groups, 0..) |g, i| {
            stats_list[i] = try computeStats(allocator, g.values);
        }

        const raw_dom = self.resolveDomain(stats_list) orelse {
            return commands.toOwnedSlice(allocator);
        };

        const val_scale: Scale = .{ .linear = .{
            .domain = raw_dom,
            .nice = true,
            .zero = false,
        } };

        switch (self.orientation) {
            .horizontal => try self.renderHorizontal(&commands, size, stats_list, val_scale, allocator),
            .vertical => try self.renderVertical(&commands, size, stats_list, val_scale, allocator),
        }

        return commands.toOwnedSlice(allocator);
    }

    fn renderHorizontal(
        self: *const BoxPlot,
        commands: *std.ArrayListUnmanaged(DrawCommand),
        size: LayoutSize,
        stats_list: []const ?BoxStats,
        val_scale: Scale,
        allocator: Allocator,
    ) !void {
        const w: usize = size.w;
        const h: usize = size.h;

        // 1. Optional title row
        const has_title = self.title != null and h >= 3;
        const top_y: usize = if (has_title) 1 else 0;
        if (has_title) {
            const title_str = self.title.?;
            const sliced = layout.sliceToCols(title_str, w);
            try emitStyledText(commands, allocator, 0, 0, sliced.slice, self.title_style);
        }

        // 2. Reserve bottom axis rows
        const avail_h = h - top_y;
        const has_axis_label = self.show_axis and self.axis_label != null and self.axis_label.?.len > 0 and avail_h >= 5;
        const axis_rows: usize = if (!self.show_axis or avail_h < 2)
            0
        else if (has_axis_label)
            3
        else if (avail_h >= 3)
            2
        else
            1;

        const plot_h = avail_h - axis_rows;
        if (plot_h == 0) return;

        // 3. Left label gutter
        var raw_lbl_w: usize = 0;
        if (self.show_labels) {
            for (self.groups) |g| {
                const cols: usize = layout.utf8ColumnCount(g.label);
                if (cols > raw_lbl_w) raw_lbl_w = cols;
            }
        }
        const show_lbls = self.show_labels and raw_lbl_w > 0 and w >= 6;
        const label_w: usize = if (show_lbls) @min(raw_lbl_w, @max(@as(usize, 1), w / 3)) else 0;
        const plot_x: usize = if (label_w > 0) label_w + 1 else 0;
        if (plot_x >= w) return;
        const plot_w = w - plot_x;

        // 4. Render each visible group row
        const visible_groups = @min(self.groups.len, plot_h);
        const row_stride: usize = if (visible_groups > 0 and plot_h >= visible_groups * 2) 2 else 1;

        for (0..visible_groups) |gi| {
            const y = top_y + gi * row_stride;
            if (y >= top_y + plot_h) break;
            const grp = self.groups[gi];

            // Group label (right-aligned in label gutter)
            if (label_w > 0 and grp.label.len > 0) {
                const sliced = layout.sliceToCols(grp.label, label_w);
                const pad = label_w - sliced.cols;
                try emitStyledText(commands, allocator, @intCast(pad), @intCast(y), sliced.slice, self.label_style);
            }

            const stats = stats_list[gi] orelse continue;
            const fg = groupColor(grp, gi);
            const box_style: Style = .{ .fg = fg };
            const med_style: Style = .{
                .fg = self.median_style.fg orelse .{ .rgb = 0x0D1117 },
                .bg = fg,
                .bold = true,
            };

            const x_lo = plot_x;
            const x_hi = plot_x + plot_w - 1;

            const c_wlo = mapClamped(val_scale, stats.whisker_low, x_lo, x_hi, false);
            const c_q1 = mapClamped(val_scale, stats.q1, x_lo, x_hi, false);
            const c_med = mapClamped(val_scale, stats.median, x_lo, x_hi, false);
            const c_q3 = mapClamped(val_scale, stats.q3, x_lo, x_hi, false);
            const c_whi = mapClamped(val_scale, stats.whisker_high, x_lo, x_hi, false);

            // Left whisker: ├────
            if (c_wlo < c_q1) {
                try emitStyledText(commands, allocator, @intCast(c_wlo), @intCast(y), "├", self.whisker_style);
                if (c_q1 > c_wlo + 1) {
                    const line = try repeatGlyph(allocator, "─", c_q1 - c_wlo - 1);
                    try emitStyledText(commands, allocator, @intCast(c_wlo + 1), @intCast(y), line, self.whisker_style);
                }
            }

            // Right whisker: ────┤
            if (c_whi > c_q3) {
                if (c_whi > c_q3 + 1) {
                    const line = try repeatGlyph(allocator, "─", c_whi - c_q3 - 1);
                    try emitStyledText(commands, allocator, @intCast(c_q3 + 1), @intCast(y), line, self.whisker_style);
                }
                try emitStyledText(commands, allocator, @intCast(c_whi), @intCast(y), "┤", self.whisker_style);
            }

            // IQR box: ██┃██
            if (c_q3 > c_q1) {
                const box_w = c_q3 - c_q1 + 1;
                const box_str = try repeatGlyph(allocator, "█", box_w);
                try emitStyledText(commands, allocator, @intCast(c_q1), @intCast(y), box_str, box_style);
                // Median marker inside box
                try emitStyledText(commands, allocator, @intCast(c_med), @intCast(y), "┃", med_style);
            } else {
                // Collapsed IQR (e.g. single value or identical quartiles)
                try emitStyledText(commands, allocator, @intCast(c_med), @intCast(y), "┃", .{ .fg = fg, .bold = true });
            }

            // Outliers: ●
            if (self.show_outliers) {
                for (grp.values) |v| {
                    if (!stats.isOutlier(v)) continue;
                    const c_out = mapClamped(val_scale, v, x_lo, x_hi, false);
                    if (c_out >= c_q1 and c_out <= c_q3) continue;
                    try emitStyledText(commands, allocator, @intCast(c_out), @intCast(y), "●", self.outlier_style);
                }
            }
        }

        // 5. Bottom value axis
        if (axis_rows > 0) {
            const max_ticks: u8 = @intCast(std.math.clamp(plot_w / 10 + 1, 2, 16));
            const tick_list = val_scale.ticks(max_ticks, .auto);
            const ticks = tick_list.slice();

            const axis_line_y: ?usize = if (axis_rows >= 2) top_y + plot_h else null;
            const tick_lbl_y: usize = if (axis_line_y) |ay| ay + 1 else top_y + plot_h;

            if (axis_line_y) |ay| {
                const bar = try repeatGlyph(allocator, "─", plot_w);
                try emitStyledText(commands, allocator, @intCast(plot_x), @intCast(ay), bar, self.axis_style);
                for (ticks) |*t| {
                    const tx = mapClamped(val_scale, t.value, plot_x, plot_x + plot_w - 1, false);
                    try emitStyledText(commands, allocator, @intCast(tx), @intCast(ay), "┬", self.axis_style);
                }
            }

            // Tick labels without overlap
            var next_free_x: usize = plot_x;
            for (ticks) |*t| {
                const lbl = t.label();
                if (lbl.len == 0) continue;
                const lbl_cols: usize = layout.utf8ColumnCount(lbl);
                const tx = mapClamped(val_scale, t.value, plot_x, plot_x + plot_w - 1, false);
                var lx: usize = tx -| (lbl_cols / 2);
                if (lx < plot_x) lx = plot_x;
                if (lx + lbl_cols > w) lx = w -| lbl_cols;
                if (lx < next_free_x) continue;
                const copy = try allocator.dupe(u8, lbl);
                const sliced = layout.sliceToCols(copy, w - lx);
                try emitStyledText(commands, allocator, @intCast(lx), @intCast(tick_lbl_y), sliced.slice, self.axis_style);
                next_free_x = lx + sliced.cols + 1;
            }

            // Optional axis label centered on final row
            if (has_axis_label and tick_lbl_y + 1 < h) {
                const albl = self.axis_label.?;
                const sliced = layout.sliceToCols(albl, plot_w);
                const ax_x = plot_x + (plot_w -| sliced.cols) / 2;
                try emitStyledText(commands, allocator, @intCast(ax_x), @intCast(tick_lbl_y + 1), sliced.slice, self.axis_style);
            }
        }
    }

    fn renderVertical(
        self: *const BoxPlot,
        commands: *std.ArrayListUnmanaged(DrawCommand),
        size: LayoutSize,
        stats_list: []const ?BoxStats,
        val_scale: Scale,
        allocator: Allocator,
    ) !void {
        const w: usize = size.w;
        const h: usize = size.h;

        // 1. Optional title row
        const has_title = self.title != null and h >= 3;
        const top_y: usize = if (has_title) 1 else 0;
        if (has_title) {
            const sliced = layout.sliceToCols(self.title.?, w);
            try emitStyledText(commands, allocator, 0, 0, sliced.slice, self.title_style);
        }

        // 2. Bottom group label row
        const avail_h = h - top_y;
        const has_group_labels = self.show_labels and avail_h >= 2;
        const plot_h = avail_h - @as(usize, if (has_group_labels) 1 else 0);
        if (plot_h == 0) return;

        // 3. Left Y-axis gutter
        const max_y_ticks: u8 = @intCast(std.math.clamp(plot_h / 3 + 1, 2, 12));
        const y_tick_list = val_scale.ticks(max_y_ticks, .auto);
        const y_ticks = y_tick_list.slice();

        var max_tick_w: usize = 0;
        for (y_ticks) |*t| {
            const cols: usize = layout.utf8ColumnCount(t.label());
            if (cols > max_tick_w) max_tick_w = cols;
        }

        const draw_y_axis = self.show_axis and w >= 6;
        const y_lbl_w: usize = if (draw_y_axis) @min(max_tick_w, @max(@as(usize, 1), w / 3)) else 0;
        const axis_x: usize = if (draw_y_axis) y_lbl_w else 0;
        const plot_x: usize = if (draw_y_axis) axis_x + 2 else 0;
        if (plot_x >= w) return;
        const plot_w = w - plot_x;

        const y_top = top_y;
        const y_bot = top_y + plot_h - 1;

        if (draw_y_axis) {
            for (y_top..y_bot + 1) |row| {
                try emitStyledText(commands, allocator, @intCast(axis_x), @intCast(row), "│", self.axis_style);
            }
            var prev_y: ?usize = null;
            for (y_ticks) |*t| {
                const ty = mapClamped(val_scale, t.value, y_top, y_bot, true);
                if (prev_y) |py| {
                    if (py == ty) continue;
                }
                prev_y = ty;
                try emitStyledText(commands, allocator, @intCast(axis_x), @intCast(ty), "┤", self.axis_style);
                if (y_lbl_w > 0) {
                    const copy = try allocator.dupe(u8, t.label());
                    const sliced = layout.sliceToCols(copy, y_lbl_w);
                    const lx = y_lbl_w - sliced.cols;
                    try emitStyledText(commands, allocator, @intCast(lx), @intCast(ty), sliced.slice, self.axis_style);
                }
            }
        }

        // 4. Distribute groups evenly across plot_w
        const visible_groups = @min(self.groups.len, plot_w);
        if (visible_groups == 0) return;
        const col_slot = plot_w / visible_groups;

        for (0..visible_groups) |gi| {
            const grp = self.groups[gi];
            const slot_start = plot_x + gi * col_slot;
            const col_x = @min(slot_start + col_slot / 2, w - 1);

            // Bottom group label
            if (has_group_labels and grp.label.len > 0) {
                const max_cols = @min(@max(col_slot, 1), w - slot_start);
                const sliced = layout.sliceToCols(grp.label, max_cols);
                const lx = @min(slot_start + (max_cols -| sliced.cols) / 2, w - sliced.cols);
                try emitStyledText(commands, allocator, @intCast(lx), @intCast(h - 1), sliced.slice, self.label_style);
            }

            const stats = stats_list[gi] orelse continue;
            const fg = groupColor(grp, gi);
            const box_style: Style = .{ .fg = fg };
            const med_style: Style = .{
                .fg = self.median_style.fg orelse .{ .rgb = 0x0D1117 },
                .bg = fg,
                .bold = true,
            };

            // Note: vertical axis is inverted (higher values -> smaller row index)
            const r_whi = mapClamped(val_scale, stats.whisker_high, y_top, y_bot, true);
            const r_q3 = mapClamped(val_scale, stats.q3, y_top, y_bot, true);
            const r_med = mapClamped(val_scale, stats.median, y_top, y_bot, true);
            const r_q1 = mapClamped(val_scale, stats.q1, y_top, y_bot, true);
            const r_wlo = mapClamped(val_scale, stats.whisker_low, y_top, y_bot, true);

            // Upper whisker: ┬ + │
            if (r_whi < r_q3) {
                try emitStyledText(commands, allocator, @intCast(col_x), @intCast(r_whi), "┬", self.whisker_style);
                var row = r_whi + 1;
                while (row < r_q3) : (row += 1) {
                    try emitStyledText(commands, allocator, @intCast(col_x), @intCast(row), "│", self.whisker_style);
                }
            }

            // Lower whisker: │ + ┴
            if (r_wlo > r_q1) {
                var row = r_q1 + 1;
                while (row < r_wlo) : (row += 1) {
                    try emitStyledText(commands, allocator, @intCast(col_x), @intCast(row), "│", self.whisker_style);
                }
                try emitStyledText(commands, allocator, @intCast(col_x), @intCast(r_wlo), "┴", self.whisker_style);
            }

            // IQR box: █ with ─ median
            if (r_q1 > r_q3) {
                var row = r_q3;
                while (row <= r_q1) : (row += 1) {
                    try emitStyledText(commands, allocator, @intCast(col_x), @intCast(row), "█", box_style);
                }
                try emitStyledText(commands, allocator, @intCast(col_x), @intCast(r_med), "─", med_style);
            } else {
                try emitStyledText(commands, allocator, @intCast(col_x), @intCast(r_med), "─", .{ .fg = fg, .bold = true });
            }

            // Outliers: ●
            if (self.show_outliers) {
                for (grp.values) |v| {
                    if (!stats.isOutlier(v)) continue;
                    const r_out = mapClamped(val_scale, v, y_top, y_bot, true);
                    if (r_out >= r_q3 and r_out <= r_q1) continue;
                    try emitStyledText(commands, allocator, @intCast(col_x), @intCast(r_out), "●", self.outlier_style);
                }
            }
        }
    }
};

// ─────────────────────────────────────────────────────────────
// Unit Tests
// ─────────────────────────────────────────────────────────────

test "computeStats quartiles, Tukey whiskers, outliers, and NaN/Inf filtering" {
    const alloc = std.testing.allocator;

    // Empty & all non-finite
    try std.testing.expect((try computeStats(alloc, &.{})) == null);
    const all_bad = [_]f64{ std.math.nan(f64), std.math.inf(f64), -std.math.inf(f64) };
    try std.testing.expect((try computeStats(alloc, &all_bad)) == null);

    // Single value (zero IQR)
    const single = [_]f64{42.0};
    const s1 = (try computeStats(alloc, &single)).?;
    try std.testing.expectEqual(@as(usize, 1), s1.valid_count);
    try std.testing.expectEqual(@as(f64, 42.0), s1.min);
    try std.testing.expectEqual(@as(f64, 42.0), s1.q1);
    try std.testing.expectEqual(@as(f64, 42.0), s1.median);
    try std.testing.expectEqual(@as(f64, 42.0), s1.q3);
    try std.testing.expectEqual(@as(f64, 42.0), s1.max);
    try std.testing.expectEqual(@as(f64, 42.0), s1.whisker_low);
    try std.testing.expectEqual(@as(f64, 42.0), s1.whisker_high);
    try std.testing.expect(!s1.isOutlier(42.0));

    // Unsorted values with NaN/Inf + clear high and low outliers
    // Finite sorted: [-50, 10, 12, 14, 16, 18, 20, 22, 100] (n = 9)
    // Indices: 0=-50, 1=10, 2=12, 3=14, 4=16, 5=18, 6=20, 7=22, 8=100
    // Q1 = sorted[2] = 12, median = sorted[4] = 16, Q3 = sorted[6] = 20
    // IQR = 8 -> fences [12 - 12, 20 + 12] = [0, 32]
    // Clamped whiskers: whisker_low = 10, whisker_high = 22; outliers = -50 and 100
    const vals = [_]f64{ 18, std.math.nan(f64), 100, 12, -50, 14, std.math.inf(f64), 22, 10, 20, 16 };
    const st = (try computeStats(alloc, &vals)).?;
    try std.testing.expectEqual(@as(usize, 9), st.valid_count);
    try std.testing.expectEqual(@as(f64, -50.0), st.min);
    try std.testing.expectEqual(@as(f64, 12.0), st.q1);
    try std.testing.expectEqual(@as(f64, 16.0), st.median);
    try std.testing.expectEqual(@as(f64, 20.0), st.q3);
    try std.testing.expectEqual(@as(f64, 100.0), st.max);
    try std.testing.expectEqual(@as(f64, 10.0), st.whisker_low);
    try std.testing.expectEqual(@as(f64, 22.0), st.whisker_high);
    try std.testing.expect(st.isOutlier(-50.0));
    try std.testing.expect(st.isOutlier(100.0));
    try std.testing.expect(!st.isOutlier(10.0));
    try std.testing.expect(!st.isOutlier(22.0));
    try std.testing.expect(!st.isOutlier(std.math.nan(f64)));
}

test "BoxPlot horizontal renders whiskers, box, median, outliers, labels, and axis" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const g1 = [_]f64{ 10, 12, 14, 16, 18, 20, 22, 85 };
    const g2 = [_]f64{ 30, 32, 35, 38, 40, 42, 45 };
    const groups = [_]BoxGroup{
        .{ .label = "API", .values = &g1, .color = .{ .rgb = 0x38BDF8 } },
        .{ .label = "DB", .values = &g2 },
    };

    const bp = BoxPlot{
        .groups = &groups,
        .title = "Latency (ms)",
        .orientation = .horizontal,
        .show_axis = true,
        .show_outliers = true,
        .show_labels = true,
        .axis_label = "ms",
    };

    const cmds = try bp.localWidget().view(.{ .w = 60, .h = 10 }, alloc);

    var saw_title = false;
    var saw_api = false;
    var saw_db = false;
    var saw_box = false;
    var saw_median = false;
    var saw_whisker_cap = false;
    var saw_outlier = false;
    var saw_axis_tick = false;

    for (cmds) |cmd| {
        if (cmd == .draw_text) {
            const t = cmd.draw_text.text;
            if (std.mem.eql(u8, t, "Latency (ms)")) saw_title = true;
            if (std.mem.eql(u8, t, "API")) saw_api = true;
            if (std.mem.eql(u8, t, "DB")) saw_db = true;
            if (std.mem.indexOf(u8, t, "█") != null) saw_box = true;
            if (std.mem.eql(u8, t, "┃")) saw_median = true;
            if (std.mem.eql(u8, t, "├") or std.mem.eql(u8, t, "┤")) saw_whisker_cap = true;
            if (std.mem.eql(u8, t, "●")) saw_outlier = true;
            if (std.mem.eql(u8, t, "┬")) saw_axis_tick = true;
        }
    }

    try std.testing.expect(saw_title);
    try std.testing.expect(saw_api);
    try std.testing.expect(saw_db);
    try std.testing.expect(saw_box);
    try std.testing.expect(saw_median);
    try std.testing.expect(saw_whisker_cap);
    try std.testing.expect(saw_outlier);
    try std.testing.expect(saw_axis_tick);
}

test "BoxPlot vertical renders vertical glyphs, labels, and Y axis" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const g1 = [_]f64{ 5, 15, 20, 25, 30, 35, 40, 95 };
    const g2 = [_]f64{ 40, 45, 50, 55, 60, 65, 70 };
    const groups = [_]BoxGroup{
        .{ .label = "A", .values = &g1 },
        .{ .label = "B", .values = &g2 },
    };

    const bp = BoxPlot{
        .groups = &groups,
        .title = "Vertical",
        .orientation = .vertical,
        .show_axis = true,
        .show_outliers = true,
    };

    const cmds = try bp.localWidget().view(.{ .w = 40, .h = 14 }, alloc);

    var saw_top_cap = false;
    var saw_bot_cap = false;
    var saw_box = false;
    var saw_median = false;
    var saw_outlier = false;
    var saw_y_axis = false;

    for (cmds) |cmd| {
        if (cmd == .draw_text) {
            const t = cmd.draw_text.text;
            if (std.mem.eql(u8, t, "┬")) saw_top_cap = true;
            if (std.mem.eql(u8, t, "┴")) saw_bot_cap = true;
            if (std.mem.eql(u8, t, "█")) saw_box = true;
            if (std.mem.eql(u8, t, "─")) saw_median = true;
            if (std.mem.eql(u8, t, "●")) saw_outlier = true;
            if (std.mem.eql(u8, t, "┤")) saw_y_axis = true;
        }
    }

    try std.testing.expect(saw_top_cap);
    try std.testing.expect(saw_bot_cap);
    try std.testing.expect(saw_box);
    try std.testing.expect(saw_median);
    try std.testing.expect(saw_outlier);
    try std.testing.expect(saw_y_axis);
}

test "BoxPlot degenerate sizes 0x0..3x3, empty, all-NaN, single-value, and node helpers" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // Empty groups
    const empty = BoxPlot{ .groups = &.{} };
    const empty_cmds = try empty.localWidget().view(.{ .w = 40, .h = 10 }, alloc);
    try std.testing.expectEqual(@as(usize, 0), empty_cmds.len);

    // All-NaN groups
    const nan_vals = [_]f64{ std.math.nan(f64), std.math.inf(f64) };
    const nan_groups = [_]BoxGroup{.{ .label = "bad", .values = &nan_vals }};
    const nan_bp = BoxPlot{ .groups = &nan_groups };
    const nan_cmds = try nan_bp.localWidget().view(.{ .w = 40, .h = 10 }, alloc);
    try std.testing.expectEqual(@as(usize, 0), nan_cmds.len);

    // Single-value (zero IQR) + all-NaN mixed
    const single_val = [_]f64{10.0};
    const mixed_groups = [_]BoxGroup{
        .{ .label = "One", .values = &single_val },
        .{ .label = "Bad", .values = &nan_vals },
    };

    const orientations = [_]Orientation{ .horizontal, .vertical };
    for (orientations) |orient| {
        const bp = BoxPlot{
            .groups = &mixed_groups,
            .title = "Edge",
            .orientation = orient,
            .axis_label = "val",
            .preferred_height = 12,
        };

        try std.testing.expectEqual(@as(u16, 12), bp.localWidget().getPreferredHeight(80));
        const n = bp.node();
        try std.testing.expect(n.content == .local_widget);
        const ns = bp.nodeSized(.{ .w = .{ .fixed = 30 }, .h = .{ .fixed = 8 } });
        try std.testing.expectEqual(@as(u16, 30), ns.sizing.w.fixed);
        try std.testing.expectEqual(@as(u16, 8), ns.sizing.h.fixed);

        for (0..4) |w| {
            for (0..4) |h| {
                const cmds = try bp.localWidget().view(.{ .w = @intCast(w), .h = @intCast(h) }, alloc);
                if (w == 0 or h == 0) {
                    try std.testing.expectEqual(@as(usize, 0), cmds.len);
                } else {
                    for (cmds) |cmd| {
                        if (cmd == .move_cursor) {
                            try std.testing.expect(cmd.move_cursor.x < w);
                            try std.testing.expect(cmd.move_cursor.y < h);
                        }
                    }
                }
            }
        }
    }
}
