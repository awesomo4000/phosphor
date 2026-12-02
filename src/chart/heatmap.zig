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

/// Matrix intensity heatmap widget.
///
/// Renders a row-major `values` slice (`rows * cols`) using:
/// - `.half_block` (default): packs 2 data rows per terminal cell via `▀`
///   (upper half = `fg`, lower half = `bg`) in 24-bit TrueColor.
/// - `.full`: 1 terminal row per data row (`██` when width allows, else `█`)
///   in 24-bit TrueColor `fg`.
/// - `.shade`: monochrome / `NO_COLOR` fallback using ` ░▒▓█` density glyphs.
pub const Heatmap = struct {
    values: []const f64 = &.{},
    rows: usize = 0,
    cols: usize = 0,
    row_labels: []const []const u8 = &.{},
    col_labels: []const []const u8 = &.{},
    min: ?f64 = null,
    max: ?f64 = null,
    diverging_center: ?f64 = null,
    palette: gradient.Palette = .inferno,
    cell_mode: CellMode = .half_block,
    label_style: Style = .{ .dim = true },

    pub const CellMode = enum {
        half_block,
        full,
        shade,
    };

    pub const Options = struct {
        values: []const f64 = &.{},
        rows: usize = 0,
        cols: usize = 0,
        row_labels: []const []const u8 = &.{},
        col_labels: []const []const u8 = &.{},
        min: ?f64 = null,
        max: ?f64 = null,
        diverging_center: ?f64 = null,
        palette: gradient.Palette = .inferno,
        cell_mode: CellMode = .half_block,
        label_style: Style = .{ .dim = true },
    };

    const shade_glyphs_1 = [5][]const u8{ " ", "░", "▒", "▓", "█" };
    const shade_glyphs_2 = [5][]const u8{ "  ", "░░", "▒▒", "▓▓", "██" };

    pub fn init(opts: Options) Heatmap {
        return .{
            .values = opts.values,
            .rows = opts.rows,
            .cols = opts.cols,
            .row_labels = opts.row_labels,
            .col_labels = opts.col_labels,
            .min = opts.min,
            .max = opts.max,
            .diverging_center = opts.diverging_center,
            .palette = opts.palette,
            .cell_mode = opts.cell_mode,
            .label_style = opts.label_style,
        };
    }

    pub fn localWidget(self: *const Heatmap) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
        };
    }

    pub fn node(self: *const Heatmap) LayoutNode {
        return self.nodeSized(.{
            .w = .{ .grow = .{} },
            .h = .{ .grow = .{} },
        });
    }

    pub fn nodeSized(self: *const Heatmap, sizing: Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    fn maxRowLabelWidth(self: *const Heatmap) usize {
        var max_w: usize = 0;
        for (self.row_labels) |lbl| {
            const w: usize = layout.utf8ColumnCount(lbl);
            if (w > max_w) max_w = w;
        }
        return max_w;
    }

    fn getPreferredWidth(ptr: *anyopaque) u16 {
        const self: *const Heatmap = @ptrCast(@alignCast(ptr));
        const lbl_w = self.maxRowLabelWidth();
        const gutter: usize = if (lbl_w > 0) lbl_w + 1 else 0;
        const cell_w: usize = switch (self.cell_mode) {
            .half_block => 1,
            .full, .shade => 2,
        };
        const data_w: usize = if (self.cols == 0) 1 else std.math.mul(usize, self.cols, cell_w) catch 65535;
        const total = gutter +| data_w;
        return @intCast(@min(@max(total, 1), 65535));
    }

    fn getPreferredHeight(ptr: *anyopaque, _: u16) u16 {
        const self: *const Heatmap = @ptrCast(@alignCast(ptr));
        const data_h: usize = if (self.rows == 0)
            1
        else switch (self.cell_mode) {
            .half_block => (self.rows + 1) / 2,
            .full, .shade => self.rows,
        };
        const extra: usize = if (self.col_labels.len > 0) 1 else 0;
        const total = data_h +| extra;
        return @intCast(@min(@max(total, 1), 65535));
    }

    const Domain = struct {
        lo: f64,
        hi: f64,
        has_finite: bool,
    };

    fn computeDomain(self: *const Heatmap) Domain {
        const total_cells = std.math.mul(usize, self.rows, self.cols) catch self.values.len;
        const limit = @min(self.values.len, total_cells);

        var data_min: f64 = std.math.inf(f64);
        var data_max: f64 = -std.math.inf(f64);
        var any_finite = false;

        for (self.values[0..limit]) |v| {
            if (std.math.isFinite(v)) {
                if (v < data_min) data_min = v;
                if (v > data_max) data_max = v;
                any_finite = true;
            }
        }

        const lo = if (self.min) |m|
            (if (std.math.isFinite(m)) m else if (any_finite) data_min else 0.0)
        else if (any_finite)
            data_min
        else
            0.0;

        const hi = if (self.max) |m|
            (if (std.math.isFinite(m)) m else if (any_finite) data_max else 1.0)
        else if (any_finite)
            data_max
        else
            1.0;

        return .{
            .lo = lo,
            .hi = hi,
            .has_finite = any_finite,
        };
    }

    /// Normalize a finite value into `[0.0, 1.0]`, honoring `diverging_center` when set.
    pub fn normalize(self: *const Heatmap, v: f64, lo: f64, hi: f64) f32 {
        if (!std.math.isFinite(v)) return 0.0;

        if (self.diverging_center) |center| {
            if (std.math.isFinite(center)) {
                const max_dist = @max(@abs(hi - center), @abs(lo - center));
                if (max_dist <= 0.0 or !std.math.isFinite(max_dist)) return 0.5;
                const t = 0.5 + 0.5 * ((v - center) / max_dist);
                return @floatCast(std.math.clamp(t, 0.0, 1.0));
            }
        }

        const span = hi - lo;
        if (span <= 0.0 or !std.math.isFinite(span)) return 0.5;
        const t = (v - lo) / span;
        return @floatCast(std.math.clamp(t, 0.0, 1.0));
    }

    fn valueAt(self: *const Heatmap, r: usize, c: usize) ?f64 {
        if (r >= self.rows or c >= self.cols) return null;
        const row_off = std.math.mul(usize, r, self.cols) catch return null;
        const idx = std.math.add(usize, row_off, c) catch return null;
        if (idx >= self.values.len) return null;
        const v = self.values[idx];
        if (!std.math.isFinite(v)) return null;
        return v;
    }

    fn shadeIndex(t: f32) usize {
        const clamped = if (std.math.isNan(t)) @as(f32, 0.0) else std.math.clamp(t, 0.0, 1.0);
        const scaled = @round(clamped * 4.0);
        return @min(@as(usize, @intFromFloat(scaled)), 4);
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const self: *const Heatmap = @ptrCast(@alignCast(ptr));
        var commands: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer commands.deinit(allocator);

        if (size.w == 0 or size.h == 0 or self.rows == 0 or self.cols == 0 or self.values.len == 0) {
            return commands.toOwnedSlice(allocator);
        }

        const domain = self.computeDomain();
        const grad = self.palette.gradient();

        // Reserve bottom row for column labels if present and vertical space permits.
        const show_col_labels = self.col_labels.len > 0 and size.h >= 2;
        const plot_h: usize = if (show_col_labels) size.h - 1 else size.h;

        // Reserve left gutter for row labels if present and horizontal space permits.
        const max_rlbl = self.maxRowLabelWidth();
        const gutter_w: usize = if (max_rlbl > 0 and size.w >= 4)
            @min(max_rlbl + 1, size.w / 2)
        else
            0;
        const plot_w: usize = size.w - gutter_w;
        if (plot_w == 0 or plot_h == 0) {
            return commands.toOwnedSlice(allocator);
        }

        // Determine display columns and per-column cell width.
        const cell_w: usize = switch (self.cell_mode) {
            .half_block => 1,
            .full, .shade => if (self.cols <= plot_w / 2) @as(usize, 2) else @as(usize, 1),
        };
        const disp_cols: usize = @min(self.cols, plot_w / cell_w);
        if (disp_cols == 0) {
            return commands.toOwnedSlice(allocator);
        }

        // Determine display rows.
        const disp_rows: usize = switch (self.cell_mode) {
            .half_block => @min((self.rows + 1) / 2, plot_h),
            .full, .shade => @min(self.rows, plot_h),
        };
        if (disp_rows == 0) {
            return commands.toOwnedSlice(allocator);
        }

        const has_lbl_style = !self.label_style.isEmpty();

        for (0..disp_rows) |ty| {
            // Map terminal row `ty` to source data row(s).
            const src_r0: usize = switch (self.cell_mode) {
                .half_block => if ((self.rows + 1) / 2 <= plot_h)
                    ty * 2
                else
                    (ty * self.rows) / disp_rows,
                .full, .shade => if (self.rows <= plot_h)
                    ty
                else
                    (ty * self.rows) / disp_rows,
            };

            // Optional row label in left gutter.
            if (gutter_w > 0 and src_r0 < self.row_labels.len) {
                const lbl = self.row_labels[src_r0];
                if (lbl.len > 0) {
                    const fitted = layout.sliceToCols(lbl, gutter_w - 1);
                    if (fitted.slice.len > 0) {
                        try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = @intCast(ty) } });
                        if (has_lbl_style) try commands.append(allocator, .{ .set_style = self.label_style });
                        try commands.append(allocator, .{ .draw_text = .{ .text = fitted.slice } });
                        if (has_lbl_style) try commands.append(allocator, .reset_attributes);
                    }
                }
            }

            // Render data cells for this terminal row.
            switch (self.cell_mode) {
                .half_block => {
                    const src_r1: usize = if ((self.rows + 1) / 2 <= plot_h)
                        src_r0 + 1
                    else
                        @min(src_r0 + 1, self.rows);

                    for (0..disp_cols) |cx| {
                        const src_c: usize = if (self.cols <= disp_cols)
                            cx
                        else
                            (cx * self.cols) / disp_cols;

                        const top_val = self.valueAt(src_r0, src_c);
                        const bot_val = self.valueAt(src_r1, src_c);

                        const x: u16 = @intCast(gutter_w + cx);
                        const y: u16 = @intCast(ty);

                        if (top_val != null and bot_val != null) {
                            const t_top = self.normalize(top_val.?, domain.lo, domain.hi);
                            const t_bot = self.normalize(bot_val.?, domain.lo, domain.hi);
                            const fg = grad.sample(t_top).toStyleColor();
                            const bg = grad.sample(t_bot).toStyleColor();
                            try commands.append(allocator, .{ .move_cursor = .{ .x = x, .y = y } });
                            try commands.append(allocator, .{ .set_style = .{ .fg = fg, .bg = bg } });
                            try commands.append(allocator, .{ .draw_text = .{ .text = "▀" } });
                            try commands.append(allocator, .reset_attributes);
                        } else if (top_val != null) {
                            const t_top = self.normalize(top_val.?, domain.lo, domain.hi);
                            const fg = grad.sample(t_top).toStyleColor();
                            try commands.append(allocator, .{ .move_cursor = .{ .x = x, .y = y } });
                            try commands.append(allocator, .{ .set_style = .{ .fg = fg } });
                            try commands.append(allocator, .{ .draw_text = .{ .text = "▀" } });
                            try commands.append(allocator, .reset_attributes);
                        } else if (bot_val != null) {
                            const t_bot = self.normalize(bot_val.?, domain.lo, domain.hi);
                            const fg = grad.sample(t_bot).toStyleColor();
                            try commands.append(allocator, .{ .move_cursor = .{ .x = x, .y = y } });
                            try commands.append(allocator, .{ .set_style = .{ .fg = fg } });
                            try commands.append(allocator, .{ .draw_text = .{ .text = "▄" } });
                            try commands.append(allocator, .reset_attributes);
                        }
                    }
                },
                .full => {
                    const glyph: []const u8 = if (cell_w == 2) "██" else "█";
                    for (0..disp_cols) |cx| {
                        const src_c: usize = if (self.cols <= disp_cols)
                            cx
                        else
                            (cx * self.cols) / disp_cols;

                        if (self.valueAt(src_r0, src_c)) |v| {
                            const t = self.normalize(v, domain.lo, domain.hi);
                            const fg = grad.sample(t).toStyleColor();
                            const x: u16 = @intCast(gutter_w + cx * cell_w);
                            const y: u16 = @intCast(ty);
                            try commands.append(allocator, .{ .move_cursor = .{ .x = x, .y = y } });
                            try commands.append(allocator, .{ .set_style = .{ .fg = fg } });
                            try commands.append(allocator, .{ .draw_text = .{ .text = glyph } });
                            try commands.append(allocator, .reset_attributes);
                        }
                    }
                },
                .shade => {
                    for (0..disp_cols) |cx| {
                        const src_c: usize = if (self.cols <= disp_cols)
                            cx
                        else
                            (cx * self.cols) / disp_cols;

                        if (self.valueAt(src_r0, src_c)) |v| {
                            const t = self.normalize(v, domain.lo, domain.hi);
                            const idx = shadeIndex(t);
                            const glyph = if (cell_w == 2) shade_glyphs_2[idx] else shade_glyphs_1[idx];
                            const x: u16 = @intCast(gutter_w + cx * cell_w);
                            const y: u16 = @intCast(ty);
                            try commands.append(allocator, .{ .move_cursor = .{ .x = x, .y = y } });
                            try commands.append(allocator, .{ .draw_text = .{ .text = glyph } });
                        }
                    }
                },
            }
        }

        // Optional column labels along the bottom row.
        if (show_col_labels) {
            const label_y: u16 = @intCast(plot_h);
            var next_free_x: usize = gutter_w;
            for (0..disp_cols) |cx| {
                const src_c: usize = if (self.cols <= disp_cols)
                    cx
                else
                    (cx * self.cols) / disp_cols;
                if (src_c >= self.col_labels.len) continue;
                const lbl = self.col_labels[src_c];
                if (lbl.len == 0) continue;

                const col_x = gutter_w + cx * cell_w;
                if (col_x < next_free_x or col_x >= size.w) continue;

                const fitted = layout.sliceToCols(lbl, size.w - col_x);
                if (fitted.slice.len == 0) continue;

                try commands.append(allocator, .{ .move_cursor = .{ .x = @intCast(col_x), .y = label_y } });
                if (has_lbl_style) try commands.append(allocator, .{ .set_style = self.label_style });
                try commands.append(allocator, .{ .draw_text = .{ .text = fitted.slice } });
                if (has_lbl_style) try commands.append(allocator, .reset_attributes);

                next_free_x = if (fitted.cols <= cell_w)
                    col_x + fitted.cols
                else
                    col_x + fitted.cols + 1;
            }
        }

        return commands.toOwnedSlice(allocator);
    }
};

