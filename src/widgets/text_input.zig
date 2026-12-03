const std = @import("std");
const Allocator = std.mem.Allocator;
const layout = @import("../layout.zig");
const render_commands = @import("../render_commands.zig");
const effect_mod = @import("../effect.zig");
const unicode = @import("unicode");
const Key = @import("thermite").terminal.Key;

const LayoutNode = layout.LayoutNode;
const LocalWidgetVTable = layout.LocalWidgetVTable;
const LayoutSize = layout.Size;
const DrawCommand = render_commands.DrawCommand;
const Style = render_commands.Style;
const Effect = effect_mod.Effect;

/// Single-line text input widget with horizontal scrolling, cursor movement,
/// UTF-8 display-width tracking, paste support, placeholder text, password
/// masking, and focus/background styling.
pub const TextInput = struct {
    allocator: Allocator,
    buffer: std.ArrayListUnmanaged(u8) = .empty,
    /// Byte offset of the cursor within `buffer` (always on a UTF-8 boundary)
    cursor: usize = 0,
    /// Horizontal scroll offset in terminal display columns
    scroll_offset: usize = 0,
    /// Most recently rendered viewport width (used to keep `scroll_offset` in sync on edits)
    last_width: u16 = 0,
    focused: bool = false,
    placeholder: []const u8 = "",
    password: bool = false,
    mask_char: u8 = '*',
    style: Style = .{},
    focused_style: Style = .{},
    placeholder_style: Style = .{ .dim = true },

    pub const Options = struct {
        placeholder: []const u8 = "",
        password: bool = false,
        mask_char: u8 = '*',
        focused: bool = false,
        style: Style = .{},
        focused_style: Style = .{},
        placeholder_style: Style = .{ .dim = true },
    };

    /// Pure action produced by handling a key event
    pub const Action = enum {
        none,
        changed,
        submitted,
    };

    pub fn init(allocator: Allocator, opts: Options) TextInput {
        return .{
            .allocator = allocator,
            .placeholder = opts.placeholder,
            .password = opts.password,
            .mask_char = opts.mask_char,
            .focused = opts.focused,
            .style = opts.style,
            .focused_style = opts.focused_style,
            .placeholder_style = opts.placeholder_style,
        };
    }

    pub fn deinit(self: *TextInput) void {
        self.buffer.deinit(self.allocator);
    }

    /// Current text slice
    pub fn text(self: *const TextInput) []const u8 {
        return self.buffer.items;
    }

    /// Replace contents and place cursor at end
    pub fn setText(self: *TextInput, value: []const u8) !void {
        self.buffer.clearRetainingCapacity();
        try self.buffer.appendSlice(self.allocator, value);
        self.cursor = self.buffer.items.len;
        self.scroll_offset = 0;
        if (self.last_width > 0) {
            self.ensureCursorVisible(self.last_width);
        }
    }

    /// Clear contents and reset cursor and scroll offset
    pub fn clear(self: *TextInput) void {
        self.buffer.clearRetainingCapacity();
        self.cursor = 0;
        self.scroll_offset = 0;
    }

    /// Display column of the cursor (in terminal columns; 1 per codepoint when password-masked)
    pub fn cursorColumn(self: *const TextInput) usize {
        if (self.password) {
            return countCodepoints(self.buffer.items[0..self.cursor]);
        }
        return unicode.strWidth(self.buffer.items[0..self.cursor]);
    }

    /// Total display width of the buffer in terminal columns
    pub fn displayWidth(self: *const TextInput) usize {
        if (self.password) {
            return self.charLen();
        }
        return unicode.strWidth(self.buffer.items);
    }

    /// Number of Unicode codepoints in the buffer
    pub fn charLen(self: *const TextInput) usize {
        return countCodepoints(self.buffer.items);
    }

    /// Adjust `scroll_offset` so the cursor stays within `[scroll_offset, scroll_offset + viewport_width)`.
    pub fn ensureCursorVisible(self: *TextInput, viewport_width: usize) void {
        if (viewport_width == 0) return;

        const cursor_col = self.cursorColumn();
        const total_width = self.displayWidth();

        // Clamp scroll_offset so deleting text pulls the viewport back cleanly
        const max_scroll = (total_width + 1) -| viewport_width;
        if (self.scroll_offset > max_scroll) {
            self.scroll_offset = max_scroll;
        }

        if (cursor_col < self.scroll_offset) {
            self.scroll_offset = cursor_col;
        } else if (cursor_col >= self.scroll_offset + viewport_width) {
            self.scroll_offset = cursor_col - viewport_width + 1;
        }
    }

    /// Insert pasted text at the current cursor position, normalizing newlines (`\r\n`, `\n`, `\r`)
    /// to spaces so the single-line input stays clean. Returns `.changed` if non-empty.
    pub fn paste(self: *TextInput, pasted: []const u8) !Action {
        if (pasted.len == 0) return .none;

        var sanitized: std.ArrayListUnmanaged(u8) = .empty;
        defer sanitized.deinit(self.allocator);
        try sanitized.ensureTotalCapacity(self.allocator, pasted.len);

        var i: usize = 0;
        while (i < pasted.len) {
            if (pasted[i] == '\r') {
                if (i + 1 < pasted.len and pasted[i + 1] == '\n') {
                    i += 2;
                } else {
                    i += 1;
                }
                sanitized.appendAssumeCapacity(' ');
            } else if (pasted[i] == '\n') {
                i += 1;
                sanitized.appendAssumeCapacity(' ');
            } else {
                sanitized.appendAssumeCapacity(pasted[i]);
                i += 1;
            }
        }

        if (sanitized.items.len == 0) return .none;

        try self.buffer.insertSlice(self.allocator, self.cursor, sanitized.items);
        self.cursor += sanitized.items.len;
        if (self.last_width > 0) {
            self.ensureCursorVisible(self.last_width);
        }
        return .changed;
    }

    fn countCodepoints(bytes: []const u8) usize {
        var count: usize = 0;
        var i: usize = 0;
        while (i < bytes.len) {
            const len = std.unicode.utf8ByteSequenceLength(bytes[i]) catch 1;
            i += @min(len, bytes.len - i);
            count += 1;
        }
        return count;
    }

    fn prevCodepointBoundary(bytes: []const u8, pos: usize) usize {
        if (pos == 0) return 0;
        var p = pos - 1;
        // Skip UTF-8 continuation bytes (10xxxxxx)
        while (p > 0 and (bytes[p] & 0xC0) == 0x80) {
            p -= 1;
        }
        return p;
    }

    fn nextCodepointBoundary(bytes: []const u8, pos: usize) usize {
        if (pos >= bytes.len) return bytes.len;
        const len = std.unicode.utf8ByteSequenceLength(bytes[pos]) catch 1;
        return @min(pos + len, bytes.len);
    }

    fn isWordSpace(byte: u8) bool {
        return byte == ' ' or byte == '\t';
    }

    /// Pure state transition for a key event. Ignores input when not focused.
    pub fn handleKey(self: *TextInput, key: Key) !Action {
        if (!self.focused) return .none;

        const action: Action = switch (key) {
            .char => |cp| blk: {
                var utf8_buf: [4]u8 = undefined;
                const len = std.unicode.utf8Encode(cp, &utf8_buf) catch break :blk .none;
                try self.buffer.insertSlice(self.allocator, self.cursor, utf8_buf[0..len]);
                self.cursor += len;
                break :blk .changed;
            },
            .backspace => blk: {
                if (self.cursor > 0) {
                    const prev = prevCodepointBoundary(self.buffer.items, self.cursor);
                    const remove_len = self.cursor - prev;
                    self.buffer.replaceRangeAssumeCapacity(prev, remove_len, &.{});
                    self.cursor = prev;
                    break :blk .changed;
                }
                break :blk .none;
            },
            .delete => blk: {
                if (self.cursor < self.buffer.items.len) {
                    const next = nextCodepointBoundary(self.buffer.items, self.cursor);
                    const remove_len = next - self.cursor;
                    self.buffer.replaceRangeAssumeCapacity(self.cursor, remove_len, &.{});
                    break :blk .changed;
                }
                break :blk .none;
            },
            .left => blk: {
                self.cursor = prevCodepointBoundary(self.buffer.items, self.cursor);
                break :blk .none;
            },
            .right => blk: {
                self.cursor = nextCodepointBoundary(self.buffer.items, self.cursor);
                break :blk .none;
            },
            .home, .ctrl_a => blk: {
                self.cursor = 0;
                break :blk .none;
            },
            .end, .ctrl_e => blk: {
                self.cursor = self.buffer.items.len;
                break :blk .none;
            },
            .ctrl_u => blk: {
                if (self.cursor > 0) {
                    self.buffer.replaceRangeAssumeCapacity(0, self.cursor, &.{});
                    self.cursor = 0;
                    break :blk .changed;
                }
                break :blk .none;
            },
            .ctrl_k => blk: {
                if (self.cursor < self.buffer.items.len) {
                    self.buffer.shrinkRetainingCapacity(self.cursor);
                    break :blk .changed;
                }
                break :blk .none;
            },
            .ctrl_w => blk: {
                if (self.cursor == 0) break :blk .none;
                var p = self.cursor;
                // Skip trailing whitespace left of cursor
                while (p > 0) {
                    const prev = prevCodepointBoundary(self.buffer.items, p);
                    if (p - prev == 1 and isWordSpace(self.buffer.items[prev])) {
                        p = prev;
                    } else {
                        break;
                    }
                }
                // Skip non-whitespace word characters left of cursor
                while (p > 0) {
                    const prev = prevCodepointBoundary(self.buffer.items, p);
                    if (p - prev == 1 and isWordSpace(self.buffer.items[prev])) {
                        break;
                    }
                    p = prev;
                }
                self.buffer.replaceRangeAssumeCapacity(p, self.cursor - p, &.{});
                self.cursor = p;
                break :blk .changed;
            },
            .enter => .submitted,
            else => .none,
        };

        if (self.last_width > 0) {
            self.ensureCursorVisible(self.last_width);
        }
        return action;
    }

    /// TEA helper: handle a key and produce an `Effect(Msg)` using optional callbacks.
    pub fn handleKeyEffect(
        self: *TextInput,
        comptime Msg: type,
        key: Key,
        callbacks: struct {
            on_change: ?*const fn ([]const u8) Msg = null,
            on_submit: ?*const fn ([]const u8) Msg = null,
        },
    ) !Effect(Msg) {
        const action = try self.handleKey(key);
        return switch (action) {
            .changed => if (callbacks.on_change) |f| .{ .dispatch = f(self.text()) } else .none,
            .submitted => if (callbacks.on_submit) |f| .{ .dispatch = f(self.text()) } else .none,
            .none => .none,
        };
    }

    pub fn localWidget(self: *const TextInput) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
        };
    }

    pub fn node(self: *const TextInput) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .fixed = 1 } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn nodeSized(self: *const TextInput, sizing: layout.Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn measureWidth(self: *const TextInput) u16 {
        const len = if (self.buffer.items.len > 0)
            self.displayWidth() + 1
        else
            @max(unicode.strWidth(self.placeholder), 1);
        return @intCast(@min(len, 65535));
    }

    fn getPreferredWidth(ptr: *anyopaque) u16 {
        const self: *const TextInput = @ptrCast(@alignCast(ptr));
        return self.measureWidth();
    }

    fn getPreferredHeight(_: *anyopaque, _: u16) u16 {
        return 1;
    }

    const VisibleSlice = struct {
        leading_pad: usize = 0,
        slice: []const u8 = "",
        drawn_cols: usize = 0,
    };

    fn sliceByDisplayColumns(bytes: []const u8, start_col: usize, max_cols: usize) VisibleSlice {
        if (max_cols == 0 or bytes.len == 0) return .{};

        var col: usize = 0;
        var start_byte: ?usize = null;
        var end_byte: usize = bytes.len;
        var leading_pad: usize = 0;
        var drawn_cols: usize = 0;

        var iter = unicode.unicode(bytes).iterator();
        while (iter.next()) |g| {
            const g_bytes = g.slice(bytes);
            const g_width = unicode.strWidth(g_bytes);

            if (start_byte == null) {
                if (col + g_width <= start_col) {
                    if (g_width == 0 and col == start_col) {
                        start_byte = g.offset;
                    } else {
                        col += g_width;
                        continue;
                    }
                } else if (col < start_col) {
                    // Wide grapheme straddling the left viewport edge: pad the visible right half.
                    const overlap = (col + g_width) - start_col;
                    leading_pad = @min(overlap, max_cols);
                    drawn_cols = leading_pad;
                    col += g_width;
                    start_byte = g.offset + g.len;
                    if (drawn_cols >= max_cols) {
                        end_byte = start_byte.?;
                        break;
                    }
                    continue;
                } else {
                    start_byte = g.offset;
                }
            }

            if (drawn_cols + g_width > max_cols) {
                end_byte = g.offset;
                break;
            }
            drawn_cols += g_width;
            col += g_width;
            end_byte = g.offset + g.len;
        }

        const sb = start_byte orelse return .{};
        return .{
            .leading_pad = leading_pad,
            .slice = bytes[sb..end_byte],
            .drawn_cols = drawn_cols,
        };
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const self: *TextInput = @ptrCast(@alignCast(ptr));
        var commands: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer commands.deinit(allocator);

        if (size.w == 0 or size.h == 0) {
            return commands.toOwnedSlice(allocator);
        }

        const width: usize = size.w;
        self.last_width = size.w;
        self.ensureCursorVisible(width);

        try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = 0 } });

        const active_style = if (self.focused and !self.focused_style.isEmpty())
            self.focused_style
        else
            self.style;
        const effective_bg = active_style.bg orelse self.style.bg;

        if (self.buffer.items.len == 0 and self.placeholder.len > 0) {
            var ph_style = self.placeholder_style;
            if (ph_style.bg == null) ph_style.bg = effective_bg;
            const has_style = !ph_style.isEmpty();
            if (has_style) {
                try commands.append(allocator, .{ .set_style = ph_style });
            }
            const shown = sliceByDisplayColumns(self.placeholder, 0, width);
            if (shown.slice.len > 0) {
                try commands.append(allocator, .{ .draw_text = .{ .text = shown.slice } });
            }
            if (ph_style.bg != null and shown.drawn_cols < width) {
                const pad = try allocator.alloc(u8, width - shown.drawn_cols);
                @memset(pad, ' ');
                try commands.append(allocator, .{ .draw_text = .{ .text = pad } });
            }
            if (has_style) {
                try commands.append(allocator, .reset_attributes);
            }
        } else {
            var text_style = active_style;
            if (text_style.bg == null) text_style.bg = self.style.bg;
            const has_style = !text_style.isEmpty();
            if (has_style) {
                try commands.append(allocator, .{ .set_style = text_style });
            }

            var drawn_cols: usize = 0;
            if (self.password) {
                const total_chars = self.charLen();
                const visible_chars = @min(total_chars -| self.scroll_offset, width);
                if (visible_chars > 0) {
                    const masked = try allocator.alloc(u8, visible_chars);
                    @memset(masked, self.mask_char);
                    try commands.append(allocator, .{ .draw_text = .{ .text = masked } });
                    drawn_cols = visible_chars;
                }
            } else {
                const visible = sliceByDisplayColumns(self.buffer.items, self.scroll_offset, width);
                if (visible.leading_pad > 0) {
                    const lead = try allocator.alloc(u8, visible.leading_pad);
                    @memset(lead, ' ');
                    try commands.append(allocator, .{ .draw_text = .{ .text = lead } });
                }
                if (visible.slice.len > 0) {
                    try commands.append(allocator, .{ .draw_text = .{ .text = visible.slice } });
                }
                drawn_cols = visible.drawn_cols;
            }

            if (text_style.bg != null and drawn_cols < width) {
                const pad = try allocator.alloc(u8, width - drawn_cols);
                @memset(pad, ' ');
                try commands.append(allocator, .{ .draw_text = .{ .text = pad } });
            }

            if (has_style) {
                try commands.append(allocator, .reset_attributes);
            }
        }

        if (self.focused) {
            const cursor_col = self.cursorColumn();
            const cursor_x: u16 = @intCast(@min(cursor_col -| self.scroll_offset, width - 1));
            try commands.append(allocator, .{ .move_cursor = .{ .x = cursor_x, .y = 0 } });
            try commands.append(allocator, .{ .show_cursor = .{ .visible = true } });
        }

        return commands.toOwnedSlice(allocator);
    }
};

