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
const StyleColor = render_commands.StyleColor;
const Effect = effect_mod.Effect;

/// Interactive checkbox widget rendering `[✓] Label` / `[ ] Label` with
/// transparent-background state styles and keyboard/mouse toggle support.
pub const Checkbox = struct {
    label: []const u8,
    checked: bool = false,
    focused: bool = false,
    hovered: bool = false,
    disabled: bool = false,
    style: Style = .{},
    checked_style: Style = .{ .fg = StyleColor.fromRgb(0x34, 0xD3, 0x99), .bold = true },
    hover_style: Style = .{ .fg = StyleColor.fromRgb(0xE2, 0xE8, 0xF0), .bold = true },
    focused_style: Style = .{ .fg = StyleColor.fromRgb(0x60, 0xA5, 0xFA), .bold = true, .underline = true },
    disabled_style: Style = .{ .dim = true },

    pub const Options = struct {
        checked: bool = false,
        focused: bool = false,
        hovered: bool = false,
        disabled: bool = false,
        style: Style = .{},
        checked_style: Style = .{ .fg = StyleColor.fromRgb(0x34, 0xD3, 0x99), .bold = true },
        hover_style: Style = .{ .fg = StyleColor.fromRgb(0xE2, 0xE8, 0xF0), .bold = true },
        focused_style: Style = .{ .fg = StyleColor.fromRgb(0x60, 0xA5, 0xFA), .bold = true, .underline = true },
        disabled_style: Style = .{ .dim = true },
    };

    pub const Action = union(enum) {
        none,
        toggled: bool,
    };

    pub fn init(label: []const u8, opts: Options) Checkbox {
        return .{
            .label = label,
            .checked = opts.checked,
            .focused = opts.focused,
            .hovered = opts.hovered,
            .disabled = opts.disabled,
            .style = opts.style,
            .checked_style = opts.checked_style,
            .hover_style = opts.hover_style,
            .focused_style = opts.focused_style,
            .disabled_style = opts.disabled_style,
        };
    }

    /// Flip `checked` when enabled.
    pub fn toggle(self: *Checkbox) void {
        if (self.disabled) return;
        self.checked = !self.checked;
    }

    /// Pure key handler: toggles on Enter or Space when focused and enabled.
    pub fn handleKey(self: *Checkbox, key: Key) Action {
        if (self.disabled or !self.focused) return .none;
        return switch (key) {
            .enter => blk: {
                self.checked = !self.checked;
                break :blk .{ .toggled = self.checked };
            },
            .char => |c| if (c == ' ') blk: {
                self.checked = !self.checked;
                break :blk .{ .toggled = self.checked };
            } else .none,
            else => .none,
        };
    }

    /// Pure click handler: toggles when enabled.
    pub fn handleClick(self: *Checkbox) Action {
        if (self.disabled) return .none;
        self.checked = !self.checked;
        return .{ .toggled = self.checked };
    }

    /// TEA helper returning `Effect(Msg)` on key toggle.
    pub fn handleKeyEffect(self: *Checkbox, comptime Msg: type, key: Key, on_toggle: *const fn (bool) Msg) Effect(Msg) {
        return switch (self.handleKey(key)) {
            .toggled => |val| .{ .dispatch = on_toggle(val) },
            .none => .none,
        };
    }

    /// TEA helper returning `Effect(Msg)` on click toggle.
    pub fn handleClickEffect(self: *Checkbox, comptime Msg: type, on_toggle: *const fn (bool) Msg) Effect(Msg) {
        return switch (self.handleClick()) {
            .toggled => |val| .{ .dispatch = on_toggle(val) },
            .none => .none,
        };
    }

    pub fn indicatorStyle(self: *const Checkbox) Style {
        if (self.disabled) return self.disabled_style;
        if (self.checked) return self.checked_style;
        if (self.focused) return self.focused_style;
        if (self.hovered) return self.hover_style;
        return self.style;
    }

    pub fn labelStyle(self: *const Checkbox) Style {
        if (self.disabled) return self.disabled_style;
        if (self.focused) return self.focused_style;
        if (self.hovered) return self.hover_style;
        return self.style;
    }

    pub fn measureWidth(self: *const Checkbox) u16 {
        // "[✓]" / "[ ]" is 3 columns, plus " " + label when non-empty.
        if (self.label.len == 0) return 3;
        const label_cols: usize = layout.utf8ColumnCount(self.label);
        return @intCast(@min(4 + label_cols, 65535));
    }

    pub fn measureHeight(_: *const Checkbox) u16 {
        return 1;
    }

    pub fn localWidget(self: *const Checkbox) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
        };
    }

    pub fn node(self: *const Checkbox) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .fit = .{} }, .h = .{ .fixed = 1 } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn nodeSized(self: *const Checkbox, sizing: layout.Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    fn getPreferredWidth(ptr: *anyopaque) u16 {
        const self: *const Checkbox = @ptrCast(@alignCast(ptr));
        return self.measureWidth();
    }

    fn getPreferredHeight(ptr: *anyopaque, _: u16) u16 {
        const self: *const Checkbox = @ptrCast(@alignCast(ptr));
        return self.measureHeight();
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const self: *const Checkbox = @ptrCast(@alignCast(ptr));
        var commands: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer commands.deinit(allocator);

        if (size.w == 0 or size.h == 0) {
            return commands.toOwnedSlice(allocator);
        }

        const box_text = if (self.checked) "[✓]" else "[ ]";
        const box_slice = layout.sliceToCols(box_text, size.w);
        const ind_st = self.indicatorStyle();
        const ind_has_style = !ind_st.isEmpty();

        try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = 0 } });
        if (ind_has_style) try commands.append(allocator, .{ .set_style = ind_st });
        try commands.append(allocator, .{ .draw_text = .{ .text = box_slice.slice } });
        if (ind_has_style) try commands.append(allocator, .reset_attributes);

        var rem: usize = size.w -| box_slice.cols;
        if (rem > 0 and self.label.len > 0) {
            const lbl_st = self.labelStyle();
            const lbl_has_style = !lbl_st.isEmpty();
            if (lbl_has_style) try commands.append(allocator, .{ .set_style = lbl_st });
            try commands.append(allocator, .{ .draw_text = .{ .text = " " } });
            rem -= 1;
            if (rem > 0) {
                const shown = layout.sliceToCols(self.label, rem).slice;
                if (shown.len > 0) {
                    try commands.append(allocator, .{ .draw_text = .{ .text = shown } });
                }
            }
            if (lbl_has_style) try commands.append(allocator, .reset_attributes);
        }

        return commands.toOwnedSlice(allocator);
    }
};

