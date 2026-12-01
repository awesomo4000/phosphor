const std = @import("std");
const Allocator = std.mem.Allocator;
const layout = @import("../layout.zig");
const render_commands = @import("../render_commands.zig");

const LayoutNode = layout.LayoutNode;
const LocalWidgetVTable = layout.LocalWidgetVTable;
const LayoutSize = layout.Size;
const Padding = layout.Padding;
const Rect = layout.Rect;
const Sizing = layout.Sizing;
const DrawCommand = render_commands.DrawCommand;
const Style = render_commands.Style;
const StyleColor = render_commands.StyleColor;

/// Border drawing style for Box container
pub const BorderStyle = enum {
    none,
    single,
    double,
    rounded,
    heavy,

    pub const Chars = struct {
        top_left: []const u8,
        top_right: []const u8,
        bottom_left: []const u8,
        bottom_right: []const u8,
        horizontal: []const u8,
        vertical: []const u8,
    };

    pub fn chars(self: BorderStyle) Chars {
        return switch (self) {
            .none => .{
                .top_left = "",
                .top_right = "",
                .bottom_left = "",
                .bottom_right = "",
                .horizontal = "",
                .vertical = "",
            },
            .single => .{
                .top_left = "┌",
                .top_right = "┐",
                .bottom_left = "└",
                .bottom_right = "┘",
                .horizontal = "─",
                .vertical = "│",
            },
            .double => .{
                .top_left = "╔",
                .top_right = "╗",
                .bottom_left = "╚",
                .bottom_right = "╝",
                .horizontal = "═",
                .vertical = "║",
            },
            .rounded => .{
                .top_left = "╭",
                .top_right = "╮",
                .bottom_left = "╰",
                .bottom_right = "╯",
                .horizontal = "─",
                .vertical = "│",
            },
            .heavy => .{
                .top_left = "┏",
                .top_right = "┓",
                .bottom_left = "┗",
                .bottom_right = "┛",
                .horizontal = "━",
                .vertical = "┃",
            },
        };
    }
};