// ─────────────────────────────────────────────────────────────
// Tests
// ─────────────────────────────────────────────────────────────

test "TextInput editing, cursor movement, and actions" {
    var input = TextInput.init(std.testing.allocator, .{ .focused = true });
    defer input.deinit();

    try std.testing.expectEqual(TextInput.Action.changed, try input.handleKey(.{ .char = 'a' }));
    try std.testing.expectEqual(TextInput.Action.changed, try input.handleKey(.{ .char = 'b' }));
    try std.testing.expectEqual(TextInput.Action.changed, try input.handleKey(.{ .char = 'c' }));
    try std.testing.expectEqualStrings("abc", input.text());
    try std.testing.expectEqual(@as(usize, 3), input.cursorColumn());

    // Move left and insert
    try std.testing.expectEqual(TextInput.Action.none, try input.handleKey(.left));
    try std.testing.expectEqual(TextInput.Action.changed, try input.handleKey(.{ .char = 'X' }));
    try std.testing.expectEqualStrings("abXc", input.text());

    // Backspace deletes 'X'
    try std.testing.expectEqual(TextInput.Action.changed, try input.handleKey(.backspace));
    try std.testing.expectEqualStrings("abc", input.text());

    // Home + delete deletes 'a'
    try std.testing.expectEqual(TextInput.Action.none, try input.handleKey(.home));
    try std.testing.expectEqual(@as(usize, 0), input.cursorColumn());
    try std.testing.expectEqual(TextInput.Action.changed, try input.handleKey(.delete));
    try std.testing.expectEqualStrings("bc", input.text());

    // End + submit
    try std.testing.expectEqual(TextInput.Action.none, try input.handleKey(.end));
    try std.testing.expectEqual(@as(usize, 2), input.cursorColumn());
    try std.testing.expectEqual(TextInput.Action.submitted, try input.handleKey(.enter));

    // Unfocused ignores input
    input.focused = false;
    try std.testing.expectEqual(TextInput.Action.none, try input.handleKey(.{ .char = 'z' }));
    try std.testing.expectEqualStrings("bc", input.text());
}

