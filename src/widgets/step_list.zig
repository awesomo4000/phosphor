//! General-purpose, zero-allocation live checklist and step-progress widget (`StepList`).
//!
//! Operates directly over a borrowed `[]const Step` slice and renders one clean row per step:
//! status glyph (`○` / braille spinner `⠋..` / `✓` / `✗` / `–`), label, optional muted detail,
//! and optional right-aligned compact elapsed time (e.g. `1.4s`).
//!
//! Gracefully degrades down to `0x0..3x3` with smart ellipsis (`…`) truncation and zero
//! per-string heap allocations during rendering.

const std = @import("std");
const Allocator = std.mem.Allocator;
const layout = @import("../layout.zig");
const render_commands = @import("../render_commands.zig");

const LayoutNode = layout.LayoutNode;
const LocalWidgetVTable = layout.LocalWidgetVTable;
const LayoutSize = layout.Size;
const DrawCommand = render_commands.DrawCommand;
const Style = render_commands.Style;
const StyleColor = render_commands.StyleColor;

const SPINNER_FRAMES = [_][]const u8{ "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" };

const GLYPH_PENDING = "○";
const GLYPH_DONE = "✓";
const GLYPH_FAILED = "✗";
const GLYPH_SKIPPED = "–";
const ELLIPSIS = "…";

// Comptime static formatting tables for `elapsed_s` so rendering never allocates
// per-command text strings (zero leaks under `std.testing.allocator`).
const ElapsedTenthsTable = struct {
    buf: [1000 * 5]u8,
    lens: [1000]u8,
};

const ELAPSED_TENTHS: ElapsedTenthsTable = blk: {
    @setEvalBranchQuota(20000);
    var t: ElapsedTenthsTable = .{
        .buf = @splat(0),
        .lens = @splat(0),
    };
    for (0..1000) |i| {
        const whole = i / 10;
        const frac = i % 10;
        const base = i * 5;
        var pos: usize = 0;
        if (whole >= 10) {
            t.buf[base + pos] = '0' + @as(u8, @intCast(whole / 10));
            pos += 1;
        }
        t.buf[base + pos] = '0' + @as(u8, @intCast(whole % 10));
        pos += 1;
        t.buf[base + pos] = '.';
        pos += 1;
        t.buf[base + pos] = '0' + @as(u8, @intCast(frac));
        pos += 1;
        t.buf[base + pos] = 's';
        pos += 1;
        t.lens[i] = @intCast(pos);
    }
    break :blk t;
};

const ELAPSED_SECS: [900][4]u8 = blk: {
    @setEvalBranchQuota(20000);
    var arr: [900][4]u8 = undefined;
    for (0..900) |i| {
        const v = i + 100;
        arr[i] = .{
            '0' + @as(u8, @intCast(v / 100)),
            '0' + @as(u8, @intCast((v / 10) % 10)),
            '0' + @as(u8, @intCast(v % 10)),
            's',
        };
    }
    break :blk arr;
};

/// Format a finite non-negative duration in seconds into a static slice like `"1.4s"`.
/// Returns `null` for NaN, +/-Inf, or negative values (never panics).
pub fn formatElapsedStatic(elapsed_s: f32) ?[]const u8 {
    if (!std.math.isFinite(elapsed_s) or elapsed_s < 0.0) return null;
    if (elapsed_s < 99.95) {
        const tenths_f = @round(elapsed_s * 10.0);
        const tenths: usize = @min(@as(usize, @intFromFloat(@max(tenths_f, 0.0))), 999);
        const base = tenths * 5;
        return ELAPSED_TENTHS.buf[base .. base + ELAPSED_TENTHS.lens[tenths]];
    }
    if (elapsed_s < 999.5) {
        const secs: usize = std.math.clamp(@as(usize, @intFromFloat(@round(elapsed_s))), 100, 999);
        return ELAPSED_SECS[secs - 100][0..4];
    }
    return "999+s";
}

/// Execution status of a single step in a `StepList`.
pub const Status = enum {
    pending,
    running,
    done,
    failed,
    skipped,
};

/// Borrowed descriptor for a single row in a `StepList`.
pub const Step = struct {
    label: []const u8,
    detail: ?[]const u8 = null,
    status: Status = .pending,
    elapsed_s: ?f32 = null,
};

