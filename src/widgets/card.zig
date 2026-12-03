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
const RenderResult = layout.RenderResult;
const WidgetPosition = layout.WidgetPosition;
const DrawCommand = render_commands.DrawCommand;
const Style = render_commands.Style;
const StyleColor = render_commands.StyleColor;

/// Composable minimalist rounded-border card container wrapping any child
/// `LayoutNode`, with optional title, subtitle, right-aligned badge,
/// selected/hovered border lift, scissor clipping, and child `HitMap`
/// (`WidgetPosition`) bubbling.
pub const Card = struct {
    child: *const LayoutNode,
    title: ?[]const u8 = null,
    subtitle: ?[]const u8 = null,
    badge: ?[]const u8 = null,
    selected: bool = false,
    hovered: bool = false,
    border_style: Style = .{ .fg = StyleColor.fromRgb(0x47, 0x55, 0x69) },
    selected_border_style: Style = .{ .fg = StyleColor.fromRgb(0x60, 0xA5, 0xFA) },
    hover_border_style: Style = .{ .fg = StyleColor.fromRgb(0x94, 0xA3, 0xB8) },
    title_style: Style = .{ .bold = true },
    subtitle_style: Style = .{ .dim = true },
    badge_style: Style = .{ .fg = StyleColor.fromRgb(0x38, 0xBD, 0xF8), .bold = true },
    padding: Padding = Padding.xy(0, 1),

    pub const Options = struct {
        title: ?[]const u8 = null,
        subtitle: ?[]const u8 = null,
        badge: ?[]const u8 = null,
        selected: bool = false,
        hovered: bool = false,
        border_style: Style = .{ .fg = StyleColor.fromRgb(0x47, 0x55, 0x69) },
        selected_border_style: Style = .{ .fg = StyleColor.fromRgb(0x60, 0xA5, 0xFA) },
        hover_border_style: Style = .{ .fg = StyleColor.fromRgb(0x94, 0xA3, 0xB8) },
        title_style: Style = .{ .bold = true },
        subtitle_style: Style = .{ .dim = true },
        badge_style: Style = .{ .fg = StyleColor.fromRgb(0x38, 0xBD, 0xF8), .bold = true },
        padding: Padding = Padding.xy(0, 1),
    };

    pub fn init(child: *const LayoutNode, opts: Options) Card {
        return .{
            .child = child,
            .title = opts.title,
            .subtitle = opts.subtitle,
            .badge = opts.badge,
            .selected = opts.selected,
            .hovered = opts.hovered,
            .border_style = opts.border_style,
            .selected_border_style = opts.selected_border_style,
            .hover_border_style = opts.hover_border_style,
            .title_style = opts.title_style,
            .subtitle_style = opts.subtitle_style,
            .badge_style = opts.badge_style,
            .padding = opts.padding,
        };
    }

    pub fn localWidget(self: *const Card) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
            .renderWithPositionsFn = renderWithPositions,
        };
    }

    pub fn node(self: *const Card) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn nodeSized(self: *const Card, sizing: Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    /// Resolve the active border style based on `selected` and `hovered` state.
    pub fn activeBorderStyle(self: *const Card) Style {
        if (self.selected) return self.selected_border_style;
        if (self.hovered) return self.hover_border_style;
        return self.border_style;
    }

    fn hasTitle(self: *const Card) bool {
        return if (self.title) |t| t.len > 0 else false;
    }

    fn hasSubtitle(self: *const Card) bool {
        return if (self.subtitle) |s| s.len > 0 else false;
    }

    fn hasBadge(self: *const Card) bool {
        return if (self.badge) |b| b.len > 0 else false;
    }

    /// Compute the local content rectangle available to `self.child`.
    pub fn contentRect(self: *const Card, size: LayoutSize) Rect {
        if (size.w < 2 or size.h < 2) {
            return .{ .x = 0, .y = 0, .w = 0, .h = 0 };
        }
        const sub_rows: u16 = if (self.hasSubtitle() and size.h >= 3) 1 else 0;
        const inner_x: u16 = 1 +| self.padding.left;
        const inner_y: u16 = 1 +| sub_rows +| self.padding.top;
        const inner_w: u16 = size.w -| (2 +| self.padding.horizontal());
        const inner_h: u16 = size.h -| (2 +| sub_rows +| self.padding.vertical());
        return .{
            .x = inner_x,
            .y = inner_y,
            .w = inner_w,
            .h = inner_h,
        };
    }

    pub fn measureWidth(self: *const Card) u16 {
        const pad_h = self.padding.horizontal();
        const child_w: u16 = switch (self.child.content) {
            .text => |s| layout.utf8ColumnCount(s),
            .widget => |w| w.getPreferredWidth(),
            .local_widget => |w| w.getPreferredWidth(),
            .empty, .cursor => 0,
            else => 0,
        };

        const title_block: u16 = if (self.title) |t|
            if (t.len > 0) 3 +| layout.utf8ColumnCount(t) else 0
        else
            0;
        const badge_block: u16 = if (self.badge) |b|
            if (b.len > 0) 5 +| layout.utf8ColumnCount(b) else 0
        else
            0;
        const header_w: u16 = if (title_block > 0 and badge_block > 0)
            title_block +| 1 +| badge_block
        else
            title_block +| badge_block;

        const sub_w: u16 = if (self.subtitle) |s|
            if (s.len > 0) layout.utf8ColumnCount(s) +| pad_h else 0
        else
            0;

        return @max(@max(child_w +| pad_h, sub_w), header_w) +| 2;
    }

    pub fn measureHeight(self: *const Card, available_width: u16) u16 {
        const pad_v = self.padding.vertical();
        const inner_w = available_width -| (2 +| self.padding.horizontal());
        const child_h: u16 = switch (self.child.content) {
            .text => 1,
            .widget => |w| w.getPreferredHeight(inner_w),
            .local_widget => |w| w.getPreferredHeight(inner_w),
            .empty, .cursor => 0,
            else => 1,
        };
        const sub_h: u16 = if (self.hasSubtitle()) 1 else 0;
        return child_h +| sub_h +| pad_v +| 2;
    }

    fn getPreferredWidth(ptr: *anyopaque) u16 {
        const self: *const Card = @ptrCast(@alignCast(ptr));
        return self.measureWidth();
    }

    fn getPreferredHeight(ptr: *anyopaque, width: u16) u16 {
        const self: *const Card = @ptrCast(@alignCast(ptr));
        return self.measureHeight(width);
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

    const TruncatedSlice = struct {
        prefix: []const u8,
        truncated: bool,
        cols: usize,
    };

    fn truncateToCols(str: []const u8, max_cols: usize) TruncatedSlice {
        if (max_cols == 0 or str.len == 0) {
            return .{ .prefix = "", .truncated = false, .cols = 0 };
        }
        const full = sliceToCols(str, max_cols);
        if (full.slice.len == str.len) {
            return .{ .prefix = full.slice, .truncated = false, .cols = full.cols };
        }
        if (max_cols == 1) {
            return .{ .prefix = "", .truncated = true, .cols = 1 };
        }
        var prefix = sliceToCols(str, max_cols - 1);
        while (prefix.slice.len > 0 and prefix.slice[prefix.slice.len - 1] == ' ') {
            prefix.slice = prefix.slice[0 .. prefix.slice.len - 1];
            prefix.cols -|= 1;
        }
        return .{
            .prefix = prefix.slice,
            .truncated = true,
            .cols = prefix.cols + 1,
        };
    }

    fn emitTruncated(
        cmds: *std.ArrayListUnmanaged(DrawCommand),
        allocator: Allocator,
        shown: TruncatedSlice,
    ) !void {
        if (shown.prefix.len > 0) {
            try cmds.append(allocator, .{ .draw_text = .{ .text = shown.prefix } });
        }
        if (shown.truncated) {
            try cmds.append(allocator, .{ .draw_text = .{ .text = "…" } });
        }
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

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const res = try renderWithPositions(ptr, size, allocator);
        allocator.free(res.widget_positions);
        return res.commands;
    }

    fn renderWithPositions(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) !RenderResult {
        const self: *const Card = @ptrCast(@alignCast(ptr));
        var cmds: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer cmds.deinit(allocator);
        var positions: std.ArrayListUnmanaged(WidgetPosition) = .empty;
        errdefer positions.deinit(allocator);

        if (size.w < 2 or size.h < 2) {
            return .{
                .commands = try cmds.toOwnedSlice(allocator),
                .widget_positions = try positions.toOwnedSlice(allocator),
            };
        }

        const bstyle = self.activeBorderStyle();
        const inner_span: usize = size.w - 2;

        // Top border: ╭─ Title ──── [badge] ─╮
        try cmds.append(allocator, .{ .move_cursor = .{ .x = 0, .y = 0 } });
        try emitStyle(&cmds, allocator, bstyle);
        try cmds.append(allocator, .{ .draw_text = .{ .text = "╭" } });

        const has_t = self.hasTitle();
        const has_b = self.hasBadge();

        if (has_t and has_b) {
            const title_str = self.title.?;
            const badge_str = self.badge.?;
            const badge_cols: usize = layout.utf8ColumnCount(badge_str);
            const badge_block: usize = 5 + badge_cols; // " [" + badge + "] ─"

            if (inner_span >= badge_block + 5) {
                const max_title_cols = inner_span - badge_block - 4; // "─ " + title + " " + at least 1 "─"
                const shown_title = truncateToCols(title_str, max_title_cols);
                const dashes = inner_span - (3 + shown_title.cols) - badge_block;

                try cmds.append(allocator, .{ .draw_text = .{ .text = "─ " } });
                try emitStyle(&cmds, allocator, self.title_style);
                try emitTruncated(&cmds, allocator, shown_title);
                try emitStyle(&cmds, allocator, bstyle);
                try cmds.append(allocator, .{ .draw_text = .{ .text = " " } });
                try emitHorizontalRule(&cmds, allocator, dashes);
                try cmds.append(allocator, .{ .draw_text = .{ .text = " " } });
                try emitStyle(&cmds, allocator, self.badge_style);
                try cmds.append(allocator, .{ .draw_text = .{ .text = "[" } });
                try cmds.append(allocator, .{ .draw_text = .{ .text = badge_str } });
                try cmds.append(allocator, .{ .draw_text = .{ .text = "]" } });
                try emitStyle(&cmds, allocator, bstyle);
                try cmds.append(allocator, .{ .draw_text = .{ .text = " ─" } });
            } else if (inner_span >= 4) {
                const shown_title = truncateToCols(title_str, inner_span - 3);
                const dashes = inner_span - (3 + shown_title.cols);
                try cmds.append(allocator, .{ .draw_text = .{ .text = "─ " } });
                try emitStyle(&cmds, allocator, self.title_style);
                try emitTruncated(&cmds, allocator, shown_title);
                try emitStyle(&cmds, allocator, bstyle);
                try cmds.append(allocator, .{ .draw_text = .{ .text = " " } });
                try emitHorizontalRule(&cmds, allocator, dashes);
            } else {
                try emitHorizontalRule(&cmds, allocator, inner_span);
            }
        } else if (has_t) {
            const title_str = self.title.?;
            if (inner_span >= 4) {
                const shown_title = truncateToCols(title_str, inner_span - 3);
                const dashes = inner_span - (3 + shown_title.cols);
                try cmds.append(allocator, .{ .draw_text = .{ .text = "─ " } });
                try emitStyle(&cmds, allocator, self.title_style);
                try emitTruncated(&cmds, allocator, shown_title);
                try emitStyle(&cmds, allocator, bstyle);
                try cmds.append(allocator, .{ .draw_text = .{ .text = " " } });
                try emitHorizontalRule(&cmds, allocator, dashes);
            } else {
                try emitHorizontalRule(&cmds, allocator, inner_span);
            }
        } else if (has_b) {
            const badge_str = self.badge.?;
            if (inner_span >= 6) {
                const max_badge_cols = inner_span - 5;
                const shown_badge = truncateToCols(badge_str, max_badge_cols);
                const dashes = inner_span - (5 + shown_badge.cols);
                try emitHorizontalRule(&cmds, allocator, dashes);
                try cmds.append(allocator, .{ .draw_text = .{ .text = " " } });
                try emitStyle(&cmds, allocator, self.badge_style);
                try cmds.append(allocator, .{ .draw_text = .{ .text = "[" } });
                try emitTruncated(&cmds, allocator, shown_badge);
                try cmds.append(allocator, .{ .draw_text = .{ .text = "]" } });
                try emitStyle(&cmds, allocator, bstyle);
                try cmds.append(allocator, .{ .draw_text = .{ .text = " ─" } });
            } else {
                try emitHorizontalRule(&cmds, allocator, inner_span);
            }
        } else {
            try emitHorizontalRule(&cmds, allocator, inner_span);
        }

        try cmds.append(allocator, .{ .move_cursor = .{ .x = size.w - 1, .y = 0 } });
        try emitStyle(&cmds, allocator, bstyle);
        try cmds.append(allocator, .{ .draw_text = .{ .text = "╮" } });

        // Side borders
        var y: u16 = 1;
        while (y < size.h - 1) : (y += 1) {
            try cmds.append(allocator, .{ .move_cursor = .{ .x = 0, .y = y } });
            try cmds.append(allocator, .{ .draw_text = .{ .text = "│" } });
            try cmds.append(allocator, .{ .move_cursor = .{ .x = size.w - 1, .y = y } });
            try cmds.append(allocator, .{ .draw_text = .{ .text = "│" } });
        }

        // Bottom border
        try cmds.append(allocator, .{ .move_cursor = .{ .x = 0, .y = size.h - 1 } });
        try cmds.append(allocator, .{ .draw_text = .{ .text = "╰" } });
        try emitHorizontalRule(&cmds, allocator, inner_span);
        try cmds.append(allocator, .{ .draw_text = .{ .text = "╯" } });
        try cmds.append(allocator, .reset_attributes);

        // Optional subtitle row right below top border
        if (self.hasSubtitle() and size.h >= 3) {
            const sub_x: u16 = 1 +| self.padding.left;
            const sub_w: u16 = size.w -| (2 +| self.padding.horizontal());
            if (sub_w > 0 and sub_x < size.w - 1) {
                const shown_sub = truncateToCols(self.subtitle.?, sub_w);
                if (shown_sub.cols > 0) {
                    try cmds.append(allocator, .{ .move_cursor = .{ .x = sub_x, .y = 1 } });
                    try emitStyle(&cmds, allocator, self.subtitle_style);
                    try emitTruncated(&cmds, allocator, shown_sub);
                    try cmds.append(allocator, .reset_attributes);
                }
            }
        }

        // Render child inside inner content rect with scissor clipping + HitMap bubbling
        const inner = self.contentRect(size);
        if (inner.w > 0 and inner.h > 0) {
            const sub = try layout.renderTreeWithPositions(self.child, inner, allocator);
            defer allocator.free(sub.commands);
            defer allocator.free(sub.widget_positions);

            const clipped = try layout.clipCommands(sub.commands, inner, allocator);
            defer allocator.free(clipped);
            try cmds.appendSlice(allocator, clipped);

            for (sub.widget_positions) |wp| {
                const inter = wp.bounds.intersect(inner);
                if (inter.w > 0 and inter.h > 0) {
                    try positions.append(allocator, .{
                        .widget_ptr = wp.widget_ptr,
                        .bounds = inter,
                    });
                }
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

test "Card measure includes border, padding, title, badge, and subtitle" {
    const child = LayoutNode.text("Body");
    const card = Card.init(&child, .{
        .title = "Metrics",
        .subtitle = "Updated 2s ago",
        .badge = "LIVE",
        .padding = Padding.xy(1, 2),
    });

    // Header: "─ Metrics " (10) + "─" (1) + " [LIVE] ─" (9) = 20 -> +2 border = 22
    // Subtitle: 14 + 4 pad = 18 -> +2 border = 20
    // Child: 4 + 4 pad = 8 -> +2 border = 10
    try std.testing.expectEqual(@as(u16, 22), card.measureWidth());
    // Height: 1 (child) + 1 (subtitle) + 2 (padding) + 2 (border) = 6
    try std.testing.expectEqual(@as(u16, 6), card.measureHeight(40));
}

test "Card renders rounded border, title, badge, subtitle, and clipped text child" {
    const alloc = std.testing.allocator;

    const child = LayoutNode.text("Hello World");
    const card = Card.init(&child, .{
        .title = "Deploy",
        .subtitle = "prod-us-east",
        .badge = "LIVE",
    });

    const res = try card.localWidget().renderWithPositionsFn.?(card.localWidget().ptr, .{ .w = 28, .h = 5 }, alloc);
    defer alloc.free(res.commands);
    defer alloc.free(res.widget_positions);

    var saw_top_left = false;
    var saw_top_right = false;
    var saw_bottom_left = false;
    var saw_bottom_right = false;
    var saw_title = false;
    var saw_badge = false;
    var saw_subtitle = false;
    var saw_child = false;

    for (res.commands) |cmd| {
        if (cmd == .draw_text) {
            const t = cmd.draw_text.text;
            if (std.mem.eql(u8, t, "╭")) saw_top_left = true;
            if (std.mem.eql(u8, t, "╮")) saw_top_right = true;
            if (std.mem.eql(u8, t, "╰")) saw_bottom_left = true;
            if (std.mem.eql(u8, t, "╯")) saw_bottom_right = true;
            if (std.mem.eql(u8, t, "Deploy")) saw_title = true;
            if (std.mem.eql(u8, t, "LIVE")) saw_badge = true;
            if (std.mem.eql(u8, t, "prod-us-east")) saw_subtitle = true;
            if (std.mem.eql(u8, t, "Hello World")) saw_child = true;
        }
    }

    try std.testing.expect(saw_top_left);
    try std.testing.expect(saw_top_right);
    try std.testing.expect(saw_bottom_left);
    try std.testing.expect(saw_bottom_right);
    try std.testing.expect(saw_title);
    try std.testing.expect(saw_badge);
    try std.testing.expect(saw_subtitle);
    try std.testing.expect(saw_child);
}

test "Card selected and hovered states lift border style" {
    const alloc = std.testing.allocator;
    const child = LayoutNode.text("Item");

    const base_style: Style = .{ .fg = StyleColor.fromRgb(10, 20, 30) };
    const hover_style: Style = .{ .fg = StyleColor.fromRgb(100, 110, 120) };
    const selected_style: Style = .{ .fg = StyleColor.fromRgb(200, 210, 220) };

    var card = Card.init(&child, .{
        .title = "State",
        .border_style = base_style,
        .hover_border_style = hover_style,
        .selected_border_style = selected_style,
    });

    try std.testing.expectEqual(base_style, card.activeBorderStyle());

    card.hovered = true;
    try std.testing.expectEqual(hover_style, card.activeBorderStyle());

    // Selected takes precedence over hovered
    card.selected = true;
    try std.testing.expectEqual(selected_style, card.activeBorderStyle());

    const cmds = try card.localWidget().view(.{ .w = 16, .h = 4 }, alloc);
    defer alloc.free(cmds);

    var saw_selected_style = false;
    for (cmds) |cmd| {
        if (cmd == .set_style and std.meta.eql(cmd.set_style, selected_style)) {
            saw_selected_style = true;
        }
    }
    try std.testing.expect(saw_selected_style);
}

test "Card bubbles child local widget HitMap positions with border, subtitle, and padding offsets" {
    const alloc = std.testing.allocator;

    var inner_widget = layout.LocalText.init("Click Me");
    const child = LayoutNode.localWidget(inner_widget.localWidget());
    const card = Card.init(&child, .{
        .title = "Action",
        .subtitle = "Interactive child",
        .badge = "v2",
        .padding = Padding.xy(1, 2),
    });

    const root = card.node();
    // Card placed at screen (6, 4), size 26x8:
    // border(1) + pad.left(2) => child x = 6 + 3 = 9
    // border(1) + subtitle(1) + pad.top(1) => child y = 4 + 3 = 7
    // inner w = 26 - (2 + 4) = 20, inner h = 8 - (2 + 1 + 2) = 3
    const res = try layout.renderTreeWithPositions(&root, .{ .x = 6, .y = 4, .w = 26, .h = 8 }, alloc);
    defer alloc.free(res.commands);
    defer alloc.free(res.widget_positions);

    var found_child = false;
    for (res.widget_positions) |wp| {
        if (wp.widget_ptr == @as(*anyopaque, @ptrCast(&inner_widget))) {
            try std.testing.expectEqual(Rect{ .x = 9, .y = 7, .w = 20, .h = 3 }, wp.bounds);
            found_child = true;
        }
    }
    try std.testing.expect(found_child);
}

test "Card handles degenerate sizes 0x0..3x3 cleanly with zero leaks" {
    const alloc = std.testing.allocator;

    const child = LayoutNode.text("Overflowing content text");
    const card = Card.init(&child, .{
        .title = "Long Card Title",
        .subtitle = "Long Subtitle",
        .badge = "3 tasks",
        .padding = Padding.xy(0, 1),
    });

    const sizes = [_]LayoutSize{
        .{ .w = 0, .h = 0 },
        .{ .w = 0, .h = 5 },
        .{ .w = 5, .h = 0 },
        .{ .w = 1, .h = 1 },
        .{ .w = 1, .h = 4 },
        .{ .w = 4, .h = 1 },
        .{ .w = 2, .h = 2 },
        .{ .w = 3, .h = 3 },
        .{ .w = 6, .h = 3 },
        .{ .w = 10, .h = 4 },
    };

    for (sizes) |sz| {
        const res = try card.localWidget().renderWithPositionsFn.?(card.localWidget().ptr, sz, alloc);
        defer alloc.free(res.commands);
        defer alloc.free(res.widget_positions);

        if (sz.w < 2 or sz.h < 2) {
            try std.testing.expectEqual(@as(usize, 0), res.commands.len);
        } else {
            try std.testing.expect(res.commands.len > 0);
        }
    }
}

test "Card narrow-width truncates long title and subtitle with ellipsis (UTF-8 safe, zero leaks)" {
    const alloc = std.testing.allocator;

    const child = LayoutNode.text("Body");
    const card = Card.init(&child, .{
        .title = "Production Cluster Telemetry",
        .subtitle = "us-east-1-primary-replica-node",
        .badge = "LIVE",
        .padding = Padding.xy(0, 1),
    });

    // Narrow width: w=14 -> inner_span=12, sub_w=10; both title and subtitle must truncate with "…"
    const res = try card.localWidget().renderWithPositionsFn.?(card.localWidget().ptr, .{ .w = 14, .h = 4 }, alloc);
    defer alloc.free(res.commands);
    defer alloc.free(res.widget_positions);

    var ellipsis_count: usize = 0;
    for (res.commands) |cmd| {
        if (cmd == .draw_text) {
            try std.testing.expect(std.unicode.utf8ValidateSlice(cmd.draw_text.text));
            if (std.mem.eql(u8, cmd.draw_text.text, "…")) {
                ellipsis_count += 1;
            }
        }
    }
    try std.testing.expect(ellipsis_count >= 2);

    // UTF-8 multi-byte title & subtitle truncation
    const utf8_card = Card.init(&child, .{
        .title = "日本語カードタイトル",
        .subtitle = "🚀ステータス監視パネル",
        .padding = Padding.xy(0, 1),
    });
    const res_utf8 = try utf8_card.localWidget().renderWithPositionsFn.?(utf8_card.localWidget().ptr, .{ .w = 10, .h = 4 }, alloc);
    defer alloc.free(res_utf8.commands);
    defer alloc.free(res_utf8.widget_positions);

    var utf8_ellipsis: usize = 0;
    for (res_utf8.commands) |cmd| {
        if (cmd == .draw_text) {
            try std.testing.expect(std.unicode.utf8ValidateSlice(cmd.draw_text.text));
            if (std.mem.eql(u8, cmd.draw_text.text, "…")) {
                utf8_ellipsis += 1;
            }
        }
    }
    try std.testing.expect(utf8_ellipsis >= 2);
}
