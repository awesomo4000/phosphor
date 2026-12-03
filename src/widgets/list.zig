const std = @import("std");
const Allocator = std.mem.Allocator;
const layout = @import("../layout.zig");
const render_commands = @import("../render_commands.zig");
const effect_mod = @import("../effect.zig");
const Key = @import("thermite").terminal.Key;

const LayoutNode = layout.LayoutNode;
const LocalWidgetVTable = layout.LocalWidgetVTable;
const LayoutSize = layout.Size;
const DrawCommand = render_commands.DrawCommand;
const Style = render_commands.Style;
const Effect = effect_mod.Effect;

/// Scrollable list / select widget with keyboard navigation and highlight styling.
pub const List = struct {
    items: []const []const u8,
    selected: usize = 0,
    hovered: ?usize = null,
    scroll_offset: usize = 0,
    /// Viewport height hint used for page_up / page_down / scroll clamping
    page_size: usize = 10,
    focused: bool = true,
    prefix_selected: []const u8 = "> ",
    prefix_normal: []const u8 = "  ",
    style: Style = .{},
    hover_style: Style = .{},
    highlight_style: Style = .{ .bold = true, .reverse = true },

    pub const Options = struct {
        selected: usize = 0,
        hovered: ?usize = null,
        page_size: usize = 10,
        focused: bool = true,
        prefix_selected: []const u8 = "> ",
        prefix_normal: []const u8 = "  ",
        style: Style = .{},
        hover_style: Style = .{},
        highlight_style: Style = .{ .bold = true, .reverse = true },
    };

    pub const Action = union(enum) {
        none,
        selection_changed: usize,
        selected: usize,
    };

    pub fn init(items: []const []const u8, opts: Options) List {
        const clamped = if (items.len == 0) 0 else @min(opts.selected, items.len - 1);
        return .{
            .items = items,
            .selected = clamped,
            .hovered = opts.hovered,
            .scroll_offset = 0,
            .page_size = @max(opts.page_size, 1),
            .focused = opts.focused,
            .prefix_selected = opts.prefix_selected,
            .prefix_normal = opts.prefix_normal,
            .style = opts.style,
            .hover_style = opts.hover_style,
            .highlight_style = opts.highlight_style,
        };
    }

    pub fn selectedItem(self: *const List) ?[]const u8 {
        if (self.items.len == 0 or self.selected >= self.items.len) return null;
        return self.items[self.selected];
    }

    /// Ensure `scroll_offset` keeps `selected` inside a viewport of `visible_rows`,
    /// and never scrolls past the end when all items fit in the viewport.
    pub fn ensureVisible(self: *List, visible_rows: usize) void {
        if (visible_rows == 0 or self.items.len == 0) {
            self.scroll_offset = 0;
            return;
        }
        const max_offset = self.items.len -| visible_rows;
        if (self.scroll_offset > max_offset) {
            self.scroll_offset = max_offset;
        }
        if (self.selected < self.scroll_offset) {
            self.scroll_offset = self.selected;
        } else if (self.selected >= self.scroll_offset + visible_rows) {
            self.scroll_offset = self.selected - visible_rows + 1;
        }
    }

    /// Update viewport height (call on init/resize so scrolling matches the real pane height).
    pub fn setViewportHeight(self: *List, rows: usize) void {
        self.page_size = @max(rows, 1);
        self.ensureVisible(self.page_size);
    }

    /// Pure key handler for list navigation and selection.
    pub fn handleKey(self: *List, key: Key) Action {
        if (!self.focused or self.items.len == 0) return .none;

        const prev = self.selected;
        switch (key) {
            .up => {
                if (self.selected > 0) self.selected -= 1;
            },
            .down => {
                if (self.selected + 1 < self.items.len) self.selected += 1;
            },
            .page_up => {
                self.selected -|= self.page_size;
            },
            .page_down => {
                self.selected = @min(self.selected + self.page_size, self.items.len - 1);
            },
            .home => {
                self.selected = 0;
            },
            .end => {
                self.selected = self.items.len - 1;
            },
            .enter => {
                return .{ .selected = self.selected };
            },
            else => return .none,
        }

        if (self.selected != prev) {
            self.hovered = null;
            self.ensureVisible(self.page_size);
            return .{ .selection_changed = self.selected };
        }
        return .none;
    }

    /// TEA helper returning `Effect(Msg)` on selection change or confirmation.
    pub fn handleKeyEffect(
        self: *List,
        comptime Msg: type,
        key: Key,
        callbacks: struct {
            on_change: ?*const fn (usize) Msg = null,
            on_select: ?*const fn (usize) Msg = null,
        },
    ) Effect(Msg) {
        return switch (self.handleKey(key)) {
            .none => .none,
            .selection_changed => |idx| if (callbacks.on_change) |f| .{ .dispatch = f(idx) } else .none,
            .selected => |idx| if (callbacks.on_select) |f| .{ .dispatch = f(idx) } else .none,
        };
    }

    pub fn localWidget(self: *const List) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
        };
    }

    pub fn node(self: *const List) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn nodeSized(self: *const List, sizing: layout.Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn measureWidth(self: *const List) u16 {
        const prefix_w = @max(self.prefix_selected.len, self.prefix_normal.len);
        var max_w: usize = 0;
        for (self.items) |item| {
            max_w = @max(max_w, prefix_w + item.len);
        }
        return @intCast(@min(max_w, 65535));
    }

    pub fn measureHeight(self: *const List) u16 {
        return @intCast(@min(self.items.len, 65535));
    }

    fn getPreferredWidth(ptr: *anyopaque) u16 {
        const self: *const List = @ptrCast(@alignCast(ptr));
        return self.measureWidth();
    }

    fn getPreferredHeight(ptr: *anyopaque, _: u16) u16 {
        const self: *const List = @ptrCast(@alignCast(ptr));
        return self.measureHeight();
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const self: *const List = @ptrCast(@alignCast(ptr));
        var commands: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer commands.deinit(allocator);

        if (size.w == 0 or size.h == 0 or self.items.len == 0) {
            return commands.toOwnedSlice(allocator);
        }

        const visible_rows: usize = size.h;
        var start: usize = self.scroll_offset;
        const max_start = self.items.len -| visible_rows;
        if (start > max_start) {
            start = max_start;
        }
        if (self.selected < start) {
            start = self.selected;
        } else if (self.selected >= start + visible_rows) {
            start = self.selected - visible_rows + 1;
        }

        const end = @min(start + visible_rows, self.items.len);
        for (start..end, 0..) |idx, row| {
            const is_selected = idx == self.selected;
            const is_hovered = if (self.hovered) |h| h == idx else false;
            const prefix = if (is_selected) self.prefix_selected else self.prefix_normal;
            const st = if (is_selected)
                self.highlight_style
            else if (is_hovered)
                self.hover_style
            else
                self.style;
            const has_style = !st.isEmpty();

            try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = @intCast(row) } });
            if (has_style) {
                try commands.append(allocator, .{ .set_style = st });
            }

            const line = try std.fmt.allocPrint(allocator, "{s}{s}", .{ prefix, self.items[idx] });
            // Clip safely on UTF-8 codepoint boundary to size.w columns
            var bytes: usize = 0;
            var cols: usize = 0;
            while (bytes < line.len and cols < size.w) {
                const cp_len = std.unicode.utf8ByteSequenceLength(line[bytes]) catch 1;
                if (bytes + cp_len > line.len) break;
                bytes += cp_len;
                cols += 1;
            }
            if (st.bg != null and cols < size.w) {
                const pad = size.w - cols;
                var padded = try allocator.alloc(u8, bytes + pad);
                @memcpy(padded[0..bytes], line[0..bytes]);
                @memset(padded[bytes..], ' ');
                try commands.append(allocator, .{ .draw_text = .{ .text = padded } });
            } else {
                try commands.append(allocator, .{ .draw_text = .{ .text = line[0..bytes] } });
            }

            if (has_style) {
                try commands.append(allocator, .reset_attributes);
            }
        }

        return commands.toOwnedSlice(allocator);
    }
};