/// Sleek toggle switch widget rendering `━━● ON  Label` / `●── OFF Label`
/// (or compact `━━● Label` / `●── Label` when `show_state_text` is false)
/// with semantic ON/OFF accent styling and transparent backgrounds.
pub const Switch = struct {
    label: []const u8,
    checked: bool = false,
    focused: bool = false,
    hovered: bool = false,
    disabled: bool = false,
    show_state_text: bool = true,
    on_style: Style = .{ .fg = StyleColor.fromRgb(0x34, 0xD3, 0x99), .bold = true },
    off_style: Style = .{ .fg = StyleColor.fromRgb(0x64, 0x74, 0x8B) },
    style: Style = .{},
    hover_style: Style = .{ .fg = StyleColor.fromRgb(0xE2, 0xE8, 0xF0), .bold = true },
    focused_style: Style = .{ .fg = StyleColor.fromRgb(0x60, 0xA5, 0xFA), .bold = true, .underline = true },
    disabled_style: Style = .{ .dim = true },

    pub const Options = struct {
        checked: bool = false,
        focused: bool = false,
        hovered: bool = false,
        disabled: bool = false,
        show_state_text: bool = true,
        on_style: Style = .{ .fg = StyleColor.fromRgb(0x34, 0xD3, 0x99), .bold = true },
        off_style: Style = .{ .fg = StyleColor.fromRgb(0x64, 0x74, 0x8B) },
        style: Style = .{},
        hover_style: Style = .{ .fg = StyleColor.fromRgb(0xE2, 0xE8, 0xF0), .bold = true },
        focused_style: Style = .{ .fg = StyleColor.fromRgb(0x60, 0xA5, 0xFA), .bold = true, .underline = true },
        disabled_style: Style = .{ .dim = true },
    };

    pub const Action = union(enum) {
        none,
        toggled: bool,
    };

    pub fn init(label: []const u8, opts: Options) Switch {
        return .{
            .label = label,
            .checked = opts.checked,
            .focused = opts.focused,
            .hovered = opts.hovered,
            .disabled = opts.disabled,
            .show_state_text = opts.show_state_text,
            .on_style = opts.on_style,
            .off_style = opts.off_style,
            .style = opts.style,
            .hover_style = opts.hover_style,
            .focused_style = opts.focused_style,
            .disabled_style = opts.disabled_style,
        };
    }

    /// Flip `checked` when enabled.
    pub fn toggle(self: *Switch) void {
        if (self.disabled) return;
        self.checked = !self.checked;
    }

    /// Pure key handler: toggles on Enter or Space when focused and enabled.
    pub fn handleKey(self: *Switch, key: Key) Action {
        if (self.disabled or !self.focused) return .none;
        return switch (key) {
            .enter => blk: {
                self.checked = !self.checked;
                break :blk .{ .toggled = self.checked };
            },
            .char => |c| if (c == ' ') blk: {
                self.checked = !self.checked;
                break :blk .{ .toggled = self.checked };
            } else .none,
            else => .none,
        };
    }

    /// Pure click handler: toggles when enabled.
    pub fn handleClick(self: *Switch) Action {
        if (self.disabled) return .none;
        self.checked = !self.checked;
        return .{ .toggled = self.checked };
    }

    /// TEA helper returning `Effect(Msg)` on key toggle.
    pub fn handleKeyEffect(self: *Switch, comptime Msg: type, key: Key, on_toggle: *const fn (bool) Msg) Effect(Msg) {
        return switch (self.handleKey(key)) {
            .toggled => |val| .{ .dispatch = on_toggle(val) },
            .none => .none,
        };
    }

    /// TEA helper returning `Effect(Msg)` on click toggle.
    pub fn handleClickEffect(self: *Switch, comptime Msg: type, on_toggle: *const fn (bool) Msg) Effect(Msg) {
        return switch (self.handleClick()) {
            .toggled => |val| .{ .dispatch = on_toggle(val) },
            .none => .none,
        };
    }

    pub fn trackStyle(self: *const Switch) Style {
        if (self.disabled) return self.disabled_style;
        return if (self.checked) self.on_style else self.off_style;
    }

    pub fn labelStyle(self: *const Switch) Style {
        if (self.disabled) return self.disabled_style;
        if (self.focused) return self.focused_style;
        if (self.hovered) return self.hover_style;
        return self.style;
    }

    pub fn measureWidth(self: *const Switch) u16 {
        // Track is 3 cols ("━━●" / "●──").
        // With state text: "━━● ON " / "●── OFF" is 7 cols, plus " " + label if non-empty.
        // Without state text: 3 cols, plus " " + label if non-empty.
        const base: usize = if (self.show_state_text) 7 else 3;
        if (self.label.len == 0) return @intCast(base);
        const label_cols: usize = layout.utf8ColumnCount(self.label);
        return @intCast(@min(base + 1 + label_cols, 65535));
    }

    pub fn measureHeight(_: *const Switch) u16 {
        return 1;
    }

    pub fn localWidget(self: *const Switch) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
        };
    }

    pub fn node(self: *const Switch) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .fit = .{} }, .h = .{ .fixed = 1 } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn nodeSized(self: *const Switch, sizing: layout.Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    fn getPreferredWidth(ptr: *anyopaque) u16 {
        const self: *const Switch = @ptrCast(@alignCast(ptr));
        return self.measureWidth();
    }

    fn getPreferredHeight(ptr: *anyopaque, _: u16) u16 {
        const self: *const Switch = @ptrCast(@alignCast(ptr));
        return self.measureHeight();
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const self: *const Switch = @ptrCast(@alignCast(ptr));
        var commands: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer commands.deinit(allocator);

        if (size.w == 0 or size.h == 0) {
            return commands.toOwnedSlice(allocator);
        }

        const prefix_text: []const u8 = if (self.show_state_text)
            (if (self.checked) "━━● ON " else "●── OFF")
        else
            (if (self.checked) "━━●" else "●──");

        const prefix_slice = layout.sliceToCols(prefix_text, size.w);
        const trk_st = self.trackStyle();
        const trk_has_style = !trk_st.isEmpty();

        try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = 0 } });
        if (trk_has_style) try commands.append(allocator, .{ .set_style = trk_st });
        try commands.append(allocator, .{ .draw_text = .{ .text = prefix_slice.slice } });
        if (trk_has_style) try commands.append(allocator, .reset_attributes);

        var rem: usize = size.w -| prefix_slice.cols;
        if (rem > 0 and self.label.len > 0) {
            const lbl_st = self.labelStyle();
            const lbl_has_style = !lbl_st.isEmpty();
            if (lbl_has_style) try commands.append(allocator, .{ .set_style = lbl_st });
            try commands.append(allocator, .{ .draw_text = .{ .text = " " } });
            rem -= 1;
            if (rem > 0) {
                const shown = layout.sliceToCols(self.label, rem).slice;
                if (shown.len > 0) {
                    try commands.append(allocator, .{ .draw_text = .{ .text = shown } });
                }
            }
            if (lbl_has_style) try commands.append(allocator, .reset_attributes);
        }

        return commands.toOwnedSlice(allocator);
    }
};

