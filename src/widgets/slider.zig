const std = @import("std");
const Allocator = std.mem.Allocator;
const layout = @import("../layout.zig");
const render_commands = @import("../render_commands.zig");
const Key = @import("thermite").terminal.Key;

const LayoutNode = layout.LayoutNode;
const LocalWidgetVTable = layout.LocalWidgetVTable;
const LayoutSize = layout.Size;
const Sizing = layout.Sizing;
const DrawCommand = render_commands.DrawCommand;
const Style = render_commands.Style;

/// Reusable horizontal slider widget with keyboard & mouse support,
/// fixed-width numeric readout, and optional bipolar zero-centered fill.
pub const Slider = struct {
    min: f64 = 0.0,
    max: f64 = 1.0,
    value: f64 = 0.0,
    step: f64 = 0.05,
    label: []const u8 = "",
    unit: []const u8 = "",
    bipolar_zero: bool = false,
    focused: bool = false,
    hovered: bool = false,
    dragging: bool = false,
    last_width: u16 = 0,

    label_style: Style = .{},
    track_style: Style = .{ .dim = true },
    fill_style: Style = .{ .fg = .{ .ansi = .light_cyan } },
    neg_fill_style: Style = .{ .fg = .{ .ansi = .light_magenta } },
    thumb_style: Style = .{ .fg = .{ .ansi = .white } },
    value_style: Style = .{},

    pub const Options = struct {
        min: f64 = 0.0,
        max: f64 = 1.0,
        value: f64 = 0.0,
        step: f64 = 0.05,
        label: []const u8 = "",
        unit: []const u8 = "",
        bipolar_zero: bool = false,
        focused: bool = false,
        hovered: bool = false,
        dragging: bool = false,
        label_style: Style = .{},
        track_style: Style = .{ .dim = true },
        fill_style: Style = .{ .fg = .{ .ansi = .light_cyan } },
        neg_fill_style: Style = .{ .fg = .{ .ansi = .light_magenta } },
        thumb_style: Style = .{ .fg = .{ .ansi = .white } },
        value_style: Style = .{},
    };

    const TrackLayout = struct {
        show_label: bool,
        label_cols: usize,
        track_start: usize,
        track_w: usize,
        show_value: bool,
        value_start: usize,
        num_w: usize,
    };

    pub fn init(opts: Options) Slider {
        const safe_min = if (std.math.isFinite(opts.min)) opts.min else 0.0;
        const safe_max_raw = if (std.math.isFinite(opts.max)) opts.max else 1.0;
        const lo = @min(safe_min, safe_max_raw);
        const hi = @max(safe_min, safe_max_raw);
        const safe_step = if (std.math.isFinite(opts.step) and opts.step > 0.0) opts.step else 0.05;

        var s: Slider = .{
            .min = lo,
            .max = hi,
            .value = lo,
            .step = safe_step,
            .label = opts.label,
            .unit = opts.unit,
            .bipolar_zero = opts.bipolar_zero,
            .focused = opts.focused,
            .hovered = opts.hovered,
            .dragging = opts.dragging,
            .last_width = 0,
            .label_style = opts.label_style,
            .track_style = opts.track_style,
            .fill_style = opts.fill_style,
            .neg_fill_style = opts.neg_fill_style,
            .thumb_style = opts.thumb_style,
            .value_style = opts.value_style,
        };
        if (std.math.isFinite(opts.value)) {
            s.setValue(opts.value);
        } else {
            s.setValue(0.0);
        }
        return s;
    }

    /// Set the slider value, clamping to `[min, max]` and ignoring NaN/Inf.
    pub fn setValue(self: *Slider, v: f64) void {
        if (!std.math.isFinite(v)) return;
        const lo = @min(self.min, self.max);
        const hi = @max(self.min, self.max);
        const clamped = std.math.clamp(v, lo, hi);
        // Normalize -0.0 to +0.0 so formatted output never shows "-0.00".
        self.value = if (clamped == 0.0) 0.0 else clamped;
    }

    /// Adjust the slider value by `steps * self.step`.
    pub fn nudge(self: *Slider, steps: f64) void {
        if (!std.math.isFinite(steps) or !std.math.isFinite(self.step)) return;
        self.setValue(self.value + steps * self.step);
    }

    /// Map a widget-local mouse X coordinate within the track region to `[min, max]`.
    /// If `widget_w == 0`, falls back to `self.last_width` recorded during the last render.
    pub fn setFromLocalX(self: *Slider, local_x: u16, widget_w: u16) void {
        const eff_w: u16 = if (widget_w > 0) widget_w else self.last_width;
        if (eff_w == 0) return;

        const lay = self.computeLayout(eff_w);
        if (lay.track_w == 0) return;

        const lo = @min(self.min, self.max);
        const hi = @max(self.min, self.max);
        if (hi <= lo) {
            self.setValue(lo);
            return;
        }

        const x: usize = local_x;
        const track_end = lay.track_start + lay.track_w - 1;
        const ratio: f64 = if (x <= lay.track_start or lay.track_w <= 1)
            0.0
        else if (x >= track_end)
            1.0
        else
            @as(f64, @floatFromInt(x - lay.track_start)) / @as(f64, @floatFromInt(lay.track_w - 1));

        self.setValue(lo + ratio * (hi - lo));
    }

    /// Handle keyboard adjustments. Returns true if the slider value changed.
    pub fn handleKey(self: *Slider, key: Key) bool {
        const prev = self.value;
        switch (key) {
            .left => self.nudge(-1.0),
            .right => self.nudge(1.0),
            .home => self.setValue(@min(self.min, self.max)),
            .end => self.setValue(@max(self.min, self.max)),
            .char => |c| switch (c) {
                '-' => self.nudge(-1.0),
                '+', '=' => self.nudge(1.0),
                '0' => self.setValue(0.0),
                else => return false,
            },
            else => return false,
        }
        return self.value != prev;
    }

    pub fn isBipolar(self: *const Slider) bool {
        const lo = @min(self.min, self.max);
        const hi = @max(self.min, self.max);
        return self.bipolar_zero and lo < 0.0 and hi > 0.0;
    }

    pub fn activeThumbStyle(self: *const Slider) Style {
        var st = self.thumb_style;
        if (self.dragging) {
            st.bold = true;
            st.reverse = true;
            st.fg = .{ .ansi = .yellow };
        } else if (self.focused) {
            st.bold = true;
            st.fg = .{ .ansi = .yellow };
        } else if (self.hovered) {
            st.bold = true;
        }
        return st;
    }

    pub fn localWidget(self: *const Slider) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
        };
    }

    pub fn node(self: *const Slider) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .fixed = 1 } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn nodeSized(self: *const Slider, sizing: Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn measureWidth(self: *const Slider) u16 {
        const label_cols: usize = layout.utf8ColumnCount(self.label);
        const label_prefix: usize = if (label_cols > 0) label_cols + 1 else 0;
        const unit_cols: usize = layout.utf8ColumnCount(self.unit);
        const readout_suffix: usize = 1 + self.readoutNumWidth() + unit_cols;
        const min_track: usize = 12;
        return @intCast(@min(label_prefix + min_track + readout_suffix, 65535));
    }

    fn getPreferredWidth(ptr: *anyopaque) u16 {
        const self: *const Slider = @ptrCast(@alignCast(ptr));
        return self.measureWidth();
    }

    fn getPreferredHeight(_: *anyopaque, _: u16) u16 {
        return 1;
    }

    fn readoutNumWidth(self: *const Slider) usize {
        const lo = if (std.math.isFinite(self.min)) self.min else 0.0;
        const hi = if (std.math.isFinite(self.max)) self.max else 1.0;
        var buf_min: [32]u8 = undefined;
        var buf_max: [32]u8 = undefined;
        const min_s = std.fmt.bufPrint(&buf_min, "{d: >6.2}", .{lo}) catch "  0.00";
        const max_s = std.fmt.bufPrint(&buf_max, "{d: >6.2}", .{hi}) catch "  1.00";
        return @max(@as(usize, 6), @max(min_s.len, max_s.len));
    }

    fn computeLayout(self: *const Slider, widget_w: u16) TrackLayout {
        const w: usize = widget_w;
        if (w == 0) {
            return .{
                .show_label = false,
                .label_cols = 0,
                .track_start = 0,
                .track_w = 0,
                .show_value = false,
                .value_start = 0,
                .num_w = 6,
            };
        }

        const label_cols: usize = layout.utf8ColumnCount(self.label);
        const label_prefix: usize = if (label_cols > 0) label_cols + 1 else 0;
        const unit_cols: usize = layout.utf8ColumnCount(self.unit);
        const num_w = self.readoutNumWidth();
        const readout_suffix: usize = 1 + num_w + unit_cols;

        if (w >= label_prefix + 1 + readout_suffix) {
            const track_w = w - label_prefix - readout_suffix;
            return .{
                .show_label = label_cols > 0,
                .label_cols = label_cols,
                .track_start = label_prefix,
                .track_w = track_w,
                .show_value = true,
                .value_start = label_prefix + track_w + 1,
                .num_w = num_w,
            };
        }

        if (label_cols > 0 and w >= label_prefix + 1) {
            return .{
                .show_label = true,
                .label_cols = label_cols,
                .track_start = label_prefix,
                .track_w = w - label_prefix,
                .show_value = false,
                .value_start = w,
                .num_w = num_w,
            };
        }

        return .{
            .show_label = false,
            .label_cols = 0,
            .track_start = 0,
            .track_w = w,
            .show_value = false,
            .value_start = w,
            .num_w = num_w,
        };
    }

    fn valueToCol(self: *const Slider, v: f64, track_w: usize) usize {
        if (track_w <= 1) return 0;
        const lo = @min(self.min, self.max);
        const hi = @max(self.min, self.max);
        if (hi <= lo or !std.math.isFinite(v)) return 0;
        const t = std.math.clamp((v - lo) / (hi - lo), 0.0, 1.0);
        const col_f = @round(t * @as(f64, @floatFromInt(track_w - 1)));
        return @min(@as(usize, @intFromFloat(col_f)), track_w - 1);
    }

    fn applyStyle(
        commands: *std.ArrayListUnmanaged(DrawCommand),
        allocator: Allocator,
        style: Style,
        active: *?Style,
    ) !void {
        if (active.*) |cur| {
            if (std.meta.eql(cur, style)) return;
        }
        if (style.isEmpty()) {
            if (active.* != null) {
                try commands.append(allocator, .reset_attributes);
                active.* = null;
            }
        } else {
            try commands.append(allocator, .{ .set_style = style });
            active.* = style;
        }
    }

    fn formatReadout(self: *const Slider, val: f64, num_w: usize, allocator: Allocator) ![]u8 {
        const display_val: f64 = if (std.math.isFinite(val))
            (if (val == 0.0) 0.0 else val)
        else
            0.0;

        var raw_buf: [64]u8 = undefined;
        const raw_num = std.fmt.bufPrint(&raw_buf, "{d: >6.2}", .{display_val}) catch "  0.00";
        const pad = if (num_w > raw_num.len) num_w - raw_num.len else 0;

        const out = try allocator.alloc(u8, pad + raw_num.len + self.unit.len);
        @memset(out[0..pad], ' ');
        @memcpy(out[pad .. pad + raw_num.len], raw_num);
        if (self.unit.len > 0) {
            @memcpy(out[pad + raw_num.len ..], self.unit);
        }
        return out;
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const self: *Slider = @ptrCast(@alignCast(ptr));
        self.last_width = size.w;

        var commands: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer commands.deinit(allocator);

        if (size.w == 0 or size.h == 0) {
            return commands.toOwnedSlice(allocator);
        }

        const lay = self.computeLayout(size.w);
        var active_style: ?Style = null;

        const clamped_val = blk: {
            const lo = @min(self.min, self.max);
            const hi = @max(self.min, self.max);
            const v = if (std.math.isFinite(self.value)) self.value else lo;
            break :blk std.math.clamp(v, lo, hi);
        };

        // 1. Optional leading label
        if (lay.show_label) {
            try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = 0 } });
            try applyStyle(&commands, allocator, self.label_style, &active_style);
            try commands.append(allocator, .{ .draw_text = .{ .text = self.label } });
        }

        // 2. Track with fill, optional bipolar zero tick, and thumb
        if (lay.track_w > 0) {
            const thumb_col = self.valueToCol(clamped_val, lay.track_w);
            const bipolar = self.isBipolar();
            const zero_col = if (bipolar) self.valueToCol(0.0, lay.track_w) else 0;
            const thumb_st = self.activeThumbStyle();

            try commands.append(allocator, .{ .move_cursor = .{ .x = @intCast(lay.track_start), .y = 0 } });
            for (0..lay.track_w) |i| {
                const cell: struct { glyph: []const u8, style: Style } = if (i == thumb_col)
                    .{ .glyph = "●", .style = thumb_st }
                else if (bipolar) blk: {
                    if (i == zero_col) {
                        break :blk .{ .glyph = "│", .style = self.track_style };
                    } else if (clamped_val > 0.0 and i > zero_col and i < thumb_col) {
                        break :blk .{ .glyph = "━", .style = self.fill_style };
                    } else if (clamped_val < 0.0 and i > thumb_col and i < zero_col) {
                        break :blk .{ .glyph = "━", .style = self.neg_fill_style };
                    } else {
                        break :blk .{ .glyph = "─", .style = self.track_style };
                    }
                } else blk: {
                    if (i < thumb_col) {
                        break :blk .{ .glyph = "━", .style = self.fill_style };
                    } else {
                        break :blk .{ .glyph = "─", .style = self.track_style };
                    }
                };

                try applyStyle(&commands, allocator, cell.style, &active_style);
                try commands.append(allocator, .{ .draw_text = .{ .text = cell.glyph } });
            }
        }

        // 3. Fixed-width numeric value readout + unit
        if (lay.show_value and lay.value_start < size.w) {
            const readout = try self.formatReadout(clamped_val, lay.num_w, allocator);
            errdefer allocator.free(readout);
            try commands.append(allocator, .{ .move_cursor = .{ .x = @intCast(lay.value_start), .y = 0 } });
            try applyStyle(&commands, allocator, self.value_style, &active_style);
            try commands.append(allocator, .{ .draw_text = .{ .text = readout } });
        }

        if (active_style != null) {
            try commands.append(allocator, .reset_attributes);
        }

        return commands.toOwnedSlice(allocator);
    }
};