/// Zero-allocation live checklist / step-progress widget over a borrowed `[]const Step`.
pub const StepList = struct {
    pub const default_pending_style: Style = .{
        .fg = StyleColor.fromRgb(0x64, 0x74, 0x8B),
        .dim = true,
    };
    pub const default_running_style: Style = .{
        .fg = StyleColor.fromRgb(0x38, 0xE8, 0xFF),
        .bold = true,
    };
    pub const default_done_style: Style = .{
        .fg = StyleColor.fromRgb(0x33, 0xFF, 0x88),
        .bold = true,
    };
    pub const default_failed_style: Style = .{
        .fg = StyleColor.fromRgb(0xFF, 0x5F, 0x6D),
        .bold = true,
    };
    pub const default_skipped_style: Style = .{
        .fg = StyleColor.fromRgb(0x64, 0x74, 0x8B),
        .dim = true,
    };
    pub const default_detail_style: Style = .{
        .fg = StyleColor.fromRgb(0x94, 0xA3, 0xB8),
        .dim = true,
    };
    pub const default_elapsed_style: Style = .{
        .fg = StyleColor.fromRgb(0x64, 0x74, 0x8B),
        .dim = true,
    };

    pub const Options = struct {
        spinner_frame: u8 = 0,
        show_elapsed: bool = true,
        pending_style: Style = default_pending_style,
        running_style: Style = default_running_style,
        done_style: Style = default_done_style,
        failed_style: Style = default_failed_style,
        skipped_style: Style = default_skipped_style,
        label_style: Style = .{},
        detail_style: Style = default_detail_style,
        elapsed_style: Style = default_elapsed_style,
    };

    steps: []const Step = &.{},
    spinner_frame: u8 = 0,
    show_elapsed: bool = true,
    pending_style: Style = default_pending_style,
    running_style: Style = default_running_style,
    done_style: Style = default_done_style,
    failed_style: Style = default_failed_style,
    skipped_style: Style = default_skipped_style,
    label_style: Style = .{},
    detail_style: Style = default_detail_style,
    elapsed_style: Style = default_elapsed_style,

    pub fn init(steps: []const Step, opts: Options) StepList {
        return .{
            .steps = steps,
            .spinner_frame = opts.spinner_frame,
            .show_elapsed = opts.show_elapsed,
            .pending_style = opts.pending_style,
            .running_style = opts.running_style,
            .done_style = opts.done_style,
            .failed_style = opts.failed_style,
            .skipped_style = opts.skipped_style,
            .label_style = opts.label_style,
            .detail_style = opts.detail_style,
            .elapsed_style = opts.elapsed_style,
        };
    }

    /// Current braille spinner glyph for `spinner_frame`.
    pub fn spinnerGlyph(self: *const StepList) []const u8 {
        return SPINNER_FRAMES[@as(usize, self.spinner_frame) % SPINNER_FRAMES.len];
    }

    /// Status glyph for a given `Status`.
    pub fn statusGlyph(self: *const StepList, status: Status) []const u8 {
        return switch (status) {
            .pending => GLYPH_PENDING,
            .running => self.spinnerGlyph(),
            .done => GLYPH_DONE,
            .failed => GLYPH_FAILED,
            .skipped => GLYPH_SKIPPED,
        };
    }

    /// Semantic style for a given `Status`.
    pub fn statusStyle(self: *const StepList, status: Status) Style {
        return switch (status) {
            .pending => self.pending_style,
            .running => self.running_style,
            .done => self.done_style,
            .failed => self.failed_style,
            .skipped => self.skipped_style,
        };
    }

    /// Preferred column width across all steps (glyph + space + label + optional detail + optional elapsed).
    pub fn measureWidth(self: *const StepList) u16 {
        var max_cols: usize = 0;
        for (self.steps) |step| {
            var row_cols: usize = 2 + @as(usize, layout.utf8ColumnCount(step.label));
            if (step.detail) |det| {
                if (det.len > 0) {
                    if (step.label.len > 0) row_cols += 2;
                    row_cols += @as(usize, layout.utf8ColumnCount(det));
                }
            }
            if (self.show_elapsed) {
                if (step.elapsed_s) |el| {
                    if (formatElapsedStatic(el)) |el_str| {
                        row_cols += 2 + el_str.len;
                    }
                }
            }
            max_cols = @max(max_cols, row_cols);
        }
        return @intCast(@min(max_cols, 65535));
    }

    /// Preferred row height (one row per step).
    pub fn measureHeight(self: *const StepList) u16 {
        return @intCast(@min(self.steps.len, 65535));
    }

    pub fn localWidget(self: *const StepList) LocalWidgetVTable {
        return .{
            .ptr = @ptrCast(@constCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
        };
    }

    pub fn node(self: *const StepList) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .fixed = self.measureHeight() } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn nodeSized(self: *const StepList, sizing: layout.Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    fn getPreferredWidth(ptr: *anyopaque) u16 {
        const self: *const StepList = @ptrCast(@alignCast(ptr));
        return self.measureWidth();
    }

    fn getPreferredHeight(ptr: *anyopaque, _: u16) u16 {
        const self: *const StepList = @ptrCast(@alignCast(ptr));
        return self.measureHeight();
    }

    fn drawStyledText(
        commands: *std.ArrayListUnmanaged(DrawCommand),
        allocator: Allocator,
        x: usize,
        y: usize,
        text: []const u8,
        st: Style,
    ) !void {
        if (text.len == 0) return;
        try commands.append(allocator, .{ .move_cursor = .{ .x = @intCast(x), .y = @intCast(y) } });
        const has_style = !st.isEmpty();
        if (has_style) try commands.append(allocator, .{ .set_style = st });
        try commands.append(allocator, .{ .draw_text = .{ .text = text } });
        if (has_style) try commands.append(allocator, .reset_attributes);
    }

    /// Draw `text` starting at `(x, y)` within at most `max_cols`, appending `…`
    /// when truncated and `max_cols >= 2`. Zero per-string heap allocation.
    /// Returns the number of columns drawn (always `<= max_cols`).
    fn drawTruncatedText(
        commands: *std.ArrayListUnmanaged(DrawCommand),
        allocator: Allocator,
        x: usize,
        y: usize,
        text: []const u8,
        max_cols: usize,
        st: Style,
    ) !usize {
        if (max_cols == 0 or text.len == 0) return 0;

        const total_cols: usize = layout.utf8ColumnCount(text);
        if (total_cols <= max_cols) {
            try drawStyledText(commands, allocator, x, y, text, st);
            return total_cols;
        }

        if (max_cols == 1) {
            const s = layout.sliceToCols(text, 1);
            if (s.cols == 0) return 0;
            try drawStyledText(commands, allocator, x, y, s.slice, st);
            return s.cols;
        }

        const prefix = layout.sliceToCols(text, max_cols - 1);
        const has_style = !st.isEmpty();
        try commands.append(allocator, .{ .move_cursor = .{ .x = @intCast(x), .y = @intCast(y) } });
        if (has_style) try commands.append(allocator, .{ .set_style = st });
        if (prefix.slice.len > 0) {
            try commands.append(allocator, .{ .draw_text = .{ .text = prefix.slice } });
        }
        try commands.append(allocator, .{ .draw_text = .{ .text = ELLIPSIS } });
        if (has_style) try commands.append(allocator, .reset_attributes);
        return prefix.cols + 1;
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const self: *const StepList = @ptrCast(@alignCast(ptr));
        var commands: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer commands.deinit(allocator);

        if (size.w == 0 or size.h == 0 or self.steps.len == 0) {
            return commands.toOwnedSlice(allocator);
        }

        const max_w: usize = size.w;
        const visible_rows: usize = @min(self.steps.len, @as(usize, size.h));

        for (0..visible_rows) |row| {
            const step = self.steps[row];
            const glyph = self.statusGlyph(step.status);
            const glyph_st = self.statusStyle(step.status);

            // Column 0: status glyph (always fits since max_w >= 1).
            try drawStyledText(&commands, allocator, 0, row, glyph, glyph_st);

            if (max_w < 3) {
                // Width 1: glyph only. Width 2: glyph + trailing space (no room for text).
                continue;
            }

            var cx: usize = 2; // column 0 = glyph, column 1 = space gap

            // Optional right-aligned elapsed time.
            var elapsed_str: ?[]const u8 = null;
            if (self.show_elapsed) {
                if (step.elapsed_s) |el| {
                    if (formatElapsedStatic(el)) |el_s| {
                        const rem = max_w -| cx;
                        const min_label_space: usize = if (step.label.len > 0) 3 else 0; // >=2 label cols + 1 space gap
                        if (rem >= el_s.len + min_label_space) {
                            elapsed_str = el_s;
                        }
                    }
                }
            }

            const content_limit: usize = if (elapsed_str) |el_s|
                max_w - el_s.len - 1
            else
                max_w;

            // Label
            if (step.label.len > 0 and cx < content_limit) {
                const label_avail = content_limit - cx;
                const drawn = try drawTruncatedText(
                    &commands,
                    allocator,
                    cx,
                    row,
                    step.label,
                    label_avail,
                    self.label_style,
                );
                cx += drawn;
            }

            // Optional muted detail (separated by 2 spaces when label is present)
            if (step.detail) |det| {
                if (det.len > 0) {
                    const gap: usize = if (step.label.len > 0) 2 else 0;
                    if (cx + gap < content_limit) {
                        const det_avail = content_limit - (cx + gap);
                        const det_cols: usize = layout.utf8ColumnCount(det);
                        if (det_avail >= 2 or det_avail >= det_cols) {
                            _ = try drawTruncatedText(
                                &commands,
                                allocator,
                                cx + gap,
                                row,
                                det,
                                det_avail,
                                self.detail_style,
                            );
                        }
                    }
                }
            }

            // Right-aligned elapsed time
            if (elapsed_str) |el_s| {
                const el_x = max_w - el_s.len;
                try drawStyledText(&commands, allocator, el_x, row, el_s, self.elapsed_style);
            }
        }

        return commands.toOwnedSlice(allocator);
    }
};

// ============================================================================
// Unit Tests
// ============================================================================

fn assertCommandsWithinBounds(commands: []const DrawCommand, max_w: u16, max_h: u16) !void {
    var cx: usize = 0;
    var cy: usize = 0;
    for (commands) |cmd| {
        switch (cmd) {
            .move_cursor => |pos| {
                cx = pos.x;
                cy = pos.y;
                try std.testing.expect(cx < max_w or (max_w == 0 and cx == 0));
                try std.testing.expect(cy < max_h or (max_h == 0 and cy == 0));
            },
            .draw_text => |dt| {
                const cols: usize = layout.utf8ColumnCount(dt.text);
                try std.testing.expect(cx + cols <= max_w);
                try std.testing.expect(cy < max_h);
                cx += cols;
            },
            else => {},
        }
    }
}

fn concatDrawText(allocator: Allocator, commands: []const DrawCommand) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(allocator);
    for (commands) |cmd| {
        if (cmd == .draw_text) {
            try out.appendSlice(allocator, cmd.draw_text.text);
        }
    }
    return out.toOwnedSlice(allocator);
}