// ─────────────────────────────────────────────────────────────
// Tests
// ─────────────────────────────────────────────────────────────

test "Checkbox toggle, keyboard, click, and disabled handling" {
    const Msg = union(enum) { changed: bool };
    const onToggle = struct {
        fn f(v: bool) Msg {
            return .{ .changed = v };
        }
    }.f;

    var cb = Checkbox.init("Dark mode", .{ .focused = true });
    try std.testing.expect(!cb.checked);
    try std.testing.expectEqual(@as(u16, 13), cb.measureWidth()); // "[ ] Dark mode"
    try std.testing.expectEqual(@as(u16, 1), cb.measureHeight());

    // Enter & Space toggle when focused
    try std.testing.expectEqual(Checkbox.Action{ .toggled = true }, cb.handleKey(.enter));
    try std.testing.expect(cb.checked);
    try std.testing.expectEqual(Checkbox.Action{ .toggled = false }, cb.handleKey(.{ .char = ' ' }));
    try std.testing.expect(!cb.checked);
    try std.testing.expectEqual(Checkbox.Action.none, cb.handleKey(.{ .char = 'x' }));

    // TEA effect helper
    const eff = cb.handleKeyEffect(Msg, .enter, onToggle);
    try std.testing.expectEqual(Effect(Msg){ .dispatch = .{ .changed = true } }, eff);
    try std.testing.expect(cb.checked);

    // Unfocused ignores keys, allows click
    cb.focused = false;
    try std.testing.expectEqual(Checkbox.Action.none, cb.handleKey(.enter));
    try std.testing.expectEqual(Checkbox.Action{ .toggled = false }, cb.handleClick());
    try std.testing.expect(!cb.checked);

    // Direct toggle
    cb.toggle();
    try std.testing.expect(cb.checked);

    // Disabled blocks toggle, key, and click
    cb.focused = true;
    cb.disabled = true;
    cb.toggle();
    try std.testing.expect(cb.checked);
    try std.testing.expectEqual(Checkbox.Action.none, cb.handleKey(.enter));
    try std.testing.expectEqual(Checkbox.Action.none, cb.handleClick());
}