/// Bordered container widget that wraps a child LayoutNode with optional title,
/// border style, inner padding, and styling.
pub const Box = struct {
    child: *const LayoutNode,
    border: BorderStyle = .single,
    title: ?[]const u8 = null,
    padding: Padding = .{},
    style: Style = .{},
    title_style: ?Style = null,

    pub const Options = struct {
        border: BorderStyle = .single,
        title: ?[]const u8 = null,
        padding: Padding = .{},
        style: Style = .{},
        title_style: ?Style = null,
    };

    pub fn init(child: *const LayoutNode, opts: Options) Box {
        return .{
            .child = child,
            .border = opts.border,
            .title = opts.title,
            .padding = opts.padding,
            .style = opts.style,
            .title_style = opts.title_style,
        };
    }

    pub fn localWidget(self: *const Box) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
            .renderWithPositionsFn = renderWithPositions,
        };
    }

    pub fn node(self: *const Box) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn nodeSized(self: *const Box, sizing: Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    fn borderThickness(self: *const Box) u16 {
        return if (self.border == .none) 0 else 1;
    }

    pub fn measureWidth(self: *const Box) u16 {
        const border_total: u16 = self.borderThickness() * 2;
        const pad_h = self.padding.horizontal();
        const child_w: u16 = switch (self.child.content) {
            .text => |s| @intCast(@min(s.len, 65535)),
            .widget => |w| w.getPreferredWidth(),
            .local_widget => |w| w.getPreferredWidth(),
            .empty, .cursor => 0,
            else => 0,
        };
        const title_w: u16 = if (self.title) |t|
            @intCast(@min(t.len + 2, 65535))
        else
            0;
        return @max(child_w + pad_h, title_w) + border_total;
    }

    pub fn measureHeight(self: *const Box, available_width: u16) u16 {
        const border_total: u16 = self.borderThickness() * 2;
        const pad_v = self.padding.vertical();
        const inner_w = available_width -| (border_total + self.padding.horizontal());
        const child_h: u16 = switch (self.child.content) {
            .text => 1,
            .widget => |w| w.getPreferredHeight(inner_w),
            .local_widget => |w| w.getPreferredHeight(inner_w),
            .empty, .cursor => 0,
            else => 1,
        };
        return child_h + pad_v + border_total;
    }

    fn getPreferredWidth(ptr: *anyopaque) u16 {
        const self: *const Box = @ptrCast(@alignCast(ptr));
        return self.measureWidth();
    }

    fn getPreferredHeight(ptr: *anyopaque, width: u16) u16 {
        const self: *const Box = @ptrCast(@alignCast(ptr));
        return self.measureHeight(width);
    }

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

    fn appendRepeated(buf: *std.ArrayListUnmanaged(u8), allocator: Allocator, glyph: []const u8, count: usize) !void {
        for (0..count) |_| {
            try buf.appendSlice(allocator, glyph);
        }
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const self: *const Box = @ptrCast(@alignCast(ptr));
        var commands: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer commands.deinit(allocator);

        if (size.w == 0 or size.h == 0) {
            return commands.toOwnedSlice(allocator);
        }

        const bt = self.borderThickness();
        const has_border = bt > 0 and size.w >= 2 and size.h >= 2;

        if (has_border) {
            const c = self.border.chars();
            const has_style = !self.style.isEmpty();

            if (has_style) {
                try commands.append(allocator, .{ .set_style = self.style });
            }

            // Top border
            const inner_span: usize = size.w - 2;
            try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = 0 } });

            if (self.title) |title| blk: {
                if (title.len == 0 or inner_span < 2) break :blk;
                // Format: ┌─ Title ────┐ (or truncated if narrow)
                const max_title = inner_span -| 2; // leave at least 1 space on each side or 1 edge
                const shown = sliceToCols(title, max_title);
                const shown_title = shown.slice;
                const shown_cols = shown.cols;

                if (self.title_style) |tstyle| {
                    // Emit corner + leading horizontal, then styled title, then trailing horizontal + corner
                    var left_buf: std.ArrayListUnmanaged(u8) = .empty;
                    try left_buf.appendSlice(allocator, c.top_left);
                    if (inner_span > shown_cols) {
                        try left_buf.appendSlice(allocator, c.horizontal);
                    }
                    try commands.append(allocator, .{ .draw_text = .{ .text = try left_buf.toOwnedSlice(allocator) } });

                    try commands.append(allocator, .{ .set_style = tstyle });
                    try commands.append(allocator, .{ .draw_text = .{ .text = shown_title } });
                    if (has_style) {
                        try commands.append(allocator, .{ .set_style = self.style });
                    } else {
                        try commands.append(allocator, .reset_attributes);
                    }

                    const used = (if (inner_span > shown_cols) @as(usize, 1) else @as(usize, 0)) + shown_cols;
                    const rem = inner_span -| used;
                    var right_buf: std.ArrayListUnmanaged(u8) = .empty;
                    try appendRepeated(&right_buf, allocator, c.horizontal, rem);
                    try right_buf.appendSlice(allocator, c.top_right);
                    try commands.append(allocator, .{ .draw_text = .{ .text = try right_buf.toOwnedSlice(allocator) } });
                } else {
                    var top_buf: std.ArrayListUnmanaged(u8) = .empty;
                    try top_buf.appendSlice(allocator, c.top_left);
                    if (inner_span >= shown_cols + 3) {
                        try top_buf.appendSlice(allocator, c.horizontal);
                        try top_buf.append(allocator, ' ');
                        try top_buf.appendSlice(allocator, shown_title);
                        try top_buf.append(allocator, ' ');
                        const rem = inner_span - (shown_cols + 3);
                        try appendRepeated(&top_buf, allocator, c.horizontal, rem);
                    } else {
                        try top_buf.appendSlice(allocator, shown_title);
                        const rem = inner_span -| shown_cols;
                        try appendRepeated(&top_buf, allocator, c.horizontal, rem);
                    }
                    try top_buf.appendSlice(allocator, c.top_right);
                    try commands.append(allocator, .{ .draw_text = .{ .text = try top_buf.toOwnedSlice(allocator) } });
                }
            } else {
                var top_buf: std.ArrayListUnmanaged(u8) = .empty;
                try top_buf.appendSlice(allocator, c.top_left);
                try appendRepeated(&top_buf, allocator, c.horizontal, inner_span);
                try top_buf.appendSlice(allocator, c.top_right);
                try commands.append(allocator, .{ .draw_text = .{ .text = try top_buf.toOwnedSlice(allocator) } });
            }

            // Side borders
            var y: u16 = 1;
            while (y < size.h - 1) : (y += 1) {
                try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = y } });
                try commands.append(allocator, .{ .draw_text = .{ .text = c.vertical } });
                try commands.append(allocator, .{ .move_cursor = .{ .x = size.w - 1, .y = y } });
                try commands.append(allocator, .{ .draw_text = .{ .text = c.vertical } });
            }

            // Bottom border
            try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = size.h - 1 } });
            var bot_buf: std.ArrayListUnmanaged(u8) = .empty;
            try bot_buf.appendSlice(allocator, c.bottom_left);
            try appendRepeated(&bot_buf, allocator, c.horizontal, inner_span);
            try bot_buf.appendSlice(allocator, c.bottom_right);
            try commands.append(allocator, .{ .draw_text = .{ .text = try bot_buf.toOwnedSlice(allocator) } });

            if (has_style) {
                try commands.append(allocator, .reset_attributes);
            }
        }

        // Render child inside inner bounds
        const effective_bt: u16 = if (has_border) 1 else 0;
        const inner = Rect{
            .x = effective_bt + self.padding.left,
            .y = effective_bt + self.padding.top,
            .w = size.w -| (effective_bt * 2 + self.padding.horizontal()),
            .h = size.h -| (effective_bt * 2 + self.padding.vertical()),
        };

        if (inner.w > 0 and inner.h > 0) {
            const child_cmds = try layout.renderTree(self.child, inner, allocator);
            defer allocator.free(child_cmds);
            try commands.appendSlice(allocator, child_cmds);
        }

        return commands.toOwnedSlice(allocator);
    }

    fn renderWithPositions(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) !layout.RenderResult {
        const self: *const Box = @ptrCast(@alignCast(ptr));
        var commands: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer commands.deinit(allocator);
        var positions: std.ArrayListUnmanaged(layout.WidgetPosition) = .empty;
        errdefer positions.deinit(allocator);

        if (size.w == 0 or size.h == 0) {
            return .{
                .commands = try commands.toOwnedSlice(allocator),
                .widget_positions = try positions.toOwnedSlice(allocator),
            };
        }

        const bt = self.borderThickness();
        const has_border = bt > 0 and size.w >= 2 and size.h >= 2;
        const effective_bt: u16 = if (has_border) 1 else 0;
        const inner = Rect{
            .x = effective_bt + self.padding.left,
            .y = effective_bt + self.padding.top,
            .w = size.w -| (effective_bt * 2 + self.padding.horizontal()),
            .h = size.h -| (effective_bt * 2 + self.padding.vertical()),
        };

        // Draw border using existing render logic by temporarily rendering without child?
        // Simpler: render border + child with positions directly.
        if (has_border) {
            const empty_child: LayoutNode = .{ .content = .empty };
            var border_only = self.*;
            border_only.child = &empty_child;
            const border_cmds = try render(@ptrCast(&border_only), size, allocator);
            defer allocator.free(border_cmds);
            try commands.appendSlice(allocator, border_cmds);
        }

        if (inner.w > 0 and inner.h > 0) {
            const sub = try layout.renderTreeWithPositions(self.child, inner, allocator);
            defer allocator.free(sub.commands);
            defer allocator.free(sub.widget_positions);
            try commands.appendSlice(allocator, sub.commands);
            try positions.appendSlice(allocator, sub.widget_positions);
        }

        return .{
            .commands = try commands.toOwnedSlice(allocator),
            .widget_positions = try positions.toOwnedSlice(allocator),
        };
    }
};