fn collectRowText(allocator: Allocator, commands: []const DrawCommand, target_y: u16) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(allocator);
    var cur_y: u16 = 0;
    for (commands) |cmd| {
        switch (cmd) {
            .move_cursor => |pos| cur_y = pos.y,
            .draw_text => |dt| {
                if (cur_y == target_y) {
                    try out.appendSlice(allocator, dt.text);
                }
            },
            else => {},
        }
    }
    return out.toOwnedSlice(allocator);
}

test "StepList renders all five statuses with expected glyphs, detail, and right-aligned elapsed" {
    const steps = [_]Step{
        .{ .label = "Initialize", .detail = "loading config", .status = .done, .elapsed_s = 0.4 },
        .{ .label = "Compile", .detail = "14 modules", .status = .running, .elapsed_s = 1.4 },
        .{ .label = "Lint", .status = .failed, .elapsed_s = 12.8 },
        .{ .label = "Publish", .detail = "dry run", .status = .skipped },
        .{ .label = "Notify", .status = .pending },
    };

    const list = StepList.init(&steps, .{ .spinner_frame = 0 });
    try std.testing.expectEqual(@as(u16, 5), list.measureHeight());
    try std.testing.expect(list.measureWidth() > 0);

    const cmds = try list.localWidget().view(.{ .w = 60, .h = 5 }, std.testing.allocator);
    defer std.testing.allocator.free(cmds);
    try assertCommandsWithinBounds(cmds, 60, 5);

    const r0 = try collectRowText(std.testing.allocator, cmds, 0);
    defer std.testing.allocator.free(r0);
    try std.testing.expect(std.mem.indexOf(u8, r0, "✓") != null);
    try std.testing.expect(std.mem.indexOf(u8, r0, "Initialize") != null);
    try std.testing.expect(std.mem.indexOf(u8, r0, "loading config") != null);
    try std.testing.expect(std.mem.indexOf(u8, r0, "0.4s") != null);

    const r1 = try collectRowText(std.testing.allocator, cmds, 1);
    defer std.testing.allocator.free(r1);
    try std.testing.expect(std.mem.indexOf(u8, r1, "⠋") != null);
    try std.testing.expect(std.mem.indexOf(u8, r1, "Compile") != null);
    try std.testing.expect(std.mem.indexOf(u8, r1, "14 modules") != null);
    try std.testing.expect(std.mem.indexOf(u8, r1, "1.4s") != null);

    const r2 = try collectRowText(std.testing.allocator, cmds, 2);
    defer std.testing.allocator.free(r2);
    try std.testing.expect(std.mem.indexOf(u8, r2, "✗") != null);
    try std.testing.expect(std.mem.indexOf(u8, r2, "Lint") != null);
    try std.testing.expect(std.mem.indexOf(u8, r2, "12.8s") != null);

    const r3 = try collectRowText(std.testing.allocator, cmds, 3);
    defer std.testing.allocator.free(r3);
    try std.testing.expect(std.mem.indexOf(u8, r3, "–") != null);
    try std.testing.expect(std.mem.indexOf(u8, r3, "Publish") != null);
    try std.testing.expect(std.mem.indexOf(u8, r3, "dry run") != null);

    const r4 = try collectRowText(std.testing.allocator, cmds, 4);
    defer std.testing.allocator.free(r4);
    try std.testing.expect(std.mem.indexOf(u8, r4, "○") != null);
    try std.testing.expect(std.mem.indexOf(u8, r4, "Notify") != null);

    // Verify elapsed time is right-aligned at column `60 - len`.
    var found_right_aligned = false;
    var last_x: u16 = 0;
    var last_y: u16 = 0;
    for (cmds) |cmd| {
        switch (cmd) {
            .move_cursor => |pos| {
                last_x = pos.x;
                last_y = pos.y;
            },
            .draw_text => |dt| {
                if (last_y == 1 and std.mem.eql(u8, dt.text, "1.4s")) {
                    try std.testing.expectEqual(@as(u16, 60 - 4), last_x);
                    found_right_aligned = true;
                }
            },
            else => {},
        }
    }
    try std.testing.expect(found_right_aligned);
}

