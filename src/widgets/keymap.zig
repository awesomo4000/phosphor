const std = @import("std");
const Allocator = std.mem.Allocator;
const layout = @import("../layout.zig");
const render_commands = @import("../render_commands.zig");

const LayoutNode = layout.LayoutNode;
const LocalWidgetVTable = layout.LocalWidgetVTable;
const LayoutSize = layout.Size;
const Sizing = layout.Sizing;
const DrawCommand = render_commands.DrawCommand;
const Style = render_commands.Style;

/// Single keybinding entry for keymaps and footer help bars.
pub const KeyBinding = struct {
    key: []const u8,
    desc: []const u8,
    group: []const u8 = "",
};

/// Collection of keybindings with lookup and footer helpers.
pub const KeyMap = struct {
    bindings: []const KeyBinding,

    pub fn init(bindings: []const KeyBinding) KeyMap {
        return .{ .bindings = bindings };
    }

    pub fn len(self: KeyMap) usize {
        return self.bindings.len;
    }

    /// Find the first binding matching `key` (exact match).
    pub fn find(self: KeyMap, key: []const u8) ?KeyBinding {
        for (self.bindings) |b| {
            if (std.mem.eql(u8, b.key, key)) return b;
        }
        return null;
    }

    /// Count distinct groups in order of first appearance.
    pub fn groupCount(self: KeyMap) usize {
        var count: usize = 0;
        for (self.bindings, 0..) |b, i| {
            if (!isGroupSeenBefore(self.bindings, i, b.group)) {
                count += 1;
            }
        }
        return count;
    }

    /// Create a `Footer` widget backed by this keymap.
    pub fn footer(self: KeyMap, opts: Footer.Options) Footer {
        return Footer.init(self.bindings, opts);
    }
};

fn isGroupSeenBefore(bindings: []const KeyBinding, idx: usize, group: []const u8) bool {
    for (bindings[0..idx]) |prev| {
        if (std.mem.eql(u8, prev.group, group)) return true;
    }
    return false;
}

