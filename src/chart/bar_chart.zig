//! Tier-1 cell chart widget: categorical BarChart (horizontal or vertical).
//!
//! Renders borrowed `[]const BarItem` data using:
//! - `.horizontal`: left eighth-blocks (`▏▎▍▌▋▊▉█`) with aligned labels & value readouts
//! - `.vertical`: lower eighth-blocks (`▁▂▃▄▅▆▇█`) with column labels & optional value readouts
//!
//! Honest by default: bars always start at `0`. Negative and non-finite (NaN/Inf)
//! values are handled safely without panics or underflows.

const std = @import("std");
const Allocator = std.mem.Allocator;
const layout = @import("../layout.zig");
const render_commands = @import("../render_commands.zig");

const LayoutNode = layout.LayoutNode;
const LocalWidgetVTable = layout.LocalWidgetVTable;
const LayoutSize = layout.Size;
const Sizing = layout.Sizing;
const DrawCommand = render_commands.DrawCommand;
const Style = render_commands.Style;
const StyleColor = render_commands.StyleColor;

/// Left eighth-block glyphs representing 1/8 through 8/8 horizontal fill.
const LEFT_BLOCKS = [8][]const u8{
    "▏", "▎", "▍", "▌", "▋", "▊", "▉", "█",
};

/// Lower eighth-block glyphs representing 1/8 through 8/8 vertical fill.
const LOWER_BLOCKS = [8][]const u8{
    "▁", "▂", "▃", "▄", "▅", "▆", "▇", "█",
};

pub const Orientation = enum {
    horizontal,
    vertical,
};

pub const BarItem = struct {
    label: []const u8,
    value: f64,
    color: ?StyleColor = null,
};

