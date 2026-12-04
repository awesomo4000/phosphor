const std = @import("std");
const Allocator = std.mem.Allocator;
const render_commands = @import("render_commands.zig");
const DrawCommand = render_commands.DrawCommand;

/// Calculate how many bytes of a UTF-8 string fit in the given column width.
/// Assumes each codepoint takes 1 column (doesn't handle wide chars like CJK).
pub fn utf8BytesForColumns(str: []const u8, max_cols: u16) usize {
    var cols: u16 = 0;
    var bytes: usize = 0;

    while (bytes < str.len and cols < max_cols) {
        const byte = str[bytes];
        // UTF-8 leading byte tells us how many bytes in this codepoint
        const codepoint_len: usize = if (byte < 0x80) 1 // ASCII
        else if (byte < 0xE0) 2 // 2-byte sequence
        else if (byte < 0xF0) 3 // 3-byte sequence
        else 4; // 4-byte sequence

        if (bytes + codepoint_len > str.len) break; // Truncated sequence
        bytes += codepoint_len;
        cols += 1;
    }

    return bytes;
}

/// Count how many terminal columns (UTF-8 codepoints) are in `str`.
pub fn utf8ColumnCount(str: []const u8) u16 {
    var cols: u16 = 0;
    var bytes: usize = 0;

    while (bytes < str.len) {
        const byte = str[bytes];
        const codepoint_len: usize = if (byte < 0x80) 1 else if (byte < 0xE0) 2 else if (byte < 0xF0) 3 else 4;

        if (bytes + codepoint_len > str.len) break;
        bytes += codepoint_len;
        cols +|= 1;
    }

    return cols;
}

/// Result of slicing a UTF-8 string to fit within `max_cols` terminal columns.
pub const ColSlice = struct {
    slice: []const u8,
    cols: usize,
};

/// Slice `str` to at most `max_cols` UTF-8 codepoints, returning the valid slice and column count.
pub fn sliceToCols(str: []const u8, max_cols: usize) ColSlice {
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

/// Static spaces buffer used for clearing overlay regions without heap allocation.
const CLEAR_SPACES: [256]u8 = @splat(' ');

/// Word-wrap `text` into lines of at most `max_cols` columns (UTF-8 safe).
/// Respects explicit `\n` newlines, wraps on spaces when possible, and hard-breaks
/// single words longer than `max_cols`.
pub fn wrapText(allocator: Allocator, text: []const u8, max_cols: u16) ![]const []const u8 {
    var lines: std.ArrayList([]const u8) = .empty;
    errdefer lines.deinit(allocator);

    if (max_cols == 0) return lines.toOwnedSlice(allocator);
    if (text.len == 0) {
        try lines.append(allocator, "");
        return lines.toOwnedSlice(allocator);
    }

    var para_iter = std.mem.splitScalar(u8, text, '\n');
    while (para_iter.next()) |para| {
        if (para.len == 0) {
            try lines.append(allocator, "");
            continue;
        }

        var rem = para;
        while (rem.len > 0) {
            const fit = utf8BytesForColumns(rem, max_cols);
            if (fit == 0) break;
            if (fit >= rem.len) {
                try lines.append(allocator, rem);
                break;
            }

            // Look for last space within [0..fit] for clean word wrap
            var cut = fit;
            if (rem[fit] != ' ') {
                if (std.mem.lastIndexOfScalar(u8, rem[0..fit], ' ')) |sp| {
                    if (sp > 0) cut = sp;
                }
            }

            const line = std.mem.trimEnd(u8, rem[0..cut], " ");
            try lines.append(allocator, line);

            rem = rem[cut..];
            while (rem.len > 0 and rem[0] == ' ') {
                rem = rem[1..];
            }
        }
    }

    return lines.toOwnedSlice(allocator);
}

/// Size without position (for widgets that draw in local coords)
pub const Size = struct {
    w: u16,
    h: u16,
};

/// Rectangle bounds for layout
pub const Rect = struct {
    x: u16,
    y: u16,
    w: u16,
    h: u16,

    pub fn right(self: Rect) u16 {
        return self.x +| self.w;
    }

    pub fn bottom(self: Rect) u16 {
        return self.y +| self.h;
    }

    pub fn size(self: Rect) Size {
        return .{ .w = self.w, .h = self.h };
    }

    /// Return the intersection of two rectangles (empty `0x0` rect if disjoint).
    pub fn intersect(self: Rect, other: Rect) Rect {
        const x0 = @max(self.x, other.x);
        const y0 = @max(self.y, other.y);
        const x1 = @min(self.right(), other.right());
        const y1 = @min(self.bottom(), other.bottom());
        if (x0 >= x1 or y0 >= y1) {
            return .{ .x = x0, .y = y0, .w = 0, .h = 0 };
        }
        return .{ .x = x0, .y = y0, .w = x1 - x0, .h = y1 - y0 };
    }
};

/// Widget position entry - maps widget pointer to screen position
pub const WidgetPosition = struct {
    widget_ptr: *anyopaque,
    bounds: Rect,
};

/// Result of rendering a layout tree
pub const RenderResult = struct {
    commands: []DrawCommand,
    widget_positions: []WidgetPosition,
};

/// Layout direction
pub const Direction = enum {
    horizontal,
    vertical,
};

/// Alignment of children along the main or cross axis
pub const Alignment = enum {
    start,
    center,
    end,
};

/// How an element sizes along one axis
pub const SizingAxis = union(enum) {
    /// Fixed size in characters/rows
    fixed: u16,

    /// Fit to content with min/max bounds
    fit: struct { min: u16 = 0, max: u16 = 65535 },

    /// Grow to fill available space with min/max bounds and proportional weight
    grow: struct { min: u16 = 0, max: u16 = 65535, weight: u16 = 1 },

    /// Percentage of parent's available dimension (0..100, clamped at 100)
    percent: u8,
};

/// Sizing for both axes
pub const Sizing = struct {
    w: SizingAxis = .{ .grow = .{} },
    h: SizingAxis = .{ .grow = .{} },
};

/// Padding on all sides
pub const Padding = struct {
    left: u16 = 0,
    right: u16 = 0,
    top: u16 = 0,
    bottom: u16 = 0,

    pub fn all(size: u16) Padding {
        return .{ .left = size, .right = size, .top = size, .bottom = size };
    }

    pub fn xy(v: u16, h: u16) Padding {
        return .{ .left = h, .right = h, .top = v, .bottom = v };
    }

    pub fn horizontal(self: Padding) u16 {
        return self.left +| self.right;
    }

    pub fn vertical(self: Padding) u16 {
        return self.top +| self.bottom;
    }
};

/// Interface for widgets that can be laid out
pub const WidgetVTable = struct {
    ptr: *anyopaque,

    /// Given available width, what height does this widget prefer?
    /// Used for text wrapping and content-based sizing.
    getPreferredHeightFn: ?*const fn (ptr: *anyopaque, width: u16) u16 = null,

    /// What width does this widget prefer (for horizontal fit sizing)?
    getPreferredWidthFn: ?*const fn (ptr: *anyopaque) u16 = null,

    /// Render the widget into the given bounds
    viewFn: *const fn (ptr: *anyopaque, bounds: Rect, allocator: Allocator) anyerror![]DrawCommand,

    pub fn getPreferredHeight(self: WidgetVTable, width: u16) u16 {
        if (self.getPreferredHeightFn) |f| {
            return f(self.ptr, width);
        }
        return 1; // Default: single row
    }

    pub fn getPreferredWidth(self: WidgetVTable) u16 {
        if (self.getPreferredWidthFn) |f| {
            return f(self.ptr);
        }
        return 1; // Default: single column
    }

    pub fn view(self: WidgetVTable, bounds: Rect, allocator: Allocator) ![]DrawCommand {
        return self.viewFn(self.ptr, bounds, allocator);
    }
};

/// Interface for widgets that draw in local coordinates (0,0 origin).
/// The layout system will translate commands to final screen position.
/// This is the preferred pattern for new widgets.
pub const LocalWidgetVTable = struct {
    ptr: *anyopaque,

    /// Given available width, what height does this widget prefer?
    getPreferredHeightFn: ?*const fn (ptr: *anyopaque, width: u16) u16 = null,

    /// What width does this widget prefer?
    getPreferredWidthFn: ?*const fn (ptr: *anyopaque) u16 = null,

    /// Render the widget using local coordinates (0,0 is top-left of widget).
    /// Widget only needs to know its SIZE, not its position.
    /// Layout will translate all coordinates to final screen position.
    viewFn: *const fn (ptr: *anyopaque, size: Size, allocator: Allocator) anyerror![]DrawCommand,

    /// Optional render hook for container widgets (e.g. `Box`, `SplitPane`) that
    /// render nested `LayoutNode` children and want to bubble child `widget_positions`
    /// up to the root `HitMap` for layout-driven mouse hit-testing.
    renderWithPositionsFn: ?*const fn (ptr: *anyopaque, size: Size, allocator: Allocator) anyerror!RenderResult = null,

    pub fn getPreferredHeight(self: LocalWidgetVTable, width: u16) u16 {
        if (self.getPreferredHeightFn) |f| {
            return f(self.ptr, width);
        }
        return 1;
    }

    pub fn getPreferredWidth(self: LocalWidgetVTable) u16 {
        if (self.getPreferredWidthFn) |f| {
            return f(self.ptr);
        }
        return 1;
    }

    pub fn view(self: LocalWidgetVTable, size: Size, allocator: Allocator) ![]DrawCommand {
        return self.viewFn(self.ptr, size, allocator);
    }
};

/// A node in the layout tree
pub const LayoutNode = struct {
    /// How this node sizes within its parent
    sizing: Sizing = .{},

    /// Padding inside this node
    padding: Padding = .{},

    /// Gap between children
    gap: u16 = 0,

    /// Layout direction for children
    direction: Direction = .vertical,

    /// Alignment of children along the main axis
    main_align: Alignment = .start,

    /// Alignment of children along the cross axis
    cross_align: Alignment = .start,

    /// Content: either a widget (leaf) or children (branch)
    content: Content,

    pub const Content = union(enum) {
        /// Leaf node with a widget (legacy vtable approach - widget positions itself)
        widget: WidgetVTable,

        /// Leaf node with a local widget (new approach - draws at 0,0, layout translates)
        local_widget: LocalWidgetVTable,

        /// Branch node with children
        children: []const LayoutNode,

        /// Empty placeholder
        empty,

        // ─────────────────────────────────────────────────────────────
        // Declarative node types (new approach)
        // ─────────────────────────────────────────────────────────────

        /// Simple text content
        text: []const u8,

        /// Cursor position marker - runtime will position cursor here
        cursor,

        /// Styled content - applies fg/bg color to child
        styled: StyledContent,

        /// Pixel canvas content (for graphics/pixel rendering)
        canvas: CanvasRef,

        /// Overlay content - renders `base`, optionally clears under `floating`, then renders `floating` on top
        overlay: @This().OverlayContent,

        /// Clipped content - scissor-clips child draw commands and widget positions to this node's bounds
        clip: *const LayoutNode,

        pub const StyledContent = struct {
            fg: ?u32 = null,
            bg: ?u32 = null,
            child: *const LayoutNode,
        };

        pub const OverlayContent = struct {
            base: *const LayoutNode,
            floating: *const LayoutNode,
            clear_floating: bool = true,
        };

        /// Type-erased canvas reference (for generic Canvas(Ctx))
        pub const CanvasRef = struct {
            pixels: *[]u32,
            width: *u32,
            height: *u32,
            render_fn: ?*const fn (*anyopaque) void,
            render_ctx: *anyopaque,
            overlay_text: ?[]const u8 = null,
        };
    };

    /// Create a leaf node from a widget (legacy - widget positions itself)
    pub fn leaf(widget: WidgetVTable) LayoutNode {
        return .{ .content = .{ .widget = widget } };
    }

    /// Create a leaf node with sizing (legacy)
    pub fn leafSized(widget: WidgetVTable, sizing: Sizing) LayoutNode {
        return .{ .sizing = sizing, .content = .{ .widget = widget } };
    }

    /// Create a leaf node from a local widget (new - draws at 0,0, layout translates)
    pub fn localWidget(widget: LocalWidgetVTable) LayoutNode {
        return .{ .content = .{ .local_widget = widget } };
    }

    /// Create a local widget leaf with sizing
    pub fn localWidgetSized(widget: LocalWidgetVTable, sizing: Sizing) LayoutNode {
        return .{ .sizing = sizing, .content = .{ .local_widget = widget } };
    }

    /// Create a branch node with children
    pub fn branch(children: []const LayoutNode) LayoutNode {
        return .{ .content = .{ .children = children } };
    }

    /// Create a vertical container
    pub fn vbox(children: []const LayoutNode) LayoutNode {
        return .{ .direction = .vertical, .content = .{ .children = children } };
    }

    /// Create a horizontal container
    pub fn hbox(children: []const LayoutNode) LayoutNode {
        return .{ .direction = .horizontal, .content = .{ .children = children } };
    }

    // ─────────────────────────────────────────────────────────────
    // Declarative node constructors
    // ─────────────────────────────────────────────────────────────

    /// Create a text node
    pub fn text(str: []const u8) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .fit = .{} }, .h = .{ .fixed = 1 } },
            .content = .{ .text = str },
        };
    }

    /// Create a cursor marker node
    pub fn cursorNode() LayoutNode {
        return .{
            .sizing = .{ .w = .{ .fixed = 0 }, .h = .{ .fixed = 0 } },
            .content = .cursor,
        };
    }

    /// Create a styled wrapper
    pub fn styled(fg: ?u32, bg: ?u32, child: *const LayoutNode) LayoutNode {
        return .{
            .content = .{ .styled = .{ .fg = fg, .bg = bg, .child = child } },
        };
    }

    /// Create an overlay node (renders `base`, clears under `floating`, renders `floating` on top)
    pub fn overlay(base: *const LayoutNode, floating: *const LayoutNode) LayoutNode {
        return .{
            .content = .{ .overlay = .{ .base = base, .floating = floating, .clear_floating = true } },
        };
    }

    /// Create a scissor-clipped wrapper node (inherits `child.sizing`)
    pub fn clip(child: *const LayoutNode) LayoutNode {
        return .{
            .sizing = child.sizing,
            .content = .{ .clip = child },
        };
    }

    /// Create a canvas node (grows to fill available space)
    pub fn canvas(ref: Content.CanvasRef) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } },
            .content = .{ .canvas = ref },
        };
    }
};

