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

/// Collapsible dropdown / select menu widget.
/// - Closed (`height = 1`): `▸ Selected Option`
/// - Open (`height = 1 + @min(options.len, max_visible)`): trigger row (`▾ Selected Option`)
///   followed by a crisp bordered option list with highlight/selection markers and
///   HitMap-friendly `itemAtLocalY` mapping (`local_y == 0` trigger, `local_y >= 1` option).
pub const Dropdown = struct {
    options: []const []const u8,
    selected: usize = 0,
    highlighted: usize = 0,
    open: bool = false,
    hovered: bool = false,
    hovered_item: ?usize = null,
    focused: bool = false,
    disabled: bool = false,
    max_visible: u16 = 6,
    scroll_offset: usize = 0,
    placeholder: []const u8 = "Select...",
    style: Style = .{},
    hover_style: Style = .{ .fg = StyleColor.fromRgb(0xE2, 0xE8, 0xF0), .bold = true },
    focused_style: Style = .{ .fg = StyleColor.fromRgb(0x60, 0xA5, 0xFA), .bold = true },
    highlight_style: Style = .{ .fg = StyleColor.fromRgb(0x60, 0xA5, 0xFA), .bold = true, .reverse = true },
    selected_item_style: Style = .{ .fg = StyleColor.fromRgb(0x34, 0xD3, 0x99), .bold = true },
    border_style: Style = .{ .fg = StyleColor.fromRgb(0x47, 0x55, 0x69) },
    disabled_style: Style = .{ .dim = true },

    pub const Options = struct {
        selected: usize = 0,
        highlighted: usize = 0,
        open: bool = false,
        hovered: bool = false,
        hovered_item: ?usize = null,
        focused: bool = false,
        disabled: bool = false,
        max_visible: u16 = 6,
        placeholder: []const u8 = "Select...",
        style: Style = .{},
        hover_style: Style = .{ .fg = StyleColor.fromRgb(0xE2, 0xE8, 0xF0), .bold = true },
        focused_style: Style = .{ .fg = StyleColor.fromRgb(0x60, 0xA5, 0xFA), .bold = true },
        highlight_style: Style = .{ .fg = StyleColor.fromRgb(0x60, 0xA5, 0xFA), .bold = true, .reverse = true },
        selected_item_style: Style = .{ .fg = StyleColor.fromRgb(0x34, 0xD3, 0x99), .bold = true },
        border_style: Style = .{ .fg = StyleColor.fromRgb(0x47, 0x55, 0x69) },
        disabled_style: Style = .{ .dim = true },
    };

    pub const Action = union(enum) {
        none,
        opened,
        closed,
        highlighted: usize,
        selected: usize,
    };

    pub fn init(options: []const []const u8, opts: Options) Dropdown {
        const clamped_sel = if (options.len == 0) 0 else @min(opts.selected, options.len - 1);
        const clamped_hi = if (options.len == 0) 0 else @min(opts.highlighted, options.len - 1);
        var dd: Dropdown = .{
            .options = options,
            .selected = clamped_sel,
            .highlighted = if (opts.open) clamped_hi else clamped_sel,
            .open = opts.open and options.len > 0 and !opts.disabled,
            .hovered = opts.hovered,
            .hovered_item = opts.hovered_item,
            .focused = opts.focused,
            .disabled = opts.disabled,
            .max_visible = opts.max_visible,
            .scroll_offset = 0,
            .placeholder = opts.placeholder,
            .style = opts.style,
            .hover_style = opts.hover_style,
            .focused_style = opts.focused_style,
            .highlight_style = opts.highlight_style,
            .selected_item_style = opts.selected_item_style,
            .border_style = opts.border_style,
            .disabled_style = opts.disabled_style,
        };
        dd.ensureHighlightedVisible();
        return dd;
    }

    pub fn selectedOption(self: *const Dropdown) ?[]const u8 {
        if (self.options.len == 0 or self.selected >= self.options.len) return null;
        return self.options[self.selected];
    }

    pub fn visibleCount(self: *const Dropdown) usize {
        if (!self.open or self.options.len == 0 or self.max_visible == 0) return 0;
        return @min(self.options.len, @as(usize, self.max_visible));
    }

    /// Ensure `scroll_offset` keeps `highlighted` inside the visible option window.
    pub fn ensureHighlightedVisible(self: *Dropdown) void {
        const vis: usize = @min(self.options.len, @as(usize, self.max_visible));
        if (vis == 0 or self.options.len == 0) {
            self.scroll_offset = 0;
            return;
        }
        const max_offset = self.options.len -| vis;
        if (self.scroll_offset > max_offset) {
            self.scroll_offset = max_offset;
        }
        if (self.highlighted < self.scroll_offset) {
            self.scroll_offset = self.highlighted;
        } else if (self.highlighted >= self.scroll_offset + vis) {
            self.scroll_offset = self.highlighted - vis + 1;
        }
    }

    /// Toggle dropdown open/closed state when enabled.
    pub fn toggle(self: *Dropdown) Action {
        if (self.disabled) return .none;
        if (self.open) {
            self.open = false;
            self.hovered_item = null;
            return .closed;
        }
        if (self.options.len == 0) return .none;
        self.open = true;
        self.highlighted = @min(self.selected, self.options.len - 1);
        self.hovered_item = null;
        self.ensureHighlightedVisible();
        return .opened;
    }

    /// Close the dropdown without changing selection.
    pub fn close(self: *Dropdown) void {
        self.open = false;
        self.hovered_item = null;
    }

    /// Select option `idx`, close the dropdown, and return `.{ .selected = idx }`.
    pub fn select(self: *Dropdown, idx: usize) Action {
        if (self.disabled or idx >= self.options.len) return .none;
        self.selected = idx;
        self.highlighted = idx;
        self.open = false;
        self.hovered_item = null;
        self.ensureHighlightedVisible();
        return .{ .selected = idx };
    }

    /// Map a widget-local `local_y` HitMap coordinate to an option index.
    /// `local_y == 0` is the trigger row (returns `null`); `local_y >= 1` maps to
    /// the visible option at `scroll_offset + (local_y - 1)`.
    pub fn itemAtLocalY(self: *const Dropdown, local_y: u16) ?usize {
        if (!self.open or local_y == 0 or self.options.len == 0 or self.max_visible == 0) return null;
        const row: usize = local_y - 1;
        const vis = self.visibleCount();
        if (row >= vis) return null;
        const idx = self.scroll_offset + row;
        if (idx >= self.options.len) return null;
        return idx;
    }

    /// Handle a click at widget-local `local_y`: toggles on row 0, selects on option rows.
    pub fn handleClick(self: *Dropdown, local_y: u16) Action {
        if (self.disabled) return .none;
        if (local_y == 0) return self.toggle();
        if (self.itemAtLocalY(local_y)) |idx| {
            return self.select(idx);
        }
        return .none;
    }

    /// Pure key handler supporting Up/Down/Home/End/Enter/Space/Escape.
    pub fn handleKey(self: *Dropdown, key: Key) Action {
        if (self.disabled or !self.focused) return .none;

        if (!self.open) {
            return switch (key) {
                .enter, .down, .up => self.toggle(),
                .char => |c| if (c == ' ') self.toggle() else .none,
                else => .none,
            };
        }

        switch (key) {
            .escape => {
                self.open = false;
                self.hovered_item = null;
                return .closed;
            },
            .up => {
                if (self.highlighted > 0) {
                    self.highlighted -= 1;
                    self.hovered_item = null;
                    self.ensureHighlightedVisible();
                    return .{ .highlighted = self.highlighted };
                }
                return .none;
            },
            .down => {
                if (self.highlighted + 1 < self.options.len) {
                    self.highlighted += 1;
                    self.hovered_item = null;
                    self.ensureHighlightedVisible();
                    return .{ .highlighted = self.highlighted };
                }
                return .none;
            },
            .home => {
                if (self.options.len > 0 and self.highlighted != 0) {
                    self.highlighted = 0;
                    self.hovered_item = null;
                    self.ensureHighlightedVisible();
                    return .{ .highlighted = 0 };
                }
                return .none;
            },
            .end => {
                if (self.options.len > 0 and self.highlighted != self.options.len - 1) {
                    self.highlighted = self.options.len - 1;
                    self.hovered_item = null;
                    self.ensureHighlightedVisible();
                    return .{ .highlighted = self.highlighted };
                }
                return .none;
            },
            .enter => {
                if (self.options.len == 0) {
                    self.open = false;
                    return .closed;
                }
                return self.select(self.highlighted);
            },
            .char => |c| {
                if (c == ' ') {
                    if (self.options.len == 0) {
                        self.open = false;
                        return .closed;
                    }
                    return self.select(self.highlighted);
                }
                return .none;
            },
            else => return .none,
        }
    }

    /// TEA helper returning `Effect(Msg)` on selection.
    pub fn handleKeyEffect(
        self: *Dropdown,
        comptime Msg: type,
        key: Key,
        on_select: *const fn (usize) Msg,
    ) Effect(Msg) {
        return switch (self.handleKey(key)) {
            .selected => |idx| .{ .dispatch = on_select(idx) },
            else => .none,
        };
    }

    pub fn triggerStyle(self: *const Dropdown) Style {
        if (self.disabled) return self.disabled_style;
        if (self.focused or self.open) return self.focused_style;
        if (self.hovered) return self.hover_style;
        return self.style;
    }

    pub fn measureWidth(self: *const Dropdown) u16 {
        // Trigger: "▸ " + label (2 + cols).
        // Open option row: "│ ▸ " + label + " │" (6 + cols).
        var max_label: usize = layout.utf8ColumnCount(self.placeholder);
        for (self.options) |opt| {
            max_label = @max(max_label, @as(usize, layout.utf8ColumnCount(opt)));
        }
        return @intCast(@min(max_label + 6, 65535));
    }

    pub fn measureHeight(self: *const Dropdown) u16 {
        if (!self.open) return 1;
        return @intCast(@min(1 + self.visibleCount(), 65535));
    }

    pub fn localWidget(self: *const Dropdown) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
        };
    }

    pub fn node(self: *const Dropdown) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .fit = .{} }, .h = .{ .fixed = self.measureHeight() } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn nodeSized(self: *const Dropdown, sizing: layout.Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    fn getPreferredWidth(ptr: *anyopaque) u16 {
        const self: *const Dropdown = @ptrCast(@alignCast(ptr));
        return self.measureWidth();
    }

    fn getPreferredHeight(ptr: *anyopaque, _: u16) u16 {
        const self: *const Dropdown = @ptrCast(@alignCast(ptr));
        return self.measureHeight();
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const self: *const Dropdown = @ptrCast(@alignCast(ptr));
        var commands: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer commands.deinit(allocator);

        if (size.w == 0 or size.h == 0) {
            return commands.toOwnedSlice(allocator);
        }

        // Row 0: trigger ("▸ Selected Option" or "▾ Selected Option")
        const arrow = if (self.open) "▾ " else "▸ ";
        const trigger_label = self.selectedOption() orelse self.placeholder;
        const trig_text = try std.fmt.allocPrint(allocator, "{s}{s}", .{ arrow, trigger_label });
        const trig_shown = layout.sliceToCols(trig_text, size.w).slice;
        const trig_st = self.triggerStyle();
        const trig_has_style = !trig_st.isEmpty();

        try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = 0 } });
        if (trig_has_style) try commands.append(allocator, .{ .set_style = trig_st });
        try commands.append(allocator, .{ .draw_text = .{ .text = trig_shown } });
        if (trig_has_style) try commands.append(allocator, .reset_attributes);

        if (!self.open or size.h <= 1 or self.options.len == 0 or self.max_visible == 0) {
            return commands.toOwnedSlice(allocator);
        }

        const max_rows_avail: usize = @as(usize, size.h) - 1;
        const vis: usize = @min(self.visibleCount(), max_rows_avail);
        if (vis == 0) {
            return commands.toOwnedSlice(allocator);
        }

        var start: usize = self.scroll_offset;
        const max_start = self.options.len -| vis;
        if (start > max_start) start = max_start;

        const use_border = size.w >= 4;
        const inner_w: usize = if (use_border) @as(usize, size.w) - 2 else size.w;
        const border_has_style = !self.border_style.isEmpty();

        for (0..vis) |row_idx| {
            const opt_idx = start + row_idx;
            if (opt_idx >= self.options.len) break;

            const is_last_row = (row_idx + 1 == vis);
            const is_highlighted = opt_idx == self.highlighted;
            const is_selected = opt_idx == self.selected;
            const is_hovered = if (self.hovered_item) |h| h == opt_idx else false;

            const left_border = if (is_last_row) "╰" else "│";
            const right_border = if (is_last_row) "╯" else "│";

            const marker: []const u8 = if (is_highlighted)
                " ▸ "
            else if (is_selected)
                " ✓ "
            else
                "   ";

            const item_st: Style = if (self.disabled)
                self.disabled_style
            else if (is_highlighted)
                self.highlight_style
            else if (is_hovered)
                self.hover_style
            else if (is_selected)
                self.selected_item_style
            else
                self.style;
            const item_has_style = !item_st.isEmpty();

            try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = @intCast(1 + row_idx) } });

            if (use_border) {
                if (border_has_style) try commands.append(allocator, .{ .set_style = self.border_style });
                try commands.append(allocator, .{ .draw_text = .{ .text = left_border } });
                if (border_has_style) try commands.append(allocator, .reset_attributes);
            }

            const raw_item = if (use_border)
                try std.fmt.allocPrint(allocator, "{s}{s}", .{ marker, self.options[opt_idx] })
            else
                self.options[opt_idx];

            const sliced = layout.sliceToCols(raw_item, inner_w);
            const pad_cols = inner_w -| sliced.cols;

            if (item_has_style) try commands.append(allocator, .{ .set_style = item_st });
            if (pad_cols > 0 and use_border) {
                const padded = try allocator.alloc(u8, sliced.slice.len + pad_cols);
                @memcpy(padded[0..sliced.slice.len], sliced.slice);
                @memset(padded[sliced.slice.len..], ' ');
                try commands.append(allocator, .{ .draw_text = .{ .text = padded } });
            } else {
                try commands.append(allocator, .{ .draw_text = .{ .text = sliced.slice } });
            }
            if (item_has_style) try commands.append(allocator, .reset_attributes);

            if (use_border) {
                if (border_has_style) try commands.append(allocator, .{ .set_style = self.border_style });
                try commands.append(allocator, .{ .draw_text = .{ .text = right_border } });
                if (border_has_style) try commands.append(allocator, .reset_attributes);
            }
        }

        return commands.toOwnedSlice(allocator);
    }
};

