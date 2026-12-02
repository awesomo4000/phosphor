const std = @import("std");
const Allocator = std.mem.Allocator;
const layout = @import("../layout.zig");
const render_commands = @import("../render_commands.zig");
const modal_mod = @import("modal.zig");
const fuzzy_mod = @import("fuzzy_list.zig");
const Key = @import("thermite").terminal.Key;

const LayoutNode = layout.LayoutNode;
const LocalWidgetVTable = layout.LocalWidgetVTable;
const LayoutSize = layout.Size;
const Padding = layout.Padding;
const Rect = layout.Rect;
const Sizing = layout.Sizing;
const DrawCommand = render_commands.DrawCommand;
const Style = render_commands.Style;
const Modal = modal_mod.Modal;
const BorderStyle = modal_mod.BorderStyle;
const FuzzyList = fuzzy_mod.FuzzyList;

/// Executable command entry displayed in a `CommandPalette`.
pub const Command = struct {
    id: []const u8,
    label: []const u8,
    hint: []const u8 = "",
};

/// Modal command palette composing `Modal` and `FuzzyList` with open/close
/// lifecycle, fuzzy command filtering, shortcut hints, and Esc dismissal.
pub const CommandPalette = struct {
    pub const Options = struct {
        title: ?[]const u8 = "Commands",
        placeholder: []const u8 = "Type a command...",
        max_width: u16 = 60,
        max_height: u16 = 16,
        border: BorderStyle = .rounded,
        padding: Padding = Padding.all(1),
        border_style: Style = .{},
        title_style: ?Style = .{ .bold = true },
        hint_style: Style = .{ .dim = true },
        clear_backdrop: bool = true,
        is_open: bool = false,
        fuzzy_options: FuzzyList.Options = .{
            .placeholder = "Type a command...",
        },
    };

    pub const Action = union(enum) {
        none,
        closed,
        executed: []const u8,
    };

    allocator: Allocator,
    commands: []const Command,
    labels: [][]const u8,
    list: FuzzyList,
    is_open: bool = false,
    title: ?[]const u8 = "Commands",
    max_width: u16 = 60,
    max_height: u16 = 16,
    border: BorderStyle = .rounded,
    padding: Padding = Padding.all(1),
    border_style: Style = .{},
    title_style: ?Style = .{ .bold = true },
    hint_style: Style = .{ .dim = true },
    clear_backdrop: bool = true,

    pub fn init(allocator: Allocator, commands: []const Command, opts: Options) !CommandPalette {
        const labels = try allocator.alloc([]const u8, commands.len);
        errdefer allocator.free(labels);
        for (commands, 0..) |cmd, i| {
            labels[i] = cmd.label;
        }

        var fuzzy_opts = opts.fuzzy_options;
        fuzzy_opts.placeholder = opts.placeholder;
        fuzzy_opts.focused = opts.is_open;

        var list = try FuzzyList.init(allocator, labels, fuzzy_opts);
        errdefer list.deinit();

        return .{
            .allocator = allocator,
            .commands = commands,
            .labels = labels,
            .list = list,
            .is_open = opts.is_open,
            .title = opts.title,
            .max_width = opts.max_width,
            .max_height = opts.max_height,
            .border = opts.border,
            .padding = opts.padding,
            .border_style = opts.border_style,
            .title_style = opts.title_style,
            .hint_style = opts.hint_style,
            .clear_backdrop = opts.clear_backdrop,
        };
    }

    pub fn deinit(self: *CommandPalette) void {
        self.list.deinit();
        self.allocator.free(self.labels);
    }

    /// Open the palette, reset query and selection, and focus the input.
    pub fn open(self: *CommandPalette) void {
        self.is_open = true;
        self.list.setFocused(true);
        self.list.clearQuery() catch {};
    }

    /// Close the palette and unfocus the input.
    pub fn close(self: *CommandPalette) void {
        self.is_open = false;
        self.list.setFocused(false);
    }

    /// Toggle between open and closed states.
    pub fn toggle(self: *CommandPalette) void {
        if (self.is_open) {
            self.close();
        } else {
            self.open();
        }
    }

    pub fn query(self: *const CommandPalette) []const u8 {
        return self.list.query();
    }

    pub fn selectedCommand(self: *const CommandPalette) ?Command {
        const orig = self.list.selectedOriginalIndex() orelse return null;
        if (orig >= self.commands.len) return null;
        return self.commands[orig];
    }

    /// Handle a key event while open. Returns `.none`, `.closed`, or `.executed` (command id).
    pub fn handleKey(self: *CommandPalette, key: Key) !Action {
        if (!self.is_open) return .none;

        // Escape dismisses the modal palette
        const empty_node = LayoutNode{ .content = .empty };
        const modal = Modal.init(&empty_node, .{});
        if (modal.handleKey(key) == .dismiss) {
            self.close();
            return .closed;
        }

        const list_action = try self.list.handleKey(key);
        return switch (list_action) {
            .selected => |orig_idx| blk: {
                self.close();
                if (orig_idx < self.commands.len) {
                    break :blk .{ .executed = self.commands[orig_idx].id };
                }
                break :blk .none;
            },
            .query_changed, .selection_changed, .none => .none,
        };
    }

    pub fn localWidget(self: *const CommandPalette) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
            .renderWithPositionsFn = renderWithPositions,
        };
    }

    pub fn node(self: *const CommandPalette) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn nodeSized(self: *const CommandPalette, sizing: Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    fn getPreferredWidth(ptr: *anyopaque) u16 {
        const self: *const CommandPalette = @ptrCast(@alignCast(ptr));
        return self.max_width;
    }

    fn getPreferredHeight(ptr: *anyopaque, _: u16) u16 {
        const self: *const CommandPalette = @ptrCast(@alignCast(ptr));
        return self.max_height;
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

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const res = try renderWithPositions(ptr, size, allocator);
        allocator.free(res.widget_positions);
        return res.commands;
    }

    fn renderWithPositions(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) !layout.RenderResult {
        const self: *const CommandPalette = @ptrCast(@alignCast(ptr));
        if (!self.is_open or size.w == 0 or size.h == 0) {
            return .{
                .commands = try allocator.alloc(DrawCommand, 0),
                .widget_positions = try allocator.alloc(layout.WidgetPosition, 0),
            };
        }

        const list_node = self.list.node();
        const modal = Modal.init(&list_node, .{
            .max_width = self.max_width,
            .max_height = self.max_height,
            .title = self.title,
            .border = self.border,
            .padding = self.padding,
            .border_style = self.border_style,
            .title_style = self.title_style,
            .clear_backdrop = self.clear_backdrop,
        });

        const modal_vt = modal.localWidget();
        const sub = try modal_vt.renderWithPositionsFn.?(modal_vt.ptr, size, allocator);

        // If any visible command has a right-aligned shortcut hint and fits cleanly, emit it.
        var list_bounds: ?Rect = null;
        for (sub.widget_positions) |wp| {
            if (wp.widget_ptr == self.list.listPtr()) {
                list_bounds = wp.bounds;
                break;
            }
        }

        const lb = list_bounds orelse return sub;
        if (lb.w == 0 or lb.h == 0 or self.list.filtered.items.len == 0) {
            return sub;
        }

        var commands: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer commands.deinit(allocator);

        // Preserve trailing input cursor move/show so cursor stays in query input
        var trailing_cursor_start = sub.commands.len;
        if (trailing_cursor_start >= 1 and sub.commands[trailing_cursor_start - 1] == .show_cursor) {
            trailing_cursor_start -= 1;
            if (trailing_cursor_start >= 1 and sub.commands[trailing_cursor_start - 1] == .move_cursor) {
                trailing_cursor_start -= 1;
            }
        }

        try commands.appendSlice(allocator, sub.commands[0..trailing_cursor_start]);

        const visible_rows: usize = lb.h;
        var start: usize = self.list.scroll_offset;
        const max_start = self.list.filtered.items.len -| visible_rows;
        if (start > max_start) start = max_start;
        if (self.list.selected < start) {
            start = self.list.selected;
        } else if (self.list.selected >= start + visible_rows) {
            start = self.list.selected - visible_rows + 1;
        }
        const end = @min(start + visible_rows, self.list.filtered.items.len);

        for (start..end, 0..) |fidx, row| {
            const orig_idx = self.list.filtered.items[fidx].index;
            if (orig_idx >= self.commands.len) continue;
            const cmd_entry = self.commands[orig_idx];
            if (cmd_entry.hint.len == 0) continue;

            const prefix = if (fidx == self.list.selected) self.list.prefix_selected else self.list.prefix_normal;
            const left_cols = countCodepoints(prefix) + countCodepoints(cmd_entry.label);
            const hint_cols = countCodepoints(cmd_entry.hint);

            if (left_cols + 2 + hint_cols <= lb.w) {
                const hint_x: u16 = lb.x + lb.w - @as(u16, @intCast(hint_cols));
                const hint_y: u16 = lb.y + @as(u16, @intCast(row));
                try commands.append(allocator, .{ .move_cursor = .{ .x = hint_x, .y = hint_y } });
                const has_style = !self.hint_style.isEmpty();
                if (has_style) {
                    try commands.append(allocator, .{ .set_style = self.hint_style });
                }
                try commands.append(allocator, .{ .draw_text = .{ .text = cmd_entry.hint } });
                if (has_style) {
                    try commands.append(allocator, .reset_attributes);
                }
            }
        }

        try commands.appendSlice(allocator, sub.commands[trailing_cursor_start..]);
        allocator.free(sub.commands);

        return .{
            .commands = try commands.toOwnedSlice(allocator),
            .widget_positions = sub.widget_positions,
        };
    }
};

