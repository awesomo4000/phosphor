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

/// Single OHLC candlestick data point.
pub const Candle = struct {
    open: f64,
    high: f64,
    low: f64,
    close: f64,
    label: []const u8 = "",

    pub fn isFinite(self: Candle) bool {
        return std.math.isFinite(self.open) and
            std.math.isFinite(self.high) and
            std.math.isFinite(self.low) and
            std.math.isFinite(self.close);
    }

    pub fn isBullish(self: Candle) bool {
        return self.close >= self.open;
    }

    pub fn isDoji(self: Candle, span: f64) bool {
        const eps = 1e-12 * @max(1.0, @abs(span));
        return @abs(self.close - self.open) <= eps;
    }
};

/// OHLC candlestick chart widget rendered with sub-cell box-drawing wicks
/// (`│`, `╽`, `╿`, `╷`, `╵`) and open-close bodies (`┃` / `█`, `─` for doji).
pub const Candlestick = struct {
    candles: []const Candle = &.{},
    min: ?f64 = null,
    max: ?f64 = null,
    up_color: StyleColor = .{ .rgb = 0x33FF88 },
    down_color: StyleColor = .{ .rgb = 0xFF5566 },
    body_style: BodyStyle = .heavy_line,
    show_y_axis: bool = true,
    show_x_labels: bool = true,
    label_style: Style = .{ .dim = true },

    pub const BodyStyle = enum {
        /// Heavy vertical box-drawing body (`┃`) with seamless `╿`/`╽` wick transitions.
        heavy_line,
        /// Solid full-block body (`█`) with `▀`/`▄` half-block transitions.
        block,
    };

    pub const Options = struct {
        candles: []const Candle = &.{},
        min: ?f64 = null,
        max: ?f64 = null,
        up_color: StyleColor = .{ .rgb = 0x33FF88 },
        down_color: StyleColor = .{ .rgb = 0xFF5566 },
        body_style: BodyStyle = .heavy_line,
        show_y_axis: bool = true,
        show_x_labels: bool = true,
        label_style: Style = .{ .dim = true },
    };

    pub fn init(opts: Options) Candlestick {
        return .{
            .candles = opts.candles,
            .min = opts.min,
            .max = opts.max,
            .up_color = opts.up_color,
            .down_color = opts.down_color,
            .body_style = opts.body_style,
            .show_y_axis = opts.show_y_axis,
            .show_x_labels = opts.show_x_labels,
            .label_style = opts.label_style,
        };
    }

    pub fn localWidget(self: *const Candlestick) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
        };
    }

    pub fn node(self: *const Candlestick) LayoutNode {
        return self.nodeSized(.{
            .w = .{ .grow = .{} },
            .h = .{ .grow = .{} },
        });
    }

    pub fn nodeSized(self: *const Candlestick, sizing: Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    fn getPreferredWidth(ptr: *anyopaque) u16 {
        const self: *const Candlestick = @ptrCast(@alignCast(ptr));
        const gutter: usize = if (self.show_y_axis) 8 else 0;
        const body: usize = if (self.candles.len == 0) 8 else std.math.mul(usize, self.candles.len, 2) catch 65535;
        return @intCast(@min(@max(gutter +| body, 1), 65535));
    }

    fn getPreferredHeight(ptr: *anyopaque, _: u16) u16 {
        const self: *const Candlestick = @ptrCast(@alignCast(ptr));
        const extra: u16 = if (self.show_x_labels and self.hasAnyLabel(self.candles)) 1 else 0;
        return 10 + extra;
    }

    fn hasAnyLabel(_: *const Candlestick, slice: []const Candle) bool {
        for (slice) |c| {
            if (c.label.len > 0) return true;
        }
        return false;
    }

    const Domain = struct {
        lo: f64,
        hi: f64,
        has_finite: bool,
    };

    fn computeDomain(self: *const Candlestick, visible: []const Candle) Domain {
        var data_min: f64 = std.math.inf(f64);
        var data_max: f64 = -std.math.inf(f64);
        var any_finite = false;

        for (visible) |c| {
            if (!c.isFinite()) continue;
            const c_lo = @min(@min(c.open, c.close), @min(c.low, c.high));
            const c_hi = @max(@max(c.open, c.close), @max(c.low, c.high));
            if (c_lo < data_min) data_min = c_lo;
            if (c_hi > data_max) data_max = c_hi;
            any_finite = true;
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

        if (lo > hi) {
            return .{ .lo = hi, .hi = lo, .has_finite = any_finite };
        }
        return .{ .lo = lo, .hi = hi, .has_finite = any_finite };
    }

    fn mapSubY(v: f64, lo: f64, hi: f64, sub_h: usize) usize {
        if (sub_h <= 1) return 0;
        const span = hi - lo;
        const norm: f64 = if (span <= 0.0 or !std.math.isFinite(span))
            0.5
        else
            std.math.clamp((v - lo) / span, 0.0, 1.0);
        const scaled = @round((1.0 - norm) * @as(f64, @floatFromInt(sub_h - 1)));
        return @min(@as(usize, @intFromFloat(scaled)), sub_h - 1);
    }

    fn formatAxisValue(buf: []u8, raw: f64) []const u8 {
        const v = if (@abs(raw) < 1e-12) 0.0 else raw;
        const av = @abs(v);
        if (av >= 1_000_000.0) {
            return std.fmt.bufPrint(buf, "{d:.1}M", .{v / 1_000_000.0}) catch "";
        } else if (av >= 10_000.0) {
            return std.fmt.bufPrint(buf, "{d:.1}k", .{v / 1_000.0}) catch "";
        } else if (av >= 100.0) {
            return std.fmt.bufPrint(buf, "{d:.0}", .{v}) catch "";
        } else if (av >= 10.0) {
            return std.fmt.bufPrint(buf, "{d:.1}", .{v}) catch "";
        } else {
            return std.fmt.bufPrint(buf, "{d:.2}", .{v}) catch "";
        }
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const self: *const Candlestick = @ptrCast(@alignCast(ptr));
        var commands: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer commands.deinit(allocator);

        if (size.w == 0 or size.h == 0 or self.candles.len == 0) {
            return commands.toOwnedSlice(allocator);
        }

        // First determine if we can show X labels at the bottom row.
        const want_x_labels = self.show_x_labels and size.h >= 2 and self.hasAnyLabel(self.candles);
        const plot_h: usize = if (want_x_labels) size.h - 1 else size.h;
        if (plot_h == 0) return commands.toOwnedSlice(allocator);

        // Provisional visible slice for computing Y-axis domain/gutter width.
        // If Y-axis is shown, we'll refine visible slice after knowing `plot_w`.
        const approx_gutter: usize = if (self.show_y_axis and size.w >= 8) 7 else 0;
        const approx_plot_w: usize = size.w -| approx_gutter;
        const approx_vis = if (self.candles.len > approx_plot_w and approx_plot_w > 0)
            self.candles[self.candles.len - approx_plot_w ..]
        else
            self.candles;

        const domain = self.computeDomain(approx_vis);
        if (!domain.has_finite) {
            return commands.toOwnedSlice(allocator);
        }

        // Format Y-axis labels into stack buffers to determine exact gutter width.
        var max_buf: [24]u8 = undefined;
        var mid_buf: [24]u8 = undefined;
        var min_buf: [24]u8 = undefined;

        const max_str = formatAxisValue(&max_buf, domain.hi);
        const mid_str = formatAxisValue(&mid_buf, (domain.lo + domain.hi) * 0.5);
        const min_str = formatAxisValue(&min_buf, domain.lo);

        var max_y_lbl_w: usize = max_str.len;
        if (plot_h >= 3 and mid_str.len > max_y_lbl_w) max_y_lbl_w = mid_str.len;
        if (plot_h >= 2 and min_str.len > max_y_lbl_w) max_y_lbl_w = min_str.len;

        const draw_y_axis = self.show_y_axis and size.w >= 8 and (max_y_lbl_w + 2 <= size.w);
        const gutter_w: usize = if (draw_y_axis) max_y_lbl_w + 1 else 0;
        const plot_w: usize = size.w - gutter_w;
        if (plot_w == 0) return commands.toOwnedSlice(allocator);

        // Final visible candle slice (most recent candles when count > plot_w).
        const visible: []const Candle = if (self.candles.len > plot_w)
            self.candles[self.candles.len - plot_w ..]
        else
            self.candles;

        const has_lbl_style = !self.label_style.isEmpty();

        // Draw Y-axis labels (max / mid / min) and axis divider.
        if (draw_y_axis) {
            const label_col_w = gutter_w - 1;
            const axis_x: u16 = @intCast(label_col_w);

            // Top (max)
            try emitRightAlignedLabel(&commands, allocator, max_str, label_col_w, 0, self.label_style, has_lbl_style);

            // Middle (mid)
            if (plot_h >= 3) {
                const mid_y: u16 = @intCast(plot_h / 2);
                try emitRightAlignedLabel(&commands, allocator, mid_str, label_col_w, mid_y, self.label_style, has_lbl_style);
            }

            // Bottom (min)
            if (plot_h >= 2) {
                const min_y: u16 = @intCast(plot_h - 1);
                try emitRightAlignedLabel(&commands, allocator, min_str, label_col_w, min_y, self.label_style, has_lbl_style);
            }

            // Axis vertical rule
            for (0..plot_h) |ty| {
                try commands.append(allocator, .{ .move_cursor = .{ .x = axis_x, .y = @intCast(ty) } });
                if (has_lbl_style) try commands.append(allocator, .{ .set_style = self.label_style });
                try commands.append(allocator, .{ .draw_text = .{ .text = "│" } });
                if (has_lbl_style) try commands.append(allocator, .reset_attributes);
            }
        }

        // Compute horizontal step per candle and render each candle.
        const step: usize = @max(@as(usize, 1), plot_w / visible.len);
        const sub_h: usize = plot_h * 2;
        const span = domain.hi - domain.lo;

        var next_free_x: usize = gutter_w;

        for (visible, 0..) |c, i| {
            const col_x = gutter_w + i * step + (step - 1) / 2;
            if (col_x >= size.w) break;

            // Draw X label even if candle is NaN (if it has one and fits).
            if (want_x_labels and c.label.len > 0 and col_x >= next_free_x) {
                const fitted = layout.sliceToCols(c.label, size.w - col_x);
                if (fitted.slice.len > 0) {
                    try commands.append(allocator, .{ .move_cursor = .{ .x = @intCast(col_x), .y = @intCast(plot_h) } });
                    if (has_lbl_style) try commands.append(allocator, .{ .set_style = self.label_style });
                    try commands.append(allocator, .{ .draw_text = .{ .text = fitted.slice } });
                    if (has_lbl_style) try commands.append(allocator, .reset_attributes);
                    next_free_x = col_x + fitted.cols + 1;
                }
            }

            if (!c.isFinite()) continue;

            const body_hi = @max(c.open, c.close);
            const body_lo = @min(c.open, c.close);
            const wick_hi = @max(c.high, body_hi);
            const wick_lo = @min(c.low, body_lo);

            const w_top = mapSubY(wick_hi, domain.lo, domain.hi, sub_h);
            const w_bot = mapSubY(wick_lo, domain.lo, domain.hi, sub_h);
            const b_top = mapSubY(body_hi, domain.lo, domain.hi, sub_h);
            const b_bot = mapSubY(body_lo, domain.lo, domain.hi, sub_h);

            const is_doji = c.isDoji(span);
            const doji_row = b_top / 2;
            const candle_color = if (c.isBullish()) self.up_color else self.down_color;
            const candle_style: Style = .{ .fg = candle_color };

            const row_start = w_top / 2;
            const row_end = @min(w_bot / 2, plot_h - 1);

            for (row_start..row_end + 1) |ty| {
                const glyph: ?[]const u8 = if (is_doji and ty == doji_row)
                    "─"
                else blk: {
                    const top_s = ty * 2;
                    const bot_s = ty * 2 + 1;

                    const top_body = !is_doji and top_s >= b_top and top_s <= b_bot;
                    const bot_body = !is_doji and bot_s >= b_top and bot_s <= b_bot;
                    const top_wick = top_s >= w_top and top_s <= w_bot;
                    const bot_wick = bot_s >= w_top and bot_s <= w_bot;

                    break :blk selectGlyph(self.body_style, top_body, bot_body, top_wick, bot_wick);
                };

                if (glyph) |g| {
                    try commands.append(allocator, .{ .move_cursor = .{ .x = @intCast(col_x), .y = @intCast(ty) } });
                    try commands.append(allocator, .{ .set_style = candle_style });
                    try commands.append(allocator, .{ .draw_text = .{ .text = g } });
                    try commands.append(allocator, .reset_attributes);
                }
            }
        }

        return commands.toOwnedSlice(allocator);
    }

    fn selectGlyph(
        body_style: BodyStyle,
        top_body: bool,
        bot_body: bool,
        top_wick: bool,
        bot_wick: bool,
    ) ?[]const u8 {
        if (top_body and bot_body) {
            return switch (body_style) {
                .heavy_line => "┃",
                .block => "█",
            };
        }
        if (top_body and !bot_body) {
            if (bot_wick) {
                return switch (body_style) {
                    .heavy_line => "╿",
                    .block => "▀",
                };
            }
            return switch (body_style) {
                .heavy_line => "╹",
                .block => "▀",
            };
        }
        if (!top_body and bot_body) {
            if (top_wick) {
                return switch (body_style) {
                    .heavy_line => "╽",
                    .block => "▄",
                };
            }
            return switch (body_style) {
                .heavy_line => "╻",
                .block => "▄",
            };
        }
        // Wick-only cell
        if (top_wick and bot_wick) return "│";
        if (top_wick) return "╵";
        if (bot_wick) return "╷";
        return null;
    }

    fn emitRightAlignedLabel(
        commands: *std.ArrayListUnmanaged(DrawCommand),
        allocator: Allocator,
        text: []const u8,
        col_w: usize,
        y: u16,
        style: Style,
        has_style: bool,
    ) !void {
        if (text.len == 0 or col_w == 0) return;
        const fitted = layout.sliceToCols(text, col_w);
        if (fitted.slice.len == 0) return;
        const duped = try allocator.dupe(u8, fitted.slice);
        const x: u16 = @intCast(col_w - fitted.cols);
        try commands.append(allocator, .{ .move_cursor = .{ .x = x, .y = y } });
        if (has_style) try commands.append(allocator, .{ .set_style = style });
        try commands.append(allocator, .{ .draw_text = .{ .text = duped } });
        if (has_style) try commands.append(allocator, .reset_attributes);
    }
};

// ─────────────────────────────────────────────────────────────
// Tests
// ─────────────────────────────────────────────────────────────

test "Candlestick bullish, bearish, and doji candles render with proper colors and glyphs" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const candles = [_]Candle{
        // Bullish: open 100, close 120, low 90, high 130
        .{ .open = 100, .high = 130, .low = 90, .close = 120, .label = "M" },
        // Bearish: open 125, close 95, low 85, high 135
        .{ .open = 125, .high = 135, .low = 85, .close = 95, .label = "T" },
        // Doji: open == close == 110, low 95, high 125
        .{ .open = 110, .high = 125, .low = 95, .close = 110, .label = "W" },
    };

    const chart = Candlestick.init(.{
        .candles = &candles,
        .show_y_axis = true,
        .show_x_labels = true,
    });

    const cmds = try chart.localWidget().view(.{ .w = 30, .h = 12 }, alloc);

    var saw_up_color = false;
    var saw_down_color = false;
    var saw_body = false;
    var saw_wick = false;
    var saw_doji = false;
    var saw_x_m = false;
    var saw_x_t = false;
    var saw_x_w = false;

    for (cmds) |cmd| {
        switch (cmd) {
            .move_cursor => |mc| {
                try std.testing.expect(mc.x < 30);
                try std.testing.expect(mc.y < 12);
            },
            .set_style => |st| {
                if (st.fg) |fg| {
                    if (fg == .rgb and fg.rgb == 0x33FF88) saw_up_color = true;
                    if (fg == .rgb and fg.rgb == 0xFF5566) saw_down_color = true;
                }
            },
            .draw_text => |dt| {
                if (std.mem.eql(u8, dt.text, "┃") or std.mem.eql(u8, dt.text, "╿") or std.mem.eql(u8, dt.text, "╽")) {
                    saw_body = true;
                }
                if (std.mem.eql(u8, dt.text, "│") or std.mem.eql(u8, dt.text, "╷") or std.mem.eql(u8, dt.text, "╵")) {
                    saw_wick = true;
                }
                if (std.mem.eql(u8, dt.text, "─")) saw_doji = true;
                if (std.mem.eql(u8, dt.text, "M")) saw_x_m = true;
                if (std.mem.eql(u8, dt.text, "T")) saw_x_t = true;
                if (std.mem.eql(u8, dt.text, "W")) saw_x_w = true;
            },
            else => {},
        }
    }

    try std.testing.expect(saw_up_color);
    try std.testing.expect(saw_down_color);
    try std.testing.expect(saw_body);
    try std.testing.expect(saw_wick);
    try std.testing.expect(saw_doji);
    try std.testing.expect(saw_x_m);
    try std.testing.expect(saw_x_t);
    try std.testing.expect(saw_x_w);
}

