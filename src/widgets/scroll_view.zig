const std = @import("std");
const Allocator = std.mem.Allocator;
const layout = @import("../layout.zig");
const render_commands = @import("../render_commands.zig");
const effect_mod = @import("../effect.zig");
const scrollbar_mod = @import("scrollbar.zig");
const Key = @import("thermite").terminal.Key;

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
const Color = render_commands.Color;
const Effect = effect_mod.Effect;
const Scrollbar = scrollbar_mod.Scrollbar;

/// Generic scrollable viewport container wrapping any `*const LayoutNode` child.
/// Renders the child into a virtual height (`@max(content_height, size.h)`), shifts
/// and clips `DrawCommand`s strictly to `[0..size.h)`, draws an optional `Scrollbar`
/// on the rightmost column when content overflows, and bubbles visible child
/// `widget_positions` (translated and clipped to the viewport) into the root `HitMap`.
pub const ScrollView = struct {
    child: *const LayoutNode,
    offset_y: usize = 0,
    content_height: usize = 0,
    viewport_height: usize = 0,
    show_scrollbar: bool = true,
    scrollbar_style: Style = .{ .dim = true },
    scrollbar_thumb_style: Style = .{},
    focused: bool = true,

    pub const Options = struct {
        offset_y: usize = 0,
        content_height: usize = 0,
        viewport_height: usize = 0,
        show_scrollbar: bool = true,
        scrollbar_style: Style = .{ .dim = true },
        scrollbar_thumb_style: Style = .{},
        focused: bool = true,
    };

    pub const Action = union(enum) {
        none,
        scrolled: usize,
    };

    pub fn init(child: *const LayoutNode, opts: Options) ScrollView {
        var sv = ScrollView{
            .child = child,
            .offset_y = opts.offset_y,
            .content_height = opts.content_height,
            .viewport_height = opts.viewport_height,
            .show_scrollbar = opts.show_scrollbar,
            .scrollbar_style = opts.scrollbar_style,
            .scrollbar_thumb_style = opts.scrollbar_thumb_style,
            .focused = opts.focused,
        };
        sv.clampOffset();
        return sv;
    }

    pub fn maxOffset(self: *const ScrollView) usize {
        return self.content_height -| self.viewport_height;
    }

    pub fn clampOffset(self: *ScrollView) void {
        self.offset_y = @min(self.offset_y, self.maxOffset());
    }

    pub fn setContentHeight(self: *ScrollView, height: usize) void {
        self.content_height = height;
        self.clampOffset();
    }

    pub fn setViewportHeight(self: *ScrollView, height: usize) void {
        self.viewport_height = height;
        self.clampOffset();
    }

    pub fn scrollTo(self: *ScrollView, y: usize) Action {
        const prev = self.offset_y;
        self.offset_y = @min(y, self.maxOffset());
        if (self.offset_y != prev) {
            return .{ .scrolled = self.offset_y };
        }
        return .none;
    }

    /// Relative scroll (positive scrolls down, negative scrolls up) — ideal for mouse wheel.
    pub fn scrollBy(self: *ScrollView, delta: i32) Action {
        if (delta == 0) return .none;
        const prev = self.offset_y;
        if (delta > 0) {
            const step: usize = @intCast(delta);
            self.offset_y = @min(self.offset_y +| step, self.maxOffset());
        } else {
            const step: usize = @intCast(-@as(i64, delta));
            self.offset_y = @min(self.offset_y -| step, self.maxOffset());
        }
        if (self.offset_y != prev) {
            return .{ .scrolled = self.offset_y };
        }
        return .none;
    }

    /// Pure key handler for vertical scrolling (`up`, `down`, `page_up`, `page_down`, `home`, `end`).
    pub fn handleKey(self: *ScrollView, key: Key) Action {
        if (!self.focused) return .none;
        const page: usize = @max(self.viewport_height, 1);
        return switch (key) {
            .up => self.scrollBy(-1),
            .down => self.scrollBy(1),
            .page_up => self.scrollTo(self.offset_y -| page),
            .page_down => self.scrollTo(self.offset_y +| page),
            .home => self.scrollTo(0),
            .end => self.scrollTo(self.maxOffset()),
            else => .none,
        };
    }

    /// TEA helper returning `Effect(Msg)` when scroll offset changes.
    pub fn handleKeyEffect(
        self: *ScrollView,
        comptime Msg: type,
        key: Key,
        on_scroll: ?*const fn (usize) Msg,
    ) Effect(Msg) {
        return switch (self.handleKey(key)) {
            .none => .none,
            .scrolled => |y| if (on_scroll) |f| .{ .dispatch = f(y) } else .none,
        };
    }

    pub fn localWidget(self: *const ScrollView) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = null,
            .getPreferredHeightFn = null,
            .viewFn = render,
            .renderWithPositionsFn = renderWithPositions,
        };
    }

    pub fn node(self: *const ScrollView) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn nodeSized(self: *const ScrollView, sizing: Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    const StyleState = union(enum) {
        none,
        style: Style,
        color: struct { fg: ?Color, bg: ?Color },
    };

    fn syncStyle(
        commands: *std.ArrayListUnmanaged(DrawCommand),
        allocator: Allocator,
        desired: StyleState,
        emitted: *StyleState,
    ) !void {
        if (std.meta.eql(desired, emitted.*)) return;
        switch (desired) {
            .none => try commands.append(allocator, .reset_attributes),
            .style => |st| {
                if (st.isEmpty()) {
                    try commands.append(allocator, .reset_attributes);
                } else {
                    try commands.append(allocator, .{ .set_style = st });
                }
            },
            .color => |c| try commands.append(allocator, .{ .set_color = .{ .fg = c.fg, .bg = c.bg } }),
        }
        emitted.* = desired;
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const res = try renderWithPositions(ptr, size, allocator);
        allocator.free(res.widget_positions);
        return res.commands;
    }

    fn renderWithPositions(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) !RenderResult {
        const self: *const ScrollView = @ptrCast(@alignCast(ptr));
        var commands: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer commands.deinit(allocator);
        var positions: std.ArrayListUnmanaged(WidgetPosition) = .empty;
        errdefer positions.deinit(allocator);

        if (size.w == 0 or size.h == 0) {
            return .{
                .commands = try commands.toOwnedSlice(allocator),
                .widget_positions = try positions.toOwnedSlice(allocator),
            };
        }

        const view_h: usize = size.h;
        const virtual_h_usize: usize = @min(@max(self.content_height, view_h), std.math.maxInt(u16));
        const virtual_h: u16 = @intCast(virtual_h_usize);

        const needs_scrollbar = self.show_scrollbar and self.content_height > view_h and size.w >= 2;
        const content_w: u16 = if (needs_scrollbar) size.w - 1 else size.w;

        const max_off: usize = virtual_h_usize -| view_h;
        const eff_offset: usize = @min(self.offset_y, max_off);
        const view_end: usize = eff_offset + view_h;

        // Render child into virtual canvas of height `@max(content_height, size.h)`
        const sub = try layout.renderTreeWithPositions(
            self.child,
            .{ .x = 0, .y = 0, .w = content_w, .h = virtual_h },
            allocator,
        );
        defer allocator.free(sub.commands);
        defer allocator.free(sub.widget_positions);

        // Shift and strictly clip child DrawCommands to [0..size.h)
        var cursor_visible = false;
        var desired_style: StyleState = .none;
        var emitted_style: StyleState = .none;

        for (sub.commands) |cmd| {
            switch (cmd) {
                .set_style => |st| {
                    desired_style = if (st.isEmpty()) .none else .{ .style = st };
                },
                .set_color => |c| {
                    desired_style = .{ .color = .{ .fg = c.fg, .bg = c.bg } };
                },
                .reset_attributes => {
                    desired_style = .none;
                },
                .move_cursor => |pos| {
                    if (pos.y >= eff_offset and pos.y < view_end and pos.x < content_w) {
                        cursor_visible = true;
                        try commands.append(allocator, .{
                            .move_cursor = .{
                                .x = pos.x,
                                .y = @intCast(pos.y - eff_offset),
                            },
                        });
                    } else {
                        cursor_visible = false;
                    }
                },
                .draw_text => |t| {
                    if (cursor_visible) {
                        try syncStyle(&commands, allocator, desired_style, &emitted_style);
                        try commands.append(allocator, .{ .draw_text = t });
                    }
                },
                .clear_line => {
                    if (cursor_visible) {
                        try syncStyle(&commands, allocator, desired_style, &emitted_style);
                        try commands.append(allocator, .clear_line);
                    }
                },
                .show_cursor => |sc| {
                    if (cursor_visible) {
                        try commands.append(allocator, .{ .show_cursor = sc });
                    }
                },
                .tint_rect, .set_preserve_bg => {},
                .draw_line => |line| {
                    switch (line.direction) {
                        .horizontal => {
                            if (line.y >= eff_offset and line.y < view_end and line.x < content_w) {
                                try syncStyle(&commands, allocator, desired_style, &emitted_style);
                                try commands.append(allocator, .{
                                    .draw_line = .{
                                        .x = line.x,
                                        .y = @intCast(line.y - eff_offset),
                                        .length = @min(line.length, content_w - line.x),
                                        .direction = .horizontal,
                                        .style = line.style,
                                    },
                                });
                            }
                        },
                        .vertical => {
                            const y0 = @max(@as(usize, line.y), eff_offset);
                            const y1 = @min(@as(usize, line.y) + @as(usize, line.length), view_end);
                            if (y1 > y0 and line.x < content_w) {
                                try syncStyle(&commands, allocator, desired_style, &emitted_style);
                                try commands.append(allocator, .{
                                    .draw_line = .{
                                        .x = line.x,
                                        .y = @intCast(y0 - eff_offset),
                                        .length = @intCast(y1 - y0),
                                        .direction = .vertical,
                                        .style = line.style,
                                    },
                                });
                            }
                        },
                    }
                },
                .draw_box => |b| {
                    const y0 = @max(@as(usize, b.y), eff_offset);
                    const y1 = @min(@as(usize, b.y) + @as(usize, b.height), view_end);
                    if (y1 > y0 and b.x < content_w) {
                        try syncStyle(&commands, allocator, desired_style, &emitted_style);
                        try commands.append(allocator, .{
                            .draw_box = .{
                                .x = b.x,
                                .y = @intCast(y0 - eff_offset),
                                .width = @min(b.width, content_w - b.x),
                                .height = @intCast(y1 - y0),
                                .style = b.style,
                            },
                        });
                    }
                },
                .clear_screen, .flush => {},
            }
        }

        if (emitted_style != .none) {
            try commands.append(allocator, .reset_attributes);
        }

        // Bubble visible child widget_positions translated by -eff_offset and clipped to viewport
        for (sub.widget_positions) |wp| {
            const y0 = @max(@as(usize, wp.bounds.y), eff_offset);
            const y1 = @min(@as(usize, wp.bounds.y) + @as(usize, wp.bounds.h), view_end);
            if (y1 > y0 and wp.bounds.x < content_w) {
                const clamped_w = @min(wp.bounds.w, content_w - wp.bounds.x);
                if (clamped_w > 0) {
                    try positions.append(allocator, .{
                        .widget_ptr = wp.widget_ptr,
                        .bounds = .{
                            .x = wp.bounds.x,
                            .y = @intCast(y0 - eff_offset),
                            .w = clamped_w,
                            .h = @intCast(y1 - y0),
                        },
                    });
                }
            }
        }

        // Draw optional Scrollbar on the rightmost column when content overflows
        if (needs_scrollbar) {
            const sb = Scrollbar.init(.{
                .orientation = .vertical,
                .total = @max(self.content_height, virtual_h_usize),
                .visible = view_h,
                .offset = eff_offset,
                .track_style = self.scrollbar_style,
                .thumb_style = self.scrollbar_thumb_style,
            });
            const sb_cmds = try sb.localWidget().view(.{ .w = 1, .h = size.h }, allocator);
            defer allocator.free(sb_cmds);

            const sb_x: u16 = size.w - 1;
            for (sb_cmds) |cmd| {
                var shifted = cmd;
                switch (shifted) {
                    .move_cursor => |*p| p.x += sb_x,
                    .draw_box => |*b| b.x += sb_x,
                    .draw_line => |*l| l.x += sb_x,
                    else => {},
                }
                try commands.append(allocator, shifted);
            }
        }

        return .{
            .commands = try commands.toOwnedSlice(allocator),
            .widget_positions = try positions.toOwnedSlice(allocator),
        };
    }
};