test "StepList spinner animation cycles through braille frames" {
    const steps = [_]Step{
        .{ .label = "Running job", .status = .running },
    };

    for (0..12) |frame| {
        const list = StepList.init(&steps, .{ .spinner_frame = @intCast(frame) });
        const expected_glyph = SPINNER_FRAMES[frame % SPINNER_FRAMES.len];
        try std.testing.expectEqualStrings(expected_glyph, list.spinnerGlyph());
        try std.testing.expectEqualStrings(expected_glyph, list.statusGlyph(.running));

        const cmds = try list.localWidget().view(.{ .w = 30, .h = 1 }, std.testing.allocator);
        defer std.testing.allocator.free(cmds);
        const text = try concatDrawText(std.testing.allocator, cmds);
        defer std.testing.allocator.free(text);
        try std.testing.expect(std.mem.indexOf(u8, text, expected_glyph) != null);
    }
}

test "StepList formatElapsedStatic and rendering are safe on NaN, Inf, negative, and huge values" {
    try std.testing.expectEqual(@as(?[]const u8, null), formatElapsedStatic(std.math.nan(f32)));
    try std.testing.expectEqual(@as(?[]const u8, null), formatElapsedStatic(std.math.inf(f32)));
    try std.testing.expectEqual(@as(?[]const u8, null), formatElapsedStatic(-std.math.inf(f32)));
    try std.testing.expectEqual(@as(?[]const u8, null), formatElapsedStatic(-0.01));
    try std.testing.expectEqual(@as(?[]const u8, null), formatElapsedStatic(-42.0));
    try std.testing.expectEqualStrings("0.0s", formatElapsedStatic(0.0).?);
    try std.testing.expectEqualStrings("1.4s", formatElapsedStatic(1.4).?);
    try std.testing.expectEqualStrings("99.9s", formatElapsedStatic(99.9).?);
    try std.testing.expectEqualStrings("100s", formatElapsedStatic(99.96).?);
    try std.testing.expectEqualStrings("120s", formatElapsedStatic(120.0).?);
    try std.testing.expectEqualStrings("999+s", formatElapsedStatic(1e20).?);

    const steps = [_]Step{
        .{ .label = "NaN step", .status = .running, .elapsed_s = std.math.nan(f32) },
        .{ .label = "PosInf step", .status = .running, .elapsed_s = std.math.inf(f32) },
        .{ .label = "NegInf step", .status = .failed, .elapsed_s = -std.math.inf(f32) },
        .{ .label = "Neg step", .status = .done, .elapsed_s = -3.5 },
        .{ .label = "Huge step", .status = .done, .elapsed_s = 1e30 },
    };

    const list = StepList.init(&steps, .{ .show_elapsed = true });
    const cmds = try list.localWidget().view(.{ .w = 40, .h = 5 }, std.testing.allocator);
    defer std.testing.allocator.free(cmds);
    try assertCommandsWithinBounds(cmds, 40, 5);

    const r4 = try collectRowText(std.testing.allocator, cmds, 4);
    defer std.testing.allocator.free(r4);
    try std.testing.expect(std.mem.indexOf(u8, r4, "999+s") != null);

    // show_elapsed = false hides valid elapsed times
    const hidden = StepList.init(&steps, .{ .show_elapsed = false });
    const hidden_cmds = try hidden.localWidget().view(.{ .w = 40, .h = 5 }, std.testing.allocator);
    defer std.testing.allocator.free(hidden_cmds);
    const hidden_text = try concatDrawText(std.testing.allocator, hidden_cmds);
    defer std.testing.allocator.free(hidden_text);
    try std.testing.expect(std.mem.indexOf(u8, hidden_text, "999+s") == null);
}