// ─────────────────────────────────────────────────────────────
// Tests
// ─────────────────────────────────────────────────────────────

test "Slider clamping, NaN/Inf safety, and nudge" {
    var s = Slider.init(.{
        .min = 0.0,
        .max = 10.0,
        .value = 5.0,
        .step = 0.5,
    });
    try std.testing.expectEqual(@as(f64, 5.0), s.value);

    // Clamping bounds
    s.setValue(-5.0);
    try std.testing.expectEqual(@as(f64, 0.0), s.value);
    s.setValue(42.0);
    try std.testing.expectEqual(@as(f64, 10.0), s.value);

    // NaN / Inf ignored
    s.setValue(3.5);
    s.setValue(std.math.nan(f64));
    try std.testing.expectEqual(@as(f64, 3.5), s.value);
    s.setValue(std.math.inf(f64));
    try std.testing.expectEqual(@as(f64, 3.5), s.value);
    s.setValue(-std.math.inf(f64));
    try std.testing.expectEqual(@as(f64, 3.5), s.value);

    // Nudge forward/backward and clamp
    s.nudge(2.0);
    try std.testing.expectApproxEqAbs(@as(f64, 4.5), s.value, 1e-9);
    s.nudge(-100.0);
    try std.testing.expectEqual(@as(f64, 0.0), s.value);
    s.nudge(std.math.nan(f64));
    try std.testing.expectEqual(@as(f64, 0.0), s.value);

    // Init with NaN clamps safely
    const nan_init = Slider.init(.{ .min = -2.0, .max = 2.0, .value = std.math.nan(f64) });
    try std.testing.expectEqual(@as(f64, 0.0), nan_init.value);
}