/// Top-level alias for `LayoutNode.Content.OverlayContent`
pub const OverlayContent = LayoutNode.Content.OverlayContent;

/// Translate all position-related commands by an offset.
/// Used to convert local widget coordinates to screen coordinates.
pub fn translateCommands(commands: []DrawCommand, offset_x: u16, offset_y: u16) void {
    for (commands) |*cmd| {
        switch (cmd.*) {
            .move_cursor => |*pos| {
                pos.x +|= offset_x;
                pos.y +|= offset_y;
            },
            .draw_box => |*box| {
                box.x +|= offset_x;
                box.y +|= offset_y;
            },
            .draw_line => |*line| {
                line.x +|= offset_x;
                line.y +|= offset_y;
            },
            .tint_rect => |*tr| {
                tr.x +|= offset_x;
                tr.y +|= offset_y;
            },
            // These commands don't have positions
            .set_preserve_bg,
            .draw_text,
            .set_color,
            .set_style,
            .reset_attributes,
            .clear_screen,
            .clear_line,
            .flush,
            .show_cursor,
            => {},
        }
    }
}

/// Append commands that clear every cell in `rect` to spaces with default attributes.
fn appendClearRect(
    rect: Rect,
    allocator: Allocator,
    commands: *std.ArrayList(DrawCommand),
) !void {
    if (rect.w == 0 or rect.h == 0) return;

    try commands.append(allocator, .reset_attributes);
    var row: u16 = 0;
    while (row < rect.h) : (row += 1) {
        try commands.append(allocator, .{ .move_cursor = .{ .x = rect.x, .y = rect.y +| row } });
        var rem: u16 = rect.w;
        while (rem > 0) {
            const chunk: u16 = @min(rem, @as(u16, @intCast(CLEAR_SPACES.len)));
            try commands.append(allocator, .{ .draw_text = .{ .text = CLEAR_SPACES[0..chunk] } });
            rem -= chunk;
        }
    }
}

/// Scissor-clip a stream of draw commands cleanly to `bounds`.
/// `draw_text` commands are clipped on UTF-8 codepoint boundaries without allocating
/// new strings (returned slices subslice the original text).
pub fn clipCommands(
    commands: []const DrawCommand,
    bounds: Rect,
    allocator: Allocator,
) ![]DrawCommand {
    var out: std.ArrayList(DrawCommand) = .empty;
    errdefer out.deinit(allocator);

    if (bounds.w == 0 or bounds.h == 0) {
        return out.toOwnedSlice(allocator);
    }

    const bx0: u16 = bounds.x;
    const by0: u16 = bounds.y;
    const bx1: u16 = bounds.right();
    const by1: u16 = bounds.bottom();

    var cur_x: u16 = 0;
    var cur_y: u16 = 0;

    for (commands) |cmd| {
        switch (cmd) {
            .move_cursor => |pos| {
                cur_x = pos.x;
                cur_y = pos.y;
            },
            .draw_text => |t| {
                const total_cols = utf8ColumnCount(t.text);
                if (cur_y >= by0 and cur_y < by1 and cur_x < bx1 and total_cols > 0) {
                    const skip_cols: u16 = if (cur_x < bx0) bx0 - cur_x else 0;
                    const start_x: u16 = @max(cur_x, bx0);
                    const max_visible_cols: u16 = bx1 -| start_x;

                    if (skip_cols < total_cols and max_visible_cols > 0) {
                        const start_byte = utf8BytesForColumns(t.text, skip_cols);
                        const rem_text = t.text[start_byte..];
                        const vis_bytes = utf8BytesForColumns(rem_text, max_visible_cols);
                        if (vis_bytes > 0) {
                            try out.append(allocator, .{ .move_cursor = .{ .x = start_x, .y = cur_y } });
                            try out.append(allocator, .{ .draw_text = .{ .text = rem_text[0..vis_bytes] } });
                        }
                    }
                }
                cur_x +|= total_cols;
            },
            .draw_box => |box| {
                const box_rect = Rect{ .x = box.x, .y = box.y, .w = box.width, .h = box.height };
                const inter = box_rect.intersect(bounds);
                if (inter.w > 0 and inter.h > 0) {
                    try out.append(allocator, .{ .draw_box = .{
                        .x = inter.x,
                        .y = inter.y,
                        .width = inter.w,
                        .height = inter.h,
                        .style = box.style,
                    } });
                }
            },
            .draw_line => |line| {
                switch (line.direction) {
                    .horizontal => {
                        if (line.y >= by0 and line.y < by1) {
                            const ix0 = @max(line.x, bx0);
                            const ix1 = @min(line.x +| line.length, bx1);
                            if (ix0 < ix1) {
                                try out.append(allocator, .{ .draw_line = .{
                                    .x = ix0,
                                    .y = line.y,
                                    .length = ix1 - ix0,
                                    .direction = .horizontal,
                                    .style = line.style,
                                } });
                            }
                        }
                    },
                    .vertical => {
                        if (line.x >= bx0 and line.x < bx1) {
                            const iy0 = @max(line.y, by0);
                            const iy1 = @min(line.y +| line.length, by1);
                            if (iy0 < iy1) {
                                try out.append(allocator, .{ .draw_line = .{
                                    .x = line.x,
                                    .y = iy0,
                                    .length = iy1 - iy0,
                                    .direction = .vertical,
                                    .style = line.style,
                                } });
                            }
                        }
                    },
                }
            },
            .show_cursor => |sc| {
                if (!sc.visible) {
                    try out.append(allocator, cmd);
                } else if (cur_x >= bx0 and cur_x < bx1 and cur_y >= by0 and cur_y < by1) {
                    try out.append(allocator, .{ .move_cursor = .{ .x = cur_x, .y = cur_y } });
                    try out.append(allocator, cmd);
                }
            },
            .clear_line => {
                if (cur_y >= by0 and cur_y < by1 and cur_x < bx1) {
                    const start_x = @max(cur_x, bx0);
                    const clear_w = bx1 -| start_x;
                    if (clear_w > 0) {
                        try out.append(allocator, .{ .move_cursor = .{ .x = start_x, .y = cur_y } });
                        var rem: u16 = clear_w;
                        while (rem > 0) {
                            const chunk: u16 = @min(rem, @as(u16, @intCast(CLEAR_SPACES.len)));
                            try out.append(allocator, .{ .draw_text = .{ .text = CLEAR_SPACES[0..chunk] } });
                            rem -= chunk;
                        }
                    }
                }
            },
            .clear_screen => {
                try appendClearRect(bounds, allocator, &out);
                cur_x = bx0;
                cur_y = by0;
            },
            .tint_rect => |tr| {
                const tr_rect = Rect{ .x = tr.x, .y = tr.y, .w = tr.width, .h = tr.height };
                const inter = tr_rect.intersect(bounds);
                if (inter.w > 0 and inter.h > 0) {
                    try out.append(allocator, .{ .tint_rect = .{
                        .x = inter.x,
                        .y = inter.y,
                        .width = inter.w,
                        .height = inter.h,
                        .color = tr.color,
                        .alpha = tr.alpha,
                        .clear_glyphs = tr.clear_glyphs,
                    } });
                }
            },
            .set_preserve_bg,
            .set_color,
            .set_style,
            .reset_attributes,
            .flush,
            => {
                try out.append(allocator, cmd);
            },
        }
    }

    return out.toOwnedSlice(allocator);
}

