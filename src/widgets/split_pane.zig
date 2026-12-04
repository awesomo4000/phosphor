const std = @import("std");
const Allocator = std.mem.Allocator;
const layout = @import("../layout.zig");
const render_commands = @import("../render_commands.zig");
const hit_test = @import("../hit_test.zig");
const subs_mod = @import("../subs.zig");
const text_selection = @import("../text_selection.zig");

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
                text_selection.suppressForDrag();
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
    /// Optional horizontal inner padding override for the first (left/top) pane.
    /// When `null`, defaults to `0` for direct borderless `SplitPane` children and `inner_pad_x` otherwise.
    left_pad_x: ?u16 = null,
    /// Optional horizontal inner padding override for the second (right/bottom) pane.
    /// When `null`, defaults to `0` for direct borderless `SplitPane` children and `inner_pad_x` otherwise.
    right_pad_x: ?u16 = null,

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
        left_pad_x: ?u16 = null,
        right_pad_x: ?u16 = null,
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
            .left_pad_x = opts.left_pad_x,
            .right_pad_x = opts.right_pad_x,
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

    const ColRange = struct {
        start: u16 = 0,
        end: u16 = 0,
        fn contains(self: ColRange, x: u16) bool {
            return x >= self.start and x < self.end;
        }
    };

    fn rowSegmentTitleRange(start_x: u16, span: usize, title: []const u8) ColRange {
        if (title.len > 0 and span >= 4) {
            const shown = sliceToCols(title, span - 3);
            if (shown.cols > 0) {
                return .{
                    .start = start_x + 1,
                    .end = start_x + 3 + @as(u16, @intCast(shown.cols)),
                };
            }
        }
        return .{};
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

    /// Detect when a direct child `LayoutNode` is itself a borderless `SplitPane`
    /// with no outer node padding, so parent borders can sit flush and render
    /// seamless T-junctions (`├`, `┤`, `┬`, `┴`, `┼`).
    fn asBorderlessSplitPane(node_ptr: *const LayoutNode) ?*const SplitPane {
        if (node_ptr.padding.left != 0 or node_ptr.padding.right != 0 or
            node_ptr.padding.top != 0 or node_ptr.padding.bottom != 0)
        {
            return null;
        }
        if (node_ptr.content == .local_widget) {
            const lw = node_ptr.content.local_widget;
            if (lw.viewFn == &render and lw.renderWithPositionsFn == &renderWithPositions) {
                const child: *const SplitPane = @ptrCast(@alignCast(lw.ptr));
                if (!child.outer_border) return child;
            }
        }
        return null;
    }

    fn effectivePadX(override: ?u16, child: *const LayoutNode, default_pad: u16) u16 {
        if (override) |p| return p;
        if (asBorderlessSplitPane(child) != null) return 0;
        return default_pad;
    }

    fn effectivePadY(child: *const LayoutNode, default_pad: u16) u16 {
        if (asBorderlessSplitPane(child) != null) return 0;
        return default_pad;
    }

    const MAX_JUNCTIONS = 16;

    const JunctionList = struct {
        coords: [MAX_JUNCTIONS]u16 = undefined,
        len: usize = 0,

        fn add(self: *JunctionList, coord: u16) void {
            if (self.len >= MAX_JUNCTIONS) return;
            for (self.coords[0..self.len]) |c| {
                if (c == coord) return;
            }
            self.coords[self.len] = coord;
            self.len += 1;
        }

        fn contains(self: *const JunctionList, coord: u16) bool {
            for (self.coords[0..self.len]) |c| {
                if (c == coord) return true;
            }
            return false;
        }
    };

    const SideEdge = enum { left, right };
    const CrossEdge = enum { top, bottom };

    /// Collect parent-local `y` rows where nested borderless horizontal dividers
    /// meet the `edge` vertical boundary of `node_ptr`.
    fn collectVerticalJunctions(
        node_ptr: *const LayoutNode,
        w: u16,
        h: u16,
        y_offset: u16,
        edge: SideEdge,
        out: *JunctionList,
    ) void {
        const child = asBorderlessSplitPane(node_ptr) orelse return;
        if (child.orientation == .vertical) {
            if (w < 1 or h < 3) return;
            const div_y = child.resolveDivider(h);
            out.add(y_offset + div_y);
            const top_h = div_y;
            const bot_h = h -| (div_y + 1);
            if (top_h > 0 and effectivePadX(child.left_pad_x, child.left, child.inner_pad_x) == 0) {
                collectVerticalJunctions(child.left, w, top_h, y_offset, edge, out);
            }
            if (bot_h > 0 and effectivePadX(child.right_pad_x, child.right, child.inner_pad_x) == 0) {
                collectVerticalJunctions(child.right, w, bot_h, y_offset + div_y + 1, edge, out);
            }
        } else {
            if (w < 3 or h < 1) return;
            const div_x = child.resolveDivider(w);
            switch (edge) {
                .left => {
                    if (div_x > 0 and effectivePadX(child.left_pad_x, child.left, child.inner_pad_x) == 0 and
                        effectivePadY(child.left, child.inner_pad_y) == 0)
                    {
                        collectVerticalJunctions(child.left, div_x, h, y_offset, .left, out);
                    }
                },
                .right => {
                    const right_w = w -| (div_x + 1);
                    if (right_w > 0 and effectivePadX(child.right_pad_x, child.right, child.inner_pad_x) == 0 and
                        effectivePadY(child.right, child.inner_pad_y) == 0)
                    {
                        collectVerticalJunctions(child.right, right_w, h, y_offset, .right, out);
                    }
                },
            }
        }
    }

    /// Collect parent-local `x` columns where nested borderless vertical dividers
    /// meet the `edge` horizontal boundary of `node_ptr`.
    fn collectHorizontalJunctions(
        node_ptr: *const LayoutNode,
        w: u16,
        h: u16,
        x_offset: u16,
        edge: CrossEdge,
        out: *JunctionList,
    ) void {
        const child = asBorderlessSplitPane(node_ptr) orelse return;
        if (child.orientation == .horizontal) {
            if (w < 3 or h < 1) return;
            const div_x = child.resolveDivider(w);
            out.add(x_offset + div_x);
            const left_w = div_x;
            const right_w = w -| (div_x + 1);
            if (left_w > 0 and effectivePadX(child.left_pad_x, child.left, child.inner_pad_x) == 0 and
                effectivePadY(child.left, child.inner_pad_y) == 0)
            {
                collectHorizontalJunctions(child.left, left_w, h, x_offset, edge, out);
            }
            if (right_w > 0 and effectivePadX(child.right_pad_x, child.right, child.inner_pad_x) == 0 and
                effectivePadY(child.right, child.inner_pad_y) == 0)
            {
                collectHorizontalJunctions(child.right, right_w, h, x_offset + div_x + 1, edge, out);
            }
        } else {
            if (w < 1 or h < 3) return;
            const div_y = child.resolveDivider(h);
            switch (edge) {
                .top => {
                    if (div_y > 0 and effectivePadX(child.left_pad_x, child.left, child.inner_pad_x) == 0) {
                        collectHorizontalJunctions(child.left, w, div_y, x_offset, .top, out);
                    }
                },
                .bottom => {
                    const bot_h = h -| (div_y + 1);
                    if (bot_h > 0 and effectivePadX(child.right_pad_x, child.right, child.inner_pad_x) == 0) {
                        collectHorizontalJunctions(child.right, w, bot_h, x_offset, .bottom, out);
                    }
                },
            }
        }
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
            const inner_h: u16 = size.h - 2;

            const l_pad_x: u16 = effectivePadX(self.left_pad_x, self.left, self.inner_pad_x);
            const r_pad_x: u16 = effectivePadX(self.right_pad_x, self.right, self.inner_pad_x);
            const l_pad_y: u16 = effectivePadY(self.left, self.inner_pad_y);
            const r_pad_y: u16 = effectivePadY(self.right, self.inner_pad_y);

            // Collect flush T-junction rows from direct borderless SplitPane children
            var outer_left_j: JunctionList = .{};
            var outer_right_j: JunctionList = .{};
            var div_left_j: JunctionList = .{};
            var div_right_j: JunctionList = .{};

            if (l_pad_x == 0 and l_pad_y == 0 and left_span > 0 and inner_h > 0) {
                const lw: u16 = @intCast(left_span);
                collectVerticalJunctions(self.left, lw, inner_h, 1, .left, &outer_left_j);
                collectVerticalJunctions(self.left, lw, inner_h, 1, .right, &div_left_j);
            }
            if (r_pad_x == 0 and r_pad_y == 0 and right_span > 0 and inner_h > 0) {
                const rw: u16 = @intCast(right_span);
                collectVerticalJunctions(self.right, rw, inner_h, 1, .left, &div_right_j);
                collectVerticalJunctions(self.right, rw, inner_h, 1, .right, &outer_right_j);
            }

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

            // Pick grip row: prefer midpoint, nudging ±1 if a T-junction sits on the midpoint
            const grip_y: ?u16 = blk: {
                if (!self.show_grip or size.h < 5) break :blk null;
                if (!div_left_j.contains(grip_mid_y) and !div_right_j.contains(grip_mid_y)) break :blk grip_mid_y;
                if (grip_mid_y > 1 and !div_left_j.contains(grip_mid_y - 1) and !div_right_j.contains(grip_mid_y - 1)) break :blk grip_mid_y - 1;
                if (grip_mid_y + 1 < size.h - 1 and !div_left_j.contains(grip_mid_y + 1) and !div_right_j.contains(grip_mid_y + 1)) break :blk grip_mid_y + 1;
                break :blk null;
            };

            // Side borders & shared continuous non-bold vertical divider (with flush T-junctions)
            var y: u16 = 1;
            while (y < size.h - 1) : (y += 1) {
                try emitStyle(&cmds, allocator, self.border_style);
                try cmds.append(allocator, .{ .move_cursor = .{ .x = 0, .y = y } });
                try cmds.append(allocator, .{ .draw_text = .{ .text = if (outer_left_j.contains(y)) "├" else "│" } });
                try cmds.append(allocator, .{ .move_cursor = .{ .x = size.w - 1, .y = y } });
                try cmds.append(allocator, .{ .draw_text = .{ .text = if (outer_right_j.contains(y)) "┤" else "│" } });

                try emitStyle(&cmds, allocator, safe_divider_style);
                try cmds.append(allocator, .{ .move_cursor = .{ .x = div_x, .y = y } });
                const l_hit = div_left_j.contains(y);
                const r_hit = div_right_j.contains(y);
                const glyph: []const u8 = if (l_hit and r_hit)
                    "┼"
                else if (l_hit)
                    "┤"
                else if (r_hit)
                    "├"
                else if (grip_y != null and y == grip_y.?)
                    "⋮"
                else
                    "│";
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

            const l_pad_x2: usize = @as(usize, l_pad_x) * 2;
            const l_pad_y2: u16 = l_pad_y *| 2;
            if (left_span > l_pad_x2 and inner_h > l_pad_y2) {
                const left_bounds = Rect{
                    .x = 1 + l_pad_x,
                    .y = 1 + l_pad_y,
                    .w = @intCast(left_span - l_pad_x2),
                    .h = inner_h - l_pad_y2,
                };
                const left_res = try layout.renderTreeWithPositions(self.left, left_bounds, allocator);
                defer allocator.free(left_res.commands);
                defer allocator.free(left_res.widget_positions);
                try cmds.appendSlice(allocator, left_res.commands);
                try positions.appendSlice(allocator, left_res.widget_positions);
            }

            const r_pad_x2: usize = @as(usize, r_pad_x) * 2;
            const r_pad_y2: u16 = r_pad_y *| 2;
            if (right_span > r_pad_x2 and inner_h > r_pad_y2) {
                const right_bounds = Rect{
                    .x = div_x + 1 + r_pad_x,
                    .y = 1 + r_pad_y,
                    .w = @intCast(right_span - r_pad_x2),
                    .h = inner_h - r_pad_y2,
                };
                const right_res = try layout.renderTreeWithPositions(self.right, right_bounds, allocator);
                defer allocator.free(right_res.commands);
                defer allocator.free(right_res.widget_positions);
                try cmds.appendSlice(allocator, right_res.commands);
                try positions.appendSlice(allocator, right_res.widget_positions);
            }
        } else {
            // Borderless nested horizontal split: only the shared interior vertical divider
            const left_w: u16 = div_x;
            const right_w: u16 = size.w -| (div_x + 1);
            const l_pad_x: u16 = effectivePadX(self.left_pad_x, self.left, self.inner_pad_x);
            const r_pad_x: u16 = effectivePadX(self.right_pad_x, self.right, self.inner_pad_x);
            const l_pad_y: u16 = effectivePadY(self.left, self.inner_pad_y);
            const r_pad_y: u16 = effectivePadY(self.right, self.inner_pad_y);

            var div_left_j: JunctionList = .{};
            var div_right_j: JunctionList = .{};
            if (l_pad_x == 0 and l_pad_y == 0 and left_w > 0 and size.h > 0) {
                collectVerticalJunctions(self.left, left_w, size.h, 0, .right, &div_left_j);
            }
            if (r_pad_x == 0 and r_pad_y == 0 and right_w > 0 and size.h > 0) {
                collectVerticalJunctions(self.right, right_w, size.h, 0, .left, &div_right_j);
            }

            const grip_y: ?u16 = blk: {
                if (!self.show_grip or size.h < 3) break :blk null;
                if (!div_left_j.contains(grip_mid_y) and !div_right_j.contains(grip_mid_y)) break :blk grip_mid_y;
                if (grip_mid_y > 0 and !div_left_j.contains(grip_mid_y - 1) and !div_right_j.contains(grip_mid_y - 1)) break :blk grip_mid_y - 1;
                if (grip_mid_y + 1 < size.h and !div_left_j.contains(grip_mid_y + 1) and !div_right_j.contains(grip_mid_y + 1)) break :blk grip_mid_y + 1;
                break :blk null;
            };

            var y: u16 = 0;
            while (y < size.h) : (y += 1) {
                try emitStyle(&cmds, allocator, safe_divider_style);
                try cmds.append(allocator, .{ .move_cursor = .{ .x = div_x, .y = y } });
                const l_hit = div_left_j.contains(y);
                const r_hit = div_right_j.contains(y);
                const glyph: []const u8 = if (l_hit and r_hit)
                    "┼"
                else if (l_hit)
                    "┤"
                else if (r_hit)
                    "├"
                else if (grip_y != null and y == grip_y.?)
                    "⋮"
                else
                    "│";
                try cmds.append(allocator, .{ .draw_text = .{ .text = glyph } });
            }
            try cmds.append(allocator, .reset_attributes);

            const l_pad_x2: usize = @as(usize, l_pad_x) * 2;
            const l_pad_y2: u16 = l_pad_y *| 2;
            if (left_w > l_pad_x2 and size.h > l_pad_y2) {
                const left_res = try layout.renderTreeWithPositions(self.left, .{
                    .x = l_pad_x,
                    .y = l_pad_y,
                    .w = @intCast(left_w - l_pad_x2),
                    .h = size.h - l_pad_y2,
                }, allocator);
                defer allocator.free(left_res.commands);
                defer allocator.free(left_res.widget_positions);
                try cmds.appendSlice(allocator, left_res.commands);
                try positions.appendSlice(allocator, left_res.widget_positions);
            }

            const r_pad_x2: usize = @as(usize, r_pad_x) * 2;
            const r_pad_y2: u16 = r_pad_y *| 2;
            if (right_w > r_pad_x2 and size.h > r_pad_y2) {
                const right_res = try layout.renderTreeWithPositions(self.right, .{
                    .x = div_x + 1 + r_pad_x,
                    .y = r_pad_y,
                    .w = @intCast(right_w - r_pad_x2),
                    .h = size.h - r_pad_y2,
                }, allocator);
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

        // Register exact 1-row grab target on the shared horizontal divider for HitMap
        // (a single terminal row is already ~18-20px tall, so exact-row targeting
        // avoids false hover highlights on adjacent content lines above or below).
        if (self.sizer_id) |sid| {
            try positions.append(allocator, .{
                .widget_ptr = @constCast(sid),
                .bounds = .{ .x = 0, .y = div_y, .w = size.w, .h = 1 },
            });
        }

        if (self.outer_border) {
            const inner_w: usize = size.w - 2;
            const top_h: u16 = div_y -| 1;
            const bot_h: u16 = (size.h - 1) -| (div_y + 1);
            const top_pad_x: u16 = effectivePadX(self.left_pad_x, self.left, self.inner_pad_x);
            const bot_pad_x: u16 = effectivePadX(self.right_pad_x, self.right, self.inner_pad_x);

            // Collect flush T-junction columns from direct borderless SplitPane children
            var outer_top_j: JunctionList = .{};
            var outer_bot_j: JunctionList = .{};
            var div_top_j: JunctionList = .{};
            var div_bot_j: JunctionList = .{};

            if (top_pad_x == 0 and inner_w > 0 and top_h > 0) {
                const iw: u16 = @intCast(inner_w);
                collectHorizontalJunctions(self.left, iw, top_h, 1, .top, &outer_top_j);
                collectHorizontalJunctions(self.left, iw, top_h, 1, .bottom, &div_top_j);
            }
            if (bot_pad_x == 0 and inner_w > 0 and bot_h > 0) {
                const iw: u16 = @intCast(inner_w);
                collectHorizontalJunctions(self.right, iw, bot_h, 1, .top, &div_bot_j);
                collectHorizontalJunctions(self.right, iw, bot_h, 1, .bottom, &outer_bot_j);
            }

            // Top border: ╭─ left_title ───╮ (or ╭─ child.left_title ─┬─ child.right_title ─╮ when nested!)
            try cmds.append(allocator, .{ .move_cursor = .{ .x = 0, .y = 0 } });
            try emitStyle(&cmds, allocator, self.border_style);
            try cmds.append(allocator, .{ .draw_text = .{ .text = "╭" } });
            if (asBorderlessSplitPane(self.left)) |top_child| {
                if (top_child.orientation == .horizontal and top_pad_x == 0 and inner_w >= 3 and
                    (top_child.left_title.len > 0 or top_child.right_title.len > 0))
                {
                    const jx: u16 = 1 + top_child.resolveDivider(@intCast(inner_w));
                    const lspan: usize = jx -| 1;
                    const rspan: usize = (size.w - 1) -| (jx + 1);
                    try emitRowSegment(&cmds, allocator, 1, 0, lspan, top_child.left_title, self.border_style, self.title_style);
                    try emitStyle(&cmds, allocator, self.border_style);
                    try cmds.append(allocator, .{ .move_cursor = .{ .x = jx, .y = 0 } });
                    try cmds.append(allocator, .{ .draw_text = .{ .text = "┬" } });
                    try emitRowSegment(&cmds, allocator, jx + 1, 0, rspan, top_child.right_title, self.border_style, self.title_style);
                } else {
                    try emitRowSegment(&cmds, allocator, 1, 0, inner_w, self.left_title, self.border_style, self.title_style);
                }
            } else {
                try emitRowSegment(&cmds, allocator, 1, 0, inner_w, self.left_title, self.border_style, self.title_style);
            }
            if (outer_top_j.len > 0) {
                try emitStyle(&cmds, allocator, self.border_style);
                for (outer_top_j.coords[0..outer_top_j.len]) |jx| {
                    try cmds.append(allocator, .{ .move_cursor = .{ .x = jx, .y = 0 } });
                    try cmds.append(allocator, .{ .draw_text = .{ .text = "┬" } });
                }
            }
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

            // Shared horizontal divider: ├─ right_title ───┤ (or per-pane child titles when nested!)
            try emitStyle(&cmds, allocator, safe_divider_style);
            try cmds.append(allocator, .{ .move_cursor = .{ .x = 0, .y = div_y } });
            try cmds.append(allocator, .{ .draw_text = .{ .text = "├" } });
            var div_title_ranges: [2]ColRange = .{ .{}, .{} };
            if (self.right_title.len == 0) {
                if (asBorderlessSplitPane(self.right)) |bot_child| {
                    if (bot_child.orientation == .horizontal and bot_pad_x == 0 and inner_w >= 3 and
                        (bot_child.left_title.len > 0 or bot_child.right_title.len > 0))
                    {
                        const jx: u16 = 1 + bot_child.resolveDivider(@intCast(inner_w));
                        const lspan: usize = jx -| 1;
                        const rspan: usize = (size.w - 1) -| (jx + 1);
                        try emitRowSegment(&cmds, allocator, 1, div_y, lspan, bot_child.left_title, safe_divider_style, self.title_style);
                        div_title_ranges[0] = rowSegmentTitleRange(1, lspan, bot_child.left_title);
                        try emitStyle(&cmds, allocator, safe_divider_style);
                        try cmds.append(allocator, .{ .move_cursor = .{ .x = jx, .y = div_y } });
                        try cmds.append(allocator, .{ .draw_text = .{ .text = if (div_top_j.contains(jx)) "┼" else "┬" } });
                        try emitRowSegment(&cmds, allocator, jx + 1, div_y, rspan, bot_child.right_title, safe_divider_style, self.title_style);
                        div_title_ranges[1] = rowSegmentTitleRange(jx + 1, rspan, bot_child.right_title);
                    } else {
                        try emitRowSegment(&cmds, allocator, 1, div_y, inner_w, self.right_title, safe_divider_style, self.title_style);
                        div_title_ranges[0] = rowSegmentTitleRange(1, inner_w, self.right_title);
                    }
                } else {
                    try emitRowSegment(&cmds, allocator, 1, div_y, inner_w, self.right_title, safe_divider_style, self.title_style);
                    div_title_ranges[0] = rowSegmentTitleRange(1, inner_w, self.right_title);
                }
            } else {
                try emitRowSegment(&cmds, allocator, 1, div_y, inner_w, self.right_title, safe_divider_style, self.title_style);
                div_title_ranges[0] = rowSegmentTitleRange(1, inner_w, self.right_title);
            }
            if (self.show_grip and size.w >= 7) {
                try emitStyle(&cmds, allocator, safe_divider_style);
                try cmds.append(allocator, .{ .move_cursor = .{ .x = size.w - 3, .y = div_y } });
                try cmds.append(allocator, .{ .draw_text = .{ .text = "⋯" } });
            }
            if (div_top_j.len > 0 or div_bot_j.len > 0) {
                try emitStyle(&cmds, allocator, safe_divider_style);
                for (div_top_j.coords[0..div_top_j.len]) |jx| {
                    const has_bot = div_bot_j.contains(jx);
                    // Never stamp a standalone ┴ over a title glyph on the divider
                    if (!has_bot and (div_title_ranges[0].contains(jx) or div_title_ranges[1].contains(jx))) continue;
                    try cmds.append(allocator, .{ .move_cursor = .{ .x = jx, .y = div_y } });
                    try cmds.append(allocator, .{ .draw_text = .{ .text = if (has_bot) "┼" else "┴" } });
                }
                for (div_bot_j.coords[0..div_bot_j.len]) |jx| {
                    if (div_top_j.contains(jx)) continue;
                    if (div_title_ranges[0].contains(jx) or div_title_ranges[1].contains(jx)) continue;
                    try cmds.append(allocator, .{ .move_cursor = .{ .x = jx, .y = div_y } });
                    try cmds.append(allocator, .{ .draw_text = .{ .text = "┬" } });
                }
            }
            try emitStyle(&cmds, allocator, safe_divider_style);
            try cmds.append(allocator, .{ .move_cursor = .{ .x = size.w - 1, .y = div_y } });
            try cmds.append(allocator, .{ .draw_text = .{ .text = "┤" } });

            // Bottom border: ╰───────────╯ (with optional ┴ junctions)
            try emitStyle(&cmds, allocator, self.border_style);
            try cmds.append(allocator, .{ .move_cursor = .{ .x = 0, .y = size.h - 1 } });
            try cmds.append(allocator, .{ .draw_text = .{ .text = "╰" } });
            try emitHorizontalRule(&cmds, allocator, inner_w);
            try cmds.append(allocator, .{ .draw_text = .{ .text = "╯" } });
            if (outer_bot_j.len > 0) {
                for (outer_bot_j.coords[0..outer_bot_j.len]) |jx| {
                    try cmds.append(allocator, .{ .move_cursor = .{ .x = jx, .y = size.h - 1 } });
                    try cmds.append(allocator, .{ .draw_text = .{ .text = "┴" } });
                }
            }
            try cmds.append(allocator, .reset_attributes);

            const top_pad_x2: usize = @as(usize, top_pad_x) * 2;
            if (inner_w > top_pad_x2 and top_h > 0) {
                const top_res = try layout.renderTreeWithPositions(self.left, .{
                    .x = 1 + top_pad_x,
                    .y = 1,
                    .w = @intCast(inner_w - top_pad_x2),
                    .h = top_h,
                }, allocator);
                defer allocator.free(top_res.commands);
                defer allocator.free(top_res.widget_positions);
                try cmds.appendSlice(allocator, top_res.commands);
                try positions.appendSlice(allocator, top_res.widget_positions);
            }

            const bot_pad_x2: usize = @as(usize, bot_pad_x) * 2;
            if (inner_w > bot_pad_x2 and bot_h > 0) {
                const bot_res = try layout.renderTreeWithPositions(self.right, .{
                    .x = 1 + bot_pad_x,
                    .y = div_y + 1,
                    .w = @intCast(inner_w - bot_pad_x2),
                    .h = bot_h,
                }, allocator);
                defer allocator.free(bot_res.commands);
                defer allocator.free(bot_res.widget_positions);
                try cmds.appendSlice(allocator, bot_res.commands);
                try positions.appendSlice(allocator, bot_res.widget_positions);
            }
        } else {
            // Borderless nested vertical split: divider spans full `size.w` (zero gap!),
            // while leaf children still receive `inner_pad_x` breathing room.
            const top_h: u16 = div_y;
            const bot_h: u16 = size.h -| (div_y + 1);
            const top_pad_x: u16 = effectivePadX(self.left_pad_x, self.left, self.inner_pad_x);
            const bot_pad_x: u16 = effectivePadX(self.right_pad_x, self.right, self.inner_pad_x);

            var div_top_j: JunctionList = .{};
            var div_bot_j: JunctionList = .{};
            if (top_pad_x == 0 and size.w > 0 and top_h > 0) {
                collectHorizontalJunctions(self.left, size.w, top_h, 0, .bottom, &div_top_j);
            }
            if (bot_pad_x == 0 and size.w > 0 and bot_h > 0) {
                collectHorizontalJunctions(self.right, size.w, bot_h, 0, .top, &div_bot_j);
            }

            var div_title_ranges: [2]ColRange = .{ .{}, .{} };
            if (self.right_title.len == 0) {
                if (asBorderlessSplitPane(self.right)) |bot_child| {
                    if (bot_child.orientation == .horizontal and bot_pad_x == 0 and size.w >= 3 and
                        (bot_child.left_title.len > 0 or bot_child.right_title.len > 0))
                    {
                        const jx: u16 = bot_child.resolveDivider(size.w);
                        const lspan: usize = jx;
                        const rspan: usize = size.w -| (jx + 1);
                        try emitRowSegment(&cmds, allocator, 0, div_y, lspan, bot_child.left_title, safe_divider_style, self.title_style);
                        div_title_ranges[0] = rowSegmentTitleRange(0, lspan, bot_child.left_title);
                        try emitStyle(&cmds, allocator, safe_divider_style);
                        try cmds.append(allocator, .{ .move_cursor = .{ .x = jx, .y = div_y } });
                        try cmds.append(allocator, .{ .draw_text = .{ .text = if (div_top_j.contains(jx)) "┼" else "┬" } });
                        try emitRowSegment(&cmds, allocator, jx + 1, div_y, rspan, bot_child.right_title, safe_divider_style, self.title_style);
                        div_title_ranges[1] = rowSegmentTitleRange(jx + 1, rspan, bot_child.right_title);
                    } else {
                        try emitRowSegment(&cmds, allocator, 0, div_y, size.w, self.right_title, safe_divider_style, self.title_style);
                        div_title_ranges[0] = rowSegmentTitleRange(0, size.w, self.right_title);
                    }
                } else {
                    try emitRowSegment(&cmds, allocator, 0, div_y, size.w, self.right_title, safe_divider_style, self.title_style);
                    div_title_ranges[0] = rowSegmentTitleRange(0, size.w, self.right_title);
                }
            } else {
                try emitRowSegment(&cmds, allocator, 0, div_y, size.w, self.right_title, safe_divider_style, self.title_style);
                div_title_ranges[0] = rowSegmentTitleRange(0, size.w, self.right_title);
            }
            if (self.show_grip and size.w >= 5) {
                try emitStyle(&cmds, allocator, safe_divider_style);
                try cmds.append(allocator, .{ .move_cursor = .{ .x = size.w - 2, .y = div_y } });
                try cmds.append(allocator, .{ .draw_text = .{ .text = "⋯" } });
                try cmds.append(allocator, .reset_attributes);
            }
            if (div_top_j.len > 0 or div_bot_j.len > 0) {
                try emitStyle(&cmds, allocator, safe_divider_style);
                for (div_top_j.coords[0..div_top_j.len]) |jx| {
                    const has_bot = div_bot_j.contains(jx);
                    if (!has_bot and (div_title_ranges[0].contains(jx) or div_title_ranges[1].contains(jx))) continue;
                    try cmds.append(allocator, .{ .move_cursor = .{ .x = jx, .y = div_y } });
                    try cmds.append(allocator, .{ .draw_text = .{ .text = if (has_bot) "┼" else "┴" } });
                }
                for (div_bot_j.coords[0..div_bot_j.len]) |jx| {
                    if (div_top_j.contains(jx)) continue;
                    if (div_title_ranges[0].contains(jx) or div_title_ranges[1].contains(jx)) continue;
                    try cmds.append(allocator, .{ .move_cursor = .{ .x = jx, .y = div_y } });
                    try cmds.append(allocator, .{ .draw_text = .{ .text = "┬" } });
                }
                try cmds.append(allocator, .reset_attributes);
            }

            const top_pad_x2: usize = @as(usize, top_pad_x) * 2;
            if (size.w > top_pad_x2 and top_h > 0) {
                const top_res = try layout.renderTreeWithPositions(self.left, .{
                    .x = top_pad_x,
                    .y = 0,
                    .w = @intCast(size.w - top_pad_x2),
                    .h = top_h,
                }, allocator);
                defer allocator.free(top_res.commands);
                defer allocator.free(top_res.widget_positions);
                try cmds.appendSlice(allocator, top_res.commands);
                try positions.appendSlice(allocator, top_res.widget_positions);
            }
            const bot_pad_x2: usize = @as(usize, bot_pad_x) * 2;
            if (size.w > bot_pad_x2 and bot_h > 0) {
                const bot_res = try layout.renderTreeWithPositions(self.right, .{
                    .x = bot_pad_x,
                    .y = div_y + 1,
                    .w = @intCast(size.w - bot_pad_x2),
                    .h = bot_h,
                }, allocator);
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
    try std.testing.expect(state.handleMouse(hmap, .{ .x = sizer_b.x + 2, .y = sizer_b.y, .button = .left, .kind = .press }));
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

fn replayCodepointsToGrid(
    allocator: Allocator,
    w: u16,
    h: u16,
    cmds: []const DrawCommand,
) ![]u21 {
    const grid = try allocator.alloc(u21, @as(usize, w) * @as(usize, h));
    @memset(grid, ' ');
    var cx: u16 = 0;
    var cy: u16 = 0;
    for (cmds) |cmd| {
        switch (cmd) {
            .move_cursor => |p| {
                cx = p.x;
                cy = p.y;
            },
            .draw_text => |t| {
                var it = std.unicode.Utf8Iterator{ .bytes = t.text, .i = 0 };
                while (it.nextCodepoint()) |cp| {
                    if (cx < w and cy < h) {
                        grid[@as(usize, cy) * @as(usize, w) + @as(usize, cx)] = cp;
                    }
                    cx +|= 1;
                }
            },
            else => {},
        }
    }
    return grid;
}

test "SplitPane nested borderless vertical inside bordered horizontal has flush T-junctions and leaf padding" {
    const alloc = std.testing.allocator;

    var top_w = layout.LocalText.init("TopPane");
    var bot_w = layout.LocalText.init("BottomPane");
    var side_w = layout.LocalText.init("SidePane");
    const top_node = LayoutNode.localWidget(top_w.localWidget());
    const bot_node = LayoutNode.localWidget(bot_w.localWidget());
    const side_node = LayoutNode.localWidget(side_w.localWidget());

    const nested = SplitPane.init(&top_node, &bot_node, .{
        .orientation = .vertical,
        .outer_border = false,
        .split_col = 5,
        .min_left = 2,
        .min_right = 2,
        .right_title = "Input",
    });
    const nested_node = nested.node();

    const outer = SplitPane.init(&nested_node, &side_node, .{
        .orientation = .horizontal,
        .split_col = 20,
        .min_left = 8,
        .min_right = 8,
        .left_title = "Main",
        .right_title = "Side",
    });
    const root = outer.node();

    const w: u16 = 40;
    const h: u16 = 12;
    const res = try layout.renderTreeWithPositions(&root, .{ .x = 0, .y = 0, .w = w, .h = h }, alloc);
    defer alloc.free(res.commands);
    defer alloc.free(res.widget_positions);

    const grid = try replayCodepointsToGrid(alloc, w, h, res.commands);
    defer alloc.free(grid);

    const at = struct {
        fn get(g: []const u21, width: u16, x: u16, y: u16) u21 {
            return g[@as(usize, y) * @as(usize, width) + @as(usize, x)];
        }
    }.get;

    // Outer divider at x = 20, nested horizontal divider at local y = 5 -> outer y = 6
    try std.testing.expectEqual(@as(u21, '├'), at(grid, w, 0, 6));
    try std.testing.expectEqual(@as(u21, '─'), at(grid, w, 1, 6));
    try std.testing.expectEqual(@as(u21, '─'), at(grid, w, 19, 6));
    try std.testing.expectEqual(@as(u21, '┤'), at(grid, w, 20, 6));
    try std.testing.expectEqual(@as(u21, '│'), at(grid, w, 39, 6));

    // Leaf children inside borderless vertical SplitPane STILL have 1-cell horizontal breathing room
    const hmap = HitMap{ .positions = res.widget_positions };
    const top_b = hmap.boundsOf(&top_w).?;
    const bot_b = hmap.boundsOf(&bot_w).?;
    const side_b = hmap.boundsOf(&side_w).?;

    // Left span is x=1..19 (w=19). Nested leaves get inner_pad_x=1 -> x=2, w=17
    try std.testing.expectEqual(@as(u16, 2), top_b.x);
    try std.testing.expectEqual(@as(u16, 1), top_b.y);
    try std.testing.expectEqual(@as(u16, 17), top_b.w);
    try std.testing.expectEqual(@as(u16, 5), top_b.h);

    try std.testing.expectEqual(@as(u16, 2), bot_b.x);
    try std.testing.expectEqual(@as(u16, 7), bot_b.y);
    try std.testing.expectEqual(@as(u16, 17), bot_b.w);
    try std.testing.expectEqual(@as(u16, 4), bot_b.h);

    // Right leaf pane gets normal outer inner_pad_x=1 -> x=22, w=16
    try std.testing.expectEqual(@as(u16, 22), side_b.x);
    try std.testing.expectEqual(@as(u16, 16), side_b.w);
}

test "SplitPane dual nested vertical splits emit cross junction (┼) on matching rows and T-junctions on distinct rows" {
    const alloc = std.testing.allocator;
    const leaf = LayoutNode.text("X");

    // Same row: both nested splits divide at local y = 4 -> outer y = 5
    const left_same = SplitPane.init(&leaf, &leaf, .{
        .orientation = .vertical,
        .outer_border = false,
        .split_col = 4,
        .min_left = 1,
        .min_right = 1,
    });
    const right_same = SplitPane.init(&leaf, &leaf, .{
        .orientation = .vertical,
        .outer_border = false,
        .split_col = 4,
        .min_left = 1,
        .min_right = 1,
    });
    const l_node = left_same.node();
    const r_node = right_same.node();
    const outer_same = SplitPane.init(&l_node, &r_node, .{
        .orientation = .horizontal,
        .split_col = 15,
        .min_left = 4,
        .min_right = 4,
    });
    const root_same = outer_same.node();
    const res_same = try layout.renderTreeWithPositions(&root_same, .{ .x = 0, .y = 0, .w = 32, .h = 12 }, alloc);
    defer alloc.free(res_same.commands);
    defer alloc.free(res_same.widget_positions);

    const g1 = try replayCodepointsToGrid(alloc, 32, 12, res_same.commands);
    defer alloc.free(g1);
    try std.testing.expectEqual(@as(u21, '├'), g1[5 * 32 + 0]);
    try std.testing.expectEqual(@as(u21, '┼'), g1[5 * 32 + 15]);
    try std.testing.expectEqual(@as(u21, '┤'), g1[5 * 32 + 31]);

    // Distinct rows: left at outer y = 4, right at outer y = 7
    const left_diff = SplitPane.init(&leaf, &leaf, .{
        .orientation = .vertical,
        .outer_border = false,
        .split_col = 3,
        .min_left = 1,
        .min_right = 1,
    });
    const right_diff = SplitPane.init(&leaf, &leaf, .{
        .orientation = .vertical,
        .outer_border = false,
        .split_col = 6,
        .min_left = 1,
        .min_right = 1,
    });
    const ld_node = left_diff.node();
    const rd_node = right_diff.node();
    const outer_diff = SplitPane.init(&ld_node, &rd_node, .{
        .orientation = .horizontal,
        .split_col = 15,
        .min_left = 4,
        .min_right = 4,
    });
    const root_diff = outer_diff.node();
    const res_diff = try layout.renderTreeWithPositions(&root_diff, .{ .x = 0, .y = 0, .w = 32, .h = 12 }, alloc);
    defer alloc.free(res_diff.commands);
    defer alloc.free(res_diff.widget_positions);

    const g2 = try replayCodepointsToGrid(alloc, 32, 12, res_diff.commands);
    defer alloc.free(g2);
    try std.testing.expectEqual(@as(u21, '├'), g2[4 * 32 + 0]);
    try std.testing.expectEqual(@as(u21, '┤'), g2[4 * 32 + 15]);
    try std.testing.expectEqual(@as(u21, '│'), g2[4 * 32 + 31]);
    try std.testing.expectEqual(@as(u21, '│'), g2[7 * 32 + 0]);
    try std.testing.expectEqual(@as(u21, '├'), g2[7 * 32 + 15]);
    try std.testing.expectEqual(@as(u21, '┤'), g2[7 * 32 + 31]);
}

test "SplitPane nested borderless horizontal inside bordered vertical emits ┬/┴/┼ junctions" {
    const alloc = std.testing.allocator;
    const leaf = LayoutNode.text("Cell");

    const top_hsplit = SplitPane.init(&leaf, &leaf, .{
        .orientation = .horizontal,
        .outer_border = false,
        .split_col = 10,
        .min_left = 2,
        .min_right = 2,
    });
    const bot_hsplit = SplitPane.init(&leaf, &leaf, .{
        .orientation = .horizontal,
        .outer_border = false,
        .split_col = 10,
        .min_left = 2,
        .min_right = 2,
    });
    const t_node = top_hsplit.node();
    const b_node = bot_hsplit.node();

    const outer_v = SplitPane.init(&t_node, &b_node, .{
        .orientation = .vertical,
        .split_col = 5,
        .min_left = 2,
        .min_right = 2,
    });
    const root = outer_v.node();
    const res = try layout.renderTreeWithPositions(&root, .{ .x = 0, .y = 0, .w = 30, .h = 11 }, alloc);
    defer alloc.free(res.commands);
    defer alloc.free(res.widget_positions);

    const g = try replayCodepointsToGrid(alloc, 30, 11, res.commands);
    defer alloc.free(g);

    // Local div_x = 10 -> outer x = 11
    try std.testing.expectEqual(@as(u21, '┬'), g[0 * 30 + 11]);
    try std.testing.expectEqual(@as(u21, '│'), g[2 * 30 + 11]);
    try std.testing.expectEqual(@as(u21, '┼'), g[5 * 30 + 11]);
    try std.testing.expectEqual(@as(u21, '│'), g[8 * 30 + 11]);
    try std.testing.expectEqual(@as(u21, '┴'), g[10 * 30 + 11]);
}

test "SplitPane explicit left_pad_x / right_pad_x overrides and degenerate nested sizes 0x0..4x4" {
    const alloc = std.testing.allocator;

    var left_w = layout.LocalText.init("Flush");
    var right_w = layout.LocalText.init("Padded");
    const l_leaf = LayoutNode.localWidget(left_w.localWidget());
    const r_leaf = LayoutNode.localWidget(right_w.localWidget());

    // Explicit left_pad_x = 0 removes padding for a regular leaf while right stays at inner_pad_x = 1
    const split = SplitPane.init(&l_leaf, &r_leaf, .{
        .split_col = 12,
        .min_left = 4,
        .min_right = 4,
        .inner_pad_x = 1,
        .left_pad_x = 0,
    });
    const root = split.node();
    const res = try layout.renderTreeWithPositions(&root, .{ .x = 0, .y = 0, .w = 28, .h = 6 }, alloc);
    defer alloc.free(res.commands);
    defer alloc.free(res.widget_positions);

    const hmap = HitMap{ .positions = res.widget_positions };
    const lb = hmap.boundsOf(&left_w).?;
    const rb = hmap.boundsOf(&right_w).?;
    try std.testing.expectEqual(@as(u16, 1), lb.x);
    try std.testing.expectEqual(@as(u16, 11), lb.w);
    try std.testing.expectEqual(@as(u16, 14), rb.x);
    try std.testing.expectEqual(@as(u16, 12), rb.w);

    // Explicit left_pad_x = 1 on a nested borderless SplitPane suppresses T-junctions
    const nested = SplitPane.init(&l_leaf, &r_leaf, .{
        .orientation = .vertical,
        .outer_border = false,
        .split_col = 3,
        .min_left = 1,
        .min_right = 1,
    });
    const nested_node = nested.node();
    const inset_outer = SplitPane.init(&nested_node, &r_leaf, .{
        .orientation = .horizontal,
        .split_col = 14,
        .min_left = 4,
        .min_right = 4,
        .left_pad_x = 1,
    });
    const inset_root = inset_outer.node();
    const ires = try layout.renderTreeWithPositions(&inset_root, .{ .x = 0, .y = 0, .w = 30, .h = 10 }, alloc);
    defer alloc.free(ires.commands);
    defer alloc.free(ires.widget_positions);
    const ig = try replayCodepointsToGrid(alloc, 30, 10, ires.commands);
    defer alloc.free(ig);
    try std.testing.expectEqual(@as(u21, '│'), ig[4 * 30 + 0]);
    try std.testing.expectEqual(@as(u21, '│'), ig[4 * 30 + 14]);

    // Degenerate sizes 0x0..4x4 with nested borderless splits: zero panics, zero leaks
    const flush_outer = SplitPane.init(&nested_node, &r_leaf, .{
        .orientation = .horizontal,
        .split_col = 10,
        .min_left = 2,
        .min_right = 2,
    });
    const flush_root = flush_outer.node();
    const tiny_sizes = [_]LayoutSize{
        .{ .w = 0, .h = 0 },
        .{ .w = 1, .h = 1 },
        .{ .w = 2, .h = 2 },
        .{ .w = 3, .h = 2 },
        .{ .w = 3, .h = 3 },
        .{ .w = 4, .h = 4 },
        .{ .w = 5, .h = 5 },
    };
    for (tiny_sizes) |sz| {
        const tres = try layout.renderTreeWithPositions(&flush_root, .{ .x = 0, .y = 0, .w = sz.w, .h = sz.h }, alloc);
        alloc.free(tres.commands);
        alloc.free(tres.widget_positions);
    }
}