/// Alias for List
pub const Select = List;

// ─────────────────────────────────────────────────────────────
// Tests
// ─────────────────────────────────────────────────────────────

test "List navigation, scrolling, and selection" {
    const items = [_][]const u8{ "Alpha", "Beta", "Gamma", "Delta", "Epsilon" };
    var list = List.init(&items, .{ .page_size = 2 });

    try std.testing.expectEqual(@as(usize, 0), list.selected);
    try std.testing.expectEqualStrings("Alpha", list.selectedItem().?);
    try std.testing.expectEqual(@as(u16, 9), list.measureWidth()); // "> Epsilon"
    try std.testing.expectEqual(@as(u16, 5), list.measureHeight());

    // Down twice -> scroll_offset advances for page_size=2
    try std.testing.expectEqual(List.Action{ .selection_changed = 1 }, list.handleKey(.down));
    try std.testing.expectEqual(List.Action{ .selection_changed = 2 }, list.handleKey(.down));
    try std.testing.expectEqual(@as(usize, 1), list.scroll_offset);

    // End / Home / PageDown / PageUp
    try std.testing.expectEqual(List.Action{ .selection_changed = 4 }, list.handleKey(.end));
    try std.testing.expectEqual(@as(usize, 3), list.scroll_offset);

    try std.testing.expectEqual(List.Action{ .selection_changed = 2 }, list.handleKey(.page_up));
    try std.testing.expectEqual(List.Action{ .selection_changed = 0 }, list.handleKey(.home));
    try std.testing.expectEqual(@as(usize, 0), list.scroll_offset);

    try std.testing.expectEqual(List.Action{ .selection_changed = 2 }, list.handleKey(.page_down));
    try std.testing.expectEqual(List.Action{ .selected = 2 }, list.handleKey(.enter));
}