/// Calculate layout and render the tree
pub fn renderTree(
    node: *const LayoutNode,
    bounds: Rect,
    allocator: Allocator,
) ![]DrawCommand {
    var commands: std.ArrayList(DrawCommand) = .empty;
    errdefer commands.deinit(allocator);

    var widget_positions: std.ArrayList(WidgetPosition) = .empty;
    defer widget_positions.deinit(allocator); // Not returned in legacy API

    try renderNode(node, bounds, allocator, &commands, &widget_positions);

    return commands.toOwnedSlice(allocator);
}

/// Calculate layout and render the tree, also returning widget positions.
/// Use this when you need to resolve Effect.after.set_cursor positions.
pub fn renderTreeWithPositions(
    node: *const LayoutNode,
    bounds: Rect,
    allocator: Allocator,
) !RenderResult {
    var commands: std.ArrayList(DrawCommand) = .empty;
    errdefer commands.deinit(allocator);

    var widget_positions: std.ArrayList(WidgetPosition) = .empty;
    errdefer widget_positions.deinit(allocator);

    try renderNode(node, bounds, allocator, &commands, &widget_positions);

    return .{
        .commands = try commands.toOwnedSlice(allocator),
        .widget_positions = try widget_positions.toOwnedSlice(allocator),
    };
}

fn renderNode(
    node: *const LayoutNode,
    bounds: Rect,
    allocator: Allocator,
    commands: *std.ArrayList(DrawCommand),
    widget_positions: *std.ArrayList(WidgetPosition),
) !void {
    // Apply padding to get content area, clamped strictly inside `bounds`
    const content_bounds = Rect{
        .x = bounds.x +| @min(node.padding.left, bounds.w),
        .y = bounds.y +| @min(node.padding.top, bounds.h),
        .w = bounds.w -| node.padding.horizontal(),
        .h = bounds.h -| node.padding.vertical(),
    };

    switch (node.content) {
        .widget => |widget| {
            // Leaf: render the widget (legacy vtable approach - widget positions itself)
            // Track widget position for Effect.after.set_cursor resolution
            try widget_positions.append(allocator, .{
                .widget_ptr = widget.ptr,
                .bounds = content_bounds,
            });
            const widget_commands = try widget.view(content_bounds, allocator);
            defer allocator.free(widget_commands);
            try commands.appendSlice(allocator, widget_commands);
        },
        .local_widget => |widget| {
            // Leaf: render the widget with local coords, then translate to screen position
            // Track widget position for Effect.after.set_cursor resolution
            try widget_positions.append(allocator, .{
                .widget_ptr = widget.ptr,
                .bounds = content_bounds,
            });
            if (widget.renderWithPositionsFn) |render_with_pos| {
                const sub = try render_with_pos(widget.ptr, content_bounds.size(), allocator);
                defer allocator.free(sub.commands);
                defer allocator.free(sub.widget_positions);
                translateCommands(sub.commands, content_bounds.x, content_bounds.y);
                try commands.appendSlice(allocator, sub.commands);
                for (sub.widget_positions) |wp| {
                    try widget_positions.append(allocator, .{
                        .widget_ptr = wp.widget_ptr,
                        .bounds = .{
                            .x = wp.bounds.x +| content_bounds.x,
                            .y = wp.bounds.y +| content_bounds.y,
                            .w = wp.bounds.w,
                            .h = wp.bounds.h,
                        },
                    });
                }
            } else {
                const widget_commands = try widget.view(content_bounds.size(), allocator);
                defer allocator.free(widget_commands);
                // Translate local (0,0) coords to actual screen position
                translateCommands(widget_commands, content_bounds.x, content_bounds.y);
                try commands.appendSlice(allocator, widget_commands);
            }
        },
        .children => |children| {
            // Branch: calculate child bounds (2-pass width->height + alignment) and render each
            const child_bounds = try calculateChildBounds(node, children, content_bounds, allocator);
            defer allocator.free(child_bounds);

            for (children, child_bounds) |*child, cb| {
                try renderNode(child, cb, allocator, commands, widget_positions);
            }
        },
        .empty => {},

        // ─────────────────────────────────────────────────────────────
        // Declarative node rendering
        // ─────────────────────────────────────────────────────────────

        .text => |str| {
            if (content_bounds.w == 0 or content_bounds.h == 0) return;
            // Render text at current position
            try commands.append(allocator, .{ .move_cursor = .{ .x = content_bounds.x, .y = content_bounds.y } });
            // Truncate to width in columns (not bytes) - UTF-8 aware
            const display_bytes = utf8BytesForColumns(str, content_bounds.w);
            if (display_bytes > 0) {
                try commands.append(allocator, .{ .draw_text = .{ .text = str[0..display_bytes] } });
            }
        },
        .cursor => {
            // Mark cursor position - runtime will show cursor here
            try commands.append(allocator, .{ .move_cursor = .{ .x = content_bounds.x, .y = content_bounds.y } });
            try commands.append(allocator, .{ .show_cursor = .{ .visible = true } });
        },
        .styled => |style| {
            // Apply colors, render child, reset
            if (style.fg != null or style.bg != null) {
                try commands.append(allocator, .{ .set_color = .{
                    .fg = if (style.fg) |fg| colorFromU32(fg) else null,
                    .bg = if (style.bg) |bg| colorFromU32(bg) else null,
                } });
            }
            try renderNode(style.child, content_bounds, allocator, commands, widget_positions);
            if (style.fg != null or style.bg != null) {
                try commands.append(allocator, .reset_attributes);
            }
        },
        .overlay => |ov| {
            // 1. Render base layer first
            try renderNode(ov.base, content_bounds, allocator, commands, widget_positions);

            // 2. Resolve floating layer's bounds within content_bounds using 2-pass sizing & alignment
            const floating_bounds = resolveSingleNodeBounds(
                ov.floating,
                content_bounds,
                node.direction,
                node.main_align,
                node.cross_align,
            );

            // 3. Optionally clear the floating region so base content doesn't bleed through.
            // If `floating` is a transparent single-child alignment wrapper (e.g. `ui.center(modal)`),
            // clear only the inner child's resolved rect so `base` stays visible around the modal.
            if (ov.clear_floating) {
                const clear_rect = try resolveOverlayClearRect(ov.floating, floating_bounds, allocator);
                try appendClearRect(clear_rect, allocator, commands);
            }

            // 4. Render floating layer on top so its widget_positions come LAST (topmost in HitMap)
            try renderNode(ov.floating, floating_bounds, allocator, commands, widget_positions);
        },
        .clip => |child| {
            var sub_commands: std.ArrayList(DrawCommand) = .empty;
            defer sub_commands.deinit(allocator);

            var sub_positions: std.ArrayList(WidgetPosition) = .empty;
            defer sub_positions.deinit(allocator);

            try renderNode(child, content_bounds, allocator, &sub_commands, &sub_positions);

            const clipped = try clipCommands(sub_commands.items, content_bounds, allocator);
            defer allocator.free(clipped);
            try commands.appendSlice(allocator, clipped);

            for (sub_positions.items) |wp| {
                const inter = wp.bounds.intersect(content_bounds);
                if (inter.w > 0 and inter.h > 0) {
                    try widget_positions.append(allocator, .{
                        .widget_ptr = wp.widget_ptr,
                        .bounds = inter,
                    });
                }
            }
        },
        .canvas => {
            // Pixel canvas nodes are rendered directly by the pixel backend
        },
    }
}

/// Resolve the region to clear beneath an overlay's floating node.
/// If `floating` is a full-bleed single-child alignment container (like `ui.center(modal)`),
/// returns the single child's resolved rect so only the modal area is cleared.
fn resolveOverlayClearRect(
    floating: *const LayoutNode,
    floating_bounds: Rect,
    allocator: Allocator,
) !Rect {
    if (floating.content == .children and
        floating.content.children.len == 1 and
        floating.sizing.w == .grow and
        floating.sizing.h == .grow and
        floating.padding.left == 0 and
        floating.padding.right == 0 and
        floating.padding.top == 0 and
        floating.padding.bottom == 0)
    {
        const child_bounds = try calculateChildBounds(
            floating,
            floating.content.children,
            floating_bounds,
            allocator,
        );
        defer allocator.free(child_bounds);
        return child_bounds[0];
    }
    return floating_bounds;
}