test "TextInput handleKeyEffect dispatches messages" {
    const Msg = union(enum) {
        changed: []const u8,
        submitted: []const u8,
    };
    const cbs = struct {
        fn onChange(s: []const u8) Msg {
            return .{ .changed = s };
        }
        fn onSubmit(s: []const u8) Msg {
            return .{ .submitted = s };
        }
    };

    var input = TextInput.init(std.testing.allocator, .{ .focused = true });
    defer input.deinit();

    const eff1 = try input.handleKeyEffect(Msg, .{ .char = 'h' }, .{
        .on_change = cbs.onChange,
        .on_submit = cbs.onSubmit,
    });
    try std.testing.expect(eff1 == .dispatch);
    try std.testing.expectEqualStrings("h", eff1.dispatch.changed);

    const eff2 = try input.handleKeyEffect(Msg, .enter, .{
        .on_change = cbs.onChange,
        .on_submit = cbs.onSubmit,
    });
    try std.testing.expect(eff2 == .dispatch);
    try std.testing.expectEqualStrings("h", eff2.dispatch.submitted);
}

test "TextInput renders placeholder and password mask" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var input = TextInput.init(std.testing.allocator, .{
        .placeholder = "Enter password",
        .password = true,
        .focused = true,
    });
    defer input.deinit();

    // Empty -> placeholder
    const cmds_empty = try input.localWidget().view(.{ .w = 20, .h = 1 }, alloc);
    var saw_placeholder = false;
    for (cmds_empty) |cmd| {
        if (cmd == .draw_text and std.mem.eql(u8, cmd.draw_text.text, "Enter password")) {
            saw_placeholder = true;
        }
    }
    try std.testing.expect(saw_placeholder);

    // Typed -> masked
    try input.setText("secret");
    const cmds_masked = try input.localWidget().view(.{ .w = 20, .h = 1 }, alloc);
    var saw_mask = false;
    for (cmds_masked) |cmd| {
        if (cmd == .draw_text and std.mem.eql(u8, cmd.draw_text.text, "******")) {
            saw_mask = true;
        }
    }
    try std.testing.expect(saw_mask);
}