test "Slider handleKey supports arrows, +/-/=, home/end, and 0 reset" {
    var s = Slider.init(.{
        .min = -1.0,
        .max = 1.0,
        .value = 0.0,
        .step = 0.25,
    });

    try std.testing.expect(s.handleKey(.right));
    try std.testing.expectApproxEqAbs(@as(f64, 0.25), s.value, 1e-9);

    try std.testing.expect(s.handleKey(.{ .char = '+' }));
    try std.testing.expectApproxEqAbs(@as(f64, 0.5), s.value, 1e-9);

    try std.testing.expect(s.handleKey(.{ .char = '=' }));
    try std.testing.expectApproxEqAbs(@as(f64, 0.75), s.value, 1e-9);

    try std.testing.expect(s.handleKey(.left));
    try std.testing.expectApproxEqAbs(@as(f64, 0.5), s.value, 1e-9);

    try std.testing.expect(s.handleKey(.{ .char = '-' }));
    try std.testing.expectApproxEqAbs(@as(f64, 0.25), s.value, 1e-9);

    try std.testing.expect(s.handleKey(.end));
    try std.testing.expectEqual(@as(f64, 1.0), s.value);
    // Already at max -> no change
    try std.testing.expect(!s.handleKey(.right));

    try std.testing.expect(s.handleKey(.home));
    try std.testing.expectEqual(@as(f64, -1.0), s.value);
    // Already at min -> no change
    try std.testing.expect(!s.handleKey(.left));

    // '0' resets to 0.0 clamped to [min, max]
    try std.testing.expect(s.handleKey(.{ .char = '0' }));
    try std.testing.expectEqual(@as(f64, 0.0), s.value);
    // Pressing '0' again returns false
    try std.testing.expect(!s.handleKey(.{ .char = '0' }));

    // Unhandled key returns false
    try std.testing.expect(!s.handleKey(.{ .char = 'x' }));
    try std.testing.expect(!s.handleKey(.enter));

    // Positive-only range clamps '0' reset to min
    var pos = Slider.init(.{ .min = 2.0, .max = 5.0, .value = 4.0 });
    try std.testing.expect(pos.handleKey(.{ .char = '0' }));
    try std.testing.expectEqual(@as(f64, 2.0), pos.value);
}