test "Candlestick block body style and explicit min/max with zero leaks" {
    const alloc = std.testing.allocator;

    const candles = [_]Candle{
        .{ .open = 20, .high = 90, .low = 10, .close = 80 },
        .{ .open = 70, .high = 95, .low = 5, .close = 30 },
    };

    const chart = Candlestick.init(.{
        .candles = &candles,
        .min = 0.0,
        .max = 100.0,
        .body_style = .block,
        .show_y_axis = false,
        .show_x_labels = false,
    });

    // Without Y-axis labels, render allocates only the DrawCommand slice itself.
    const cmds = try chart.localWidget().view(.{ .w = 10, .h = 10 }, alloc);
    defer alloc.free(cmds);

    var saw_block = false;
    for (cmds) |cmd| {
        if (cmd == .draw_text and std.mem.eql(u8, cmd.draw_text.text, "█")) {
            saw_block = true;
        }
    }
    try std.testing.expect(saw_block);
}

test "Candlestick Y-axis min/mid/max gutter labels" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const candles = [_]Candle{
        .{ .open = 100, .high = 200, .low = 100, .close = 150 },
    };
    const chart = Candlestick.init(.{
        .candles = &candles,
        .show_y_axis = true,
        .show_x_labels = false,
    });

    const cmds = try chart.localWidget().view(.{ .w = 20, .h = 9 }, alloc);

    var saw_max = false;
    var saw_mid = false;
    var saw_min = false;
    for (cmds) |cmd| {
        if (cmd == .draw_text) {
            if (std.mem.eql(u8, cmd.draw_text.text, "200")) saw_max = true;
            if (std.mem.eql(u8, cmd.draw_text.text, "150")) saw_mid = true;
            if (std.mem.eql(u8, cmd.draw_text.text, "100")) saw_min = true;
        }
    }
    try std.testing.expect(saw_max);
    try std.testing.expect(saw_mid);
    try std.testing.expect(saw_min);
}