/// Resolve a single node's width and height (2-pass) and align it within `available`.
fn resolveSingleNodeBounds(
    node: *const LayoutNode,
    available: Rect,
    parent_dir: Direction,
    main_align: Alignment,
    cross_align: Alignment,
) Rect {
    // Pass 1: resolve width
    const w = resolveCrossSize(node.sizing.w, available.w, measurePreferredWidth(node));
    // Pass 2: resolve height given final width
    const h = resolveCrossSize(node.sizing.h, available.h, measurePreferredHeight(node, w));

    const align_x = if (parent_dir == .horizontal) main_align else cross_align;
    const align_y = if (parent_dir == .vertical) main_align else cross_align;

    const free_x = available.w -| w;
    const free_y = available.h -| h;

    const off_x: u16 = switch (align_x) {
        .start => 0,
        .center => free_x / 2,
        .end => free_x,
    };
    const off_y: u16 = switch (align_y) {
        .start => 0,
        .center => free_y / 2,
        .end => free_y,
    };

    return .{
        .x = available.x +| off_x,
        .y = available.y +| off_y,
        .w = w,
        .h = h,
    };
}

/// Convert u32 RGB to Color enum (finds closest match)
fn colorFromU32(rgb: u32) render_commands.Color {
    // For now, just map to basic colors - could do better matching later
    const r: u8 = @truncate(rgb >> 16);
    const g: u8 = @truncate(rgb >> 8);
    const b: u8 = @truncate(rgb);

    // Simple brightness-based mapping
    const brightness = (@as(u16, r) + @as(u16, g) + @as(u16, b)) / 3;

    if (brightness < 64) return .black;
    if (brightness < 192) return .light_gray;
    return .white;
}

/// Compute `pct%` of `available`, clamping `pct` to `0..100` without overflow.
fn percentOf(available: u16, pct: u8) u16 {
    const clamped_pct: u32 = @min(pct, 100);
    return @intCast((@as(u32, available) * clamped_pct) / 100);
}

/// Resolve a single sizing axis against `available_dim` (used for cross-axis & single-node sizing).
fn resolveCrossSize(sizing: SizingAxis, available_dim: u16, preferred: u16) u16 {
    const raw: u16 = switch (sizing) {
        .fixed => |size| size,
        .percent => |pct| percentOf(available_dim, pct),
        .fit => |fit| std.math.clamp(preferred, fit.min, fit.max),
        .grow => |grow| std.math.clamp(available_dim, grow.min, grow.max),
    };
    return @min(raw, available_dim);
}

/// Distribute `remaining` space across `.grow` children proportionally to `weight`,
/// handling integer division remainders cleanly and clamping each child to `[min, max]`.
fn distributeWeightedGrow(
    children: []const LayoutNode,
    sizes: []u16,
    is_vertical: bool,
    remaining: u16,
    total_weight: u32,
) void {
    if (total_weight == 0) return;

    var allocated: u32 = 0;
    for (children, 0..) |*child, i| {
        const sizing = if (is_vertical) child.sizing.h else child.sizing.w;
        if (sizing == .grow) {
            const w: u32 = if (sizing.grow.weight == 0) 1 else sizing.grow.weight;
            const share: u32 = (@as(u32, remaining) * w) / total_weight;
            sizes[i] = @intCast(@min(share, std.math.maxInt(u16)));
            allocated += share;
        }
    }

    // Distribute any integer-division remainder (+1 each) to grow children in order
    var leftover: u32 = @as(u32, remaining) -| allocated;
    for (children, 0..) |*child, i| {
        const sizing = if (is_vertical) child.sizing.h else child.sizing.w;
        if (sizing == .grow) {
            var sz = sizes[i];
            if (leftover > 0) {
                sz +|= 1;
                leftover -= 1;
            }
            sizes[i] = std.math.clamp(sz, sizing.grow.min, sizing.grow.max);
        }
    }
}

/// Calculate bounds for each child using Clay-style 2-pass resolution:
/// - Pass 1 (Width): resolve widths (fixed, fit, percent, weighted grow), clamped inside `available`.
/// - Pass 2 (Height): resolve heights using each child's final resolved width (`getPreferredHeight(final_w)`).
/// - Pass 3 (Position): apply `main_align` / `cross_align` and clamp strictly inside `available`.
fn calculateChildBounds(
    parent: *const LayoutNode,
    children: []const LayoutNode,
    available: Rect,
    allocator: Allocator,
) ![]Rect {
    var bounds = try allocator.alloc(Rect, children.len);
    errdefer allocator.free(bounds);

    if (children.len == 0) return bounds;

    const is_vertical = parent.direction == .vertical;
    const gap_count: u16 = @intCast(@min(children.len -| 1, std.math.maxInt(u16)));
    const total_gap: u16 = parent.gap *| gap_count;

    const child_widths = try allocator.alloc(u16, children.len);
    defer allocator.free(child_widths);

    const child_heights = try allocator.alloc(u16, children.len);
    defer allocator.free(child_heights);

    // ─────────────────────────────────────────────────────────────────
    // Pass 1: Resolve Widths
    // ─────────────────────────────────────────────────────────────────
    if (is_vertical) {
        // Width is the cross axis
        for (children, 0..) |*child, i| {
            const pref_w = if (child.sizing.w == .fit) measurePreferredWidth(child) else 0;
            child_widths[i] = resolveCrossSize(child.sizing.w, available.w, pref_w);
        }
    } else {
        // Width is the main axis
        const available_w = available.w -| total_gap;
        var fixed_total: u16 = 0;
        var total_weight: u32 = 0;

        for (children, 0..) |*child, i| {
            switch (child.sizing.w) {
                .fixed => |size| {
                    child_widths[i] = size;
                    fixed_total +|= size;
                },
                .percent => |pct| {
                    const sz = percentOf(available_w, pct);
                    child_widths[i] = sz;
                    fixed_total +|= sz;
                },
                .fit => |fit| {
                    const pref = measurePreferredWidth(child);
                    const sz = std.math.clamp(pref, fit.min, fit.max);
                    child_widths[i] = sz;
                    fixed_total +|= sz;
                },
                .grow => |grow| {
                    child_widths[i] = 0;
                    total_weight += if (grow.weight == 0) 1 else grow.weight;
                },
            }
        }

        if (total_weight > 0) {
            const remaining = available_w -| fixed_total;
            distributeWeightedGrow(children, child_widths, false, remaining, total_weight);
        }

        // Clamp horizontal child widths strictly to available.w so Pass 2 sees final resolved widths
        var cursor_x: u16 = 0;
        for (0..children.len) |i| {
            const rem = available.w -| cursor_x;
            child_widths[i] = @min(child_widths[i], rem);
            cursor_x = cursor_x +| child_widths[i] +| parent.gap;
        }
    }

    // ─────────────────────────────────────────────────────────────────
    // Pass 2: Resolve Heights using each child's final resolved width
    // ─────────────────────────────────────────────────────────────────
    if (is_vertical) {
        // Height is the main axis
        const available_h = available.h -| total_gap;
        var fixed_total: u16 = 0;
        var total_weight: u32 = 0;

        for (children, 0..) |*child, i| {
            switch (child.sizing.h) {
                .fixed => |size| {
                    child_heights[i] = size;
                    fixed_total +|= size;
                },
                .percent => |pct| {
                    const sz = percentOf(available_h, pct);
                    child_heights[i] = sz;
                    fixed_total +|= sz;
                },
                .fit => |fit| {
                    const pref = measurePreferredHeight(child, child_widths[i]);
                    const sz = std.math.clamp(pref, fit.min, fit.max);
                    child_heights[i] = sz;
                    fixed_total +|= sz;
                },
                .grow => |grow| {
                    child_heights[i] = 0;
                    total_weight += if (grow.weight == 0) 1 else grow.weight;
                },
            }
        }

        if (total_weight > 0) {
            const remaining = available_h -| fixed_total;
            distributeWeightedGrow(children, child_heights, true, remaining, total_weight);
        }
    } else {
        // Height is the cross axis (uses each child's final resolved width!)
        for (children, 0..) |*child, i| {
            const pref_h = if (child.sizing.h == .fit) measurePreferredHeight(child, child_widths[i]) else 0;
            child_heights[i] = resolveCrossSize(child.sizing.h, available.h, pref_h);
        }
    }

    // ─────────────────────────────────────────────────────────────────
    // Pass 3: Position children with main_align / cross_align, strictly clamped
    // ─────────────────────────────────────────────────────────────────
    var total_main: u16 = total_gap;
    for (0..children.len) |i| {
        total_main +|= if (is_vertical) child_heights[i] else child_widths[i];
    }

    const avail_main = if (is_vertical) available.h else available.w;
    const free_main = avail_main -| total_main;
    const main_offset: u16 = switch (parent.main_align) {
        .start => 0,
        .center => free_main / 2,
        .end => free_main,
    };

    var pos: u16 = (if (is_vertical) available.y else available.x) +| main_offset;
    const max_end: u16 = if (is_vertical) available.bottom() else available.right();

    for (0..children.len) |i| {
        const clamped_pos = @min(pos, max_end);
        const rem = max_end -| clamped_pos;
        const main_size = @min(if (is_vertical) child_heights[i] else child_widths[i], rem);

        const cross_avail = if (is_vertical) available.w else available.h;
        const cross_size = @min(if (is_vertical) child_widths[i] else child_heights[i], cross_avail);
        const free_cross = cross_avail -| cross_size;
        const cross_offset: u16 = switch (parent.cross_align) {
            .start => 0,
            .center => free_cross / 2,
            .end => free_cross,
        };

        if (is_vertical) {
            bounds[i] = .{
                .x = available.x +| cross_offset,
                .y = clamped_pos,
                .w = cross_size,
                .h = main_size,
            };
        } else {
            bounds[i] = .{
                .x = clamped_pos,
                .y = available.y +| cross_offset,
                .w = main_size,
                .h = cross_size,
            };
        }

        pos = clamped_pos +| main_size +| parent.gap;
    }

    return bounds;
}