test "List renders visible window and highlights selected row" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const items = [_][]const u8{ "One", "Two", "Three", "Four" };
    var list = List.init(&items, .{ .selected = 2, .page_size = 2 });
    list.ensureVisible(2);

    const cmds = try list.localWidget().view(.{ .w = 20, .h = 2 }, alloc);

    var saw_two = false;
    var saw_three_selected = false;
    var saw_highlight = false;

    for (cmds) |cmd| {
        switch (cmd) {
            .set_style => |s| {
                if (s.bold and s.reverse) saw_highlight = true;
            },
            .draw_text => |t| {
                if (std.mem.eql(u8, t.text, "  Two")) saw_two = true;
                if (std.mem.eql(u8, t.text, "> Three")) saw_three_selected = true;
            },
            else => {},
        }
    }

    try std.testing.expect(saw_two);
    try std.testing.expect(saw_three_selected);
    try std.testing.expect(saw_highlight);
}

test "List clamps scroll_offset on viewport resize and clears hover on arrow keys" {
    const items = [_][]const u8{ "A", "B", "C", "D", "E", "F", "G", "H" };
    var list = List.init(&items, .{ .page_size = 3 });

    // Move to end in short viewport (3 rows -> scroll_offset = 5)
    _ = list.handleKey(.end);
    try std.testing.expectEqual(@as(usize, 7), list.selected);
    try std.testing.expectEqual(@as(usize, 5), list.scroll_offset);

    // Growing viewport to fit all 8 items must reset scroll_offset to 0
    list.setViewportHeight(20);
    try std.testing.expectEqual(@as(usize, 0), list.scroll_offset);

    // Setting hover then pressing Up clears hover
    list.hovered = 3;
    _ = list.handleKey(.up);
    try std.testing.expectEqual(@as(?usize, null), list.hovered);
    try std.testing.expectEqual(@as(usize, 6), list.selected);
}

test "List.nodeSized applies custom sizing" {
    const items = [_][]const u8{ "A", "B" };
    const list = List.init(&items, .{});
    const custom: layout.Sizing = .{ .w = .{ .fixed = 24 }, .h = .{ .fixed = 6 } };
    const n = list.nodeSized(custom);
    try std.testing.expectEqual(custom, n.sizing);
    try std.testing.expect(n.content == .local_widget);
}
