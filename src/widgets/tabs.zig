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

/// Horizontal tab bar widget with left/right navigation and active/inactive styling.
pub const Tabs = struct {
    labels: []const []const u8,
    active: usize = 0,
    hovered: ?usize = null,
    separator: []const u8 = " | ",
    wrap: bool = false,
    focused: bool = true,
    active_style: Style = .{ .bold = true, .underline = true },
    hover_style: Style = .{},
    inactive_style: Style = .{ .dim = true },
    separator_style: Style = .{ .dim = true },

    pub const Options = struct {
        active: usize = 0,
        hovered: ?usize = null,
        separator: []const u8 = " | ",
        wrap: bool = false,
        focused: bool = true,
        active_style: Style = .{ .bold = true, .underline = true },
        hover_style: Style = .{},
        inactive_style: Style = .{ .dim = true },
        separator_style: Style = .{ .dim = true },
    };

    pub const Action = union(enum) {
        none,
        changed: usize,
    };

    pub fn init(labels: []const []const u8, opts: Options) Tabs {
        const clamped = if (labels.len == 0) 0 else @min(opts.active, labels.len - 1);
        return .{
            .labels = labels,
            .active = clamped,
            .hovered = opts.hovered,
            .separator = opts.separator,
            .wrap = opts.wrap,
            .focused = opts.focused,
            .active_style = opts.active_style,
            .hover_style = opts.hover_style,
            .inactive_style = opts.inactive_style,
            .separator_style = opts.separator_style,
        };
    }

    /// Return the tab index at local column `x`, or null if outside/on a separator.
    pub fn tabAtX(self: *const Tabs, x: u16) ?usize {
        var cur: usize = 0;
        for (self.labels, 0..) |label, i| {
            if (i > 0) cur += self.separator.len;
            const tab_w = label.len + 2; // " label "
            if (x >= cur and x < cur + tab_w) return i;
            cur += tab_w;
        }
        return null;
    }

    pub fn activeLabel(self: *const Tabs) ?[]const u8 {
        if (self.labels.len == 0 or self.active >= self.labels.len) return null;
        return self.labels[self.active];
    }

    pub fn handleKey(self: *Tabs, key: Key) Action {
        if (!self.focused or self.labels.len == 0) return .none;

        const prev = self.active;
        switch (key) {
            .left => {
                if (self.active > 0) {
                    self.active -= 1;
                } else if (self.wrap) {
                    self.active = self.labels.len - 1;
                }
            },
            .right => {
                if (self.active + 1 < self.labels.len) {
                    self.active += 1;
                } else if (self.wrap) {
                    self.active = 0;
                }
            },
            .home => self.active = 0,
            .end => self.active = self.labels.len - 1,
            else => return .none,
        }

        if (self.active != prev) {
            return .{ .changed = self.active };
        }
        return .none;
    }

    pub fn handleKeyEffect(
        self: *Tabs,
        comptime Msg: type,
        key: Key,
        on_change: *const fn (usize) Msg,
    ) Effect(Msg) {
        return switch (self.handleKey(key)) {
            .changed => |idx| .{ .dispatch = on_change(idx) },
            .none => .none,
        };
    }

    pub fn localWidget(self: *const Tabs) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
        };
    }

    pub fn node(self: *const Tabs) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .fixed = 1 } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn nodeSized(self: *const Tabs, sizing: layout.Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn measureWidth(self: *const Tabs) u16 {
        if (self.labels.len == 0) return 0;
        var total: usize = 0;
        for (self.labels, 0..) |label, i| {
            if (i > 0) total += self.separator.len;
            total += label.len + 2; // " label "
        }
        return @intCast(@min(total, 65535));
    }

    fn getPreferredWidth(ptr: *anyopaque) u16 {
        const self: *const Tabs = @ptrCast(@alignCast(ptr));
        return self.measureWidth();
    }

    fn getPreferredHeight(_: *anyopaque, _: u16) u16 {
        return 1;
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const self: *const Tabs = @ptrCast(@alignCast(ptr));
        var commands: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer commands.deinit(allocator);

        if (size.w == 0 or size.h == 0 or self.labels.len == 0) {
            return commands.toOwnedSlice(allocator);
        }

        var x: usize = 0;
        const max_w: usize = size.w;

        for (self.labels, 0..) |label, i| {
            if (x >= max_w) break;

            if (i > 0 and self.separator.len > 0) {
                const sep_rem = @min(self.separator.len, max_w - x);
                try commands.append(allocator, .{ .move_cursor = .{ .x = @intCast(x), .y = 0 } });
                const sep_has_style = !self.separator_style.isEmpty();
                if (sep_has_style) {
                    try commands.append(allocator, .{ .set_style = self.separator_style });
                }
                try commands.append(allocator, .{ .draw_text = .{ .text = self.separator[0..sep_rem] } });
                if (sep_has_style) {
                    try commands.append(allocator, .reset_attributes);
                }
                x += sep_rem;
                if (x >= max_w) break;
            }

            const tab_text = try std.fmt.allocPrint(allocator, " {s} ", .{label});
            const shown_len = @min(tab_text.len, max_w - x);
            const is_hovered = if (self.hovered) |h| h == i else false;
            const st = if (i == self.active)
                self.active_style
            else if (is_hovered)
                self.hover_style
            else
                self.inactive_style;
            const has_style = !st.isEmpty();

            try commands.append(allocator, .{ .move_cursor = .{ .x = @intCast(x), .y = 0 } });
            if (has_style) {
                try commands.append(allocator, .{ .set_style = st });
            }
            try commands.append(allocator, .{ .draw_text = .{ .text = tab_text[0..shown_len] } });
            if (has_style) {
                try commands.append(allocator, .reset_attributes);
            }
            x += shown_len;
        }

        return commands.toOwnedSlice(allocator);
    }
};