test "Checkbox renders checked/unchecked glyphs and survives degenerate sizes" {
    const sizes = [_]LayoutSize{
        .{ .w = 0, .h = 0 },
        .{ .w = 1, .h = 1 },
        .{ .w = 2, .h = 2 },
        .{ .w = 3, .h = 3 },
        .{ .w = 20, .h = 1 },
    };

    const alloc = std.testing.allocator;

    const checked_cb = Checkbox.init("Auto-save", .{ .checked = true, .focused = true });
    const cmds = try checked_cb.localWidget().view(.{ .w = 20, .h = 1 }, alloc);
    defer alloc.free(cmds);

    var saw_check = false;
    var saw_label = false;
    for (cmds) |cmd| {
        if (cmd == .draw_text) {
            if (std.mem.eql(u8, cmd.draw_text.text, "[✓]")) saw_check = true;
            if (std.mem.eql(u8, cmd.draw_text.text, "Auto-save")) saw_label = true;
        }
    }
    try std.testing.expect(saw_check);
    try std.testing.expect(saw_label);

    const empty_cb = Checkbox.init("", .{});
    try std.testing.expectEqual(@as(u16, 3), empty_cb.measureWidth());

    for (sizes) |sz| {
        const c1 = try checked_cb.localWidget().view(sz, alloc);
        defer alloc.free(c1);
        const c2 = try empty_cb.localWidget().view(sz, alloc);
        defer alloc.free(c2);
        if (sz.w == 0 or sz.h == 0) {
            try std.testing.expectEqual(@as(usize, 0), c1.len);
            try std.testing.expectEqual(@as(usize, 0), c2.len);
        } else {
            try std.testing.expect(c1.len > 0);
            try std.testing.expect(c2.len > 0);
        }
    }
}