fn countCodepoints(str: []const u8) usize {
    var count: usize = 0;
    var i: usize = 0;
    while (i < str.len) {
        const cp_len = std.unicode.utf8ByteSequenceLength(str[i]) catch 1;
        i += @min(cp_len, str.len - i);
        count += 1;
    }
    return count;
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

/// Minimalist keybinding help bar supporting a compact 1-row footer and an
/// expanded multi-row grouped cheatsheet.
pub const Footer = struct {
    bindings: []const KeyBinding,
    expanded: bool = false,
    separator: []const u8 = "  ·  ",
    key_style: Style = .{ .bold = true },
    desc_style: Style = .{ .dim = true },
    sep_style: Style = .{ .dim = true },
    group_style: Style = .{ .bold = true },

    pub const Options = struct {
        expanded: bool = false,
        separator: []const u8 = "  ·  ",
        key_style: Style = .{ .bold = true },
        desc_style: Style = .{ .dim = true },
        sep_style: Style = .{ .dim = true },
        group_style: Style = .{ .bold = true },
    };

    pub fn init(bindings: []const KeyBinding, opts: Options) Footer {
        return .{
            .bindings = bindings,
            .expanded = opts.expanded,
            .separator = opts.separator,
            .key_style = opts.key_style,
            .desc_style = opts.desc_style,
            .sep_style = opts.sep_style,
            .group_style = opts.group_style,
        };
    }

    pub fn initFromKeyMap(km: KeyMap, opts: Options) Footer {
        return init(km.bindings, opts);
    }

    pub fn toggle(self: *Footer) void {
        self.expanded = !self.expanded;
    }

    pub fn localWidget(self: *const Footer) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
        };
    }

    pub fn node(self: *const Footer) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .fit = .{} } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn nodeSized(self: *const Footer, sizing: Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn measureWidth(self: *const Footer) u16 {
        if (self.bindings.len == 0) return 0;
        if (!self.expanded) {
            const sep_cols = countCodepoints(self.separator);
            var total: usize = 0;
            for (self.bindings, 0..) |b, i| {
                if (i > 0) total += sep_cols;
                total += countCodepoints(b.key);
                if (b.desc.len > 0) {
                    total += 1 + countCodepoints(b.desc);
                }
            }
            return @intCast(@min(total, 65535));
        }

        // Expanded mode: widest group header or indented binding row
        var max_w: usize = 0;
        for (self.bindings, 0..) |b, i| {
            if (!isGroupSeenBefore(self.bindings, i, b.group)) {
                const indent: usize = if (b.group.len > 0) 2 else 0;
                if (b.group.len > 0) {
                    max_w = @max(max_w, countCodepoints(b.group));
                }
                var max_key: usize = 0;
                for (self.bindings) |item| {
                    if (std.mem.eql(u8, item.group, b.group)) {
                        max_key = @max(max_key, countCodepoints(item.key));
                    }
                }
                for (self.bindings) |item| {
                    if (std.mem.eql(u8, item.group, b.group)) {
                        const row_w = indent + max_key + (if (item.desc.len > 0) 2 + countCodepoints(item.desc) else 0);
                        max_w = @max(max_w, row_w);
                    }
                }
            }
        }
        return @intCast(@min(max_w, 65535));
    }

    /// Exact row count for the given width.
    pub fn measureHeight(self: *const Footer, width: u16) u16 {
        if (width == 0 or self.bindings.len == 0) return 0;
        if (!self.expanded) return 1;

        var rows: usize = 0;
        var groups_emitted: usize = 0;
        for (self.bindings, 0..) |b, i| {
            if (isGroupSeenBefore(self.bindings, i, b.group)) continue;
            if (groups_emitted > 0) {
                rows += 1; // blank separator row between groups
            }
            if (b.group.len > 0) {
                rows += 1; // group header row
            }
            for (self.bindings) |item| {
                if (std.mem.eql(u8, item.group, b.group)) {
                    rows += 1;
                }
            }
            groups_emitted += 1;
        }
        return @intCast(@min(rows, 65535));
    }

    fn getPreferredWidth(ptr: *anyopaque) u16 {
        const self: *const Footer = @ptrCast(@alignCast(ptr));
        return self.measureWidth();
    }

    fn getPreferredHeight(ptr: *anyopaque, width: u16) u16 {
        const self: *const Footer = @ptrCast(@alignCast(ptr));
        return self.measureHeight(width);
    }

    fn emitStyledText(
        commands: *std.ArrayListUnmanaged(DrawCommand),
        allocator: Allocator,
        text: []const u8,
        style: Style,
    ) !void {
        if (text.len == 0) return;
        const has_style = !style.isEmpty();
        if (has_style) {
            try commands.append(allocator, .{ .set_style = style });
        }
        try commands.append(allocator, .{ .draw_text = .{ .text = text } });
        if (has_style) {
            try commands.append(allocator, .reset_attributes);
        }
    }

    fn renderShort(
        self: *const Footer,
        commands: *std.ArrayListUnmanaged(DrawCommand),
        size: LayoutSize,
        allocator: Allocator,
    ) !void {
        const max_w: usize = size.w;
        const sep_cols = countCodepoints(self.separator);
        var used: usize = 0;

        try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = 0 } });

        for (self.bindings, 0..) |b, i| {
            const key_cols = countCodepoints(b.key);
            const desc_cols = countCodepoints(b.desc);
            const item_cols = key_cols + (if (desc_cols > 0) 1 + desc_cols else 0);
            const needed = (if (i > 0) sep_cols else 0) + item_cols;

            if (used + needed <= max_w) {
                if (i > 0 and self.separator.len > 0) {
                    try emitStyledText(commands, allocator, self.separator, self.sep_style);
                    used += sep_cols;
                }
                try emitStyledText(commands, allocator, b.key, self.key_style);
                used += key_cols;
                if (b.desc.len > 0) {
                    try commands.append(allocator, .{ .draw_text = .{ .text = " " } });
                    used += 1;
                    try emitStyledText(commands, allocator, b.desc, self.desc_style);
                    used += desc_cols;
                }
            } else {
                // If even the first binding exceeds width, clip it gracefully rather than showing nothing.
                if (i == 0 and max_w > 0) {
                    const key_fit = sliceToCols(b.key, max_w);
                    try emitStyledText(commands, allocator, key_fit.slice, self.key_style);
                    used += key_fit.cols;
                    if (b.desc.len > 0 and used + 1 < max_w) {
                        try commands.append(allocator, .{ .draw_text = .{ .text = " " } });
                        used += 1;
                        const desc_fit = sliceToCols(b.desc, max_w - used);
                        try emitStyledText(commands, allocator, desc_fit.slice, self.desc_style);
                    }
                }
                break;
            }
        }
    }

    fn renderExpanded(
        self: *const Footer,
        commands: *std.ArrayListUnmanaged(DrawCommand),
        size: LayoutSize,
        allocator: Allocator,
    ) !void {
        const max_w: usize = size.w;
        var row: u16 = 0;
        var groups_emitted: usize = 0;

        for (self.bindings, 0..) |b, i| {
            if (row >= size.h) break;
            if (isGroupSeenBefore(self.bindings, i, b.group)) continue;

            if (groups_emitted > 0) {
                row += 1; // blank separator row
                if (row >= size.h) break;
            }

            const indent: usize = if (b.group.len > 0) 2 else 0;
            if (b.group.len > 0) {
                try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = row } });
                const hdr = sliceToCols(b.group, max_w);
                try emitStyledText(commands, allocator, hdr.slice, self.group_style);
                row += 1;
                if (row >= size.h) break;
            }

            // Determine max key width within this group for clean column alignment
            var max_key_cols: usize = 0;
            for (self.bindings) |item| {
                if (std.mem.eql(u8, item.group, b.group)) {
                    max_key_cols = @max(max_key_cols, countCodepoints(item.key));
                }
            }

            for (self.bindings) |item| {
                if (row >= size.h) break;
                if (!std.mem.eql(u8, item.group, b.group)) continue;

                try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = row } });
                var col: usize = 0;

                if (indent > 0 and col < max_w) {
                    const sp_count = @min(indent, max_w - col);
                    const spaces = if (sp_count == 2) "  " else " ";
                    try commands.append(allocator, .{ .draw_text = .{ .text = spaces } });
                    col += sp_count;
                }

                if (col < max_w) {
                    const key_fit = sliceToCols(item.key, max_w - col);
                    try emitStyledText(commands, allocator, key_fit.slice, self.key_style);
                    col += key_fit.cols;

                    if (item.desc.len > 0 and col < max_w) {
                        const pad_to = indent + max_key_cols + 2;
                        const gap = if (pad_to > col) @min(pad_to - col, max_w - col) else @min(@as(usize, 1), max_w - col);
                        if (gap > 0) {
                            const pad_buf = try allocator.alloc(u8, gap);
                            @memset(pad_buf, ' ');
                            try commands.append(allocator, .{ .draw_text = .{ .text = pad_buf } });
                            col += gap;
                        }
                        if (col < max_w) {
                            const desc_fit = sliceToCols(item.desc, max_w - col);
                            try emitStyledText(commands, allocator, desc_fit.slice, self.desc_style);
                        }
                    }
                }

                row += 1;
            }

            groups_emitted += 1;
        }
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const self: *const Footer = @ptrCast(@alignCast(ptr));
        var commands: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer commands.deinit(allocator);

        if (size.w == 0 or size.h == 0 or self.bindings.len == 0) {
            return commands.toOwnedSlice(allocator);
        }

        if (self.expanded) {
            try self.renderExpanded(&commands, size, allocator);
        } else {
            try self.renderShort(&commands, size, allocator);
        }

        return commands.toOwnedSlice(allocator);
    }
};