test "Slider setFromLocalX maps track coordinates and uses last_width fallback" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var s = Slider.init(.{
        .min = 0.0,
        .max = 100.0,
        .value = 0.0,
        .label = "Vol",
        .unit = "%",
    });

    // Render at width 23: "Vol" (3) + ' ' (1) + track (11) + ' ' (1) + "  0.00%" (7) = 23
    // Track spans columns 4..14 (width 11, center at col 9)
    _ = try s.localWidget().view(.{ .w = 23, .h = 1 }, alloc);
    try std.testing.expectEqual(@as(u16, 23), s.last_width);

    // Click at track start (x = 4) -> min (0)
    s.setFromLocalX(4, 23);
    try std.testing.expectApproxEqAbs(@as(f64, 0.0), s.value, 1e-9);

    // Click to the left of track (x = 0) -> clamps to min (0)
    s.setFromLocalX(0, 23);
    try std.testing.expectApproxEqAbs(@as(f64, 0.0), s.value, 1e-9);

    // Click at exact center (x = 9) -> 50.0
    s.setFromLocalX(9, 23);
    try std.testing.expectApproxEqAbs(@as(f64, 50.0), s.value, 1e-9);

    // Click at track end (x = 14) -> max (100.0)
    s.setFromLocalX(14, 23);
    try std.testing.expectApproxEqAbs(@as(f64, 100.0), s.value, 1e-9);

    // Click past track end (x = 22) -> clamps to max (100.0)
    s.setFromLocalX(22, 23);
    try std.testing.expectApproxEqAbs(@as(f64, 100.0), s.value, 1e-9);

    // Passing widget_w = 0 falls back to last_width (23)
    s.setFromLocalX(9, 0);
    try std.testing.expectApproxEqAbs(@as(f64, 50.0), s.value, 1e-9);
}