/// Alias for Box
pub const Border = Box;

// ─────────────────────────────────────────────────────────────
// Tests
// ─────────────────────────────────────────────────────────────

test "Box measure includes border and padding" {
    const child = LayoutNode.text("Hello");
    const box = Box.init(&child, .{
        .border = .rounded,
        .padding = Padding.xy(1, 2),
    });

    // width: 5 ("Hello") + 4 (padding) + 2 (border) = 11
    try std.testing.expectEqual(@as(u16, 11), box.measureWidth());
    // height: 1 + 2 (padding) + 2 (border) = 5
    try std.testing.expectEqual(@as(u16, 5), box.measureHeight(40));
}

test "Box renders rounded border, title, and child at inner offset" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const child = LayoutNode.text("Hi");
    const box = Box.init(&child, .{
        .border = .rounded,
        .title = "Info",
        .padding = Padding.all(1),
        .style = .{ .fg = StyleColor.fromRgb(100, 200, 255) },
    });

    const cmds = try box.localWidget().view(.{ .w = 14, .h = 5 }, alloc);

    // Should emit set_style, rounded top border with title, side borders, bottom border, reset, and child text at (2, 2)
    var saw_style = false;
    var saw_top = false;
    var saw_bottom = false;
    var saw_child_pos = false;
    var saw_child_text = false;

    for (cmds) |cmd| {
        switch (cmd) {
            .set_style => saw_style = true,
            .draw_text => |t| {
                if (std.mem.startsWith(u8, t.text, "╭") and std.mem.indexOf(u8, t.text, "Info") != null) {
                    saw_top = true;
                }
                if (std.mem.startsWith(u8, t.text, "╰") and std.mem.endsWith(u8, t.text, "╯")) {
                    saw_bottom = true;
                }
                if (std.mem.eql(u8, t.text, "Hi")) {
                    saw_child_text = true;
                }
            },
            .move_cursor => |p| {
                if (p.x == 2 and p.y == 2) saw_child_pos = true;
            },
            else => {},
        }
    }

    try std.testing.expect(saw_style);
    try std.testing.expect(saw_top);
    try std.testing.expect(saw_bottom);
    try std.testing.expect(saw_child_pos);
    try std.testing.expect(saw_child_text);
}