// ─────────────────────────────────────────────────────────────
// Tests
// ─────────────────────────────────────────────────────────────

test "KeyMap lookup and group counting" {
    const bindings = [_]KeyBinding{
        .{ .key = "Tab", .desc = "focus", .group = "Navigation" },
        .{ .key = "Ctrl+P", .desc = "commands", .group = "General" },
        .{ .key = "↑/↓", .desc = "move", .group = "Navigation" },
        .{ .key = "q", .desc = "quit", .group = "General" },
    };
    const km = KeyMap.init(&bindings);
    try std.testing.expectEqual(@as(usize, 4), km.len());
    try std.testing.expectEqual(@as(usize, 2), km.groupCount());
    try std.testing.expectEqualStrings("commands", km.find("Ctrl+P").?.desc);
    try std.testing.expect(km.find("x") == null);
}

test "Footer short mode renders cleanly and truncates without splitting a binding" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const bindings = [_]KeyBinding{
        .{ .key = "Tab", .desc = "focus" },
        .{ .key = "Ctrl+P", .desc = "commands" },
        .{ .key = "q", .desc = "quit" },
    };
    const footer = Footer.init(&bindings, .{});

    // Full width: "Tab focus  ·  Ctrl+P commands  ·  q quit" (9 + 5 + 15 + 5 + 6 = 40 cols)
    try std.testing.expectEqual(@as(u16, 40), footer.measureWidth());
    try std.testing.expectEqual(@as(u16, 1), footer.measureHeight(40));

    // Narrower width (32 cols): fits first two bindings (9 + 5 + 15 = 29 cols), must NOT render partial "q quit" or trailing sep
    const cmds = try footer.localWidget().view(.{ .w = 32, .h = 1 }, alloc);
    var combined: std.ArrayListUnmanaged(u8) = .empty;
    for (cmds) |cmd| {
        if (cmd == .draw_text) {
            try combined.appendSlice(alloc, cmd.draw_text.text);
        }
    }
    try std.testing.expectEqualStrings("Tab focus  ·  Ctrl+P commands", combined.items);
}

