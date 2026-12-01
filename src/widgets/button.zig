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

/// Interactive button widget supporting focused, pressed, and disabled states.
pub const Button = struct {
    label: []const u8,
    focused: bool = false,
    hovered: bool = false,
    pressed: bool = false,
    disabled: bool = false,
    style: Style = .{},
    hover_style: Style = .{ .bold = true },
    focused_style: Style = .{ .bold = true, .reverse = true },
    pressed_style: Style = .{ .bold = true, .underline = true, .reverse = true },
    disabled_style: Style = .{ .dim = true },

    pub const Options = struct {
        focused: bool = false,
        hovered: bool = false,
        pressed: bool = false,
        disabled: bool = false,
        style: Style = .{},
        hover_style: Style = .{ .bold = true },
        focused_style: Style = .{ .bold = true, .reverse = true },
        pressed_style: Style = .{ .bold = true, .underline = true, .reverse = true },
        disabled_style: Style = .{ .dim = true },
    };

    pub const Action = enum {
        none,
        activated,
    };

    pub fn init(label: []const u8, opts: Options) Button {
        return .{
            .label = label,
            .focused = opts.focused,
            .hovered = opts.hovered,
            .pressed = opts.pressed,
            .disabled = opts.disabled,
            .style = opts.style,
            .hover_style = opts.hover_style,
            .focused_style = opts.focused_style,
            .pressed_style = opts.pressed_style,
            .disabled_style = opts.disabled_style,
        };
    }

    /// Pure key handler: activates on Enter or Space when focused and enabled.
    pub fn handleKey(self: *const Button, key: Key) Action {
        if (self.disabled or !self.focused) return .none;
        return switch (key) {
            .enter => .activated,
            .char => |c| if (c == ' ') .activated else .none,
            else => .none,
        };
    }

    /// Pure click handler: activates when enabled.
    pub fn handleClick(self: *const Button) Action {
        if (self.disabled) return .none;
        return .activated;
    }

    /// TEA helper returning `Effect(Msg)` on key activation.
    pub fn handleKeyEffect(self: *const Button, comptime Msg: type, key: Key, on_activate: Msg) Effect(Msg) {
        return if (self.handleKey(key) == .activated) .{ .dispatch = on_activate } else .none;
    }

    /// TEA helper returning `Effect(Msg)` on click activation.
    pub fn handleClickEffect(self: *const Button, comptime Msg: type, on_activate: Msg) Effect(Msg) {
        return if (self.handleClick() == .activated) .{ .dispatch = on_activate } else .none;
    }

    pub fn activeStyle(self: *const Button) Style {
        if (self.disabled) return self.disabled_style;
        if (self.pressed) return self.pressed_style;
        if (self.focused) return self.focused_style;
        if (self.hovered) return self.hover_style;
        return self.style;
    }

    pub fn localWidget(self: *const Button) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
        };
    }

    pub fn node(self: *const Button) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .fit = .{} }, .h = .{ .fixed = 1 } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn measureWidth(self: *const Button) u16 {
        // "[ " + label + " ]"
        return @intCast(@min(self.label.len + 4, 65535));
    }

    fn getPreferredWidth(ptr: *anyopaque) u16 {
        const self: *const Button = @ptrCast(@alignCast(ptr));
        return self.measureWidth();
    }

    fn getPreferredHeight(_: *anyopaque, _: u16) u16 {
        return 1;
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const self: *const Button = @ptrCast(@alignCast(ptr));
        var commands: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer commands.deinit(allocator);

        if (size.w == 0 or size.h == 0) {
            return commands.toOwnedSlice(allocator);
        }

        const text = try std.fmt.allocPrint(allocator, "[ {s} ]", .{self.label});
        const shown = text[0..@min(text.len, size.w)];

        const st = self.activeStyle();
        const has_style = !st.isEmpty();

        try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = 0 } });
        if (has_style) {
            try commands.append(allocator, .{ .set_style = st });
        }
        try commands.append(allocator, .{ .draw_text = .{ .text = shown } });
        if (has_style) {
            try commands.append(allocator, .reset_attributes);
        }

        return commands.toOwnedSlice(allocator);
    }
};

// ─────────────────────────────────────────────────────────────
// Tests
// ─────────────────────────────────────────────────────────────

test "Button activation via key and click" {
    const Msg = enum { submit };

    var btn = Button.init("Submit", .{ .focused = true });
    try std.testing.expectEqual(@as(u16, 10), btn.measureWidth());
    try std.testing.expectEqual(Button.Action.activated, btn.handleKey(.enter));
    try std.testing.expectEqual(Button.Action.activated, btn.handleKey(.{ .char = ' ' }));
    try std.testing.expectEqual(Button.Action.none, btn.handleKey(.{ .char = 'x' }));
    try std.testing.expectEqual(Button.Action.activated, btn.handleClick());

    const eff = btn.handleKeyEffect(Msg, .enter, .submit);
    try std.testing.expectEqual(Effect(Msg){ .dispatch = .submit }, eff);

    // Unfocused ignores keys but allows click
    btn.focused = false;
    try std.testing.expectEqual(Button.Action.none, btn.handleKey(.enter));
    try std.testing.expectEqual(Button.Action.activated, btn.handleClick());

    // Disabled ignores both
    btn.focused = true;
    btn.disabled = true;
    try std.testing.expectEqual(Button.Action.none, btn.handleKey(.enter));
    try std.testing.expectEqual(Button.Action.none, btn.handleClick());
}

test "Button renders label with state-dependent style" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const btn = Button.init("OK", .{ .focused = true });
    const cmds = try btn.localWidget().view(.{ .w = 10, .h = 1 }, alloc);

    var saw_style = false;
    var saw_label = false;
    for (cmds) |cmd| {
        switch (cmd) {
            .set_style => |s| {
                if (s.bold and s.reverse) saw_style = true;
            },
            .draw_text => |t| {
                if (std.mem.eql(u8, t.text, "[ OK ]")) saw_label = true;
            },
            else => {},
        }
    }
    try std.testing.expect(saw_style);
    try std.testing.expect(saw_label);
}
