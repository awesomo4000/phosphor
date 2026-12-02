const std = @import("std");
const Allocator = std.mem.Allocator;
const layout = @import("../layout.zig");
const render_commands = @import("../render_commands.zig");

const LayoutNode = layout.LayoutNode;
const LocalWidgetVTable = layout.LocalWidgetVTable;
const LayoutSize = layout.Size;
const Rect = layout.Rect;
const Sizing = layout.Sizing;
const RenderResult = layout.RenderResult;
const WidgetPosition = layout.WidgetPosition;
const DrawCommand = render_commands.DrawCommand;
const Style = render_commands.Style;
const StyleColor = render_commands.StyleColor;

/// Lift an RGB color's brightness by `delta` per channel (clamped to 0xFF),
/// preserving hue for subtle hover/drag highlights on borders and dividers.
pub const brightenRgb = SplitPane.brightenRgb;

/// Safely clamp a desired divider column inside `[1 .. total_w - 2]` while respecting
/// `min_left` and `min_right` whenever possible. Never panics even when
/// `total_w < min_left + min_right` or `total_w < 3`.
pub const clampSplit = SplitPane.clampSplit;

/// Sleek single-line rounded SplitPane sharing ONE continuous non-bold vertical
/// divider (`╭─ Left ─┬─ Right ─╮`, `│`, `╰───┴───╯`) between left and right panes.
/// Bubbles child `widget_positions` and registers a 3-column sizer grab rect when
/// `sizer_id != null` for layout-driven `HitMap` mouse dragging.
pub const SplitPane = struct {
    left: *const LayoutNode,
    right: *const LayoutNode,
    sizer_id: ?*const anyopaque = null,
    left_title: []const u8 = "",
    right_title: []const u8 = "",
    split_col: u16 = 24,
    min_left: u16 = 12,
    min_right: u16 = 12,
    border_style: Style = .{},
    title_style: Style = .{},
    divider_style: Style = .{},
    /// Horizontal inner padding inside each pane (default 1 cell on left and right).
    inner_pad_x: u16 = 1,

    pub const Options = struct {
        sizer_id: ?*const anyopaque = null,
        left_title: []const u8 = "",
        right_title: []const u8 = "",
        split_col: u16 = 24,
        min_left: u16 = 12,
        min_right: u16 = 12,
        border_style: Style = .{},
        title_style: Style = .{},
        divider_style: Style = .{},
        inner_pad_x: u16 = 1,
    };

    /// Lift an RGB color's brightness by `delta` per channel (clamped to 0xFF),
    /// preserving hue for subtle hover/drag highlights on borders and dividers.
    pub fn brightenRgb(rgb: u32, delta: u8) u32 {
        const r: u32 = @min(((rgb >> 16) & 0xFF) + delta, 0xFF);
        const g: u32 = @min(((rgb >> 8) & 0xFF) + delta, 0xFF);
        const b: u32 = @min((rgb & 0xFF) + delta, 0xFF);
        return (r << 16) | (g << 8) | b;
    }

    /// Safely clamp a desired divider column inside `[1 .. total_w - 2]` while respecting
    /// `min_left` and `min_right` whenever possible. Never panics even when
    /// `total_w < min_left + min_right` or `total_w < 3`.
    pub fn clampSplit(total_w: u16, desired: u16, min_left: u16, min_right: u16) u16 {
        if (total_w < 3) return total_w / 2;

        const hard_min: u16 = 1;
        const hard_max: u16 = total_w - 2;
        const lo: u16 = @max(hard_min, min_left);
        const hi: u16 = @min(total_w -| min_right, hard_max);

        if (lo > hi) {
            return std.math.clamp(total_w / 2, hard_min, hard_max);
        }
        return std.math.clamp(desired, lo, hi);
    }

    pub fn init(left: *const LayoutNode, right: *const LayoutNode, opts: Options) SplitPane {
        return .{
            .left = left,
            .right = right,
            .sizer_id = opts.sizer_id,
            .left_title = opts.left_title,
            .right_title = opts.right_title,
            .split_col = opts.split_col,
            .min_left = opts.min_left,
            .min_right = opts.min_right,
            .border_style = opts.border_style,
            .title_style = opts.title_style,
            .divider_style = opts.divider_style,
            .inner_pad_x = opts.inner_pad_x,
        };
    }

    pub fn localWidget(self: *const SplitPane) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = null,
            .getPreferredHeightFn = null,
            .viewFn = render,
            .renderWithPositionsFn = renderWithPositions,
        };
    }

    pub fn node(self: *const SplitPane) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn nodeSized(self: *const SplitPane, sizing: Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    const HLINE_CHUNK: [64 * 3]u8 = blk: {
        var buf: [64 * 3]u8 = undefined;
        for (0..64) |i| {
            buf[i * 3 + 0] = 0xE2;
            buf[i * 3 + 1] = 0x94;
            buf[i * 3 + 2] = 0x80;
        }
        break :blk buf;
    };

    fn sliceToCols(str: []const u8, max_cols: usize) struct { slice: []const u8, cols: usize } {
        var bytes: usize = 0;
        var cols: usize = 0;
        while (bytes < str.len and cols < max_cols) {
            const cp_len = std.unicode.utf8ByteSequenceLength(str[bytes]) catch 1;
            if (bytes + cp_len > str.len) break;
            bytes += cp_len;
            cols += 1;
        }
        return .{ .slice = str[0..bytes], .cols = cols };
    }

    fn emitHorizontalRule(
        cmds: *std.ArrayListUnmanaged(DrawCommand),
        allocator: Allocator,
        count: usize,
    ) !void {
        var rem = count;
        while (rem > 0) {
            const n: usize = @min(rem, 64);
            try cmds.append(allocator, .{ .draw_text = .{ .text = HLINE_CHUNK[0 .. n * 3] } });
            rem -= n;
        }
    }

    fn emitStyle(
        cmds: *std.ArrayListUnmanaged(DrawCommand),
        allocator: Allocator,
        style: Style,
    ) !void {
        if (style.isEmpty()) {
            try cmds.append(allocator, .reset_attributes);
        } else {
            try cmds.append(allocator, .{ .set_style = style });
        }
    }

    fn emitTopSegment(
        cmds: *std.ArrayListUnmanaged(DrawCommand),
        allocator: Allocator,
        start_x: u16,
        span: usize,
        title: []const u8,
        border_style: Style,
        title_style: Style,
    ) !void {
        if (span == 0) return;
        try cmds.append(allocator, .{ .move_cursor = .{ .x = start_x, .y = 0 } });
        if (title.len > 0 and span >= 4) {
            const shown = sliceToCols(title, span - 3);
            try emitStyle(cmds, allocator, border_style);
            try cmds.append(allocator, .{ .draw_text = .{ .text = "─ " } });
            try emitStyle(cmds, allocator, title_style);
            try cmds.append(allocator, .{ .draw_text = .{ .text = shown.slice } });
            try emitStyle(cmds, allocator, border_style);
            try cmds.append(allocator, .{ .draw_text = .{ .text = " " } });
            const used = 2 + shown.cols + 1;
            try emitHorizontalRule(cmds, allocator, span -| used);
        } else {
            try emitStyle(cmds, allocator, border_style);
            try emitHorizontalRule(cmds, allocator, span);
        }
        try cmds.append(allocator, .reset_attributes);
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const res = try renderWithPositions(ptr, size, allocator);
        allocator.free(res.widget_positions);
        return res.commands;
    }

    fn renderWithPositions(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) !RenderResult {
        const self: *const SplitPane = @ptrCast(@alignCast(ptr));
        var cmds: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer cmds.deinit(allocator);
        var positions: std.ArrayListUnmanaged(WidgetPosition) = .empty;
        errdefer positions.deinit(allocator);

        if (size.w < 3 or size.h < 2) {
            return .{
                .commands = try cmds.toOwnedSlice(allocator),
                .widget_positions = try positions.toOwnedSlice(allocator),
            };
        }

        const div_x: u16 = SplitPane.clampSplit(size.w, self.split_col, self.min_left, self.min_right);
        const left_span: usize = div_x - 1;
        const right_span: usize = (size.w - 1) - (div_x + 1);

        // Enforce minimalist continuous non-bold divider
        var safe_divider_style = self.divider_style;
        safe_divider_style.bold = false;

        // Register 3-column grab target centered on the shared divider for HitMap
        if (self.sizer_id) |sid| {
            const grab_x: u16 = div_x -| 1;
            const grab_w: u16 = @min(@as(u16, 3), size.w - grab_x);
            try positions.append(allocator, .{
                .widget_ptr = @constCast(sid),
                .bounds = .{ .x = grab_x, .y = 0, .w = grab_w, .h = size.h },
            });
        }

        // Top border: ╭─ left_title ───┬─ right_title ───╮
        try cmds.append(allocator, .{ .move_cursor = .{ .x = 0, .y = 0 } });
        try emitStyle(&cmds, allocator, self.border_style);
        try cmds.append(allocator, .{ .draw_text = .{ .text = "╭" } });
        try emitTopSegment(&cmds, allocator, 1, left_span, self.left_title, self.border_style, self.title_style);

        try cmds.append(allocator, .{ .move_cursor = .{ .x = div_x, .y = 0 } });
        try emitStyle(&cmds, allocator, safe_divider_style);
        try cmds.append(allocator, .{ .draw_text = .{ .text = "┬" } });

        try emitTopSegment(&cmds, allocator, div_x + 1, right_span, self.right_title, self.border_style, self.title_style);

        try cmds.append(allocator, .{ .move_cursor = .{ .x = size.w - 1, .y = 0 } });
        try emitStyle(&cmds, allocator, self.border_style);
        try cmds.append(allocator, .{ .draw_text = .{ .text = "╮" } });

        // Side borders & shared continuous non-bold vertical divider
        var y: u16 = 1;
        while (y < size.h - 1) : (y += 1) {
            try emitStyle(&cmds, allocator, self.border_style);
            try cmds.append(allocator, .{ .move_cursor = .{ .x = 0, .y = y } });
            try cmds.append(allocator, .{ .draw_text = .{ .text = "│" } });
            try cmds.append(allocator, .{ .move_cursor = .{ .x = size.w - 1, .y = y } });
            try cmds.append(allocator, .{ .draw_text = .{ .text = "│" } });

            try emitStyle(&cmds, allocator, safe_divider_style);
            try cmds.append(allocator, .{ .move_cursor = .{ .x = div_x, .y = y } });
            try cmds.append(allocator, .{ .draw_text = .{ .text = "│" } });
        }

        // Bottom border: ╰───────────┴───────────────╯
        try emitStyle(&cmds, allocator, self.border_style);
        try cmds.append(allocator, .{ .move_cursor = .{ .x = 0, .y = size.h - 1 } });
        try cmds.append(allocator, .{ .draw_text = .{ .text = "╰" } });
        try emitHorizontalRule(&cmds, allocator, left_span);

        try emitStyle(&cmds, allocator, safe_divider_style);
        try cmds.append(allocator, .{ .move_cursor = .{ .x = div_x, .y = size.h - 1 } });
        try cmds.append(allocator, .{ .draw_text = .{ .text = "┴" } });

        try emitStyle(&cmds, allocator, self.border_style);
        try cmds.append(allocator, .{ .move_cursor = .{ .x = div_x + 1, .y = size.h - 1 } });
        try emitHorizontalRule(&cmds, allocator, right_span);
        try cmds.append(allocator, .{ .draw_text = .{ .text = "╯" } });
        try cmds.append(allocator, .reset_attributes);

        const inner_h: u16 = size.h - 2;
        const pad_x2: usize = @as(usize, self.inner_pad_x) * 2;

        if (left_span > pad_x2 and inner_h > 0) {
            const left_bounds = Rect{
                .x = 1 + self.inner_pad_x,
                .y = 1,
                .w = @intCast(left_span - pad_x2),
                .h = inner_h,
            };
            const left_res = try layout.renderTreeWithPositions(self.left, left_bounds, allocator);
            defer allocator.free(left_res.commands);
            defer allocator.free(left_res.widget_positions);
            try cmds.appendSlice(allocator, left_res.commands);
            try positions.appendSlice(allocator, left_res.widget_positions);
        }

        if (right_span > pad_x2 and inner_h > 0) {
            const right_bounds = Rect{
                .x = div_x + 1 + self.inner_pad_x,
                .y = 1,
                .w = @intCast(right_span - pad_x2),
                .h = inner_h,
            };
            const right_res = try layout.renderTreeWithPositions(self.right, right_bounds, allocator);
            defer allocator.free(right_res.commands);
            defer allocator.free(right_res.widget_positions);
            try cmds.appendSlice(allocator, right_res.commands);
            try positions.appendSlice(allocator, right_res.widget_positions);
        }

        return .{
            .commands = try cmds.toOwnedSlice(allocator),
            .widget_positions = try positions.toOwnedSlice(allocator),
        };
    }
};