/// Categorical bar chart widget (horizontal or vertical) with eighth-block precision.
pub const BarChart = struct {
    bars: []const BarItem = &.{},
    orientation: Orientation = .horizontal,
    bar_width: u16 = 3,
    gap: u16 = 1,
    show_values: bool = true,
    max: ?f64 = null,
    default_color: StyleColor = .{ .rgb = 0x33FF88 },
    label_style: Style = .{},
    value_style: Style = .{ .dim = true },

    pub const Options = struct {
        bars: []const BarItem = &.{},
        orientation: Orientation = .horizontal,
        bar_width: u16 = 3,
        gap: u16 = 1,
        show_values: bool = true,
        max: ?f64 = null,
        default_color: StyleColor = .{ .rgb = 0x33FF88 },
        label_style: Style = .{},
        value_style: Style = .{ .dim = true },
    };

    pub fn init(opts: Options) BarChart {
        return .{
            .bars = opts.bars,
            .orientation = opts.orientation,
            .bar_width = opts.bar_width,
            .gap = opts.gap,
            .show_values = opts.show_values,
            .max = opts.max,
            .default_color = opts.default_color,
            .label_style = opts.label_style,
            .value_style = opts.value_style,
        };
    }

    pub fn localWidget(self: *const BarChart) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
        };
    }

    pub fn node(self: *const BarChart) LayoutNode {
        const sizing: Sizing = switch (self.orientation) {
            .horizontal => .{ .w = .{ .grow = .{} }, .h = .{ .fit = .{} } },
            .vertical => .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } },
        };
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn nodeSized(self: *const BarChart, sizing: Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    fn getPreferredWidth(ptr: *anyopaque) u16 {
        const self: *const BarChart = @ptrCast(@alignCast(ptr));
        if (self.bars.len == 0) return 10;
        return switch (self.orientation) {
            .horizontal => blk: {
                var max_lbl: usize = 0;
                for (self.bars) |b| {
                    const cols: usize = layout.utf8ColumnCount(b.label);
                    if (cols > max_lbl) max_lbl = cols;
                }
                const val_extra: usize = if (self.show_values) 7 else 0;
                const total = max_lbl + 1 + 12 + val_extra;
                break :blk @intCast(@min(total, 65535));
            },
            .vertical => blk: {
                const bw: usize = @max(self.bar_width, 1);
                const g: usize = self.gap;
                const total = self.bars.len * bw + (self.bars.len - 1) * g;
                break :blk @intCast(@min(@max(total, 1), 65535));
            },
        };
    }

    fn getPreferredHeight(ptr: *anyopaque, _: u16) u16 {
        const self: *const BarChart = @ptrCast(@alignCast(ptr));
        return switch (self.orientation) {
            .horizontal => @intCast(@min(@max(self.bars.len, 1), 65535)),
            .vertical => 8,
        };
    }

    /// Compute the upper bound of the value scale (always >= 0; honest baseline at 0).
    fn computeMax(self: *const BarChart) f64 {
        if (self.max) |m| {
            if (std.math.isFinite(m) and m > 0.0) return m;
        }
        var max_val: f64 = 0.0;
        for (self.bars) |b| {
            if (std.math.isFinite(b.value) and b.value > max_val) {
                max_val = b.value;
            }
        }
        return max_val;
    }

    /// Format a numeric bar value compactly into `allocator`.
    pub fn formatValue(allocator: Allocator, v: f64) ![]u8 {
        if (!std.math.isFinite(v)) {
            return allocator.dupe(u8, "-");
        }
        const abs_v = @abs(v);
        if (abs_v >= 1_000_000_000.0) {
            return std.fmt.allocPrint(allocator, "{d:.1}G", .{v / 1_000_000_000.0});
        }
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
        const self: *const BarChart = @ptrCast(@alignCast(ptr));
        var commands: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer commands.deinit(allocator);

        if (size.w == 0 or size.h == 0 or self.bars.len == 0) {
            return commands.toOwnedSlice(allocator);
        }

        switch (self.orientation) {
            .horizontal => try self.renderHorizontal(&commands, size, allocator),
            .vertical => try self.renderVertical(&commands, size, allocator),
        }

        return commands.toOwnedSlice(allocator);
    }

    fn renderHorizontal(
        self: *const BarChart,
        commands: *std.ArrayListUnmanaged(DrawCommand),
        size: LayoutSize,
        allocator: Allocator,
    ) !void {
        const visible_bars = @min(self.bars.len, @as(usize, size.h));
        if (visible_bars == 0) return;

        const max_val = self.computeMax();
        const w: usize = size.w;

        // Measure label column width (capped so bar always has space when width >= 4).
        var raw_label_w: usize = 0;
        for (self.bars[0..visible_bars]) |b| {
            const cols: usize = layout.utf8ColumnCount(b.label);
            if (cols > raw_label_w) raw_label_w = cols;
        }

        const show_labels = raw_label_w > 0 and w >= 4;
        const label_w: usize = if (show_labels) @min(raw_label_w, @max(@as(usize, 1), w / 3)) else 0;
        const label_gap: usize = if (label_w > 0) 1 else 0;

        // Pre-format value strings if we have enough width to display them.
        const show_vals = self.show_values and w >= label_w + label_gap + 4;
        var val_strs: [][]u8 = &.{};
        var val_w: usize = 0;
        if (show_vals) {
            val_strs = try allocator.alloc([]u8, visible_bars);
            for (0..visible_bars) |i| {
                val_strs[i] = try formatValue(allocator, self.bars[i].value);
                if (val_strs[i].len > val_w) val_w = val_strs[i].len;
            }
        }
        defer if (show_vals) allocator.free(val_strs);

        // Ensure bar area has at least 1 column; drop value column if space is too tight.
        const val_reserve: usize = if (show_vals and w > label_w + label_gap + val_w + 1) val_w + 1 else 0;
        const bar_x: usize = label_w + label_gap;
        const bar_area_w: usize = if (w > bar_x + val_reserve) w - bar_x - val_reserve else 0;

        for (0..visible_bars) |i| {
            const bar = self.bars[i];
            const y: u16 = @intCast(i);

            // 1. Aligned label (right-aligned inside label_w for clean gutter alignment)
            if (label_w > 0 and bar.label.len > 0) {
                const sliced = layout.sliceToCols(bar.label, label_w);
                const pad = label_w - sliced.cols;
                try emitStyledText(commands, allocator, @intCast(pad), y, sliced.slice, self.label_style);
            }

            // 2. Horizontal eighth-block bar
            var bar_end_x: usize = bar_x;
            if (bar_area_w > 0 and max_val > 0.0 and std.math.isFinite(bar.value) and bar.value > 0.0) {
                const ratio = std.math.clamp(bar.value / max_val, 0.0, 1.0);
                const total_eighths: usize = bar_area_w * 8;
                const filled_eighths: usize = @min(
                    @as(usize, @intFromFloat(@round(ratio * @as(f64, @floatFromInt(total_eighths))))),
                    total_eighths,
                );
                const full_cells = filled_eighths / 8;
                const partial_rem = filled_eighths % 8;

                const fg = bar.color orelse self.default_color;
                const bar_style: Style = .{ .fg = fg };

                if (full_cells > 0 or partial_rem > 0) {
                    const partial_len: usize = if (partial_rem > 0) LEFT_BLOCKS[partial_rem - 1].len else 0;
                    const full_glyph = "█";
                    const buf = try allocator.alloc(u8, full_cells * full_glyph.len + partial_len);
                    var off: usize = 0;
                    for (0..full_cells) |_| {
                        @memcpy(buf[off .. off + full_glyph.len], full_glyph);
                        off += full_glyph.len;
                    }
                    if (partial_rem > 0) {
                        const pg = LEFT_BLOCKS[partial_rem - 1];
                        @memcpy(buf[off .. off + pg.len], pg);
                    }
                    try emitStyledText(commands, allocator, @intCast(bar_x), y, buf, bar_style);
                    bar_end_x = bar_x + full_cells + @as(usize, if (partial_rem > 0) 1 else 0);
                }
            }

            // 3. Value readout right after the bar
            if (val_reserve > 0) {
                const vs = val_strs[i];
                const vx: usize = if (bar_end_x + 1 + vs.len <= w)
                    bar_end_x + 1
                else if (w > vs.len)
                    w - vs.len
                else
                    0;
                if (vx < w) {
                    const shown = vs[0..@min(vs.len, w - vx)];
                    try emitStyledText(commands, allocator, @intCast(vx), y, shown, self.value_style);
                }
            }
        }
    }

    fn renderVertical(
        self: *const BarChart,
        commands: *std.ArrayListUnmanaged(DrawCommand),
        size: LayoutSize,
        allocator: Allocator,
    ) !void {
        const w: usize = size.w;
        const h: usize = size.h;
        const max_val = self.computeMax();

        const has_label_row = h >= 2;
        const has_value_row = self.show_values and h >= 3;
        const top_offset: usize = if (has_value_row) 1 else 0;
        const bottom_reserve: usize = if (has_label_row) 1 else 0;
        const chart_h: usize = h - top_offset - bottom_reserve;
        if (chart_h == 0) return;

        const bw: usize = @max(self.bar_width, 1);
        const step: usize = bw + @as(usize, self.gap);
        const total_eighths: usize = chart_h * 8;

        for (self.bars, 0..) |bar, idx| {
            const x_start = idx * step;
            if (x_start >= w) break;
            const actual_bw = @min(bw, w - x_start);

            // 1. Optional value readout above bar
            if (has_value_row) {
                const vs = try formatValue(allocator, bar.value);
                const max_v_cols = @min(actual_bw + @as(usize, self.gap), w - x_start);
                const shown = vs[0..@min(vs.len, max_v_cols)];
                try emitStyledText(commands, allocator, @intCast(x_start), 0, shown, self.value_style);
            }

            // 2. Vertical eighth-block bar columns
            if (max_val > 0.0 and std.math.isFinite(bar.value) and bar.value > 0.0) {
                const ratio = std.math.clamp(bar.value / max_val, 0.0, 1.0);
                const filled_eighths: usize = @min(
                    @as(usize, @intFromFloat(@round(ratio * @as(f64, @floatFromInt(total_eighths))))),
                    total_eighths,
                );
                const fg = bar.color orelse self.default_color;
                const bar_style: Style = .{ .fg = fg };

                for (0..chart_h) |row| {
                    const row_from_bottom = chart_h - 1 - row;
                    const row_base = row_from_bottom * 8;
                    if (filled_eighths <= row_base) continue;

                    const rem = @min(filled_eighths - row_base, 8);
                    const glyph = LOWER_BLOCKS[rem - 1];
                    const row_str = if (actual_bw == 1)
                        glyph
                    else
                        try repeatGlyph(allocator, glyph, actual_bw);

                    try emitStyledText(
                        commands,
                        allocator,
                        @intCast(x_start),
                        @intCast(top_offset + row),
                        row_str,
                        bar_style,
                    );
                }
            }

            // 3. Optional bottom category label
            if (has_label_row and bar.label.len > 0) {
                const max_lbl_cols = @min(actual_bw, w - x_start);
                const sliced = layout.sliceToCols(bar.label, max_lbl_cols);
                try emitStyledText(
                    commands,
                    allocator,
                    @intCast(x_start),
                    @intCast(h - 1),
                    sliced.slice,
                    self.label_style,
                );
            }
        }
    }
};