/// Intrinsic width of a child node (respecting explicit `.fixed` or `.fit` bounds).
fn childIntrinsicWidth(node: *const LayoutNode) u16 {
    return switch (node.sizing.w) {
        .fixed => |size| size,
        .fit => |fit| std.math.clamp(measurePreferredWidth(node), fit.min, fit.max),
        .grow, .percent => measurePreferredWidth(node),
    };
}

/// Intrinsic height of a child node given its resolved width.
fn childIntrinsicHeight(node: *const LayoutNode, available_width: u16) u16 {
    return switch (node.sizing.h) {
        .fixed => |size| size,
        .fit => |fit| std.math.clamp(measurePreferredHeight(node, available_width), fit.min, fit.max),
        .grow, .percent => measurePreferredHeight(node, available_width),
    };
}

/// Get preferred width of a node (Pass 1 measurement).
fn measurePreferredWidth(node: *const LayoutNode) u16 {
    const pad_h = node.padding.horizontal();
    const content_w: u16 = switch (node.content) {
        .widget => |widget| widget.getPreferredWidth(),
        .local_widget => |widget| widget.getPreferredWidth(),
        .children => |children| blk: {
            if (children.len == 0) break :blk 0;
            if (node.direction == .horizontal) {
                var total: u16 = 0;
                for (children) |*child| {
                    total +|= childIntrinsicWidth(child);
                }
                const gaps = node.gap *| @as(u16, @intCast(@min(children.len -| 1, std.math.maxInt(u16))));
                break :blk total +| gaps;
            } else {
                var max_w: u16 = 0;
                for (children) |*child| {
                    max_w = @max(max_w, childIntrinsicWidth(child));
                }
                break :blk max_w;
            }
        },
        .empty, .cursor => 0,
        .text => |str| utf8ColumnCount(str),
        .styled => |style| childIntrinsicWidth(style.child),
        .clip => |child| childIntrinsicWidth(child),
        .overlay => |ov| @max(childIntrinsicWidth(ov.base), childIntrinsicWidth(ov.floating)),
        .canvas => |ref| @intCast(@min(ref.width.*, 65535)),
    };
    return content_w +| pad_h;
}

/// Get preferred height of a node given its final resolved `available_width` (Pass 2 measurement).
fn measurePreferredHeight(node: *const LayoutNode, available_width: u16) u16 {
    const pad_v = node.padding.vertical();
    const inner_w = available_width -| node.padding.horizontal();
    const content_h: u16 = switch (node.content) {
        .widget => |widget| widget.getPreferredHeight(inner_w),
        .local_widget => |widget| widget.getPreferredHeight(inner_w),
        .children => |children| blk: {
            if (children.len == 0) break :blk 0;
            if (node.direction == .vertical) {
                var total: u16 = 0;
                for (children) |*child| {
                    const pref_cw = if (child.sizing.w == .fit) measurePreferredWidth(child) else 0;
                    const cw = resolveCrossSize(child.sizing.w, inner_w, pref_cw);
                    total +|= childIntrinsicHeight(child, cw);
                }
                const gaps = node.gap *| @as(u16, @intCast(@min(children.len -| 1, std.math.maxInt(u16))));
                break :blk total +| gaps;
            } else {
                // Horizontal container: resolve each child's width without heap allocation,
                // then take the maximum preferred height across children.
                const gaps = node.gap *| @as(u16, @intCast(@min(children.len -| 1, std.math.maxInt(u16))));
                const avail_w = inner_w -| gaps;
                var fixed_total: u16 = 0;
                var total_weight: u32 = 0;
                for (children) |*child| {
                    switch (child.sizing.w) {
                        .fixed => |sz| fixed_total +|= sz,
                        .percent => |pct| fixed_total +|= percentOf(avail_w, pct),
                        .fit => |fit| fixed_total +|= std.math.clamp(measurePreferredWidth(child), fit.min, fit.max),
                        .grow => |grow| total_weight += if (grow.weight == 0) 1 else grow.weight,
                    }
                }
                const remaining = avail_w -| fixed_total;
                var allocated_grow: u32 = 0;
                if (total_weight > 0) {
                    for (children) |*child| {
                        if (child.sizing.w == .grow) {
                            const w: u32 = if (child.sizing.w.grow.weight == 0) 1 else child.sizing.w.grow.weight;
                            allocated_grow += (@as(u32, remaining) * w) / total_weight;
                        }
                    }
                }
                var leftover: u32 = @as(u32, remaining) -| allocated_grow;
                var cursor_x: u16 = 0;
                var max_h: u16 = 0;
                for (children) |*child| {
                    const raw_w: u16 = switch (child.sizing.w) {
                        .fixed => |sz| sz,
                        .percent => |pct| percentOf(avail_w, pct),
                        .fit => |fit| std.math.clamp(measurePreferredWidth(child), fit.min, fit.max),
                        .grow => |grow| gblk: {
                            const w: u32 = if (grow.weight == 0) 1 else grow.weight;
                            var share: u16 = if (total_weight > 0)
                                @intCast(@min((@as(u32, remaining) * w) / total_weight, std.math.maxInt(u16)))
                            else
                                0;
                            if (leftover > 0) {
                                share +|= 1;
                                leftover -= 1;
                            }
                            break :gblk std.math.clamp(share, grow.min, grow.max);
                        },
                    };
                    const cw = @min(raw_w, inner_w -| cursor_x);
                    cursor_x = cursor_x +| cw +| node.gap;
                    max_h = @max(max_h, childIntrinsicHeight(child, cw));
                }
                break :blk max_h;
            }
        },
        .empty, .cursor => 0,
        .text => 1,
        .styled => |style| childIntrinsicHeight(style.child, inner_w),
        .clip => |child| childIntrinsicHeight(child, inner_w),
        .overlay => |ov| @max(childIntrinsicHeight(ov.base, inner_w), childIntrinsicHeight(ov.floating, inner_w)),
        .canvas => |ref| @intCast(@min(ref.height.*, 65535)),
    };
    return content_h +| pad_v;
}

// ─────────────────────────────────────────────────────────────
// Simple Text Widget
// ─────────────────────────────────────────────────────────────

/// A simple text widget for labels and headers
pub const Text = struct {
    text: []const u8,

    pub fn init(text: []const u8) Text {
        return .{ .text = text };
    }

    pub fn widget(self: *const Text) WidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .viewFn = view,
        };
    }

    fn getPreferredWidth(ptr: *anyopaque) u16 {
        const self: *const Text = @ptrCast(@alignCast(ptr));
        return @intCast(self.text.len);
    }

    fn view(ptr: *anyopaque, bounds: Rect, allocator: Allocator) ![]DrawCommand {
        const self: *const Text = @ptrCast(@alignCast(ptr));
        var commands = try allocator.alloc(DrawCommand, 2);
        commands[0] = .{ .move_cursor = .{ .x = bounds.x, .y = bounds.y } };
        // Truncate to fit bounds (UTF-8 aware)
        const display_bytes = utf8BytesForColumns(self.text, bounds.w);
        commands[1] = .{ .draw_text = .{ .text = self.text[0..display_bytes] } };
        return commands;
    }
};

/// A spacer that grows to fill available space
pub const Spacer = struct {
    pub fn node() LayoutNode {
        return .{ .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } }, .content = .empty };
    }
};

// ─────────────────────────────────────────────────────────────
// LocalText Widget (new pattern - draws at 0,0)
// ─────────────────────────────────────────────────────────────

/// A text widget using the new local coordinates pattern.
/// The widget draws at (0,0) and layout translates to final position.
pub const LocalText = struct {
    text: []const u8,

    pub fn init(text: []const u8) LocalText {
        return .{ .text = text };
    }

    /// Get a LocalWidgetVTable for use with LayoutNode.localWidget()
    pub fn localWidget(self: *const LocalText) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .viewFn = view,
        };
    }

    fn getPreferredWidth(ptr: *anyopaque) u16 {
        const self: *const LocalText = @ptrCast(@alignCast(ptr));
        return @intCast(self.text.len);
    }

    /// Render at local coordinates (0,0). Layout will translate to screen position.
    fn view(ptr: *anyopaque, size: Size, allocator: Allocator) ![]DrawCommand {
        const self: *const LocalText = @ptrCast(@alignCast(ptr));
        var commands = try allocator.alloc(DrawCommand, 2);
        // Draw at (0,0) - layout will translate
        commands[0] = .{ .move_cursor = .{ .x = 0, .y = 0 } };
        // Truncate to fit size (UTF-8 aware)
        const display_bytes = utf8BytesForColumns(self.text, size.w);
        commands[1] = .{ .draw_text = .{ .text = self.text[0..display_bytes] } };
        return commands;
    }
};

// ─────────────────────────────────────────────────────────────
// JustifiedRow - left/right text with right priority
// ─────────────────────────────────────────────────────────────