// ─────────────────────────────────────────────────────────────
// Tests
// ─────────────────────────────────────────────────────────────

test "SplitPane.brightenRgb lifts brightness and saturates at 0xFF" {
    try std.testing.expectEqual(@as(u32, 0x36684E), brightenRgb(0x26583E, 0x10));
    try std.testing.expectEqual(@as(u32, 0xFFFFFF), brightenRgb(0xF0F5FA, 0x30));
    try std.testing.expectEqual(@as(u32, 0x000000), brightenRgb(0x000000, 0));
}

test "SplitPane.clampSplit handles normal, narrow, and degenerate widths safely" {
    // Normal width
    try std.testing.expectEqual(@as(u16, 24), clampSplit(80, 24, 12, 12));
    try std.testing.expectEqual(@as(u16, 12), clampSplit(80, 4, 12, 12));
    try std.testing.expectEqual(@as(u16, 68), clampSplit(80, 75, 12, 12));

    // Narrow width where total_w < min_left + min_right
    try std.testing.expectEqual(@as(u16, 10), clampSplit(20, 24, 12, 12));
    try std.testing.expectEqual(@as(u16, 5), clampSplit(10, 2, 12, 12));
    try std.testing.expectEqual(@as(u16, 1), clampSplit(3, 99, 12, 12));

    // Tiny widths < 3
    try std.testing.expectEqual(@as(u16, 0), clampSplit(0, 10, 12, 12));
    try std.testing.expectEqual(@as(u16, 0), clampSplit(1, 10, 12, 12));
    try std.testing.expectEqual(@as(u16, 1), clampSplit(2, 10, 12, 12));
}