// ─────────────────────────────────────────────────────────────
// Tests
// ─────────────────────────────────────────────────────────────

test "Dropdown open, navigate, select, escape, and disabled handling" {
    const opts = [_][]const u8{ "Debug", "ReleaseSafe", "ReleaseFast", "ReleaseSmall" };
    var dd = Dropdown.init(&opts, .{ .focused = true, .max_visible = 3 });

    try std.testing.expect(!dd.open);
    try std.testing.expectEqual(@as(u16, 1), dd.measureHeight());
    try std.testing.expectEqualStrings("Debug", dd.selectedOption().?);

    // Space opens dropdown
    try std.testing.expectEqual(Dropdown.Action.opened, dd.handleKey(.{ .char = ' ' }));
    try std.testing.expect(dd.open);
    try std.testing.expectEqual(@as(u16, 4), dd.measureHeight()); // 1 + min(4, 3)

    // Navigate down past max_visible -> scroll_offset advances
    try std.testing.expectEqual(Dropdown.Action{ .highlighted = 1 }, dd.handleKey(.down));
    try std.testing.expectEqual(Dropdown.Action{ .highlighted = 2 }, dd.handleKey(.down));
    try std.testing.expectEqual(Dropdown.Action{ .highlighted = 3 }, dd.handleKey(.down));
    try std.testing.expectEqual(@as(usize, 1), dd.scroll_offset);

    // Enter selects highlighted and closes
    try std.testing.expectEqual(Dropdown.Action{ .selected = 3 }, dd.handleKey(.enter));
    try std.testing.expect(!dd.open);
    try std.testing.expectEqual(@as(usize, 3), dd.selected);
    try std.testing.expectEqualStrings("ReleaseSmall", dd.selectedOption().?);
    try std.testing.expectEqual(@as(u16, 1), dd.measureHeight());

    // Reopen then Escape closes without changing selection
    try std.testing.expectEqual(Dropdown.Action.opened, dd.handleKey(.enter));
    try std.testing.expectEqual(Dropdown.Action{ .highlighted = 2 }, dd.handleKey(.up));
    try std.testing.expectEqual(Dropdown.Action.closed, dd.handleKey(.escape));
    try std.testing.expect(!dd.open);
    try std.testing.expectEqual(@as(usize, 3), dd.selected);

    // Disabled ignores toggle, select, click, and keys
    dd.disabled = true;
    try std.testing.expectEqual(Dropdown.Action.none, dd.toggle());
    try std.testing.expectEqual(Dropdown.Action.none, dd.select(0));
    try std.testing.expectEqual(Dropdown.Action.none, dd.handleKey(.enter));
    try std.testing.expectEqual(Dropdown.Action.none, dd.handleClick(0));
}