test "Slider renders unipolar track, readout, and interactive thumb highlights" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var s = Slider.init(.{
        .min = 0.0,
        .max = 1.0,
        .value = 0.5,
        .label = "Gain",
        .unit = "x",
        .focused = true,
    });

    const vtable = s.localWidget();
    try std.testing.expectEqual(@as(u16, 1), vtable.getPreferredHeight(80));
    try std.testing.expect(vtable.getPreferredWidth() >= 20);

    const n = s.node();
    try std.testing.expectEqual(@as(u16, 1), n.sizing.h.fixed);
    const ns = s.nodeSized(.{ .w = .{ .fixed = 30 }, .h = .{ .fixed = 1 } });
    try std.testing.expectEqual(@as(u16, 30), ns.sizing.w.fixed);

    const cmds = try vtable.view(.{ .w = 24, .h = 1 }, alloc);

    var saw_label = false;
    var saw_readout = false;
    var filled_count: usize = 0;
    var empty_count: usize = 0;
    var thumb_count: usize = 0;
    var thumb_bold = false;

    var cur_style: Style = .{};
    for (cmds) |cmd| {
        switch (cmd) {
            .set_style => |st| cur_style = st,
            .reset_attributes => cur_style = .{},
            .draw_text => |t| {
                if (std.mem.eql(u8, t.text, "Gain")) saw_label = true;
                if (std.mem.eql(u8, t.text, "  0.50x")) saw_readout = true;
                if (std.mem.eql(u8, t.text, "━")) filled_count += 1;
                if (std.mem.eql(u8, t.text, "─")) empty_count += 1;
                if (std.mem.eql(u8, t.text, "●")) {
                    thumb_count += 1;
                    thumb_bold = cur_style.bold;
                }
            },
            else => {},
        }
    }

    try std.testing.expect(saw_label);
    try std.testing.expect(saw_readout);
    try std.testing.expectEqual(@as(usize, 1), thumb_count);
    try std.testing.expect(thumb_bold);
    try std.testing.expect(filled_count > 0);
    try std.testing.expect(empty_count > 0);

    // Dragging adds reverse highlight on top of bold
    s.dragging = true;
    try std.testing.expect(s.activeThumbStyle().reverse);
    try std.testing.expect(s.activeThumbStyle().bold);
}