fn collectDrawnText(cmds: []const DrawCommand, allocator: Allocator) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(allocator);
    for (cmds) |cmd| {
        if (cmd == .draw_text) {
            try out.appendSlice(allocator, cmd.draw_text.text);
        }
    }
    return out.toOwnedSlice(allocator);
}

fn findFinalCursorX(cmds: []const DrawCommand) ?u16 {
    var last_x: ?u16 = null;
    var saw_show = false;
    for (cmds) |cmd| {
        switch (cmd) {
            .move_cursor => |mc| last_x = mc.x,
            .show_cursor => |sc| if (sc.visible) {
                saw_show = true;
            },
            else => {},
        }
    }
    return if (saw_show) last_x else null;
}

test "TextInput horizontal scrolling on narrow widths (w=5, w=8), home/end, backspace/delete" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var input = TextInput.init(std.testing.allocator, .{ .focused = true });
    defer input.deinit();

    // Type "abcdefghij" (10 chars) into w=5 viewport
    for ("abcdefghij") |c| {
        try std.testing.expectEqual(TextInput.Action.changed, try input.handleKey(.{ .char = c }));
    }

    // Render w=5: scroll_offset should be 6, showing "ghij", cursor at x=4
    {
        const cmds = try input.localWidget().view(.{ .w = 5, .h = 1 }, alloc);
        const drawn = try collectDrawnText(cmds, alloc);
        try std.testing.expectEqualStrings("ghij", drawn);
        try std.testing.expectEqual(@as(usize, 6), input.scroll_offset);
        try std.testing.expectEqual(@as(?u16, 4), findFinalCursorX(cmds));
    }

    // Move left 4 times within the visible window: scroll_offset stays 6, cursor moves 4 -> 0
    for (0..4) |step| {
        _ = try input.handleKey(.left);
        const cmds = try input.localWidget().view(.{ .w = 5, .h = 1 }, alloc);
        const drawn = try collectDrawnText(cmds, alloc);
        try std.testing.expectEqualStrings("ghij", drawn);
        try std.testing.expectEqual(@as(usize, 6), input.scroll_offset);
        try std.testing.expectEqual(@as(?u16, @intCast(3 - step)), findFinalCursorX(cmds));
    }

    // Move left once more: cursor_col becomes 5 < scroll_offset(6), window scrolls left to 5 ("fghij")
    _ = try input.handleKey(.left);
    {
        const cmds = try input.localWidget().view(.{ .w = 5, .h = 1 }, alloc);
        const drawn = try collectDrawnText(cmds, alloc);
        try std.testing.expectEqualStrings("fghij", drawn);
        try std.testing.expectEqual(@as(usize, 5), input.scroll_offset);
        try std.testing.expectEqual(@as(?u16, 0), findFinalCursorX(cmds));
    }

    // Backspace while scrolled at left edge (deletes 'e', cursor_col 5 -> 4, scroll_offset -> 4)
    try std.testing.expectEqual(TextInput.Action.changed, try input.handleKey(.backspace));
    try std.testing.expectEqualStrings("abcdfghij", input.text());
    {
        const cmds = try input.localWidget().view(.{ .w = 5, .h = 1 }, alloc);
        const drawn = try collectDrawnText(cmds, alloc);
        try std.testing.expectEqualStrings("fghij", drawn);
        try std.testing.expectEqual(@as(usize, 4), input.scroll_offset);
        try std.testing.expectEqual(@as(?u16, 0), findFinalCursorX(cmds));
    }

    // Delete while scrolled (deletes 'f', text becomes "abcdghij", cursor stays at col 4)
    try std.testing.expectEqual(TextInput.Action.changed, try input.handleKey(.delete));
    try std.testing.expectEqualStrings("abcdghij", input.text());
    {
        const cmds = try input.localWidget().view(.{ .w = 5, .h = 1 }, alloc);
        const drawn = try collectDrawnText(cmds, alloc);
        try std.testing.expectEqualStrings("ghij", drawn);
        try std.testing.expectEqual(@as(usize, 4), input.scroll_offset);
        try std.testing.expectEqual(@as(?u16, 0), findFinalCursorX(cmds));
    }

    // Home jumps scroll_offset to 0, showing "abcdg"
    _ = try input.handleKey(.home);
    {
        const cmds = try input.localWidget().view(.{ .w = 5, .h = 1 }, alloc);
        const drawn = try collectDrawnText(cmds, alloc);
        try std.testing.expectEqualStrings("abcdg", drawn);
        try std.testing.expectEqual(@as(usize, 0), input.scroll_offset);
        try std.testing.expectEqual(@as(?u16, 0), findFinalCursorX(cmds));
    }

    // End jumps to end (col 8), scroll_offset = 8 - 5 + 1 = 4, showing "ghij", cursor at x=4
    _ = try input.handleKey(.end);
    {
        const cmds = try input.localWidget().view(.{ .w = 5, .h = 1 }, alloc);
        const drawn = try collectDrawnText(cmds, alloc);
        try std.testing.expectEqualStrings("ghij", drawn);
        try std.testing.expectEqual(@as(usize, 4), input.scroll_offset);
        try std.testing.expectEqual(@as(?u16, 4), findFinalCursorX(cmds));
    }

    // Render at w=8: total_width=8, cursor_col=8 -> scroll_offset = 1, showing "bcdghij", cursor at x=7
    {
        const cmds = try input.localWidget().view(.{ .w = 8, .h = 1 }, alloc);
        const drawn = try collectDrawnText(cmds, alloc);
        try std.testing.expectEqualStrings("bcdghij", drawn);
        try std.testing.expectEqual(@as(usize, 1), input.scroll_offset);
        try std.testing.expectEqual(@as(?u16, 7), findFinalCursorX(cmds));
    }

    // Backspace at end with w=8: total_width=7 < 8 -> scroll_offset pulls back to 0!
    try std.testing.expectEqual(TextInput.Action.changed, try input.handleKey(.backspace));
    try std.testing.expectEqualStrings("abcdghi", input.text());
    {
        const cmds = try input.localWidget().view(.{ .w = 8, .h = 1 }, alloc);
        const drawn = try collectDrawnText(cmds, alloc);
        try std.testing.expectEqualStrings("abcdghi", drawn);
        try std.testing.expectEqual(@as(usize, 0), input.scroll_offset);
        try std.testing.expectEqual(@as(?u16, 7), findFinalCursorX(cmds));
    }
}