// ─────────────────────────────────────────────────────────────
// Tests
// ─────────────────────────────────────────────────────────────

test "Heatmap half_block packs 2 rows per cell with TrueColor fg and bg" {
    const alloc = std.testing.allocator;

    // 4 rows x 3 cols -> 2 terminal rows in half_block mode
    const vals = [_]f64{
        0.0, 0.5, 1.0,
        1.0, 0.5, 0.0,
        0.2, 0.4, 0.8,
        0.9, 0.1, 0.3,
    };
    const hm = Heatmap.init(.{
        .values = &vals,
        .rows = 4,
        .cols = 3,
        .palette = .inferno,
        .cell_mode = .half_block,
    });

    try std.testing.expectEqual(@as(u16, 3), hm.localWidget().getPreferredWidth());
    try std.testing.expectEqual(@as(u16, 2), hm.localWidget().getPreferredHeight(80));

    const cmds = try hm.localWidget().view(.{ .w = 10, .h = 5 }, alloc);
    defer alloc.free(cmds);

    var half_block_count: usize = 0;
    var fg_bg_rgb_count: usize = 0;
    for (cmds) |cmd| {
        switch (cmd) {
            .draw_text => |dt| {
                if (std.mem.eql(u8, dt.text, "▀")) half_block_count += 1;
            },
            .set_style => |st| {
                if (st.fg != null and st.bg != null and st.fg.? == .rgb and st.bg.? == .rgb) {
                    fg_bg_rgb_count += 1;
                }
            },
            else => {},
        }
    }

    // 2 terminal rows * 3 cols = 6 half-block cells
    try std.testing.expectEqual(@as(usize, 6), half_block_count);
    try std.testing.expectEqual(@as(usize, 6), fg_bg_rgb_count);
}