// ─────────────────────────────────────────────────────────────
// Tests
// ─────────────────────────────────────────────────────────────

test "Tabs navigation and wrap behavior" {
    const labels = [_][]const u8{ "General", "Network", "Logs" };
    var tabs = Tabs.init(&labels, .{ .wrap = false });

    try std.testing.expectEqual(@as(usize, 0), tabs.active);
    try std.testing.expectEqualStrings("General", tabs.activeLabel().?);

    // At 0 with wrap=false, left does nothing
    try std.testing.expectEqual(Tabs.Action.none, tabs.handleKey(.left));
    try std.testing.expectEqual(Tabs.Action{ .changed = 1 }, tabs.handleKey(.right));
    try std.testing.expectEqual(Tabs.Action{ .changed = 2 }, tabs.handleKey(.right));
    try std.testing.expectEqual(Tabs.Action.none, tabs.handleKey(.right));

    // With wrap=true, right wraps to 0 and left wraps to 2
    tabs.wrap = true;
    try std.testing.expectEqual(Tabs.Action{ .changed = 0 }, tabs.handleKey(.right));
    try std.testing.expectEqual(Tabs.Action{ .changed = 2 }, tabs.handleKey(.left));
}

test "Tabs measure and render with active/inactive styles" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const labels = [_][]const u8{ "A", "B" };
    const tabs = Tabs.init(&labels, .{ .active = 1 });

    // " A " (3) + " | " (3) + " B " (3) = 9
    try std.testing.expectEqual(@as(u16, 9), tabs.measureWidth());

    const cmds = try tabs.localWidget().view(.{ .w = 20, .h = 1 }, alloc);

    var saw_active_style = false;
    var saw_inactive_style = false;
    var saw_a = false;
    var saw_b = false;

    for (cmds) |cmd| {
        switch (cmd) {
            .set_style => |s| {
                if (s.bold and s.underline) saw_active_style = true;
                if (s.dim) saw_inactive_style = true;
            },
            .draw_text => |t| {
                if (std.mem.eql(u8, t.text, " A ")) saw_a = true;
                if (std.mem.eql(u8, t.text, " B ")) saw_b = true;
            },
            else => {},
        }
    }

    try std.testing.expect(saw_active_style);
    try std.testing.expect(saw_inactive_style);
    try std.testing.expect(saw_a);
    try std.testing.expect(saw_b);
}

test "Tabs.nodeSized applies custom sizing" {
    const labels = [_][]const u8{ "One", "Two" };
    const tabs = Tabs.init(&labels, .{});
    const custom: layout.Sizing = .{ .w = .{ .fixed = 30 }, .h = .{ .fixed = 1 } };
    const n = tabs.nodeSized(custom);
    try std.testing.expectEqual(custom, n.sizing);
    try std.testing.expect(n.content == .local_widget);
}