test "TextInput UTF-8 display width cursor tracking and scrolled wide chars" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var input = TextInput.init(std.testing.allocator, .{ .focused = true });
    defer input.deinit();

    // "a你好b" -> widths: a(1) + 你(2) + 好(2) + b(1) = 6 columns
    try input.setText("a你好b");
    try std.testing.expectEqual(@as(usize, 4), input.charLen());
    try std.testing.expectEqual(@as(usize, 6), input.displayWidth());
    try std.testing.expectEqual(@as(usize, 6), input.cursorColumn());

    // Render with w=5: scroll_offset = 6 - 5 + 1 = 2; '你' straddles col 1..3 so left edge gets 1 space pad + "好b"
    {
        const cmds = try input.localWidget().view(.{ .w = 5, .h = 1 }, alloc);
        const drawn = try collectDrawnText(cmds, alloc);
        try std.testing.expectEqualStrings(" 好b", drawn);
        try std.testing.expectEqual(@as(usize, 2), input.scroll_offset);
        try std.testing.expectEqual(@as(?u16, 4), findFinalCursorX(cmds));
    }

    // Move left past 'b' -> col 5, x = 3
    _ = try input.handleKey(.left);
    try std.testing.expectEqual(@as(usize, 5), input.cursorColumn());
    {
        const cmds = try input.localWidget().view(.{ .w = 5, .h = 1 }, alloc);
        try std.testing.expectEqual(@as(?u16, 3), findFinalCursorX(cmds));
    }

    // Move left past '好' -> col 3, x = 1
    _ = try input.handleKey(.left);
    try std.testing.expectEqual(@as(usize, 3), input.cursorColumn());
    {
        const cmds = try input.localWidget().view(.{ .w = 5, .h = 1 }, alloc);
        try std.testing.expectEqual(@as(?u16, 1), findFinalCursorX(cmds));
    }

    // Move left past '你' -> col 1 < scroll_offset(2) -> scroll_offset becomes 1, shows "你好b", x = 0
    _ = try input.handleKey(.left);
    try std.testing.expectEqual(@as(usize, 1), input.cursorColumn());
    {
        const cmds = try input.localWidget().view(.{ .w = 5, .h = 1 }, alloc);
        const drawn = try collectDrawnText(cmds, alloc);
        try std.testing.expectEqualStrings("你好b", drawn);
        try std.testing.expectEqual(@as(usize, 1), input.scroll_offset);
        try std.testing.expectEqual(@as(?u16, 0), findFinalCursorX(cmds));
    }
}