test "StepList truncates cleanly with ellipsis at narrow widths and degrades at 0x0..3x3" {
    const steps = [_]Step{
        .{
            .label = "Synchronize repository metadata",
            .detail = "fetching origin/main objects",
            .status = .running,
            .elapsed_s = 2.7,
        },
        .{
            .label = "日本語のステップ 🎉",
            .detail = "詳細テキスト",
            .status = .done,
            .elapsed_s = 0.9,
        },
    };

    const list = StepList.init(&steps, .{ .spinner_frame = 3 });

    // Narrow width truncates label with ellipsis and never overflows.
    const narrow_cmds = try list.localWidget().view(.{ .w = 16, .h = 2 }, std.testing.allocator);
    defer std.testing.allocator.free(narrow_cmds);
    try assertCommandsWithinBounds(narrow_cmds, 16, 2);
    const narrow_r0 = try collectRowText(std.testing.allocator, narrow_cmds, 0);
    defer std.testing.allocator.free(narrow_r0);
    try std.testing.expect(std.mem.indexOf(u8, narrow_r0, "…") != null);
    try std.testing.expect(std.mem.indexOf(u8, narrow_r0, "2.7s") != null);

    // Sweep widths 0..24 and heights 0..3 (including full 0x0..3x3 matrix).
    for (0..4) |h| {
        for (0..25) |w| {
            const sz: LayoutSize = .{ .w = @intCast(w), .h = @intCast(h) };
            const cmds = try list.localWidget().view(sz, std.testing.allocator);
            defer std.testing.allocator.free(cmds);
            if (w == 0 or h == 0) {
                try std.testing.expectEqual(@as(usize, 0), cmds.len);
            } else {
                try assertCommandsWithinBounds(cmds, sz.w, sz.h);
            }
        }
    }
}