test "Slider bipolar_zero fills outward from 0.0 with distinct positive and negative styles" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const pos_style: Style = .{ .fg = .{ .ansi = .light_green } };
    const neg_style: Style = .{ .fg = .{ .ansi = .light_red } };

    var s = Slider.init(.{
        .min = -1.0,
        .max = 1.0,
        .value = 0.75,
        .bipolar_zero = true,
        .fill_style = pos_style,
        .neg_fill_style = neg_style,
    });
    try std.testing.expect(s.isBipolar());

    // Positive side: zero tick '│' visible, positive fill uses fill_style
    const pos_cmds = try s.localWidget().view(.{ .w = 24, .h = 1 }, alloc);
    var saw_zero_tick = false;
    var pos_fill_cells: usize = 0;
    var neg_fill_cells: usize = 0;
    var cur_style: Style = .{};
    for (pos_cmds) |cmd| {
        switch (cmd) {
            .set_style => |st| cur_style = st,
            .reset_attributes => cur_style = .{},
            .draw_text => |t| {
                if (std.mem.eql(u8, t.text, "│")) saw_zero_tick = true;
                if (std.mem.eql(u8, t.text, "━")) {
                    if (std.meta.eql(cur_style, pos_style)) pos_fill_cells += 1;
                    if (std.meta.eql(cur_style, neg_style)) neg_fill_cells += 1;
                }
            },
            else => {},
        }
    }
    try std.testing.expect(saw_zero_tick);
    try std.testing.expect(pos_fill_cells > 0);
    try std.testing.expectEqual(@as(usize, 0), neg_fill_cells);

    // Negative side: zero tick '│' visible, negative fill uses neg_fill_style
    s.setValue(-0.75);
    const neg_cmds = try s.localWidget().view(.{ .w = 24, .h = 1 }, alloc);
    saw_zero_tick = false;
    pos_fill_cells = 0;
    neg_fill_cells = 0;
    cur_style = .{};
    for (neg_cmds) |cmd| {
        switch (cmd) {
            .set_style => |st| cur_style = st,
            .reset_attributes => cur_style = .{},
            .draw_text => |t| {
                if (std.mem.eql(u8, t.text, "│")) saw_zero_tick = true;
                if (std.mem.eql(u8, t.text, "━")) {
                    if (std.meta.eql(cur_style, pos_style)) pos_fill_cells += 1;
                    if (std.meta.eql(cur_style, neg_style)) neg_fill_cells += 1;
                }
            },
            else => {},
        }
    }
    try std.testing.expect(saw_zero_tick);
    try std.testing.expectEqual(@as(usize, 0), pos_fill_cells);
    try std.testing.expect(neg_fill_cells > 0);

    // At exactly 0.0: thumb sits on zero, no fill cells
    s.setValue(0.0);
    const zero_cmds = try s.localWidget().view(.{ .w = 24, .h = 1 }, alloc);
    var zero_fill_cells: usize = 0;
    var zero_thumbs: usize = 0;
    for (zero_cmds) |cmd| {
        if (cmd == .draw_text) {
            if (std.mem.eql(u8, cmd.draw_text.text, "━")) zero_fill_cells += 1;
            if (std.mem.eql(u8, cmd.draw_text.text, "●")) zero_thumbs += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 0), zero_fill_cells);
    try std.testing.expectEqual(@as(usize, 1), zero_thumbs);
}