test "SplitPane renders rounded chrome, non-bold divider, and bubbles child + sizer HitMap bounds" {
    const alloc = std.testing.allocator;

    var left_widget = layout.LocalText.init("LeftBody");
    var right_widget = layout.LocalText.init("RightBody");
    var sizer_marker: u8 = 0;

    const left_node = LayoutNode.localWidget(left_widget.localWidget());
    const right_node = LayoutNode.localWidget(right_widget.localWidget());

    const split = SplitPane.init(&left_node, &right_node, .{
        .sizer_id = &sizer_marker,
        .left_title = "Left",
        .right_title = "Right",
        .split_col = 18,
        .min_left = 10,
        .min_right = 10,
        .border_style = .{ .fg = StyleColor.fromRgb(0x26, 0x58, 0x3E) },
        .title_style = .{ .fg = StyleColor.fromRgb(0x88, 0xE8, 0xB0) },
        // Even if caller passes bold=true, divider must stay non-bold
        .divider_style = .{ .fg = StyleColor.fromRgb(0x4C, 0x7E, 0x64), .bold = true },
    });

    const root = split.node();
    const res = try layout.renderTreeWithPositions(&root, .{ .x = 2, .y = 1, .w = 40, .h = 6 }, alloc);
    defer alloc.free(res.commands);
    defer alloc.free(res.widget_positions);

    var saw_top_left = false;
    var saw_top_tee = false;
    var saw_top_right = false;
    var saw_bot_left = false;
    var saw_bot_tee = false;
    var saw_bot_right = false;
    var saw_left_title = false;
    var saw_right_title = false;
    var saw_bold_style = false;

    for (res.commands) |cmd| {
        switch (cmd) {
            .set_style => |st| {
                if (st.bold) saw_bold_style = true;
            },
            .draw_text => |t| {
                if (std.mem.eql(u8, t.text, "╭")) saw_top_left = true;
                if (std.mem.eql(u8, t.text, "┬")) saw_top_tee = true;
                if (std.mem.eql(u8, t.text, "╮")) saw_top_right = true;
                if (std.mem.eql(u8, t.text, "╰")) saw_bot_left = true;
                if (std.mem.eql(u8, t.text, "┴")) saw_bot_tee = true;
                if (std.mem.eql(u8, t.text, "╯")) saw_bot_right = true;
                if (std.mem.eql(u8, t.text, "Left")) saw_left_title = true;
                if (std.mem.eql(u8, t.text, "Right")) saw_right_title = true;
            },
            else => {},
        }
    }

    try std.testing.expect(saw_top_left);
    try std.testing.expect(saw_top_tee);
    try std.testing.expect(saw_top_right);
    try std.testing.expect(saw_bot_left);
    try std.testing.expect(saw_bot_tee);
    try std.testing.expect(saw_bot_right);
    try std.testing.expect(saw_left_title);
    try std.testing.expect(saw_right_title);
    try std.testing.expect(!saw_bold_style);

    // Verify bubbled HitMap bounds (offset by root origin (2, 1))
    var found_sizer = false;
    var found_left = false;
    var found_right = false;

    for (res.widget_positions) |wp| {
        if (wp.widget_ptr == @as(*anyopaque, @ptrCast(&sizer_marker))) {
            // div_x = 18 -> local grab rect x=17, w=3 -> screen x=19, y=1, w=3, h=6
            try std.testing.expectEqual(@as(u16, 19), wp.bounds.x);
            try std.testing.expectEqual(@as(u16, 1), wp.bounds.y);
            try std.testing.expectEqual(@as(u16, 3), wp.bounds.w);
            try std.testing.expectEqual(@as(u16, 6), wp.bounds.h);
            found_sizer = true;
        }
        if (wp.widget_ptr == @as(*anyopaque, @ptrCast(&left_widget))) {
            // left_span = 17, inner_pad_x = 1 -> local x=2, y=1, w=15, h=4 -> screen (4, 2, 15, 4)
            try std.testing.expectEqual(@as(u16, 4), wp.bounds.x);
            try std.testing.expectEqual(@as(u16, 2), wp.bounds.y);
            try std.testing.expectEqual(@as(u16, 15), wp.bounds.w);
            try std.testing.expectEqual(@as(u16, 4), wp.bounds.h);
            found_left = true;
        }
        if (wp.widget_ptr == @as(*anyopaque, @ptrCast(&right_widget))) {
            // right_span = 39 - 19 = 20, inner_pad_x = 1 -> local x=20, y=1, w=18, h=4 -> screen (22, 2, 18, 4)
            try std.testing.expectEqual(@as(u16, 22), wp.bounds.x);
            try std.testing.expectEqual(@as(u16, 2), wp.bounds.y);
            try std.testing.expectEqual(@as(u16, 18), wp.bounds.w);
            try std.testing.expectEqual(@as(u16, 4), wp.bounds.h);
            found_right = true;
        }
    }

    try std.testing.expect(found_sizer);
    try std.testing.expect(found_left);
    try std.testing.expect(found_right);
}