test "Footer expanded mode height matches exact rendered rows across grouped bindings" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const bindings = [_]KeyBinding{
        .{ .key = "Tab", .desc = "focus", .group = "Navigation" },
        .{ .key = "↑/↓", .desc = "move", .group = "Navigation" },
        .{ .key = "Ctrl+P", .desc = "commands", .group = "Actions" },
        .{ .key = "q", .desc = "quit", .group = "Actions" },
    };
    const footer = Footer.init(&bindings, .{ .expanded = true });

    // Expected rows:
    // 0: Navigation
    // 1:   Tab  focus
    // 2:   ↑/↓  move
    // 3: (blank separator)
    // 4: Actions
    // 5:   Ctrl+P  commands
    // 6:   q       quit
    const expected_h = footer.measureHeight(40);
    try std.testing.expectEqual(@as(u16, 7), expected_h);

    const cmds = try footer.localWidget().view(.{ .w = 40, .h = expected_h }, alloc);
    var max_y: u16 = 0;
    var saw_nav = false;
    var saw_actions = false;
    for (cmds) |cmd| {
        switch (cmd) {
            .move_cursor => |p| max_y = @max(max_y, p.y),
            .draw_text => |t| {
                if (std.mem.eql(u8, t.text, "Navigation")) saw_nav = true;
                if (std.mem.eql(u8, t.text, "Actions")) saw_actions = true;
            },
            else => {},
        }
    }
    try std.testing.expectEqual(@as(u16, 6), max_y);
    try std.testing.expect(saw_nav);
    try std.testing.expect(saw_actions);
}

test "Footer handles degenerate sizes 0x0..3x3 cleanly without leaks" {
    const bindings = [_]KeyBinding{
        .{ .key = "Ctrl+P", .desc = "commands", .group = "General" },
        .{ .key = "q", .desc = "quit", .group = "General" },
    };

    const sizes = [_]LayoutSize{
        .{ .w = 0, .h = 0 },
        .{ .w = 1, .h = 1 },
        .{ .w = 2, .h = 2 },
        .{ .w = 3, .h = 3 },
    };

    for ([_]bool{ false, true }) |exp| {
        const footer = Footer.init(&bindings, .{ .expanded = exp });
        for (sizes) |sz| {
            var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
            defer arena.deinit();
            const cmds = try footer.localWidget().view(sz, arena.allocator());
            if (sz.w == 0 or sz.h == 0) {
                try std.testing.expectEqual(@as(usize, 0), cmds.len);
            }
        }
    }
}