test "Candlestick edge cases: 0x0..3x3, empty, NaN/Inf, inverted candles, node & nodeSized" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // Empty slice
    const empty = Candlestick.init(.{});
    const empty_cmds = try empty.localWidget().view(.{ .w = 20, .h = 10 }, alloc);
    try std.testing.expectEqual(@as(usize, 0), empty_cmds.len);

    // All-NaN candles
    const all_nan = [_]Candle{
        .{ .open = std.math.nan(f64), .high = 10, .low = 5, .close = 8 },
        .{ .open = 5, .high = std.math.inf(f64), .low = 1, .close = 4 },
    };
    const nan_chart = Candlestick.init(.{ .candles = &all_nan });
    const nan_cmds = try nan_chart.localWidget().view(.{ .w = 20, .h = 10 }, alloc);
    try std.testing.expectEqual(@as(usize, 0), nan_cmds.len);

    // Mix of NaN, inverted (high < low), equal-price, and normal candles
    const mixed = [_]Candle{
        .{ .open = std.math.nan(f64), .high = 10, .low = 5, .close = 8, .label = "bad" },
        .{ .open = 50, .high = 40, .low = 60, .close = 55, .label = "inv" }, // inverted high/low
        .{ .open = 50, .high = 50, .low = 50, .close = 50, .label = "flat" },
        .{ .open = 45, .high = 70, .low = 35, .close = 65, .label = "ok" },
    };
    const chart = Candlestick.init(.{ .candles = &mixed });

    // node() and nodeSized()
    const n1 = chart.node();
    try std.testing.expect(n1.content == .local_widget);
    const n2 = chart.nodeSized(.{ .w = .{ .fixed = 24 }, .h = .{ .fixed = 8 } });
    try std.testing.expectEqual(@as(u16, 24), n2.sizing.w.fixed);

    // 0x0 through 3x3 viewports must never panic or draw out of bounds
    for (0..4) |w| {
        for (0..4) |h| {
            const cmds = try chart.localWidget().view(.{ .w = @intCast(w), .h = @intCast(h) }, alloc);
            for (cmds) |cmd| {
                if (cmd == .move_cursor) {
                    try std.testing.expect(cmd.move_cursor.x < w);
                    try std.testing.expect(cmd.move_cursor.y < h);
                }
            }
        }
    }
}