test "Box supports all border styles" {
    try std.testing.expectEqualStrings("┌", BorderStyle.single.chars().top_left);
    try std.testing.expectEqualStrings("╔", BorderStyle.double.chars().top_left);
    try std.testing.expectEqualStrings("╭", BorderStyle.rounded.chars().top_left);
    try std.testing.expectEqualStrings("┏", BorderStyle.heavy.chars().top_left);
}

test "Box UTF-8 title width aligns across wide and tiny sizes without panicking" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const child = LayoutNode.text("Body");
    const box = Box.init(&child, .{
        .border = .rounded,
        .title = "Themes (↑/↓/Wheel)",
        .padding = Padding.xy(1, 1),
    });

    // Sweep degenerate and normal widths/heights
    const sizes = [_]LayoutSize{
        .{ .w = 0, .h = 0 },
        .{ .w = 1, .h = 1 },
        .{ .w = 2, .h = 2 },
        .{ .w = 3, .h = 3 },
        .{ .w = 5, .h = 4 },
        .{ .w = 10, .h = 5 },
        .{ .w = 26, .h = 8 },
    };
    for (sizes) |sz| {
        const res = try box.localWidget().renderWithPositionsFn.?(box.localWidget().ptr, sz, arena.allocator());
        if (sz.w >= 2 and sz.h >= 2) {
            try std.testing.expect(res.commands.len > 0);
        }
    }
}

test "Box renderWithPositions bubbles child widget bounds with border + padding offset" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    var marker = layout.LocalText.init("Inner");
    const child = LayoutNode.localWidget(marker.localWidget());
    const box = Box.init(&child, .{
        .border = .rounded,
        .padding = Padding.xy(1, 2),
    });

    const root = box.node();
    const res = try layout.renderTreeWithPositions(&root, .{ .x = 5, .y = 3, .w = 20, .h = 8 }, arena.allocator());

    var found_child = false;
    for (res.widget_positions) |wp| {
        if (wp.widget_ptr == @as(*anyopaque, @ptrCast(&marker))) {
            // Expected inner origin: box(5,3) + border(1,1) + padding(left=2,top=1) = (8, 5)
            try std.testing.expectEqual(@as(u16, 8), wp.bounds.x);
            try std.testing.expectEqual(@as(u16, 5), wp.bounds.y);
            try std.testing.expectEqual(@as(u16, 14), wp.bounds.w);
            try std.testing.expectEqual(@as(u16, 4), wp.bounds.h);
            found_child = true;
        }
    }
    try std.testing.expect(found_child);
}