// ─────────────────────────────────────────────────────────────
// Tests
// ─────────────────────────────────────────────────────────────

test "CommandPalette open, filter, execute, and Esc dismiss" {
    const cmds = [_]Command{
        .{ .id = "file.open", .label = "Open File", .hint = "Ctrl+O" },
        .{ .id = "file.save", .label = "Save File", .hint = "Ctrl+S" },
        .{ .id = "view.theme", .label = "Switch Theme", .hint = "Ctrl+T" },
        .{ .id = "app.quit", .label = "Quit Application", .hint = "Ctrl+Q" },
    };

    var palette = try CommandPalette.init(std.testing.allocator, &cmds, .{});
    defer palette.deinit();

    // Closed by default: ignores keys
    try std.testing.expect(!palette.is_open);
    try std.testing.expectEqual(CommandPalette.Action.none, try palette.handleKey(.enter));

    // Toggle opens palette
    palette.toggle();
    try std.testing.expect(palette.is_open);

    // Filter for "thm" -> matches "Switch Theme"
    try std.testing.expectEqual(CommandPalette.Action.none, try palette.handleKey(.{ .char = 't' }));
    try std.testing.expectEqual(CommandPalette.Action.none, try palette.handleKey(.{ .char = 'h' }));
    try std.testing.expectEqual(CommandPalette.Action.none, try palette.handleKey(.{ .char = 'm' }));
    try std.testing.expectEqualStrings("thm", palette.query());
    try std.testing.expectEqualStrings("view.theme", palette.selectedCommand().?.id);

    // Enter executes command and closes palette
    const exec_action = try palette.handleKey(.enter);
    try std.testing.expect(exec_action == .executed);
    try std.testing.expectEqualStrings("view.theme", exec_action.executed);
    try std.testing.expect(!palette.is_open);

    // Re-open resets query to empty
    palette.open();
    try std.testing.expect(palette.is_open);
    try std.testing.expectEqualStrings("", palette.query());

    // Escape dismisses palette and returns .closed
    const esc_action = try palette.handleKey(.escape);
    try std.testing.expectEqual(CommandPalette.Action.closed, esc_action);
    try std.testing.expect(!palette.is_open);
}