test "Heatmap half_block handles odd row count without bogus bg" {
    const alloc = std.testing.allocator;

    // 3 rows x 2 cols -> row 0 pairs (r0, r1), row 1 has only r2 (fg only, bg == null)
    const vals = [_]f64{
        0.0, 1.0,
        0.5, 0.5,
        1.0, 0.0,
    };
    const hm = Heatmap.init(.{
        .values = &vals,
        .rows = 3,
        .cols = 2,
        .cell_mode = .half_block,
    });

    const cmds = try hm.localWidget().view(.{ .w = 6, .h = 4 }, alloc);
    defer alloc.free(cmds);

    var both_count: usize = 0;
    var fg_only_count: usize = 0;
    for (cmds) |cmd| {
        if (cmd == .set_style) {
            if (cmd.set_style.fg != null and cmd.set_style.bg != null) both_count += 1;
            if (cmd.set_style.fg != null and cmd.set_style.bg == null) fg_only_count += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 2), both_count);
    try std.testing.expectEqual(@as(usize, 2), fg_only_count);
}

test "Heatmap full cell mode uses 2-col wide blocks when space allows, 1-col when tight" {
    const alloc = std.testing.allocator;

    const vals = [_]f64{
        0.0, 0.5, 1.0,
        1.0, 0.5, 0.0,
    };
    const hm = Heatmap.init(.{
        .values = &vals,
        .rows = 2,
        .cols = 3,
        .palette = .phosphor,
        .cell_mode = .full,
    });

    // Wide viewport (w=10 >= cols*2=6) -> "██"
    const wide_cmds = try hm.localWidget().view(.{ .w = 10, .h = 4 }, alloc);
    defer alloc.free(wide_cmds);
    var double_blocks: usize = 0;
    for (wide_cmds) |cmd| {
        if (cmd == .draw_text and std.mem.eql(u8, cmd.draw_text.text, "██")) {
            double_blocks += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 6), double_blocks);

    // Narrow viewport (w=3 < cols*2=6) -> "█"
    const narrow_cmds = try hm.localWidget().view(.{ .w = 3, .h = 2 }, alloc);
    defer alloc.free(narrow_cmds);
    var single_blocks: usize = 0;
    for (narrow_cmds) |cmd| {
        if (cmd == .draw_text and std.mem.eql(u8, cmd.draw_text.text, "█")) {
            single_blocks += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 6), single_blocks);
}