test "Dropdown itemAtLocalY maps trigger and option rows accurately" {
    const opts = [_][]const u8{ "One", "Two", "Three", "Four", "Five" };
    var dd = Dropdown.init(&opts, .{ .max_visible = 3 });

    // Closed: itemAtLocalY always null
    try std.testing.expectEqual(@as(?usize, null), dd.itemAtLocalY(0));
    try std.testing.expectEqual(@as(?usize, null), dd.itemAtLocalY(1));

    // Open via click on row 0
    try std.testing.expectEqual(Dropdown.Action.opened, dd.handleClick(0));
    try std.testing.expectEqual(@as(?usize, null), dd.itemAtLocalY(0));
    try std.testing.expectEqual(@as(?usize, 0), dd.itemAtLocalY(1));
    try std.testing.expectEqual(@as(?usize, 1), dd.itemAtLocalY(2));
    try std.testing.expectEqual(@as(?usize, 2), dd.itemAtLocalY(3));
    try std.testing.expectEqual(@as(?usize, null), dd.itemAtLocalY(4));

    // Click row 2 selects index 1 ("Two") and closes
    try std.testing.expectEqual(Dropdown.Action{ .selected = 1 }, dd.handleClick(2));
    try std.testing.expect(!dd.open);
    try std.testing.expectEqual(@as(usize, 1), dd.selected);
}