test "TextInput paste normalizes newlines and inserts at cursor" {
    var input = TextInput.init(std.testing.allocator, .{ .focused = true });
    defer input.deinit();

    // Empty paste returns .none
    try std.testing.expectEqual(TextInput.Action.none, try input.paste(""));
    try std.testing.expectEqualStrings("", input.text());

    // Paste with \n
    try std.testing.expectEqual(TextInput.Action.changed, try input.paste("hello\nworld"));
    try std.testing.expectEqualStrings("hello world", input.text());
    try std.testing.expectEqual(@as(usize, 11), input.cursorColumn());

    // Move cursor to middle (after "hello ") and paste with \r\n
    for (0..5) |_| _ = try input.handleKey(.left);
    try std.testing.expectEqual(TextInput.Action.changed, try input.paste("big\r\n"));
    try std.testing.expectEqualStrings("hello big world", input.text());
    try std.testing.expectEqual(@as(usize, 10), input.cursorColumn());
}

test "TextInput readline shortcuts: ctrl_a, ctrl_e, ctrl_u, ctrl_k, ctrl_w" {
    var input = TextInput.init(std.testing.allocator, .{ .focused = true });
    defer input.deinit();

    try input.setText("one two three");

    // ctrl_a -> start
    try std.testing.expectEqual(TextInput.Action.none, try input.handleKey(.ctrl_a));
    try std.testing.expectEqual(@as(usize, 0), input.cursorColumn());
    // ctrl_w at start -> no-op
    try std.testing.expectEqual(TextInput.Action.none, try input.handleKey(.ctrl_w));
    // ctrl_u at start -> no-op
    try std.testing.expectEqual(TextInput.Action.none, try input.handleKey(.ctrl_u));

    // ctrl_e -> end
    try std.testing.expectEqual(TextInput.Action.none, try input.handleKey(.ctrl_e));
    try std.testing.expectEqual(@as(usize, 13), input.cursorColumn());
    // ctrl_k at end -> no-op
    try std.testing.expectEqual(TextInput.Action.none, try input.handleKey(.ctrl_k));

    // ctrl_w deletes "three"
    try std.testing.expectEqual(TextInput.Action.changed, try input.handleKey(.ctrl_w));
    try std.testing.expectEqualStrings("one two ", input.text());
    try std.testing.expectEqual(@as(usize, 8), input.cursorColumn());

    // ctrl_w skips trailing space and deletes "two"
    try std.testing.expectEqual(TextInput.Action.changed, try input.handleKey(.ctrl_w));
    try std.testing.expectEqualStrings("one ", input.text());
    try std.testing.expectEqual(@as(usize, 4), input.cursorColumn());

    // Reset text, move to middle, test ctrl_u and ctrl_k
    try input.setText("alpha beta gamma");
    // Move to before "gamma" (col 11)
    for (0..5) |_| _ = try input.handleKey(.left);
    try std.testing.expectEqual(TextInput.Action.changed, try input.handleKey(.ctrl_k));
    try std.testing.expectEqualStrings("alpha beta ", input.text());

    // Move to after "alpha " (col 6)
    for (0..5) |_| _ = try input.handleKey(.left);
    try std.testing.expectEqual(TextInput.Action.changed, try input.handleKey(.ctrl_u));
    try std.testing.expectEqualStrings("beta ", input.text());
    try std.testing.expectEqual(@as(usize, 0), input.cursorColumn());
}

