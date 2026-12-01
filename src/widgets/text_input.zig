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

/// Single-line text input widget with cursor movement, UTF-8 editing,
/// placeholder text, password masking, and focus styling.
pub const TextInput = struct {
    allocator: Allocator,
    buffer: std.ArrayListUnmanaged(u8) = .empty,
    /// Byte offset of the cursor within `buffer` (always on a UTF-8 boundary)
    cursor: usize = 0,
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
    }

    /// Clear contents and reset cursor
    pub fn clear(self: *TextInput) void {
        self.buffer.clearRetainingCapacity();
        self.cursor = 0;
    }

    /// Number of Unicode codepoints before the cursor
    pub fn cursorColumn(self: *const TextInput) usize {
        return countCodepoints(self.buffer.items[0..self.cursor]);
    }

    /// Number of Unicode codepoints in the buffer
    pub fn charLen(self: *const TextInput) usize {
        return countCodepoints(self.buffer.items);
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

    /// Pure state transition for a key event. Ignores input when not focused.
    pub fn handleKey(self: *TextInput, key: Key) !Action {
        if (!self.focused) return .none;

        switch (key) {
            .char => |cp| {
                var utf8_buf: [4]u8 = undefined;
                const len = std.unicode.utf8Encode(cp, &utf8_buf) catch return .none;
                try self.buffer.insertSlice(self.allocator, self.cursor, utf8_buf[0..len]);
                self.cursor += len;
                return .changed;
            },
            .backspace => {
                if (self.cursor > 0) {
                    const prev = prevCodepointBoundary(self.buffer.items, self.cursor);
                    const remove_len = self.cursor - prev;
                    self.buffer.replaceRangeAssumeCapacity(prev, remove_len, &.{});
                    self.cursor = prev;
                    return .changed;
                }
                return .none;
            },
            .delete => {
                if (self.cursor < self.buffer.items.len) {
                    const next = nextCodepointBoundary(self.buffer.items, self.cursor);
                    const remove_len = next - self.cursor;
                    self.buffer.replaceRangeAssumeCapacity(self.cursor, remove_len, &.{});
                    return .changed;
                }
                return .none;
            },
            .left => {
                self.cursor = prevCodepointBoundary(self.buffer.items, self.cursor);
                return .none;
            },
            .right => {
                self.cursor = nextCodepointBoundary(self.buffer.items, self.cursor);
                return .none;
            },
            .home, .ctrl_a => {
                self.cursor = 0;
                return .none;
            },
            .end, .ctrl_e => {
                self.cursor = self.buffer.items.len;
                return .none;
            },
            .ctrl_u => {
                if (self.cursor > 0) {
                    self.buffer.replaceRangeAssumeCapacity(0, self.cursor, &.{});
                    self.cursor = 0;
                    return .changed;
                }
                return .none;
            },
            .ctrl_k => {
                if (self.cursor < self.buffer.items.len) {
                    self.buffer.shrinkRetainingCapacity(self.cursor);
                    return .changed;
                }
                return .none;
            },
            .enter => return .submitted,
            else => return .none,
        }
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

    pub fn measureWidth(self: *const TextInput) u16 {
        const len = if (self.buffer.items.len > 0)
            self.charLen() + 1
        else
            @max(countCodepoints(self.placeholder), 1);
        return @intCast(@min(len, 65535));
    }

    fn getPreferredWidth(ptr: *anyopaque) u16 {
        const self: *const TextInput = @ptrCast(@alignCast(ptr));
        return self.measureWidth();
    }

    fn getPreferredHeight(_: *anyopaque, _: u16) u16 {
        return 1;
    }

    fn sliceByCodepoints(bytes: []const u8, start_cp: usize, max_cp: usize) []const u8 {
        var i: usize = 0;
        var cp: usize = 0;
        var start_byte: usize = bytes.len;
        while (i < bytes.len) {
            if (cp == start_cp) start_byte = i;
            if (cp == start_cp + max_cp) return bytes[start_byte..i];
            const len = std.unicode.utf8ByteSequenceLength(bytes[i]) catch 1;
            i += @min(len, bytes.len - i);
            cp += 1;
        }
        if (cp == start_cp) start_byte = i;
        return bytes[start_byte..];
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const self: *const TextInput = @ptrCast(@alignCast(ptr));
        var commands: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer commands.deinit(allocator);

        if (size.w == 0 or size.h == 0) {
            return commands.toOwnedSlice(allocator);
        }

        const width: usize = size.w;
        try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = 0 } });

        if (self.buffer.items.len == 0 and self.placeholder.len > 0) {
            const has_style = !self.placeholder_style.isEmpty();
            if (has_style) {
                try commands.append(allocator, .{ .set_style = self.placeholder_style });
            }
            const shown = sliceByCodepoints(self.placeholder, 0, width);
            try commands.append(allocator, .{ .draw_text = .{ .text = shown } });
            if (has_style) {
                try commands.append(allocator, .reset_attributes);
            }
        } else {
            const active_style = if (self.focused and !self.focused_style.isEmpty())
                self.focused_style
            else
                self.style;
            const has_style = !active_style.isEmpty();
            if (has_style) {
                try commands.append(allocator, .{ .set_style = active_style });
            }

            const cursor_col = self.cursorColumn();
            const scroll_col: usize = if (cursor_col >= width) cursor_col - width + 1 else 0;

            if (self.password) {
                const total_chars = self.charLen();
                const visible_chars = @min(total_chars -| scroll_col, width);
                if (visible_chars > 0) {
                    const masked = try allocator.alloc(u8, visible_chars);
                    @memset(masked, self.mask_char);
                    try commands.append(allocator, .{ .draw_text = .{ .text = masked } });
                }
            } else {
                const visible = sliceByCodepoints(self.buffer.items, scroll_col, width);
                if (visible.len > 0) {
                    try commands.append(allocator, .{ .draw_text = .{ .text = visible } });
                }
            }

            if (has_style) {
                try commands.append(allocator, .reset_attributes);
            }
        }

        if (self.focused) {
            const cursor_col = self.cursorColumn();
            const scroll_col: usize = if (cursor_col >= width) cursor_col - width + 1 else 0;
            const cursor_x: u16 = @intCast(@min(cursor_col - scroll_col, width - 1));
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