test "Slider handles degenerate sizes 0x0..3x3 and narrow widths with zero leaks" {
    const sizes = [_]LayoutSize{
        .{ .w = 0, .h = 0 },
        .{ .w = 0, .h = 3 },
        .{ .w = 3, .h = 0 },
        .{ .w = 1, .h = 1 },
        .{ .w = 2, .h = 2 },
        .{ .w = 3, .h = 3 },
        .{ .w = 5, .h = 1 },
        .{ .w = 8, .h = 1 },
        .{ .w = 12, .h = 1 },
        .{ .w = 40, .h = 1 },
    };

    var s = Slider.init(.{
        .min = -10.0,
        .max = 10.0,
        .value = -3.25,
        .label = "Pan",
        .unit = "dB",
        .bipolar_zero = true,
        .hovered = true,
    });

    for (sizes) |sz| {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        const alloc = arena.allocator();

        const cmds = try s.localWidget().view(sz, alloc);
        try std.testing.expectEqual(sz.w, s.last_width);
        if (sz.w == 0 or sz.h == 0) {
            try std.testing.expectEqual(@as(usize, 0), cmds.len);
        } else {
            try std.testing.expect(cmds.len > 0);
        }

        // setFromLocalX never panics even at degenerate widths
        s.setFromLocalX(0, sz.w);
        s.setFromLocalX(sz.w, sz.w);
        s.setFromLocalX(100, sz.w);
    }

    // Zero-span range (min == max) and bipolar_zero with non-crossing range
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var flat = Slider.init(.{ .min = 5.0, .max = 5.0, .value = 5.0, .bipolar_zero = true });
    try std.testing.expect(!flat.isBipolar());
    flat.setFromLocalX(10, 20);
    try std.testing.expectEqual(@as(f64, 5.0), flat.value);
    const fcmds = try flat.localWidget().view(.{ .w = 20, .h = 1 }, alloc);
    try std.testing.expect(fcmds.len > 0);
}