test "Switch toggle, keyboard, click, and rendering" {
    const alloc = std.testing.allocator;
    var sw = Switch.init("Notifications", .{ .focused = true });
    try std.testing.expect(!sw.checked);
    try std.testing.expectEqual(@as(u16, 21), sw.measureWidth()); // "●── OFF Notifications"
    try std.testing.expectEqual(@as(u16, 1), sw.measureHeight());

    try std.testing.expectEqual(Switch.Action{ .toggled = true }, sw.handleKey(.{ .char = ' ' }));
    try std.testing.expect(sw.checked);

    const cmds_on = try sw.localWidget().view(.{ .w = 30, .h = 1 }, alloc);
    defer alloc.free(cmds_on);
    var saw_on = false;
    for (cmds_on) |cmd| {
        if (cmd == .draw_text and std.mem.eql(u8, cmd.draw_text.text, "━━● ON ")) {
            saw_on = true;
        }
    }
    try std.testing.expect(saw_on);

    // Compact mode (no state text)
    sw.show_state_text = false;
    try std.testing.expectEqual(@as(u16, 17), sw.measureWidth()); // "━━● Notifications"

    // Click toggles off
    try std.testing.expectEqual(Switch.Action{ .toggled = false }, sw.handleClick());
    try std.testing.expect(!sw.checked);

    // Disabled ignores interactions
    sw.disabled = true;
    try std.testing.expectEqual(Switch.Action.none, sw.handleKey(.enter));
    try std.testing.expectEqual(Switch.Action.none, sw.handleClick());
    sw.toggle();
    try std.testing.expect(!sw.checked);

    // Degenerate sizes
    const sizes = [_]LayoutSize{
        .{ .w = 0, .h = 0 },
        .{ .w = 1, .h = 1 },
        .{ .w = 2, .h = 2 },
        .{ .w = 3, .h = 3 },
    };
    for (sizes) |sz| {
        const c = try sw.localWidget().view(sz, alloc);
        defer alloc.free(c);
        if (sz.w == 0 or sz.h == 0) {
            try std.testing.expectEqual(@as(usize, 0), c.len);
        } else {
            try std.testing.expect(c.len > 0);
        }
    }
}

test "Checkbox and Switch nodeSized apply custom sizing" {
    const cb = Checkbox.init("Accept", .{});
    const sw = Switch.init("Wi-Fi", .{});
    const custom: layout.Sizing = .{ .w = .{ .fixed = 20 }, .h = .{ .fixed = 1 } };

    const cb_node = cb.nodeSized(custom);
    try std.testing.expectEqual(custom, cb_node.sizing);
    try std.testing.expect(cb_node.content == .local_widget);

    const sw_node = sw.nodeSized(custom);
    try std.testing.expectEqual(custom, sw_node.sizing);
    try std.testing.expect(sw_node.content == .local_widget);
}
