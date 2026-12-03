const std = @import("std");
const Allocator = std.mem.Allocator;
const layout = @import("../layout.zig");
const render_commands = @import("../render_commands.zig");
const hit_test = @import("../hit_test.zig");
const subs_mod = @import("../subs.zig");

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
const HitMap = hit_test.HitMap;
const MouseEvent = subs_mod.MouseEvent;

pub const SplitState = SplitPane.State;

/// Lift an RGB color's brightness by `delta` per channel (clamped to 0xFF),
/// preserving hue for subtle hover/drag highlights on borders and dividers.
pub const brightenRgb = SplitPane.brightenRgb;

/// Safely clamp a desired divider position inside `[1 .. total - 2]` while respecting
/// `min_left` and `min_right` whenever possible. Never panics even when
/// `total < min_left + min_right` or `total < 3`.
pub const clampSplit = SplitPane.clampSplit;

/// Sleek single-line rounded SplitPane sharing ONE continuous non-bold divider
/// between two panes — either `.horizontal` (`╭─ Left ─┬─ Right ─╮`, `│`, `╰───┴───╯`)
/// or `.vertical` (`╭─ Top ─╮`, `├─ Bottom ─┤`, `╰───╯`), with optional `outer_border = false`
/// for seamless borderless nesting (zero double borders, zero wasted cells!).
///
/// Bubbles child `widget_positions` and registers a 3-cell sizer grab rect when
/// `sizer_id != null` for layout-driven `HitMap` mouse dragging, plus optional
/// hover/drag grip indicators (`⋮` / `⋯`).
pub const SplitPane = struct {
    pub const Orientation = enum {
        horizontal,
        vertical,
    };

    /// Zero-allocation POD controller for a draggable `SplitPane` sizer.
    /// Wire once in your `Model`, call `state.handleMouse(hits, ev)` in `update()`,
    /// and pass `&model.split` to `ui.splitH` / `ui.splitV`!
    pub const State = struct {
        orientation: Orientation = .horizontal,
        /// Divider offset from the start edge (or from the end edge when `from_end == true`).
        pos: u16 = 24,
        min_first: u16 = 8,
        min_second: u16 = 4,
        /// When `true`, `pos` tracks the size of the second pane (right or bottom) so
        /// terminal resizes naturally expand/shrink the primary (first) pane.
        from_end: bool = false,
        dragging: bool = false,
        hovered: bool = false,
        /// Stable HitMap marker for the 3-cell draggable sizer grab target.
        sizer_hit: u8 = 0,
        /// Stable HitMap marker for the SplitPane's full bounding rect.
        pane_hit: u8 = 0,

        /// Compute a subtle hover-lifted / drag-accented divider `Style` automatically.
        pub fn dividerStyle(self: *const State, border_rgb: u32, accent_rgb: u32) Style {
            if (self.dragging) {
                return .{ .fg = .{ .rgb = SplitPane.brightenRgb(accent_rgb, 24) } };
            }
            if (self.hovered) {
                return .{ .fg = .{ .rgb = SplitPane.brightenRgb(border_rgb, 48) } };
            }
            return .{ .fg = .{ .rgb = border_rgb } };
        }

        /// Whether to display the tactile center grip (`⋮` / `⋯`) on the shared divider.
        pub fn showGrip(self: *const State) bool {
            return self.hovered or self.dragging;
        }

        /// Route a `MouseEvent` through `HitMap` to update hover/drag state and resize `pos`.
        /// Returns `true` if this sizer consumed the press/drag/release event.
        pub fn handleMouse(self: *State, hits: HitMap, ev: MouseEvent) bool {
            if (self.dragging) {
                if (ev.kind == .release) {
                    self.dragging = false;
                    self.hovered = hits.contains(&self.sizer_hit, ev.x, ev.y);
                    return true;
                }
                if (ev.kind == .drag or ev.kind == .move) {
                    if (hits.boundsOf(&self.pane_hit)) |b| {
                        const axis_len = if (self.orientation == .horizontal) b.w else b.h;
                        const origin = if (self.orientation == .horizontal) b.x else b.y;
                        const coord = if (self.orientation == .horizontal) ev.x else ev.y;
                        const local_pos: u16 = coord -| origin;
                        if (self.from_end) {
                            const raw_end: u16 = axis_len -| 1 -| local_pos;
                            const max_end: u16 = axis_len -| self.min_first -| 2;
                            self.pos = std.math.clamp(raw_end, self.min_second, @max(self.min_second, max_end));
                        } else {
                            self.pos = SplitPane.clampSplit(axis_len, local_pos, self.min_first, self.min_second);
                        }
                    }
                    return true;
                }
                return true;
            }

            self.hovered = hits.contains(&self.sizer_hit, ev.x, ev.y);
            if (ev.kind == .press and ev.button == .left and self.hovered) {
                self.dragging = true;
                return true;
            }
            return false;
        }
    };

    left: *const LayoutNode,
    right: *const LayoutNode,
    orientation: Orientation = .horizontal,
    outer_border: bool = true,
    from_end: bool = false,
    show_grip: bool = false,
    sizer_id: ?*const anyopaque = null,
    pane_id: ?*const anyopaque = null,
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
    /// Vertical inner padding inside each pane (default 0).
    inner_pad_y: u16 = 0,

    pub const Options = struct {
        orientation: Orientation = .horizontal,
        outer_border: bool = true,
        from_end: bool = false,
        show_grip: bool = false,
        sizer_id: ?*const anyopaque = null,
        pane_id: ?*const anyopaque = null,
        left_title: []const u8 = "",
        right_title: []const u8 = "",
        split_col: u16 = 24,
        min_left: u16 = 12,
        min_right: u16 = 12,
        border_style: Style = .{},
        title_style: Style = .{},
        divider_style: Style = .{},
        inner_pad_x: u16 = 1,
        inner_pad_y: u16 = 0,
    };

    /// Lift an RGB color's brightness by `delta` per channel (clamped to 0xFF),
    /// preserving hue for subtle hover/drag highlights on borders and dividers.
    pub fn brightenRgb(rgb: u32, delta: u8) u32 {
        const r: u32 = @min(((rgb >> 16) & 0xFF) + delta, 0xFF);
        const g: u32 = @min(((rgb >> 8) & 0xFF) + delta, 0xFF);
        const b: u32 = @min((rgb & 0xFF) + delta, 0xFF);
        return (r << 16) | (g << 8) | b;
    }

    /// Safely clamp a desired divider column/row inside `[1 .. total_w - 2]` while respecting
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
            .orientation = opts.orientation,
            .outer_border = opts.outer_border,
            .from_end = opts.from_end,
            .show_grip = opts.show_grip,
            .sizer_id = opts.sizer_id,
            .pane_id = opts.pane_id,
            .left_title = opts.left_title,
            .right_title = opts.right_title,
            .split_col = opts.split_col,
            .min_left = opts.min_left,
            .min_right = opts.min_right,
            .border_style = opts.border_style,
            .title_style = opts.title_style,
            .divider_style = opts.divider_style,
            .inner_pad_x = opts.inner_pad_x,
            .inner_pad_y = opts.inner_pad_y,
        };
    }

    /// Initialize a `SplitPane` wired directly to a `SplitState` (sizer, pane bounds,
    /// orientation, `from_end`, and hover/drag grip all connected automatically).
    pub fn initWithState(
        left: *const LayoutNode,
        right: *const LayoutNode,
        state: *const State,
        opts: Options,
    ) SplitPane {
        var o = opts;
        o.orientation = state.orientation;
        o.split_col = state.pos;
        o.min_left = state.min_first;
        o.min_right = state.min_second;
        o.from_end = state.from_end;
        o.show_grip = state.showGrip();
        o.sizer_id = &state.sizer_hit;
        o.pane_id = &state.pane_hit;
        return init(left, right, o);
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

    const sliceToCols = layout.sliceToCols;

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

    fn emitRowSegment(
        cmds: *std.ArrayListUnmanaged(DrawCommand),
        allocator: Allocator,
        start_x: u16,
        y: u16,
        span: usize,
        title: []const u8,
        border_style: Style,
        title_style: Style,
    ) !void {
        if (span == 0) return;
        try cmds.append(allocator, .{ .move_cursor = .{ .x = start_x, .y = y } });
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

    fn resolveDivider(self: *const SplitPane, axis_len: u16) u16 {
        const border_adj: u16 = if (self.outer_border) 1 else 0;
        const desired: u16 = if (self.from_end)
            axis_len -| 1 -| self.split_col -| border_adj
        else
            self.split_col;
        if (self.outer_border) {
            return SplitPane.clampSplit(axis_len, desired, self.min_left, self.min_right);
        }
        if (axis_len < 3) return axis_len / 2;
        const hard_min: u16 = 0;
        const hard_max: u16 = axis_len - 1;
        const lo: u16 = @min(self.min_left, hard_max);
        const hi: u16 = axis_len -| 1 -| self.min_right;
        if (lo > hi) return std.math.clamp(axis_len / 2, hard_min, hard_max);
        return std.math.clamp(desired, lo, hi);
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const res = try renderWithPositions(ptr, size, allocator);
        allocator.free(res.widget_positions);
        return res.commands;
    }

    fn renderWithPositions(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) !RenderResult {
        const self: *const SplitPane = @ptrCast(@alignCast(ptr));
        if (self.orientation == .vertical) {
            return self.renderVertical(size, allocator);
        }
        return self.renderHorizontal(size, allocator);
    }

    fn renderHorizontal(self: *const SplitPane, size: LayoutSize, allocator: Allocator) !RenderResult {
        var cmds: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer cmds.deinit(allocator);
        var positions: std.ArrayListUnmanaged(WidgetPosition) = .empty;
        errdefer positions.deinit(allocator);

        const min_w: u16 = if (self.outer_border) 3 else 3;
        const min_h: u16 = if (self.outer_border) 2 else 1;
        if (size.w < min_w or size.h < min_h) {
            return .{
                .commands = try cmds.toOwnedSlice(allocator),
                .widget_positions = try positions.toOwnedSlice(allocator),
            };
        }

        if (self.pane_id) |pid| {
            try positions.append(allocator, .{
                .widget_ptr = @constCast(pid),
                .bounds = .{ .x = 0, .y = 0, .w = size.w, .h = size.h },
            });
        }

        const div_x: u16 = self.resolveDivider(size.w);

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

        const grip_mid_y: u16 = size.h / 2;

        if (self.outer_border) {
            const left_span: usize = div_x - 1;
            const right_span: usize = (size.w - 1) - (div_x + 1);

            // Top border: ╭─ left_title ───┬─ right_title ───╮
            try cmds.append(allocator, .{ .move_cursor = .{ .x = 0, .y = 0 } });
            try emitStyle(&cmds, allocator, self.border_style);
            try cmds.append(allocator, .{ .draw_text = .{ .text = "╭" } });
            try emitRowSegment(&cmds, allocator, 1, 0, left_span, self.left_title, self.border_style, self.title_style);

            try cmds.append(allocator, .{ .move_cursor = .{ .x = div_x, .y = 0 } });
            try emitStyle(&cmds, allocator, safe_divider_style);
            try cmds.append(allocator, .{ .draw_text = .{ .text = "┬" } });

            try emitRowSegment(&cmds, allocator, div_x + 1, 0, right_span, self.right_title, self.border_style, self.title_style);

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
                const glyph: []const u8 = if (self.show_grip and size.h >= 5 and y == grip_mid_y) "⋮" else "│";
                try cmds.append(allocator, .{ .draw_text = .{ .text = glyph } });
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
            const pad_y2: u16 = self.inner_pad_y *| 2;

            if (left_span > pad_x2 and inner_h > pad_y2) {
                const left_bounds = Rect{
                    .x = 1 + self.inner_pad_x,
                    .y = 1 + self.inner_pad_y,
                    .w = @intCast(left_span - pad_x2),
                    .h = inner_h - pad_y2,
                };
                const left_res = try layout.renderTreeWithPositions(self.left, left_bounds, allocator);
                defer allocator.free(left_res.commands);
                defer allocator.free(left_res.widget_positions);
                try cmds.appendSlice(allocator, left_res.commands);
                try positions.appendSlice(allocator, left_res.widget_positions);
            }

            if (right_span > pad_x2 and inner_h > pad_y2) {
                const right_bounds = Rect{
                    .x = div_x + 1 + self.inner_pad_x,
                    .y = 1 + self.inner_pad_y,
                    .w = @intCast(right_span - pad_x2),
                    .h = inner_h - pad_y2,
                };
                const right_res = try layout.renderTreeWithPositions(self.right, right_bounds, allocator);
                defer allocator.free(right_res.commands);
                defer allocator.free(right_res.widget_positions);
                try cmds.appendSlice(allocator, right_res.commands);
                try positions.appendSlice(allocator, right_res.widget_positions);
            }
        } else {
            // Borderless nested horizontal split: only the shared interior vertical divider
            var y: u16 = 0;
            while (y < size.h) : (y += 1) {
                try emitStyle(&cmds, allocator, safe_divider_style);
                try cmds.append(allocator, .{ .move_cursor = .{ .x = div_x, .y = y } });
                const glyph: []const u8 = if (self.show_grip and size.h >= 3 and y == grip_mid_y) "⋮" else "│";
                try cmds.append(allocator, .{ .draw_text = .{ .text = glyph } });
            }
            try cmds.append(allocator, .reset_attributes);

            const left_w: u16 = div_x;
            const right_w: u16 = size.w -| (div_x + 1);
            if (left_w > 0 and size.h > 0) {
                const left_res = try layout.renderTreeWithPositions(self.left, .{ .x = 0, .y = 0, .w = left_w, .h = size.h }, allocator);
                defer allocator.free(left_res.commands);
                defer allocator.free(left_res.widget_positions);
                try cmds.appendSlice(allocator, left_res.commands);
                try positions.appendSlice(allocator, left_res.widget_positions);
            }
            if (right_w > 0 and size.h > 0) {
                const right_res = try layout.renderTreeWithPositions(self.right, .{ .x = div_x + 1, .y = 0, .w = right_w, .h = size.h }, allocator);
                defer allocator.free(right_res.commands);
                defer allocator.free(right_res.widget_positions);
                try cmds.appendSlice(allocator, right_res.commands);
                try positions.appendSlice(allocator, right_res.widget_positions);
            }
        }

        return .{
            .commands = try cmds.toOwnedSlice(allocator),
            .widget_positions = try positions.toOwnedSlice(allocator),
        };
    }

    fn renderVertical(self: *const SplitPane, size: LayoutSize, allocator: Allocator) !RenderResult {
        var cmds: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer cmds.deinit(allocator);
        var positions: std.ArrayListUnmanaged(WidgetPosition) = .empty;
        errdefer positions.deinit(allocator);

        const min_w: u16 = if (self.outer_border) 2 else 1;
        const min_h: u16 = 3;
        if (size.w < min_w or size.h < min_h) {
            return .{
                .commands = try cmds.toOwnedSlice(allocator),
                .widget_positions = try positions.toOwnedSlice(allocator),
            };
        }

        if (self.pane_id) |pid| {
            try positions.append(allocator, .{
                .widget_ptr = @constCast(pid),
                .bounds = .{ .x = 0, .y = 0, .w = size.w, .h = size.h },
            });
        }

        const div_y: u16 = self.resolveDivider(size.h);

        var safe_divider_style = self.divider_style;
        safe_divider_style.bold = false;

        // Register 3-row grab target centered on the shared horizontal divider for HitMap
        if (self.sizer_id) |sid| {
            const grab_y: u16 = div_y -| 1;
            const grab_h: u16 = @min(@as(u16, 3), size.h - grab_y);
            try positions.append(allocator, .{
                .widget_ptr = @constCast(sid),
                .bounds = .{ .x = 0, .y = grab_y, .w = size.w, .h = grab_h },
            });
        }

        if (self.outer_border) {
            const inner_w: usize = size.w - 2;
            const pad_x2: usize = @as(usize, self.inner_pad_x) * 2;

            // Top border: ╭─ left_title ───╮
            try cmds.append(allocator, .{ .move_cursor = .{ .x = 0, .y = 0 } });
            try emitStyle(&cmds, allocator, self.border_style);
            try cmds.append(allocator, .{ .draw_text = .{ .text = "╭" } });
            try emitRowSegment(&cmds, allocator, 1, 0, inner_w, self.left_title, self.border_style, self.title_style);
            try cmds.append(allocator, .{ .move_cursor = .{ .x = size.w - 1, .y = 0 } });
            try emitStyle(&cmds, allocator, self.border_style);
            try cmds.append(allocator, .{ .draw_text = .{ .text = "╮" } });

            // Side walls
            var y: u16 = 1;
            while (y < size.h - 1) : (y += 1) {
                if (y == div_y) continue;
                try emitStyle(&cmds, allocator, self.border_style);
                try cmds.append(allocator, .{ .move_cursor = .{ .x = 0, .y = y } });
                try cmds.append(allocator, .{ .draw_text = .{ .text = "│" } });
                try cmds.append(allocator, .{ .move_cursor = .{ .x = size.w - 1, .y = y } });
                try cmds.append(allocator, .{ .draw_text = .{ .text = "│" } });
            }

            // Shared horizontal divider: ├─ right_title ───┤
            try emitStyle(&cmds, allocator, safe_divider_style);
            try cmds.append(allocator, .{ .move_cursor = .{ .x = 0, .y = div_y } });
            try cmds.append(allocator, .{ .draw_text = .{ .text = "├" } });
            try emitRowSegment(&cmds, allocator, 1, div_y, inner_w, self.right_title, safe_divider_style, self.title_style);
            if (self.show_grip and size.w >= 7) {
                try emitStyle(&cmds, allocator, safe_divider_style);
                try cmds.append(allocator, .{ .move_cursor = .{ .x = size.w - 3, .y = div_y } });
                try cmds.append(allocator, .{ .draw_text = .{ .text = "⋯" } });
            }
            try emitStyle(&cmds, allocator, safe_divider_style);
            try cmds.append(allocator, .{ .move_cursor = .{ .x = size.w - 1, .y = div_y } });
            try cmds.append(allocator, .{ .draw_text = .{ .text = "┤" } });

            // Bottom border: ╰───────────╯
            try emitStyle(&cmds, allocator, self.border_style);
            try cmds.append(allocator, .{ .move_cursor = .{ .x = 0, .y = size.h - 1 } });
            try cmds.append(allocator, .{ .draw_text = .{ .text = "╰" } });
            try emitHorizontalRule(&cmds, allocator, inner_w);
            try cmds.append(allocator, .{ .draw_text = .{ .text = "╯" } });
            try cmds.append(allocator, .reset_attributes);

            const top_h: u16 = div_y -| 1;
            const bot_h: u16 = (size.h - 1) -| (div_y + 1);

            if (inner_w > pad_x2 and top_h > 0) {
                const top_res = try layout.renderTreeWithPositions(self.left, .{
                    .x = 1 + self.inner_pad_x,
                    .y = 1,
                    .w = @intCast(inner_w - pad_x2),
                    .h = top_h,
                }, allocator);
                defer allocator.free(top_res.commands);
                defer allocator.free(top_res.widget_positions);
                try cmds.appendSlice(allocator, top_res.commands);
                try positions.appendSlice(allocator, top_res.widget_positions);
            }

            if (inner_w > pad_x2 and bot_h > 0) {
                const bot_res = try layout.renderTreeWithPositions(self.right, .{
                    .x = 1 + self.inner_pad_x,
                    .y = div_y + 1,
                    .w = @intCast(inner_w - pad_x2),
                    .h = bot_h,
                }, allocator);
                defer allocator.free(bot_res.commands);
                defer allocator.free(bot_res.widget_positions);
                try cmds.appendSlice(allocator, bot_res.commands);
                try positions.appendSlice(allocator, bot_res.widget_positions);
            }
        } else {
            // Borderless nested vertical split: shared horizontal divider with optional title + hover grip
            try emitRowSegment(&cmds, allocator, 0, div_y, size.w, self.right_title, safe_divider_style, self.title_style);
            if (self.show_grip and size.w >= 5) {
                try emitStyle(&cmds, allocator, safe_divider_style);
                try cmds.append(allocator, .{ .move_cursor = .{ .x = size.w - 2, .y = div_y } });
                try cmds.append(allocator, .{ .draw_text = .{ .text = "⋯" } });
                try cmds.append(allocator, .reset_attributes);
            }

            const top_h: u16 = div_y;
            const bot_h: u16 = size.h -| (div_y + 1);
            if (top_h > 0) {
                const top_res = try layout.renderTreeWithPositions(self.left, .{ .x = 0, .y = 0, .w = size.w, .h = top_h }, allocator);
                defer allocator.free(top_res.commands);
                defer allocator.free(top_res.widget_positions);
                try cmds.appendSlice(allocator, top_res.commands);
                try positions.appendSlice(allocator, top_res.widget_positions);
            }
            if (bot_h > 0) {
                const bot_res = try layout.renderTreeWithPositions(self.right, .{ .x = 0, .y = div_y + 1, .w = size.w, .h = bot_h }, allocator);
                defer allocator.free(bot_res.commands);
                defer allocator.free(bot_res.widget_positions);
                try cmds.appendSlice(allocator, bot_res.commands);
                try positions.appendSlice(allocator, bot_res.widget_positions);
            }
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

test "SplitPane vertical + nested borderless + from_end + hover grip + SplitState.handleMouse" {
    const alloc = std.testing.allocator;

    var state = SplitState{
        .orientation = .vertical,
        .pos = 4,
        .min_first = 3,
        .min_second = 2,
        .from_end = true,
        .hovered = true,
    };
    try std.testing.expect(state.showGrip());

    var top_w = layout.LocalText.init("ChatStream");
    var bot_w = layout.LocalText.init("PromptBox");
    const top_node = LayoutNode.localWidget(top_w.localWidget());
    const bot_node = LayoutNode.localWidget(bot_w.localWidget());

    // 1. Bordered vertical split with grip & from_end
    const vsplit = SplitPane.initWithState(&top_node, &bot_node, &state, .{
        .left_title = "Chat",
        .right_title = "Prompt",
        .divider_style = state.dividerStyle(0x26583E, 0x33FF88),
    });
    const vres = try vsplit.localWidget().renderWithPositionsFn.?(vsplit.localWidget().ptr, .{ .w = 40, .h = 16 }, alloc);
    defer alloc.free(vres.commands);
    defer alloc.free(vres.widget_positions);

    var saw_tee_left = false;
    var saw_grip = false;
    for (vres.commands) |cmd| {
        if (cmd == .draw_text) {
            if (std.mem.eql(u8, cmd.draw_text.text, "├")) saw_tee_left = true;
            if (std.mem.eql(u8, cmd.draw_text.text, "⋯")) saw_grip = true;
        }
    }
    try std.testing.expect(saw_tee_left);
    try std.testing.expect(saw_grip);

    // 2. Drive SplitState.handleMouse via HitMap (press -> drag -> release)
    const hmap = HitMap{ .positions = vres.widget_positions };
    const sizer_b = hmap.boundsOf(&state.sizer_hit).?;
    try std.testing.expect(state.handleMouse(hmap, .{ .x = sizer_b.x + 2, .y = sizer_b.y + 1, .button = .left, .kind = .press }));
    try std.testing.expect(state.dragging);
    try std.testing.expect(state.handleMouse(hmap, .{ .x = sizer_b.x + 2, .y = 8, .button = .left, .kind = .drag }));
    try std.testing.expect(state.pos >= 2);
    try std.testing.expect(state.handleMouse(hmap, .{ .x = sizer_b.x + 2, .y = 8, .button = .left, .kind = .release }));
    try std.testing.expect(!state.dragging);

    // 3. Nested borderless vertical split inside horizontal outer split (zero double borders!)
    const nested = SplitPane.initWithState(&top_node, &bot_node, &state, .{
        .outer_border = false,
        .right_title = "Prompt",
    });
    const nested_node = nested.node();
    var hstate = SplitState{ .orientation = .horizontal, .pos = 14, .from_end = true, .hovered = true };
    const outer = SplitPane.initWithState(&nested_node, &bot_node, &hstate, .{
        .left_title = "ChatView",
        .right_title = "Logs",
    });
    const ores = try outer.localWidget().renderWithPositionsFn.?(outer.localWidget().ptr, .{ .w = 60, .h = 18 }, alloc);
    defer alloc.free(ores.commands);
    defer alloc.free(ores.widget_positions);

    var saw_vgrip = false;
    for (ores.commands) |cmd| {
        if (cmd == .draw_text and std.mem.eql(u8, cmd.draw_text.text, "⋮")) saw_vgrip = true;
    }
    try std.testing.expect(saw_vgrip);
}