// ─────────────────────────────────────────────────────────────
// Unit Tests
// ─────────────────────────────────────────────────────────────

test "BarChart degenerate sizes 0x0..3x3, empty, negative, and NaN" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // Empty bars
    const empty = BarChart.init(.{ .bars = &.{} });
    const empty_cmds = try empty.localWidget().view(.{ .w = 30, .h = 5 }, alloc);
    try std.testing.expectEqual(@as(usize, 0), empty_cmds.len);

    // Negative, zero, NaN, Inf bars
    const weird_bars = [_]BarItem{
        .{ .label = "Neg", .value = -25.0 },
        .{ .label = "Zero", .value = 0.0 },
        .{ .label = "NaN", .value = std.math.nan(f64) },
        .{ .label = "Inf", .value = std.math.inf(f64) },
        .{ .label = "Pos", .value = 50.0 },
    };

    const orientations = [_]Orientation{ .horizontal, .vertical };
    const sizes = [_]LayoutSize{
        .{ .w = 0, .h = 0 },
        .{ .w = 0, .h = 4 },
        .{ .w = 4, .h = 0 },
        .{ .w = 1, .h = 1 },
        .{ .w = 2, .h = 2 },
        .{ .w = 3, .h = 3 },
        .{ .w = 30, .h = 8 },
    };

    for (orientations) |orient| {
        const chart = BarChart.init(.{ .bars = &weird_bars, .orientation = orient });
        for (sizes) |sz| {
            const cmds = try chart.localWidget().view(sz, alloc);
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
    }
}