test "TextInput full-width background fill when style.bg != null" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const bg_color = render_commands.StyleColor.fromRgb(30, 30, 36);
    var input = TextInput.init(std.testing.allocator, .{
        .placeholder = "Ask",
        .focused = true,
        .style = .{ .bg = bg_color },
    });
    defer input.deinit();

    // Empty with placeholder: "Ask" (3) + 7 spaces = 10 columns
    {
        const cmds = try input.localWidget().view(.{ .w = 10, .h = 1 }, alloc);
        const drawn = try collectDrawnText(cmds, alloc);
        try std.testing.expectEqualStrings("Ask       ", drawn);
    }

    // With text: "hi" (2) + 8 spaces = 10 columns
    try input.setText("hi");
    {
        const cmds = try input.localWidget().view(.{ .w = 10, .h = 1 }, alloc);
        const drawn = try collectDrawnText(cmds, alloc);
        try std.testing.expectEqualStrings("hi        ", drawn);
    }

    // Empty with no placeholder: 10 spaces
    input.placeholder = "";
    input.clear();
    {
        const cmds = try input.localWidget().view(.{ .w = 10, .h = 1 }, alloc);
        const drawn = try collectDrawnText(cmds, alloc);
        try std.testing.expectEqualStrings("          ", drawn);
    }
}