test "StepList handles empty slice, layout node/nodeSized, and zero leaks" {
    const empty = StepList.init(&.{}, .{});
    try std.testing.expectEqual(@as(u16, 0), empty.measureWidth());
    try std.testing.expectEqual(@as(u16, 0), empty.measureHeight());

    for (0..4) |h| {
        for (0..4) |w| {
            const cmds = try empty.localWidget().view(
                .{ .w = @intCast(w), .h = @intCast(h) },
                std.testing.allocator,
            );
            defer std.testing.allocator.free(cmds);
            try std.testing.expectEqual(@as(usize, 0), cmds.len);
        }
    }

    const steps = [_]Step{
        .{ .label = "Build", .status = .done, .elapsed_s = 1.2 },
        .{ .label = "Test", .status = .running, .elapsed_s = 0.5 },
    };
    const list: StepList = .{ .steps = &steps, .spinner_frame = 1 };

    const default_node = list.node();
    try std.testing.expect(default_node.content == .local_widget);
    try std.testing.expectEqual(@as(u16, 2), default_node.sizing.h.fixed);

    const custom_sizing: layout.Sizing = .{ .w = .{ .fixed = 42 }, .h = .{ .fixed = 4 } };
    const sized_node = list.nodeSized(custom_sizing);
    try std.testing.expectEqual(custom_sizing, sized_node.sizing);
    try std.testing.expect(sized_node.content == .local_widget);

    // Direct std.testing.allocator verifies zero per-string leaks.
    const cmds = try list.localWidget().view(.{ .w = 42, .h = 4 }, std.testing.allocator);
    defer std.testing.allocator.free(cmds);
    try assertCommandsWithinBounds(cmds, 42, 4);
}