/// A row with left and right text, where right text has priority.
/// If there's not enough width, left text is truncated first.
/// A minimum of 1 space separates left and right.
pub const JustifiedRow = struct {
    left: []const u8,
    right: []const u8,

    pub fn init(left: []const u8, right: []const u8) JustifiedRow {
        return .{ .left = left, .right = right };
    }

    /// Get a LocalWidgetVTable for use with LayoutNode.localWidget()
    pub fn localWidget(self: *const JustifiedRow) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = null, // Grows to fill
            .viewFn = view,
        };
    }

    /// Create a LayoutNode for this justified row (single line height)
    pub fn node(self: *const JustifiedRow) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .fixed = 1 } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    /// Render at local coordinates (0,0). Layout will translate to screen position.
    fn view(ptr: *anyopaque, size: Size, allocator: Allocator) ![]DrawCommand {
        const self: *const JustifiedRow = @ptrCast(@alignCast(ptr));

        // Guard against degenerate size
        if (size.w < 1) {
            return try allocator.alloc(DrawCommand, 0);
        }

        var commands = try allocator.alloc(DrawCommand, 4);
        var cmd_idx: usize = 0;

        const width: usize = size.w;
        const right_len = self.right.len;
        const left_len = self.left.len;

        // Right text always shown in full (if it fits)
        const right_display = @min(right_len, width);

        // Calculate space for left text: width - right - 1 (for minimum gap)
        const left_available = if (width > right_display + 1)
            width - right_display - 1
        else
            0;
        const left_display = @min(left_len, left_available);

        // Draw left text at (0,0)
        if (left_display > 0) {
            commands[cmd_idx] = .{ .move_cursor = .{ .x = 0, .y = 0 } };
            cmd_idx += 1;
            const left_bytes = utf8BytesForColumns(self.left, @intCast(left_display));
            commands[cmd_idx] = .{ .draw_text = .{ .text = self.left[0..left_bytes] } };
            cmd_idx += 1;
        }

        // Draw right text at right edge
        if (right_display > 0) {
            const right_x: u16 = @intCast(width - right_display);
            commands[cmd_idx] = .{ .move_cursor = .{ .x = right_x, .y = 0 } };
            cmd_idx += 1;
            const right_bytes = utf8BytesForColumns(self.right, @intCast(right_display));
            commands[cmd_idx] = .{ .draw_text = .{ .text = self.right[0..right_bytes] } };
            cmd_idx += 1;
        }

        return commands[0..cmd_idx];
    }
};

// ─────────────────────────────────────────────────────────────
// Tests
// ─────────────────────────────────────────────────────────────

test "vertical layout with fixed sizes" {
    const allocator = std.testing.allocator;

    // Mock widget that just returns empty commands
    const mock_view = struct {
        fn view(_: *anyopaque, _: Rect, alloc: Allocator) ![]DrawCommand {
            return try alloc.alloc(DrawCommand, 0);
        }
    }.view;

    var dummy: u8 = 0;
    const widget = WidgetVTable{
        .ptr = &dummy,
        .viewFn = mock_view,
    };

    const layout = LayoutNode{
        .direction = .vertical,
        .content = .{ .children = &[_]LayoutNode{
            .{ .sizing = .{ .h = .{ .fixed = 3 } }, .content = .{ .widget = widget } },
            .{ .sizing = .{ .h = .{ .grow = .{} } }, .content = .{ .widget = widget } },
            .{ .sizing = .{ .h = .{ .fixed = 5 } }, .content = .{ .widget = widget } },
        } },
    };

    const available = Rect{ .x = 0, .y = 0, .w = 80, .h = 24 };

    // Calculate bounds
    const child_bounds = try calculateChildBounds(&layout, layout.content.children, available, allocator);
    defer allocator.free(child_bounds);

    // Header: fixed 3
    try std.testing.expectEqual(@as(u16, 0), child_bounds[0].y);
    try std.testing.expectEqual(@as(u16, 3), child_bounds[0].h);

    // Middle: grows to fill (24 - 3 - 5 = 16)
    try std.testing.expectEqual(@as(u16, 3), child_bounds[1].y);
    try std.testing.expectEqual(@as(u16, 16), child_bounds[1].h);

    // Footer: fixed 5
    try std.testing.expectEqual(@as(u16, 19), child_bounds[2].y);
    try std.testing.expectEqual(@as(u16, 5), child_bounds[2].h);
}

test "layout with gap" {
    const allocator = std.testing.allocator;

    const mock_view = struct {
        fn view(_: *anyopaque, _: Rect, alloc: Allocator) ![]DrawCommand {
            return try alloc.alloc(DrawCommand, 0);
        }
    }.view;

    var dummy: u8 = 0;
    const widget = WidgetVTable{
        .ptr = &dummy,
        .viewFn = mock_view,
    };

    const layout = LayoutNode{
        .direction = .vertical,
        .gap = 1,
        .content = .{ .children = &[_]LayoutNode{
            .{ .sizing = .{ .h = .{ .fixed = 3 } }, .content = .{ .widget = widget } },
            .{ .sizing = .{ .h = .{ .grow = .{} } }, .content = .{ .widget = widget } },
        } },
    };

    const available = Rect{ .x = 0, .y = 0, .w = 80, .h = 24 };

    const child_bounds = try calculateChildBounds(&layout, layout.content.children, available, allocator);
    defer allocator.free(child_bounds);

    // Header at 0, height 3
    try std.testing.expectEqual(@as(u16, 0), child_bounds[0].y);
    try std.testing.expectEqual(@as(u16, 3), child_bounds[0].h);

    // Content at 4 (3 + 1 gap), height 20 (24 - 3 - 1 gap)
    try std.testing.expectEqual(@as(u16, 4), child_bounds[1].y);
    try std.testing.expectEqual(@as(u16, 20), child_bounds[1].h);
}

test "horizontal layout" {
    const allocator = std.testing.allocator;

    const mock_view = struct {
        fn view(_: *anyopaque, _: Rect, alloc: Allocator) ![]DrawCommand {
            return try alloc.alloc(DrawCommand, 0);
        }
    }.view;

    var dummy: u8 = 0;
    const widget = WidgetVTable{
        .ptr = &dummy,
        .viewFn = mock_view,
    };

    const layout = LayoutNode{
        .direction = .horizontal,
        .content = .{ .children = &[_]LayoutNode{
            .{ .sizing = .{ .w = .{ .fixed = 20 } }, .content = .{ .widget = widget } },
            .{ .sizing = .{ .w = .{ .grow = .{} } }, .content = .{ .widget = widget } },
        } },
    };

    const available = Rect{ .x = 0, .y = 0, .w = 80, .h = 24 };

    const child_bounds = try calculateChildBounds(&layout, layout.content.children, available, allocator);
    defer allocator.free(child_bounds);

    // Sidebar: fixed 20
    try std.testing.expectEqual(@as(u16, 0), child_bounds[0].x);
    try std.testing.expectEqual(@as(u16, 20), child_bounds[0].w);

    // Content: grows to fill (80 - 20 = 60)
    try std.testing.expectEqual(@as(u16, 20), child_bounds[1].x);
    try std.testing.expectEqual(@as(u16, 60), child_bounds[1].w);
}

test "local widget coordinates are translated" {
    const allocator = std.testing.allocator;

    // Create a LocalText widget
    const local_text = LocalText.init("Hello");

    // Create layout with the local widget at y=5
    const layout = LayoutNode{
        .direction = .vertical,
        .content = .{ .children = &[_]LayoutNode{
            .{ .sizing = .{ .h = .{ .fixed = 5 } }, .content = .empty }, // Spacer at top
            LayoutNode.localWidget(local_text.localWidget()), // LocalText at y=5
        } },
    };

    // Render at position (10, 0) in an 80x24 area
    const bounds = Rect{ .x = 10, .y = 0, .w = 80, .h = 24 };
    const commands = try renderTree(&layout, bounds, allocator);
    defer allocator.free(commands);

    // Find the move_cursor command - should be translated to (10, 5)
    var found_cursor = false;
    for (commands) |cmd| {
        switch (cmd) {
            .move_cursor => |pos| {
                try std.testing.expectEqual(@as(u16, 10), pos.x); // x offset applied
                try std.testing.expectEqual(@as(u16, 5), pos.y); // y = 0 + 5 (spacer height)
                found_cursor = true;
            },
            else => {},
        }
    }
    try std.testing.expect(found_cursor);
}

test "translateCommands offsets positions correctly" {
    var commands = [_]DrawCommand{
        .{ .move_cursor = .{ .x = 0, .y = 0 } },
        .{ .draw_box = .{ .x = 5, .y = 5, .width = 10, .height = 10, .style = .square } },
        .{ .draw_line = .{ .x = 0, .y = 0, .length = 5, .direction = .horizontal, .style = .single } },
        .{ .draw_text = .{ .text = "hello" } }, // Should be unchanged
    };

    translateCommands(&commands, 10, 20);

    // Check move_cursor was translated
    try std.testing.expectEqual(@as(u16, 10), commands[0].move_cursor.x);
    try std.testing.expectEqual(@as(u16, 20), commands[0].move_cursor.y);

    // Check draw_box was translated
    try std.testing.expectEqual(@as(u16, 15), commands[1].draw_box.x);
    try std.testing.expectEqual(@as(u16, 25), commands[1].draw_box.y);

    // Check draw_line was translated
    try std.testing.expectEqual(@as(u16, 10), commands[2].draw_line.x);
    try std.testing.expectEqual(@as(u16, 20), commands[2].draw_line.y);

    // Check draw_text is unchanged (no position)
    try std.testing.expectEqualStrings("hello", commands[3].draw_text.text);
}

test "wrapText: word boundaries, newlines, hard breaks, UTF-8, and tiny widths" {
    const allocator = std.testing.allocator;

    // Word wrap on spaces
    const w1 = try wrapText(allocator, "hello world from phosphor", 11);
    defer allocator.free(w1);
    try std.testing.expectEqual(@as(usize, 3), w1.len);
    try std.testing.expectEqualStrings("hello world", w1[0]);
    try std.testing.expectEqualStrings("from", w1[1]);
    try std.testing.expectEqualStrings("phosphor", w1[2]);

    // Explicit newlines preserved
    const w2 = try wrapText(allocator, "line1\n\nline3", 20);
    defer allocator.free(w2);
    try std.testing.expectEqual(@as(usize, 3), w2.len);
    try std.testing.expectEqualStrings("line1", w2[0]);
    try std.testing.expectEqualStrings("", w2[1]);
    try std.testing.expectEqualStrings("line3", w2[2]);

    // Long word hard-breaks safely on UTF-8 boundaries
    const w3 = try wrapText(allocator, "αβγδεζ", 3);
    defer allocator.free(w3);
    try std.testing.expectEqual(@as(usize, 2), w3.len);
    try std.testing.expectEqualStrings("αβγ", w3[0]);
    try std.testing.expectEqualStrings("δεζ", w3[1]);

    // Width 1 and width 0
    const w4 = try wrapText(allocator, "ab", 1);
    defer allocator.free(w4);
    try std.testing.expectEqual(@as(usize, 2), w4.len);
    try std.testing.expectEqualStrings("a", w4[0]);
    try std.testing.expectEqualStrings("b", w4[1]);

    const w0 = try wrapText(allocator, "abc", 0);
    defer allocator.free(w0);
    try std.testing.expectEqual(@as(usize, 0), w0.len);
}