test "TextInput degenerate widths (0, 1, 2) zero panics and zero leaks" {
    const widths = [_]u16{ 0, 1, 2 };
    const samples = [_][]const u8{ "", "a", "abcdef", "你好世界", "hi 😊" };

    for (widths) |w| {
        for (samples) |sample| {
            var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            var input = TextInput.init(std.testing.allocator, .{
                .placeholder = "Type here...",
                .focused = true,
                .style = .{ .bg = render_commands.StyleColor.fromRgb(24, 24, 28) },
            });
            defer input.deinit();

            try input.setText(sample);
            const cmds1 = try input.localWidget().view(.{ .w = w, .h = 1 }, alloc);
            if (w == 0) {
                try std.testing.expectEqual(@as(usize, 0), cmds1.len);
            } else {
                const cx = findFinalCursorX(cmds1).?;
                try std.testing.expect(cx < w);
            }

            // Exercise movement & edits at degenerate width
            _ = try input.handleKey(.left);
            _ = try input.localWidget().view(.{ .w = w, .h = 1 }, alloc);
            _ = try input.handleKey(.home);
            _ = try input.localWidget().view(.{ .w = w, .h = 1 }, alloc);
            _ = try input.handleKey(.end);
            _ = try input.localWidget().view(.{ .w = w, .h = 1 }, alloc);
            _ = try input.handleKey(.backspace);
            _ = try input.localWidget().view(.{ .w = w, .h = 1 }, alloc);

            // Password mode at degenerate width
            input.password = true;
            const cmds_pw = try input.localWidget().view(.{ .w = w, .h = 1 }, alloc);
            if (w > 0) {
                try std.testing.expect(findFinalCursorX(cmds_pw).? < w);
            }
        }
    }
}

test "TextInput.nodeSized applies custom sizing" {
    var input = TextInput.init(std.testing.allocator, .{ .placeholder = "Search" });
    defer input.deinit();
    const custom: layout.Sizing = .{ .w = .{ .fixed = 25 }, .h = .{ .fixed = 1 } };
    const n = input.nodeSized(custom);
    try std.testing.expectEqual(custom, n.sizing);
    try std.testing.expect(n.content == .local_widget);
}