test "BarChart horizontal renders aligned labels, eighth-blocks, and values" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const items = [_]BarItem{
        .{ .label = "Zig", .value = 100.0, .color = .{ .rgb = 0xFFAA00 } },
        .{ .label = "Rust", .value = 50.0 },
        .{ .label = "Go", .value = 12.5 },
    };

    const chart = BarChart.init(.{
        .bars = &items,
        .orientation = .horizontal,
        .show_values = true,
    });

    const cmds = try chart.localWidget().view(.{ .w = 40, .h = 4 }, alloc);

    var saw_zig = false;
    var saw_rust = false;
    var saw_val_100 = false;
    var saw_val_12_5 = false;
    var saw_bar_glyph = false;
    var saw_custom_color = false;

    for (cmds) |cmd| {
        switch (cmd) {
            .draw_text => |dt| {
                if (std.mem.eql(u8, dt.text, "Zig")) saw_zig = true;
                if (std.mem.eql(u8, dt.text, "Rust")) saw_rust = true;
                if (std.mem.eql(u8, dt.text, "100")) saw_val_100 = true;
                if (std.mem.eql(u8, dt.text, "12.5")) saw_val_12_5 = true;
                if (std.mem.indexOf(u8, dt.text, "█") != null) saw_bar_glyph = true;
            },
            .set_style => |st| {
                if (st.fg) |fg| {
                    if (std.meta.eql(fg, StyleColor{ .rgb = 0xFFAA00 })) saw_custom_color = true;
                }
            },
            else => {},
        }
    }

    try std.testing.expect(saw_zig);
    try std.testing.expect(saw_rust);
    try std.testing.expect(saw_val_100);
    try std.testing.expect(saw_val_12_5);
    try std.testing.expect(saw_bar_glyph);
    try std.testing.expect(saw_custom_color);
}