test "weighted grow 1:2 split horizontal and vertical" {
    const allocator = std.testing.allocator;

    const h_layout = LayoutNode{
        .direction = .horizontal,
        .content = .{ .children = &[_]LayoutNode{
            .{ .sizing = .{ .w = .{ .grow = .{ .weight = 1 } } }, .content = .empty },
            .{ .sizing = .{ .w = .{ .grow = .{ .weight = 2 } } }, .content = .empty },
        } },
    };

    const h_bounds = try calculateChildBounds(&h_layout, h_layout.content.children, .{ .x = 0, .y = 0, .w = 90, .h = 20 }, allocator);
    defer allocator.free(h_bounds);

    try std.testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 30, .h = 20 }, h_bounds[0]);
    try std.testing.expectEqual(Rect{ .x = 30, .y = 0, .w = 60, .h = 20 }, h_bounds[1]);

    // Non-divisible width (10 with 1:2 -> 4 and 6)
    const h_rem = try calculateChildBounds(&h_layout, h_layout.content.children, .{ .x = 0, .y = 0, .w = 10, .h = 5 }, allocator);
    defer allocator.free(h_rem);
    try std.testing.expectEqual(@as(u16, 4), h_rem[0].w);
    try std.testing.expectEqual(@as(u16, 6), h_rem[1].w);

    // Vertical 1:2 split
    const v_layout = LayoutNode{
        .direction = .vertical,
        .content = .{ .children = &[_]LayoutNode{
            .{ .sizing = .{ .h = .{ .grow = .{ .weight = 1 } } }, .content = .empty },
            .{ .sizing = .{ .h = .{ .grow = .{ .weight = 2 } } }, .content = .empty },
        } },
    };
    const v_bounds = try calculateChildBounds(&v_layout, v_layout.content.children, .{ .x = 0, .y = 0, .w = 80, .h = 30 }, allocator);
    defer allocator.free(v_bounds);
    try std.testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 80, .h = 10 }, v_bounds[0]);
    try std.testing.expectEqual(Rect{ .x = 0, .y = 10, .w = 80, .h = 20 }, v_bounds[1]);

    // Weight 0 does not divide by zero
    const zero_w_layout = LayoutNode{
        .direction = .horizontal,
        .content = .{ .children = &[_]LayoutNode{
            .{ .sizing = .{ .w = .{ .grow = .{ .weight = 0 } } }, .content = .empty },
            .{ .sizing = .{ .w = .{ .grow = .{ .weight = 0 } } }, .content = .empty },
        } },
    };
    const zw_bounds = try calculateChildBounds(&zero_w_layout, zero_w_layout.content.children, .{ .x = 0, .y = 0, .w = 20, .h = 10 }, allocator);
    defer allocator.free(zw_bounds);
    try std.testing.expectEqual(@as(u16, 10), zw_bounds[0].w);
    try std.testing.expectEqual(@as(u16, 10), zw_bounds[1].w);
}

test "percent sizing on main and cross axes" {
    const allocator = std.testing.allocator;

    const h_layout = LayoutNode{
        .direction = .horizontal,
        .content = .{ .children = &[_]LayoutNode{
            .{ .sizing = .{ .w = .{ .percent = 25 }, .h = .{ .percent = 50 } }, .content = .empty },
            .{ .sizing = .{ .w = .{ .percent = 50 }, .h = .{ .grow = .{} } }, .content = .empty },
            .{ .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .percent = 150 } }, .content = .empty }, // >100 clamped to 100
        } },
    };

    const bounds = try calculateChildBounds(&h_layout, h_layout.content.children, .{ .x = 0, .y = 0, .w = 100, .h = 20 }, allocator);
    defer allocator.free(bounds);

    try std.testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 25, .h = 10 }, bounds[0]);
    try std.testing.expectEqual(Rect{ .x = 25, .y = 0, .w = 50, .h = 20 }, bounds[1]);
    try std.testing.expectEqual(Rect{ .x = 75, .y = 0, .w = 25, .h = 20 }, bounds[2]);
}

test "2-pass width-then-height reflow" {
    const allocator = std.testing.allocator;

    const ReflowWidget = struct {
        chars: u16,
        last_measured_width: u16 = 0,

        fn getPreferredHeightFn(ptr: *anyopaque, width: u16) u16 {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            self.last_measured_width = width;
            if (width == 0) return 0;
            return (self.chars + width - 1) / width;
        }

        fn viewFn(_: *anyopaque, _: Size, alloc: Allocator) ![]DrawCommand {
            return try alloc.alloc(DrawCommand, 0);
        }

        fn localWidget(self: *@This()) LocalWidgetVTable {
            return .{
                .ptr = self,
                .getPreferredHeightFn = getPreferredHeightFn,
                .viewFn = viewFn,
            };
        }
    };

    // Case 1: vbox child with 25% width (20 cols of 80) and fit height -> 40 chars wraps to 2 rows
    var rw1 = ReflowWidget{ .chars = 40 };
    const v_layout = LayoutNode{
        .direction = .vertical,
        .content = .{ .children = &[_]LayoutNode{
            .{
                .sizing = .{ .w = .{ .percent = 25 }, .h = .{ .fit = .{} } },
                .content = .{ .local_widget = rw1.localWidget() },
            },
            .{ .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } }, .content = .empty },
        } },
    };

    const v_bounds = try calculateChildBounds(&v_layout, v_layout.content.children, .{ .x = 0, .y = 0, .w = 80, .h = 24 }, allocator);
    defer allocator.free(v_bounds);

    try std.testing.expectEqual(@as(u16, 20), rw1.last_measured_width);
    try std.testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 20, .h = 2 }, v_bounds[0]);
    try std.testing.expectEqual(Rect{ .x = 0, .y = 2, .w = 80, .h = 22 }, v_bounds[1]);

    // Case 2: nested hbox (h = .fit) inside vbox; hbox child gets 10 cols -> 40 chars wraps to 4 rows
    var rw2 = ReflowWidget{ .chars = 40 };
    const nested = LayoutNode{
        .direction = .vertical,
        .content = .{ .children = &[_]LayoutNode{
            .{
                .direction = .horizontal,
                .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .fit = .{} } },
                .content = .{ .children = &[_]LayoutNode{
                    .{
                        .sizing = .{ .w = .{ .fixed = 10 }, .h = .{ .fit = .{} } },
                        .content = .{ .local_widget = rw2.localWidget() },
                    },
                    .{ .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .fixed = 1 } }, .content = .empty },
                } },
            },
            .{ .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } }, .content = .empty },
        } },
    };

    const n_bounds = try calculateChildBounds(&nested, nested.content.children, .{ .x = 0, .y = 0, .w = 80, .h = 24 }, allocator);
    defer allocator.free(n_bounds);

    try std.testing.expectEqual(@as(u16, 10), rw2.last_measured_width);
    try std.testing.expectEqual(@as(u16, 4), n_bounds[0].h);
    try std.testing.expectEqual(@as(u16, 4), n_bounds[1].y);
    try std.testing.expectEqual(@as(u16, 20), n_bounds[1].h);
}

test "Alignment center and end on main and cross axes" {
    const allocator = std.testing.allocator;

    const single = [_]LayoutNode{
        .{ .sizing = .{ .w = .{ .fixed = 20 }, .h = .{ .fixed = 4 } }, .content = .empty },
    };

    // Vertical center/center in 80x24 -> (30, 10, 20, 4)
    const v_center = LayoutNode{
        .direction = .vertical,
        .main_align = .center,
        .cross_align = .center,
        .content = .{ .children = &single },
    };
    const vc = try calculateChildBounds(&v_center, &single, .{ .x = 0, .y = 0, .w = 80, .h = 24 }, allocator);
    defer allocator.free(vc);
    try std.testing.expectEqual(Rect{ .x = 30, .y = 10, .w = 20, .h = 4 }, vc[0]);

    // Vertical end/end in 80x24 -> (60, 20, 20, 4)
    const v_end = LayoutNode{
        .direction = .vertical,
        .main_align = .end,
        .cross_align = .end,
        .content = .{ .children = &single },
    };
    const ve = try calculateChildBounds(&v_end, &single, .{ .x = 0, .y = 0, .w = 80, .h = 24 }, allocator);
    defer allocator.free(ve);
    try std.testing.expectEqual(Rect{ .x = 60, .y = 20, .w = 20, .h = 4 }, ve[0]);

    // Horizontal with 2 children (10x4 each, gap=2 -> total 22), main_align = .center, cross_align = .end
    const pair = [_]LayoutNode{
        .{ .sizing = .{ .w = .{ .fixed = 10 }, .h = .{ .fixed = 4 } }, .content = .empty },
        .{ .sizing = .{ .w = .{ .fixed = 10 }, .h = .{ .fixed = 4 } }, .content = .empty },
    };
    const h_align = LayoutNode{
        .direction = .horizontal,
        .gap = 2,
        .main_align = .center,
        .cross_align = .end,
        .content = .{ .children = &pair },
    };
    const ha = try calculateChildBounds(&h_align, &pair, .{ .x = 0, .y = 0, .w = 80, .h = 24 }, allocator);
    defer allocator.free(ha);
    try std.testing.expectEqual(Rect{ .x = 29, .y = 20, .w = 10, .h = 4 }, ha[0]);
    try std.testing.expectEqual(Rect{ .x = 41, .y = 20, .w = 10, .h = 4 }, ha[1]);
}