test "Heatmap shade mode emits monochrome density glyphs without color styles" {
    const alloc = std.testing.allocator;

    const vals = [_]f64{ 0.0, 0.25, 0.5, 0.75, 1.0 };
    const hm = Heatmap.init(.{
        .values = &vals,
        .rows = 1,
        .cols = 5,
        .cell_mode = .shade,
    });

    const cmds = try hm.localWidget().view(.{ .w = 5, .h = 1 }, alloc);
    defer alloc.free(cmds);

    var glyphs: [5][]const u8 = undefined;
    var g_idx: usize = 0;
    for (cmds) |cmd| {
        try std.testing.expect(cmd != .set_style);
        if (cmd == .draw_text) {
            glyphs[g_idx] = cmd.draw_text.text;
            g_idx += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 5), g_idx);
    try std.testing.expectEqualStrings(" ", glyphs[0]);
    try std.testing.expectEqualStrings("░", glyphs[1]);
    try std.testing.expectEqualStrings("▒", glyphs[2]);
    try std.testing.expectEqualStrings("▓", glyphs[3]);
    try std.testing.expectEqualStrings("█", glyphs[4]);
}

test "Heatmap diverging_center normalizes symmetrically around midpoint" {
    const hm = Heatmap.init(.{
        .diverging_center = 0.0,
    });
    // Domain [-2, 10] -> max_dist = 10 -> 0.0 maps to 0.5, +10 maps to 1.0, -10 maps to 0.0
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), hm.normalize(0.0, -2.0, 10.0), 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), hm.normalize(10.0, -2.0, 10.0), 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.4), hm.normalize(-2.0, -2.0, 10.0), 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), hm.normalize(-10.0, -2.0, 10.0), 1e-5);
}