/// Alias for ScrollView
pub const Viewport = ScrollView;

// ─────────────────────────────────────────────────────────────
// Tests
// ─────────────────────────────────────────────────────────────

test "ScrollView keyboard and mouse wheel scrolling clamps cleanly" {
    const child = LayoutNode.text("Hello");
    var sv = ScrollView.init(&child, .{
        .content_height = 20,
        .viewport_height = 5,
    });

    try std.testing.expectEqual(@as(usize, 0), sv.offset_y);
    try std.testing.expectEqual(@as(usize, 15), sv.maxOffset());

    // Scrolling up at top is a no-op
    try std.testing.expectEqual(ScrollView.Action.none, sv.handleKey(.up));
    try std.testing.expectEqual(ScrollView.Action.none, sv.scrollBy(-3));

    // Down / page_down / end / home / page_up
    try std.testing.expectEqual(ScrollView.Action{ .scrolled = 1 }, sv.handleKey(.down));
    try std.testing.expectEqual(ScrollView.Action{ .scrolled = 6 }, sv.handleKey(.page_down));
    try std.testing.expectEqual(ScrollView.Action{ .scrolled = 15 }, sv.handleKey(.end));
    try std.testing.expectEqual(ScrollView.Action.none, sv.handleKey(.down));
    try std.testing.expectEqual(ScrollView.Action{ .scrolled = 10 }, sv.handleKey(.page_up));
    try std.testing.expectEqual(ScrollView.Action{ .scrolled = 0 }, sv.handleKey(.home));

    // Wheel delta
    try std.testing.expectEqual(ScrollView.Action{ .scrolled = 4 }, sv.scrollBy(4));
    try std.testing.expectEqual(ScrollView.Action{ .scrolled = 1 }, sv.scrollBy(-3));
    try std.testing.expectEqual(ScrollView.Action{ .scrolled = 15 }, sv.scrollBy(500));
    try std.testing.expectEqual(ScrollView.Action{ .scrolled = 0 }, sv.scrollBy(std.math.minInt(i32)));

    // Resizing viewport larger than content resets offset to 0
    _ = sv.scrollTo(12);
    sv.setViewportHeight(30);
    try std.testing.expectEqual(@as(usize, 0), sv.offset_y);
}