test "Dropdown renders closed and open states and survives degenerate sizes and empty options" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const opts = [_][]const u8{ "Alpha", "Beta", "Gamma" };
    var dd = Dropdown.init(&opts, .{ .selected = 1, .focused = true });

    // Closed render
    const closed_cmds = try dd.localWidget().view(.{ .w = 20, .h = 1 }, alloc);
    var saw_closed_trigger = false;
    for (closed_cmds) |cmd| {
        if (cmd == .draw_text and std.mem.eql(u8, cmd.draw_text.text, "▸ Beta")) {
            saw_closed_trigger = true;
        }
    }
    try std.testing.expect(saw_closed_trigger);

    // Open render
    _ = dd.toggle();
    const open_cmds = try dd.localWidget().view(.{ .w = 20, .h = 4 }, alloc);
    var saw_open_trigger = false;
    var saw_border = false;
    for (open_cmds) |cmd| {
        if (cmd == .draw_text) {
            if (std.mem.eql(u8, cmd.draw_text.text, "▾ Beta")) saw_open_trigger = true;
            if (std.mem.eql(u8, cmd.draw_text.text, "╰")) saw_border = true;
        }
    }
    try std.testing.expect(saw_open_trigger);
    try std.testing.expect(saw_border);

    // Degenerate sizes
    const sizes = [_]LayoutSize{
        .{ .w = 0, .h = 0 },
        .{ .w = 1, .h = 1 },
        .{ .w = 2, .h = 2 },
        .{ .w = 3, .h = 3 },
    };
    for (sizes) |sz| {
        const c = try dd.localWidget().view(sz, alloc);
        if (sz.w == 0 or sz.h == 0) {
            try std.testing.expectEqual(@as(usize, 0), c.len);
        } else {
            try std.testing.expect(c.len > 0);
        }
    }

    // Empty options
    const empty_opts = [_][]const u8{};
    var empty_dd = Dropdown.init(&empty_opts, .{ .focused = true });
    try std.testing.expectEqual(@as(?[]const u8, null), empty_dd.selectedOption());
    try std.testing.expectEqual(Dropdown.Action.none, empty_dd.toggle());
    try std.testing.expectEqual(Dropdown.Action.none, empty_dd.handleKey(.enter));
    const empty_cmds = try empty_dd.localWidget().view(.{ .w = 15, .h = 1 }, alloc);
    try std.testing.expect(empty_cmds.len > 0); // renders placeholder
}

test "Dropdown.nodeSized applies custom sizing" {
    const opts = [_][]const u8{ "A", "B" };
    const dd = Dropdown.init(&opts, .{});
    const custom: layout.Sizing = .{ .w = .{ .fixed = 18 }, .h = .{ .fixed = 1 } };
    const n = dd.nodeSized(custom);
    try std.testing.expectEqual(custom, n.sizing);
    try std.testing.expect(n.content == .local_widget);
}
