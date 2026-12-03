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

/// Responsive multi-column grid / gallery container over borrowed `LayoutNode` items.
///
/// Automatically computes the column count from `available_width`, `min_col_width`,
/// `col_gap`, and optional `max_cols`, renders each item into its exact cell rectangle
/// with scissor clipping and coordinate translation, and bubbles all child
/// `WidgetPosition` entries into `HitMap` so interactive children (buttons, cards, etc.)
/// remain clickable across every row and column.
pub const Grid = struct {
    items: []const LayoutNode,
    min_col_width: u16 = 24,
    col_gap: u16 = 1,
    row_gap: u16 = 1,
    row_height: u16 = 6,
    max_cols: u16 = 0, // 0 = unlimited

    pub const Options = struct {
        min_col_width: u16 = 24,
        col_gap: u16 = 1,
        row_gap: u16 = 1,
        row_height: u16 = 6,
        max_cols: u16 = 0,
    };

    pub fn init(items: []const LayoutNode, opts: Options) Grid {
        return .{
            .items = items,
            .min_col_width = opts.min_col_width,
            .col_gap = opts.col_gap,
            .row_gap = opts.row_gap,
            .row_height = opts.row_height,
            .max_cols = opts.max_cols,
        };
    }

    pub fn localWidget(self: *const Grid) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
            .renderWithPositionsFn = renderWithPositions,
        };
    }

    pub fn node(self: *const Grid) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .fit = .{} } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn nodeSized(self: *const Grid, sizing: Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    /// Compute the responsive column count for `available_width`.
    /// Always returns at least `1`, safely handles `0` width / `0` `min_col_width` /
    /// `u16` overflow, and clamps to `max_cols` when `max_cols > 0`.
    pub fn columnCount(self: *const Grid, available_width: u16) u16 {
        const min_w: u32 = @max(@as(u32, 1), @as(u32, self.min_col_width));
        const gap: u32 = @as(u32, self.col_gap);
        const denom: u32 = min_w + gap;
        const num: u32 = @as(u32, available_width) + gap;
        const raw: u32 = @max(@as(u32, 1), num / denom);
        var cols: u16 = @intCast(@min(raw, std.math.maxInt(u16)));
        if (self.max_cols > 0) {
            cols = @min(cols, self.max_cols);
        }
        return cols;
    }

    /// Compute the exact preferred height for `available_width`:
    /// `rows * row_height + (rows - 1) * row_gap` where `rows = ceil(items.len / cols)`.
    /// Returns `0` when `items.len == 0`.
    pub fn preferredHeightForWidth(self: *const Grid, available_width: u16) u16 {
        if (self.items.len == 0) return 0;
        const cols: usize = self.columnCount(available_width);
        const rows: usize = 1 + (self.items.len - 1) / cols;
        const total: u64 = @as(u64, rows) * @as(u64, self.row_height) +
            @as(u64, rows - 1) * @as(u64, self.row_gap);
        return @intCast(@min(total, std.math.maxInt(u16)));
    }

    fn getPreferredWidth(ptr: *anyopaque) u16 {
        const self: *const Grid = @ptrCast(@alignCast(ptr));
        if (self.items.len == 0) return 0;
        return @max(@as(u16, 1), self.min_col_width);
    }

    fn getPreferredHeight(ptr: *anyopaque, width: u16) u16 {
        const self: *const Grid = @ptrCast(@alignCast(ptr));
        return self.preferredHeightForWidth(width);
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const res = try renderWithPositions(ptr, size, allocator);
        allocator.free(res.widget_positions);
        return res.commands;
    }

    fn renderWithPositions(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) !RenderResult {
        const self: *const Grid = @ptrCast(@alignCast(ptr));
        var cmds: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer cmds.deinit(allocator);
        var positions: std.ArrayListUnmanaged(WidgetPosition) = .empty;
        errdefer positions.deinit(allocator);

        if (size.w == 0 or size.h == 0 or self.items.len == 0 or self.row_height == 0) {
            return .{
                .commands = try cmds.toOwnedSlice(allocator),
                .widget_positions = try positions.toOwnedSlice(allocator),
            };
        }

        const cols: u16 = self.columnCount(size.w);
        const total_gap_u32: u32 = @as(u32, cols - 1) * @as(u32, self.col_gap);
        const avail_w_u32: u32 = if (@as(u32, size.w) > total_gap_u32)
            @as(u32, size.w) - total_gap_u32
        else
            0;
        const base_col_w: u16 = @intCast(avail_w_u32 / @as(u32, cols));
        const remainder: u16 = @intCast(avail_w_u32 % @as(u32, cols));

        const viewport = Rect{ .x = 0, .y = 0, .w = size.w, .h = size.h };
        const row_stride: u64 = @as(u64, self.row_height) + @as(u64, self.row_gap);

        for (self.items, 0..) |*item, idx| {
            const row: usize = idx / @as(usize, cols);
            const col: u16 = @intCast(idx % @as(usize, cols));

            const row_y_u64: u64 = @as(u64, row) * row_stride;
            if (row_y_u64 >= size.h) break;
            const row_y: u16 = @intCast(row_y_u64);

            const extra_before: u32 = @min(@as(u32, col), @as(u32, remainder));
            const col_x_u32: u32 = @as(u32, col) * (@as(u32, base_col_w) + @as(u32, self.col_gap)) + extra_before;
            const col_w: u16 = base_col_w + @as(u16, if (col < remainder) 1 else 0);
            if (col_w == 0 or col_x_u32 >= size.w) continue;
            const col_x: u16 = @intCast(col_x_u32);

            const local_cell = Rect{ .x = 0, .y = 0, .w = col_w, .h = self.row_height };
            const cell_rect = Rect{ .x = col_x, .y = row_y, .w = col_w, .h = self.row_height };
            const clip_rect = cell_rect.intersect(viewport);
            if (clip_rect.w == 0 or clip_rect.h == 0) continue;

            const sub = try layout.renderTreeWithPositions(item, local_cell, allocator);
            defer allocator.free(sub.commands);
            defer allocator.free(sub.widget_positions);

            layout.translateCommands(sub.commands, col_x, row_y);
            const clipped = try layout.clipCommands(sub.commands, clip_rect, allocator);
            defer allocator.free(clipped);
            try cmds.appendSlice(allocator, clipped);

            for (sub.widget_positions) |wp| {
                const translated = Rect{
                    .x = wp.bounds.x +| col_x,
                    .y = wp.bounds.y +| row_y,
                    .w = wp.bounds.w,
                    .h = wp.bounds.h,
                };
                const inter = translated.intersect(clip_rect);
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

test "Grid columnCount reflows across breakpoints and respects max_cols and overflow safety" {
    const items = [_]LayoutNode{
        LayoutNode.text("A"),
        LayoutNode.text("B"),
        LayoutNode.text("C"),
        LayoutNode.text("D"),
        LayoutNode.text("E"),
    };
    const grid = Grid.init(&items, .{});

    // Default: min_col_width=24, col_gap=1 => (w + 1) / 25
    try std.testing.expectEqual(@as(u16, 1), grid.columnCount(0));
    try std.testing.expectEqual(@as(u16, 1), grid.columnCount(20));
    try std.testing.expectEqual(@as(u16, 2), grid.columnCount(52));
    try std.testing.expectEqual(@as(u16, 3), grid.columnCount(80));
    try std.testing.expectEqual(@as(u16, 4), grid.columnCount(110));

    // max_cols clamping
    const capped = Grid.init(&items, .{ .max_cols = 2 });
    try std.testing.expectEqual(@as(u16, 1), capped.columnCount(20));
    try std.testing.expectEqual(@as(u16, 2), capped.columnCount(52));
    try std.testing.expectEqual(@as(u16, 2), capped.columnCount(110));

    // Overflow & zero-min-width safety
    const extreme = Grid.init(&items, .{ .min_col_width = 0, .col_gap = 0 });
    try std.testing.expectEqual(@as(u16, 1), extreme.columnCount(0));
    try std.testing.expectEqual(@as(u16, 10), extreme.columnCount(10));

    const max_u16_grid = Grid.init(&items, .{
        .min_col_width = std.math.maxInt(u16),
        .col_gap = std.math.maxInt(u16),
    });
    try std.testing.expectEqual(@as(u16, 1), max_u16_grid.columnCount(std.math.maxInt(u16)));
}

test "Grid preferredHeightForWidth computes exact rows + gaps and 0 for empty" {
    const empty_grid = Grid.init(&.{}, .{});
    try std.testing.expectEqual(@as(u16, 0), empty_grid.preferredHeightForWidth(80));
    try std.testing.expectEqual(@as(u16, 0), empty_grid.localWidget().getPreferredWidth());
    try std.testing.expectEqual(@as(u16, 0), empty_grid.localWidget().getPreferredHeight(80));

    const items = [_]LayoutNode{
        LayoutNode.text("1"),
        LayoutNode.text("2"),
        LayoutNode.text("3"),
        LayoutNode.text("4"),
        LayoutNode.text("5"),
    };
    // row_height=6, row_gap=1, min_col_width=24, col_gap=1
    const grid = Grid.init(&items, .{});

    // w=20 => 1 col => 5 rows => 5*6 + 4*1 = 34
    try std.testing.expectEqual(@as(u16, 34), grid.preferredHeightForWidth(20));
    // w=52 => 2 cols => ceil(5/2)=3 rows => 3*6 + 2*1 = 20
    try std.testing.expectEqual(@as(u16, 20), grid.preferredHeightForWidth(52));
    // w=80 => 3 cols => ceil(5/3)=2 rows => 2*6 + 1*1 = 13
    try std.testing.expectEqual(@as(u16, 13), grid.preferredHeightForWidth(80));
    // w=110 => 4 cols => ceil(5/4)=2 rows => 2*6 + 1*1 = 13
    try std.testing.expectEqual(@as(u16, 13), grid.preferredHeightForWidth(110));
    // w=150 => 6 cols => ceil(5/6)=1 row => 1*6 + 0*1 = 6
    try std.testing.expectEqual(@as(u16, 6), grid.preferredHeightForWidth(150));
}

test "Grid bubbles child HitMap positions accurately across rows and columns" {
    const alloc = std.testing.allocator;

    var w0 = layout.LocalText.init("Cell 0");
    var w1 = layout.LocalText.init("Cell 1");
    var w2 = layout.LocalText.init("Cell 2");
    var w3 = layout.LocalText.init("Cell 3");
    var w4 = layout.LocalText.init("Cell 4");

    const items = [_]LayoutNode{
        LayoutNode.localWidget(w0.localWidget()),
        LayoutNode.localWidget(w1.localWidget()),
        LayoutNode.localWidget(w2.localWidget()),
        LayoutNode.localWidget(w3.localWidget()),
        LayoutNode.localWidget(w4.localWidget()),
    };

    // Place grid at screen offset (5, 3), width=80, height=13:
    // cols = (80 + 1) / 25 = 3, total_gap = 2, avail_w = 78 => col_w = 26 each
    // col x offsets (local): 0, 27, 54
    // row y offsets (local): 0, 7 (row_height=6, row_gap=1)
    const grid = Grid.init(&items, .{
        .min_col_width = 24,
        .col_gap = 1,
        .row_gap = 1,
        .row_height = 6,
    });
    const root = grid.node();

    const res = try layout.renderTreeWithPositions(&root, .{ .x = 5, .y = 3, .w = 80, .h = 13 }, alloc);
    defer alloc.free(res.commands);
    defer alloc.free(res.widget_positions);

    const expected = [_]struct { ptr: *anyopaque, rect: Rect }{
        .{ .ptr = @ptrCast(&w0), .rect = .{ .x = 5 + 0, .y = 3 + 0, .w = 26, .h = 6 } },
        .{ .ptr = @ptrCast(&w1), .rect = .{ .x = 5 + 27, .y = 3 + 0, .w = 26, .h = 6 } },
        .{ .ptr = @ptrCast(&w2), .rect = .{ .x = 5 + 54, .y = 3 + 0, .w = 26, .h = 6 } },
        .{ .ptr = @ptrCast(&w3), .rect = .{ .x = 5 + 0, .y = 3 + 7, .w = 26, .h = 6 } },
        .{ .ptr = @ptrCast(&w4), .rect = .{ .x = 5 + 27, .y = 3 + 7, .w = 26, .h = 6 } },
    };

    for (expected) |exp| {
        var found = false;
        for (res.widget_positions) |wp| {
            if (wp.widget_ptr == exp.ptr) {
                try std.testing.expectEqual(exp.rect, wp.bounds);
                found = true;
                break;
            }
        }
        try std.testing.expect(found);
    }
}

test "Grid handles empty items and degenerate sizes 0x0..3x3 with zero leaks" {
    const alloc = std.testing.allocator;

    const empty_grid = Grid.init(&.{}, .{});
    const empty_res = try empty_grid.localWidget().renderWithPositionsFn.?(
        empty_grid.localWidget().ptr,
        .{ .w = 80, .h = 24 },
        alloc,
    );
    defer alloc.free(empty_res.commands);
    defer alloc.free(empty_res.widget_positions);
    try std.testing.expectEqual(@as(usize, 0), empty_res.commands.len);
    try std.testing.expectEqual(@as(usize, 0), empty_res.widget_positions.len);

    var w0 = layout.LocalText.init("Overflowing cell content");
    var w1 = layout.LocalText.init("Second cell content");
    const items = [_]LayoutNode{
        LayoutNode.localWidget(w0.localWidget()),
        LayoutNode.localWidget(w1.localWidget()),
    };
    const grid = Grid.init(&items, .{ .min_col_width = 10, .col_gap = 1, .row_gap = 1, .row_height = 4 });

    const sizes = [_]LayoutSize{
        .{ .w = 0, .h = 0 },
        .{ .w = 0, .h = 3 },
        .{ .w = 3, .h = 0 },
        .{ .w = 1, .h = 1 },
        .{ .w = 1, .h = 3 },
        .{ .w = 3, .h = 1 },
        .{ .w = 2, .h = 2 },
        .{ .w = 3, .h = 3 },
    };

    for (sizes) |sz| {
        const res = try grid.localWidget().renderWithPositionsFn.?(grid.localWidget().ptr, sz, alloc);
        defer alloc.free(res.commands);
        defer alloc.free(res.widget_positions);

        if (sz.w == 0 or sz.h == 0) {
            try std.testing.expectEqual(@as(usize, 0), res.commands.len);
            try std.testing.expectEqual(@as(usize, 0), res.widget_positions.len);
        } else {
            // Every emitted widget position must stay strictly within viewport bounds
            for (res.widget_positions) |wp| {
                try std.testing.expect(wp.bounds.right() <= sz.w);
                try std.testing.expect(wp.bounds.bottom() <= sz.h);
            }
        }
    }

    // Verify nodeSized builds a valid LayoutNode and viewFn works without leaks
    const sized_node = grid.nodeSized(.{ .w = .{ .fixed = 30 }, .h = .{ .fixed = 10 } });
    try std.testing.expectEqual(Sizing{ .w = .{ .fixed = 30 }, .h = .{ .fixed = 10 } }, sized_node.sizing);

    const view_cmds = try grid.localWidget().view(.{ .w = 30, .h = 10 }, alloc);
    defer alloc.free(view_cmds);
    try std.testing.expect(view_cmds.len > 0);
}

test "Grid distributes remainder width and clips partial bottom rows and nested Cards" {
    const alloc = std.testing.allocator;
    const Card = @import("card.zig").Card;

    var inner0 = layout.LocalText.init("Card 0 Body");
    var inner1 = layout.LocalText.init("Card 1 Body");
    var inner2 = layout.LocalText.init("Card 2 Body");
    var inner3 = layout.LocalText.init("Card 3 Body");

    const c0_child = LayoutNode.localWidget(inner0.localWidget());
    const c1_child = LayoutNode.localWidget(inner1.localWidget());
    const c2_child = LayoutNode.localWidget(inner2.localWidget());
    const c3_child = LayoutNode.localWidget(inner3.localWidget());

    const card0 = Card.init(&c0_child, .{ .title = "Zero" });
    const card1 = Card.init(&c1_child, .{ .title = "One" });
    const card2 = Card.init(&c2_child, .{ .title = "Two" });
    const card3 = Card.init(&c3_child, .{ .title = "Three" });

    const items = [_]LayoutNode{
        card0.node(),
        card1.node(),
        card2.node(),
        card3.node(),
    };

    // w=81, min_col_width=24, col_gap=1 => cols=3, avail=79 => widths 27, 26, 26 at x=0, 28, 55
    // row_height=6, row_gap=1 => row 0 at y=0..6, row 1 at y=7..13
    // Viewport h=9 clips row 1 to y=7..9 (h=2)
    const grid = Grid.init(&items, .{
        .min_col_width = 24,
        .col_gap = 1,
        .row_gap = 1,
        .row_height = 6,
    });
    const root = grid.node();

    const res = try layout.renderTreeWithPositions(&root, .{ .x = 0, .y = 0, .w = 81, .h = 9 }, alloc);
    defer alloc.free(res.commands);
    defer alloc.free(res.widget_positions);

    // Card 0 inner child: card border(1) + default pad.left(1) => x=2, y=1, w=27-4=23, h=6-2=4
    // Card 1 inner child: x=28+2=30, y=1, w=26-4=22, h=4
    // Card 2 inner child: x=55+2=57, y=1, w=26-4=22, h=4
    // Card 3 inner child: row 1 y=7, border(1) => y=8, clipped to viewport bottom y=9 => h=1
    var found0 = false;
    var found1 = false;
    var found2 = false;
    var found3 = false;
    for (res.widget_positions) |wp| {
        if (wp.widget_ptr == @as(*anyopaque, @ptrCast(&inner0))) {
            try std.testing.expectEqual(Rect{ .x = 2, .y = 1, .w = 23, .h = 4 }, wp.bounds);
            found0 = true;
        } else if (wp.widget_ptr == @as(*anyopaque, @ptrCast(&inner1))) {
            try std.testing.expectEqual(Rect{ .x = 30, .y = 1, .w = 22, .h = 4 }, wp.bounds);
            found1 = true;
        } else if (wp.widget_ptr == @as(*anyopaque, @ptrCast(&inner2))) {
            try std.testing.expectEqual(Rect{ .x = 57, .y = 1, .w = 22, .h = 4 }, wp.bounds);
            found2 = true;
        } else if (wp.widget_ptr == @as(*anyopaque, @ptrCast(&inner3))) {
            try std.testing.expectEqual(Rect{ .x = 2, .y = 8, .w = 23, .h = 1 }, wp.bounds);
            found3 = true;
        }
    }
    try std.testing.expect(found0 and found1 and found2 and found3);
}