test "overlay clears floating rect and orders floating widget_positions last (topmost)" {
    const allocator = std.testing.allocator;

    const base_w = LocalText.init("BASE_CONTENT");
    const float_w = LocalText.init("MODAL");

    const base_node = LayoutNode.localWidget(base_w.localWidget());
    const float_node = LayoutNode.localWidgetSized(float_w.localWidget(), .{
        .w = .{ .fixed = 10 },
        .h = .{ .fixed = 3 },
    });

    const ov = LayoutNode{
        .main_align = .center,
        .cross_align = .center,
        .content = .{ .overlay = .{
            .base = &base_node,
            .floating = &float_node,
            .clear_floating = true,
        } },
    };

    const res = try renderTreeWithPositions(&ov, .{ .x = 0, .y = 0, .w = 40, .h = 11 }, allocator);
    defer allocator.free(res.commands);
    defer allocator.free(res.widget_positions);

    // Floating widget_position must come LAST so HitMap.hit() picks it first
    try std.testing.expectEqual(@as(usize, 2), res.widget_positions.len);
    try std.testing.expectEqual(@as(*anyopaque, @constCast(@ptrCast(&base_w))), res.widget_positions[0].widget_ptr);
    try std.testing.expectEqual(@as(*anyopaque, @constCast(@ptrCast(&float_w))), res.widget_positions[1].widget_ptr);
    try std.testing.expectEqual(Rect{ .x = 15, .y = 4, .w = 10, .h = 3 }, res.widget_positions[1].bounds);

    // Verify order: BASE_CONTENT -> reset_attributes + 3 rows of 10 spaces -> MODAL
    var base_idx: ?usize = null;
    var clear_rows: usize = 0;
    var modal_idx: ?usize = null;
    for (res.commands, 0..) |cmd, i| {
        switch (cmd) {
            .draw_text => |t| {
                if (std.mem.eql(u8, t.text, "BASE_CONTENT")) base_idx = i;
                if (std.mem.eql(u8, t.text, "          ")) clear_rows += 1;
                if (std.mem.eql(u8, t.text, "MODAL")) modal_idx = i;
            },
            else => {},
        }
    }
    try std.testing.expect(base_idx != null);
    try std.testing.expect(modal_idx != null);
    try std.testing.expect(base_idx.? < modal_idx.?);
    try std.testing.expectEqual(@as(usize, 3), clear_rows);

    // Also verify clear_floating = false emits zero clearing rows
    const ov_noclear = LayoutNode{
        .main_align = .center,
        .cross_align = .center,
        .content = .{ .overlay = .{
            .base = &base_node,
            .floating = &float_node,
            .clear_floating = false,
        } },
    };
    const res2 = try renderTreeWithPositions(&ov_noclear, .{ .x = 0, .y = 0, .w = 40, .h = 11 }, allocator);
    defer allocator.free(res2.commands);
    defer allocator.free(res2.widget_positions);
    var clear_rows2: usize = 0;
    for (res2.commands) |cmd| {
        if (cmd == .draw_text and std.mem.eql(u8, cmd.draw_text.text, "          ")) {
            clear_rows2 += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 0), clear_rows2);
}

test "clip scissor-clips draw_text (UTF-8 safe), draw_box, draw_line, and LayoutNode.clip" {
    const allocator = std.testing.allocator;

    const bounds = Rect{ .x = 5, .y = 2, .w = 4, .h = 3 }; // x in [5, 9), y in [2, 5)
    const raw = [_]DrawCommand{
        // Outside vertically (y=1 < 2)
        .{ .move_cursor = .{ .x = 5, .y = 1 } },
        .{ .draw_text = .{ .text = "HIDDEN" } },
        // Overflows left (x=3) and right (3+10=13 > 9) -> keeps chars at cols 2..6 ("2345")
        .{ .move_cursor = .{ .x = 3, .y = 2 } },
        .{ .draw_text = .{ .text = "0123456789" } },
        // Multibyte UTF-8 overflowing left and right: starts at x=3, bounds.x=5 skips 2 ("αβ"), width 4 takes "γδεζ"
        .{ .move_cursor = .{ .x = 3, .y = 3 } },
        .{ .draw_text = .{ .text = "αβγδεζηθ" } },
        // Box partially outside
        .{ .draw_box = .{ .x = 3, .y = 1, .width = 5, .height = 5, .style = .single } },
        // Horizontal line partially outside
        .{ .draw_line = .{ .x = 2, .y = 4, .length = 10, .direction = .horizontal, .style = .single } },
    };

    const clipped = try clipCommands(&raw, bounds, allocator);
    defer allocator.free(clipped);

    var saw_ascii = false;
    var saw_utf8 = false;
    var saw_box = false;
    var saw_line = false;
    var last_x: u16 = 0;
    var last_y: u16 = 0;

    for (clipped) |cmd| {
        switch (cmd) {
            .move_cursor => |p| {
                try std.testing.expect(p.x >= bounds.x and p.x < bounds.right());
                try std.testing.expect(p.y >= bounds.y and p.y < bounds.bottom());
                last_x = p.x;
                last_y = p.y;
            },
            .draw_text => |t| {
                try std.testing.expect(std.unicode.utf8ValidateSlice(t.text));
                if (last_y == 2) {
                    try std.testing.expectEqual(@as(u16, 5), last_x);
                    try std.testing.expectEqualStrings("2345", t.text);
                    saw_ascii = true;
                } else if (last_y == 3) {
                    try std.testing.expectEqual(@as(u16, 5), last_x);
                    try std.testing.expectEqualStrings("γδεζ", t.text);
                    saw_utf8 = true;
                } else {
                    return error.UnexpectedTextRow;
                }
            },
            .draw_box => |b| {
                try std.testing.expectEqual(@as(u16, 5), b.x);
                try std.testing.expectEqual(@as(u16, 2), b.y);
                try std.testing.expectEqual(@as(u16, 3), b.width);
                try std.testing.expectEqual(@as(u16, 3), b.height);
                saw_box = true;
            },
            .draw_line => |l| {
                try std.testing.expectEqual(@as(u16, 5), l.x);
                try std.testing.expectEqual(@as(u16, 4), l.y);
                try std.testing.expectEqual(@as(u16, 4), l.length);
                saw_line = true;
            },
            else => {},
        }
    }

    try std.testing.expect(saw_ascii);
    try std.testing.expect(saw_utf8);
    try std.testing.expect(saw_box);
    try std.testing.expect(saw_line);

    // Also test LayoutNode.clip end-to-end with a misbehaving widget that draws outside its bounds
    const OverflowWidget = struct {
        fn viewFn(_: *anyopaque, _: Size, alloc: Allocator) ![]DrawCommand {
            const cmds = try alloc.alloc(DrawCommand, 4);
            cmds[0] = .{ .move_cursor = .{ .x = 0, .y = 0 } };
            cmds[1] = .{ .draw_text = .{ .text = "ABCDEFGHIJ" } };
            cmds[2] = .{ .move_cursor = .{ .x = 0, .y = 5 } };
            cmds[3] = .{ .draw_text = .{ .text = "OUT_OF_BOUNDS" } };
            return cmds;
        }
    };
    var dummy: u8 = 0;
    const child = LayoutNode.localWidget(.{ .ptr = &dummy, .viewFn = OverflowWidget.viewFn });
    const clipped_node = LayoutNode.clip(&child);

    const res = try renderTreeWithPositions(&clipped_node, .{ .x = 2, .y = 3, .w = 4, .h = 2 }, allocator);
    defer allocator.free(res.commands);
    defer allocator.free(res.widget_positions);

    var text_count: usize = 0;
    for (res.commands) |cmd| {
        if (cmd == .draw_text) {
            try std.testing.expectEqualStrings("ABCD", cmd.draw_text.text);
            text_count += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 1), text_count);
}

test "degenerate 0x0, 1x1, and 3x3 clamping with zero leaks" {
    const allocator = std.testing.allocator;

    const w1 = LocalText.init("Hello World");
    const w2 = LocalText.init("Floating Modal");

    const base_children = [_]LayoutNode{
        .{ .sizing = .{ .w = .{ .fixed = 50 }, .h = .{ .fixed = 10 } }, .content = .{ .local_widget = w1.localWidget() } },
        .{ .sizing = .{ .w = .{ .percent = 75 }, .h = .{ .grow = .{ .weight = 2 } } }, .content = .{ .text = "Nested text" } },
    };
    const base_box = LayoutNode{
        .direction = .vertical,
        .padding = Padding.all(2),
        .gap = 3,
        .main_align = .center,
        .cross_align = .end,
        .content = .{ .children = &base_children },
    };
    const float_leaf = LayoutNode.localWidgetSized(w2.localWidget(), .{
        .w = .{ .fixed = 20 },
        .h = .{ .fixed = 8 },
    });
    const ov = LayoutNode{
        .main_align = .center,
        .cross_align = .center,
        .content = .{ .overlay = .{ .base = &base_box, .floating = &float_leaf } },
    };
    const root = LayoutNode.clip(&ov);

    const sizes = [_]Rect{
        .{ .x = 0, .y = 0, .w = 0, .h = 0 },
        .{ .x = 0, .y = 0, .w = 1, .h = 1 },
        .{ .x = 2, .y = 2, .w = 3, .h = 3 },
    };

    for (sizes) |b| {
        const res = try renderTreeWithPositions(&root, b, allocator);
        defer allocator.free(res.commands);
        defer allocator.free(res.widget_positions);

        for (res.widget_positions) |wp| {
            try std.testing.expect(wp.bounds.x >= b.x);
            try std.testing.expect(wp.bounds.y >= b.y);
            try std.testing.expect(wp.bounds.right() <= b.right());
            try std.testing.expect(wp.bounds.bottom() <= b.bottom());
        }
    }
}