test "CommandPalette renders nothing when closed and bubbles positions + hints when open" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const cmds = [_]Command{
        .{ .id = "file.save", .label = "Save File", .hint = "Ctrl+S" },
        .{ .id = "app.quit", .label = "Quit", .hint = "Ctrl+Q" },
    };

    var palette = try CommandPalette.init(std.testing.allocator, &cmds, .{
        .max_width = 40,
        .max_height = 10,
        .title = "Palette",
    });
    defer palette.deinit();

    // Closed -> empty commands and positions
    const root = palette.node();
    const closed_res = try layout.renderTreeWithPositions(&root, .{ .x = 0, .y = 0, .w = 80, .h = 24 }, alloc);
    try std.testing.expectEqual(@as(usize, 0), closed_res.commands.len);

    // Open -> renders centered modal, hints, and bubbles input + list bounds
    palette.open();
    const open_res = try layout.renderTreeWithPositions(&root, .{ .x = 0, .y = 0, .w = 80, .h = 24 }, alloc);
    try std.testing.expect(open_res.commands.len > 0);

    var found_input = false;
    var found_list = false;
    for (open_res.widget_positions) |wp| {
        if (wp.widget_ptr == palette.list.inputPtr()) found_input = true;
        if (wp.widget_ptr == palette.list.listPtr()) found_list = true;
    }
    try std.testing.expect(found_input);
    try std.testing.expect(found_list);

    var saw_hint = false;
    for (open_res.commands) |cmd| {
        if (cmd == .draw_text and std.mem.eql(u8, cmd.draw_text.text, "Ctrl+S")) {
            saw_hint = true;
        }
    }
    try std.testing.expect(saw_hint);
}

test "CommandPalette handles degenerate sizes 0x0..3x3 without leaks" {
    const cmds = [_]Command{
        .{ .id = "a", .label = "Alpha", .hint = "Ctrl+A" },
    };
    var palette = try CommandPalette.init(std.testing.allocator, &cmds, .{ .is_open = true });
    defer palette.deinit();

    const sizes = [_]LayoutSize{
        .{ .w = 0, .h = 0 },
        .{ .w = 1, .h = 1 },
        .{ .w = 2, .h = 2 },
        .{ .w = 3, .h = 3 },
    };
    for (sizes) |sz| {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        const res = try palette.localWidget().renderWithPositionsFn.?(palette.localWidget().ptr, sz, arena.allocator());
        if (sz.w == 0 or sz.h == 0) {
            try std.testing.expectEqual(@as(usize, 0), res.commands.len);
        }
    }
}