test "ScrollView clips DrawCommands to viewport, draws scrollbar, and bubbles clipped HitMap positions" {
    const alloc = std.testing.allocator;

    var row0 = layout.LocalText.init("Row0");
    var row1 = layout.LocalText.init("Row1");
    var row2 = layout.LocalText.init("Row2");
    var row3 = layout.LocalText.init("Row3");
    var row4 = layout.LocalText.init("Row4");
    var row5 = layout.LocalText.init("Row5");

    const rows = [_]LayoutNode{
        .{ .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .fixed = 1 } }, .content = .{ .local_widget = row0.localWidget() } },
        .{ .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .fixed = 1 } }, .content = .{ .local_widget = row1.localWidget() } },
        .{ .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .fixed = 1 } }, .content = .{ .local_widget = row2.localWidget() } },
        .{ .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .fixed = 1 } }, .content = .{ .local_widget = row3.localWidget() } },
        .{ .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .fixed = 1 } }, .content = .{ .local_widget = row4.localWidget() } },
        .{ .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .fixed = 1 } }, .content = .{ .local_widget = row5.localWidget() } },
    };
    const child = LayoutNode.vbox(&rows);

    const sv = ScrollView.init(&child, .{
        .content_height = 6,
        .viewport_height = 3,
        .offset_y = 2, // Should show Row2 (y=0), Row3 (y=1), Row4 (y=2)
        .show_scrollbar = true,
        .scrollbar_style = .{ .fg = StyleColor.fromRgb(90, 90, 90) },
    });

    const root = sv.node();
    const res = try layout.renderTreeWithPositions(&root, .{ .x = 4, .y = 2, .w = 12, .h = 3 }, alloc);
    defer alloc.free(res.commands);
    defer alloc.free(res.widget_positions);

    // Verify only Row2, Row3, Row4 text appear and all cursor y coords are within [2..5)
    var saw_row0 = false;
    var saw_row1 = false;
    var saw_row2 = false;
    var saw_row3 = false;
    var saw_row4 = false;
    var saw_row5 = false;
    var saw_scrollbar = false;

    for (res.commands) |cmd| {
        switch (cmd) {
            .move_cursor => |p| {
                try std.testing.expect(p.y >= 2 and p.y < 5);
                if (p.x == 15) saw_scrollbar = true; // x = 4 + (12 - 1) = 15
            },
            .draw_text => |t| {
                if (std.mem.eql(u8, t.text, "Row0")) saw_row0 = true;
                if (std.mem.eql(u8, t.text, "Row1")) saw_row1 = true;
                if (std.mem.eql(u8, t.text, "Row2")) saw_row2 = true;
                if (std.mem.eql(u8, t.text, "Row3")) saw_row3 = true;
                if (std.mem.eql(u8, t.text, "Row4")) saw_row4 = true;
                if (std.mem.eql(u8, t.text, "Row5")) saw_row5 = true;
            },
            else => {},
        }
    }

    try std.testing.expect(!saw_row0);
    try std.testing.expect(!saw_row1);
    try std.testing.expect(saw_row2);
    try std.testing.expect(saw_row3);
    try std.testing.expect(saw_row4);
    try std.testing.expect(!saw_row5);
    try std.testing.expect(saw_scrollbar);

    // Verify HitMap widget_positions: only row2, row3, row4 bubbled at y=2, 3, 4 with width=11 (12 - 1 scrollbar)
    var found_r0 = false;
    var found_r2 = false;
    var found_r3 = false;
    var found_r4 = false;
    var found_r5 = false;

    for (res.widget_positions) |wp| {
        if (wp.widget_ptr == @as(*anyopaque, @ptrCast(&row0))) found_r0 = true;
        if (wp.widget_ptr == @as(*anyopaque, @ptrCast(&row5))) found_r5 = true;
        if (wp.widget_ptr == @as(*anyopaque, @ptrCast(&row2))) {
            try std.testing.expectEqual(@as(u16, 4), wp.bounds.x);
            try std.testing.expectEqual(@as(u16, 2), wp.bounds.y);
            try std.testing.expectEqual(@as(u16, 11), wp.bounds.w);
            try std.testing.expectEqual(@as(u16, 1), wp.bounds.h);
            found_r2 = true;
        }
        if (wp.widget_ptr == @as(*anyopaque, @ptrCast(&row3))) {
            try std.testing.expectEqual(@as(u16, 3), wp.bounds.y);
            found_r3 = true;
        }
        if (wp.widget_ptr == @as(*anyopaque, @ptrCast(&row4))) {
            try std.testing.expectEqual(@as(u16, 4), wp.bounds.y);
            found_r4 = true;
        }
    }

    try std.testing.expect(!found_r0);
    try std.testing.expect(found_r2);
    try std.testing.expect(found_r3);
    try std.testing.expect(found_r4);
    try std.testing.expect(!found_r5);
}