test "BarChart vertical renders lower eighth-blocks, labels, and honest zero baseline" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const items = [_]BarItem{
        .{ .label = "Mon", .value = 80.0 },
        .{ .label = "Tue", .value = 40.0 },
        .{ .label = "Wed", .value = 0.0 },
    };

    const chart = BarChart.init(.{
        .bars = &items,
        .orientation = .vertical,
        .bar_width = 3,
        .gap = 1,
        .show_values = true,
        .max = 100.0,
    });

    const cmds = try chart.localWidget().view(.{ .w = 20, .h = 6 }, alloc);

    var saw_mon = false;
    var saw_tue = false;
    var saw_wed = false;
    var saw_80 = false;
    var saw_blocks = false;

    for (cmds) |cmd| {
        if (cmd == .draw_text) {
            if (std.mem.eql(u8, cmd.draw_text.text, "Mon")) saw_mon = true;
            if (std.mem.eql(u8, cmd.draw_text.text, "Tue")) saw_tue = true;
            if (std.mem.eql(u8, cmd.draw_text.text, "Wed")) saw_wed = true;
            if (std.mem.eql(u8, cmd.draw_text.text, "80")) saw_80 = true;
            if (std.mem.indexOf(u8, cmd.draw_text.text, "█") != null) saw_blocks = true;
        }
    }

    try std.testing.expect(saw_mon);
    try std.testing.expect(saw_tue);
    try std.testing.expect(saw_wed);
    try std.testing.expect(saw_80);
    try std.testing.expect(saw_blocks);
}

test "BarChart node, nodeSized, and formatValue" {
    const alloc = std.testing.allocator;

    const s1 = try BarChart.formatValue(alloc, 42.0);
    defer alloc.free(s1);
    try std.testing.expectEqualStrings("42", s1);

    const s2 = try BarChart.formatValue(alloc, 12_500.0);
    defer alloc.free(s2);
    try std.testing.expectEqualStrings("12.5k", s2);

    const s3 = try BarChart.formatValue(alloc, std.math.nan(f64));
    defer alloc.free(s3);
    try std.testing.expectEqualStrings("-", s3);

    const items = [_]BarItem{.{ .label = "A", .value = 10 }};
    const chart = BarChart.init(.{ .bars = &items, .orientation = .vertical, .bar_width = 4 });
    const n = chart.node();
    try std.testing.expect(n.content == .local_widget);
    try std.testing.expectEqual(@as(u16, 4), chart.localWidget().getPreferredWidth());

    const ns = chart.nodeSized(.{ .w = .{ .fixed = 25 }, .h = .{ .fixed = 10 } });
    try std.testing.expectEqual(@as(u16, 25), ns.sizing.w.fixed);
    try std.testing.expectEqual(@as(u16, 10), ns.sizing.h.fixed);
}