test "Heatmap row and column labels render within bounds" {
    const alloc = std.testing.allocator;

    const vals = [_]f64{
        1.0, 2.0,
        3.0, 4.0,
    };
    const rlabels = [_][]const u8{ "R0", "R1" };
    const clabels = [_][]const u8{ "C0", "C1" };
    const hm = Heatmap.init(.{
        .values = &vals,
        .rows = 2,
        .cols = 2,
        .row_labels = &rlabels,
        .col_labels = &clabels,
        .cell_mode = .full,
    });

    const cmds = try hm.localWidget().view(.{ .w = 20, .h = 5 }, alloc);
    defer alloc.free(cmds);

    var saw_r0 = false;
    var saw_r1 = false;
    var saw_c0 = false;
    var saw_c1 = false;
    for (cmds) |cmd| {
        if (cmd == .move_cursor) {
            try std.testing.expect(cmd.move_cursor.x < 20);
            try std.testing.expect(cmd.move_cursor.y < 5);
        }
        if (cmd == .draw_text) {
            if (std.mem.eql(u8, cmd.draw_text.text, "R0")) saw_r0 = true;
            if (std.mem.eql(u8, cmd.draw_text.text, "R1")) saw_r1 = true;
            if (std.mem.eql(u8, cmd.draw_text.text, "C0")) saw_c0 = true;
            if (std.mem.eql(u8, cmd.draw_text.text, "C1")) saw_c1 = true;
        }
    }
    try std.testing.expect(saw_r0);
    try std.testing.expect(saw_r1);
    try std.testing.expect(saw_c0);
    try std.testing.expect(saw_c1);
}