test "ScrollView handles degenerate sizes 0x0..3x3 cleanly without leaks" {
    const alloc = std.testing.allocator;
    const child = LayoutNode.text("Degenerate test content");
    const sv = ScrollView.init(&child, .{
        .content_height = 10,
        .viewport_height = 2,
        .offset_y = 3,
    });

    const sizes = [_]LayoutSize{
        .{ .w = 0, .h = 0 },
        .{ .w = 1, .h = 0 },
        .{ .w = 0, .h = 1 },
        .{ .w = 1, .h = 1 },
        .{ .w = 2, .h = 2 },
        .{ .w = 3, .h = 3 },
    };

    for (sizes) |sz| {
        const res = try sv.localWidget().renderWithPositionsFn.?(sv.localWidget().ptr, sz, alloc);
        defer alloc.free(res.commands);
        defer alloc.free(res.widget_positions);
        if (sz.w == 0 or sz.h == 0) {
            try std.testing.expectEqual(@as(usize, 0), res.commands.len);
            try std.testing.expectEqual(@as(usize, 0), res.widget_positions.len);
        }
    }
}

test "ScrollView clips partially visible tall child bounds and respects show_scrollbar=false" {
    const alloc = std.testing.allocator;

    var top_item = layout.LocalText.init("Top");
    var tall_item = layout.LocalText.init("Tall");
    var bot_item = layout.LocalText.init("Bot");

    // Layout: top_item [0..1), tall_item [1..5), bot_item [5..6)
    const rows = [_]LayoutNode{
        .{ .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .fixed = 1 } }, .content = .{ .local_widget = top_item.localWidget() } },
        .{ .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .fixed = 4 } }, .content = .{ .local_widget = tall_item.localWidget() } },
        .{ .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .fixed = 1 } }, .content = .{ .local_widget = bot_item.localWidget() } },
    };
    const child = LayoutNode.vbox(&rows);

    // Viewport [2..5): top_item out, tall_item clipped to [2..5) -> local y=0, h=3; bot_item out
    const vp = Viewport.init(&child, .{
        .content_height = 6,
        .viewport_height = 3,
        .offset_y = 2,
        .show_scrollbar = false,
    });

    const res = try vp.localWidget().renderWithPositionsFn.?(vp.localWidget().ptr, .{ .w = 15, .h = 3 }, alloc);
    defer alloc.free(res.commands);
    defer alloc.free(res.widget_positions);

    try std.testing.expectEqual(@as(usize, 1), res.widget_positions.len);
    const wp = res.widget_positions[0];
    try std.testing.expectEqual(@as(*anyopaque, @ptrCast(&tall_item)), wp.widget_ptr);
    try std.testing.expectEqual(@as(u16, 0), wp.bounds.x);
    try std.testing.expectEqual(@as(u16, 0), wp.bounds.y);
    // show_scrollbar=false gives full width 15 to child
    try std.testing.expectEqual(@as(u16, 15), wp.bounds.w);
    try std.testing.expectEqual(@as(u16, 3), wp.bounds.h);
}