test "SplitPane handles null sizer_id and degenerate sizes 0x0..3x3 without leaks" {
    const alloc = std.testing.allocator;
    const left_node = LayoutNode.text("L");
    const right_node = LayoutNode.text("R");

    const split = SplitPane.init(&left_node, &right_node, .{
        .sizer_id = null,
        .left_title = "Themes (↑/↓)",
        .right_title = "Preview",
        .split_col = 20,
    });

    const sizes = [_]LayoutSize{
        .{ .w = 0, .h = 0 },
        .{ .w = 1, .h = 1 },
        .{ .w = 2, .h = 2 },
        .{ .w = 3, .h = 2 },
        .{ .w = 3, .h = 3 },
        .{ .w = 8, .h = 4 },
        .{ .w = 15, .h = 5 },
    };

    for (sizes) |sz| {
        const res = try split.localWidget().renderWithPositionsFn.?(split.localWidget().ptr, sz, alloc);
        defer alloc.free(res.commands);
        defer alloc.free(res.widget_positions);
        if (sz.w < 3 or sz.h < 2) {
            try std.testing.expectEqual(@as(usize, 0), res.commands.len);
            try std.testing.expectEqual(@as(usize, 0), res.widget_positions.len);
        } else {
            try std.testing.expect(res.commands.len > 0);
            // sizer_id is null so no sizer rect is registered
            try std.testing.expectEqual(@as(usize, 0), res.widget_positions.len);
        }
    }
}

test "SplitPane wide layout (>64 cols per side) and struct namespace helpers" {
    const alloc = std.testing.allocator;
    try std.testing.expectEqual(@as(u32, 0x36684E), SplitPane.brightenRgb(0x26583E, 0x10));
    try std.testing.expectEqual(@as(u16, 80), SplitPane.clampSplit(180, 80, 12, 12));

    const left_node = LayoutNode.text("Wide Left");
    const right_node = LayoutNode.text("Wide Right");
    const split = SplitPane.init(&left_node, &right_node, .{
        .left_title = "Explorer",
        .right_title = "Editor",
        .split_col = 80,
    });

    const res = try split.localWidget().renderWithPositionsFn.?(split.localWidget().ptr, .{ .w = 180, .h = 10 }, alloc);
    defer alloc.free(res.commands);
    defer alloc.free(res.widget_positions);
    try std.testing.expect(res.commands.len > 0);
}