test "Heatmap edge cases: 0x0..3x3, empty, mismatched, NaN/Inf, node & nodeSized" {
    const alloc = std.testing.allocator;

    // Empty slice
    const empty_hm = Heatmap.init(.{});
    const empty_cmds = try empty_hm.localWidget().view(.{ .w = 10, .h = 10 }, alloc);
    defer alloc.free(empty_cmds);
    try std.testing.expectEqual(@as(usize, 0), empty_cmds.len);

    // Mismatched slice (rows*cols > values.len) + NaN/Inf values
    const tricky = [_]f64{
        std.math.nan(f64),
        std.math.inf(f64),
        -std.math.inf(f64),
        42.0,
        10.0,
    };
    const rlabels = [_][]const u8{ "RowA", "RowB", "RowC", "RowD" };
    const clabels = [_][]const u8{ "Col1", "Col2", "Col3" };
    const hm = Heatmap.init(.{
        .values = &tricky,
        .rows = 4,
        .cols = 3,
        .row_labels = &rlabels,
        .col_labels = &clabels,
        .min = std.math.nan(f64),
        .max = std.math.inf(f64),
    });

    // Test node() and nodeSized()
    const n1 = hm.node();
    try std.testing.expect(n1.content == .local_widget);
    const n2 = hm.nodeSized(.{ .w = .{ .fixed = 12 }, .h = .{ .fixed = 6 } });
    try std.testing.expectEqual(@as(u16, 12), n2.sizing.w.fixed);

    // Test tiny sizes 0x0 through 3x3 across all cell modes
    const modes = [_]Heatmap.CellMode{ .half_block, .full, .shade };
    for (modes) |mode| {
        var m_hm = hm;
        m_hm.cell_mode = mode;
        for (0..4) |w| {
            for (0..4) |h| {
                const cmds = try m_hm.localWidget().view(.{ .w = @intCast(w), .h = @intCast(h) }, alloc);
                defer alloc.free(cmds);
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
