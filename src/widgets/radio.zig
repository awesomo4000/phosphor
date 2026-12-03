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

/// Single-choice radio button group supporting vertical and horizontal layouts,
/// keyboard navigation, and layout-driven HitMap click hit-testing.
pub const RadioGroup = struct {
    pub const Orientation = enum {
        vertical,
        horizontal,
    };

    options: []const []const u8,
    orientation: Orientation = .vertical,
    selected: usize = 0,
    hovered: ?usize = null,
    focused: bool = false,
    disabled: bool = false,
    /// Horizontal spacing (in columns) between options when `orientation == .horizontal`.
    gap: u16 = 2,
    style: Style = .{},
    selected_style: Style = .{ .fg = StyleColor.fromRgb(0x34, 0xD3, 0x99), .bold = true },
    hover_style: Style = .{ .fg = StyleColor.fromRgb(0xE2, 0xE8, 0xF0), .bold = true },
    focused_style: Style = .{ .fg = StyleColor.fromRgb(0x60, 0xA5, 0xFA), .bold = true, .underline = true },
    disabled_style: Style = .{ .dim = true },

    pub const Options = struct {
        orientation: Orientation = .vertical,
        selected: usize = 0,
        hovered: ?usize = null,
        focused: bool = false,
        disabled: bool = false,
        gap: u16 = 2,
        style: Style = .{},
        selected_style: Style = .{ .fg = StyleColor.fromRgb(0x34, 0xD3, 0x99), .bold = true },
        hover_style: Style = .{ .fg = StyleColor.fromRgb(0xE2, 0xE8, 0xF0), .bold = true },
        focused_style: Style = .{ .fg = StyleColor.fromRgb(0x60, 0xA5, 0xFA), .bold = true, .underline = true },
        disabled_style: Style = .{ .dim = true },
    };

    pub const Action = union(enum) {
        none,
        changed: usize,
        confirmed: usize,
    };

    pub fn init(options: []const []const u8, opts: Options) RadioGroup {
        const clamped = if (options.len == 0) 0 else @min(opts.selected, options.len - 1);
        return .{
            .options = options,
            .orientation = opts.orientation,
            .selected = clamped,
            .hovered = opts.hovered,
            .focused = opts.focused,
            .disabled = opts.disabled,
            .gap = opts.gap,
            .style = opts.style,
            .selected_style = opts.selected_style,
            .hover_style = opts.hover_style,
            .focused_style = opts.focused_style,
            .disabled_style = opts.disabled_style,
        };
    }

    pub fn selectedOption(self: *const RadioGroup) ?[]const u8 {
        if (self.options.len == 0 or self.selected >= self.options.len) return null;
        return self.options[self.selected];
    }

    /// Select option `idx` if valid and enabled.
    pub fn select(self: *RadioGroup, idx: usize) Action {
        if (self.disabled or idx >= self.options.len) return .none;
        if (self.selected == idx) return .none;
        self.selected = idx;
        self.hovered = null;
        return .{ .changed = idx };
    }

    /// Map a widget-local `(local_x, local_y)` HitMap coordinate to an option index.
    pub fn optionAtLocalPos(self: *const RadioGroup, local_x: u16, local_y: u16) ?usize {
        if (self.options.len == 0) return null;
        switch (self.orientation) {
            .vertical => {
                if (local_y >= self.options.len) return null;
                return local_y;
            },
            .horizontal => {
                if (local_y != 0) return null;
                var cur: usize = 0;
                for (self.options, 0..) |opt, i| {
                    if (i > 0) cur += self.gap;
                    const opt_w = optionCols(opt);
                    if (local_x >= cur and local_x < cur + opt_w) return i;
                    cur += opt_w;
                }
                return null;
            },
        }
    }

    /// Handle a click at widget-local `(local_x, local_y)` coordinates.
    pub fn handleClick(self: *RadioGroup, local_x: u16, local_y: u16) Action {
        if (self.disabled) return .none;
        const idx = self.optionAtLocalPos(local_x, local_y) orelse return .none;
        return self.select(idx);
    }

    /// Pure key handler supporting Up/Down/Left/Right/Home/End/Enter/Space.
    pub fn handleKey(self: *RadioGroup, key: Key) Action {
        if (self.disabled or !self.focused or self.options.len == 0) return .none;

        const prev = self.selected;
        switch (key) {
            .up, .left => {
                if (self.selected > 0) self.selected -= 1;
            },
            .down, .right => {
                if (self.selected + 1 < self.options.len) self.selected += 1;
            },
            .home => {
                self.selected = 0;
            },
            .end => {
                self.selected = self.options.len - 1;
            },
            .enter => {
                return .{ .confirmed = self.selected };
            },
            .char => |c| {
                if (c == ' ') return .{ .confirmed = self.selected };
                return .none;
            },
            else => return .none,
        }

        if (self.selected != prev) {
            self.hovered = null;
            return .{ .changed = self.selected };
        }
        return .none;
    }

    /// TEA helper returning `Effect(Msg)` on selection change or confirmation.
    pub fn handleKeyEffect(
        self: *RadioGroup,
        comptime Msg: type,
        key: Key,
        callbacks: struct {
            on_change: ?*const fn (usize) Msg = null,
            on_confirm: ?*const fn (usize) Msg = null,
        },
    ) Effect(Msg) {
        return switch (self.handleKey(key)) {
            .none => .none,
            .changed => |idx| if (callbacks.on_change) |f| .{ .dispatch = f(idx) } else .none,
            .confirmed => |idx| if (callbacks.on_confirm) |f| .{ .dispatch = f(idx) } else .none,
        };
    }

    pub fn measureWidth(self: *const RadioGroup) u16 {
        if (self.options.len == 0) return 0;
        switch (self.orientation) {
            .vertical => {
                var max_w: usize = 0;
                for (self.options) |opt| {
                    max_w = @max(max_w, optionCols(opt));
                }
                return @intCast(@min(max_w, 65535));
            },
            .horizontal => {
                var total: usize = 0;
                for (self.options, 0..) |opt, i| {
                    if (i > 0) total += self.gap;
                    total += optionCols(opt);
                }
                return @intCast(@min(total, 65535));
            },
        }
    }

    pub fn measureHeight(self: *const RadioGroup) u16 {
        if (self.options.len == 0) return 0;
        return switch (self.orientation) {
            .vertical => @intCast(@min(self.options.len, 65535)),
            .horizontal => 1,
        };
    }

    pub fn localWidget(self: *const RadioGroup) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
        };
    }

    pub fn node(self: *const RadioGroup) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .fit = .{} }, .h = .{ .fixed = self.measureHeight() } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn nodeSized(self: *const RadioGroup, sizing: layout.Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    fn optionCols(opt: []const u8) usize {
        // "(●)" / "( )" is 3 cols, plus " " + label when non-empty.
        if (opt.len == 0) return 3;
        return 4 + @as(usize, layout.utf8ColumnCount(opt));
    }

    fn indicatorStyleFor(self: *const RadioGroup, idx: usize) Style {
        if (self.disabled) return self.disabled_style;
        if (idx == self.selected) return self.selected_style;
        if (self.hovered) |h| {
            if (h == idx) return self.hover_style;
        }
        return self.style;
    }

    fn labelStyleFor(self: *const RadioGroup, idx: usize) Style {
        if (self.disabled) return self.disabled_style;
        if (idx == self.selected and self.focused) return self.focused_style;
        if (self.hovered) |h| {
            if (h == idx) return self.hover_style;
        }
        if (idx == self.selected) return .{ .bold = true };
        return self.style;
    }

    fn getPreferredWidth(ptr: *anyopaque) u16 {
        const self: *const RadioGroup = @ptrCast(@alignCast(ptr));
        return self.measureWidth();
    }

    fn getPreferredHeight(ptr: *anyopaque, _: u16) u16 {
        const self: *const RadioGroup = @ptrCast(@alignCast(ptr));
        return self.measureHeight();
    }

    fn renderOption(
        self: *const RadioGroup,
        idx: usize,
        max_cols: usize,
        allocator: Allocator,
        commands: *std.ArrayListUnmanaged(DrawCommand),
    ) !usize {
        if (max_cols == 0) return 0;

        const is_selected = idx == self.selected;
        const radio_text = if (is_selected) "(●)" else "( )";
        const radio_slice = layout.sliceToCols(radio_text, max_cols);
        const ind_st = self.indicatorStyleFor(idx);
        const ind_has_style = !ind_st.isEmpty();

        if (ind_has_style) try commands.append(allocator, .{ .set_style = ind_st });
        try commands.append(allocator, .{ .draw_text = .{ .text = radio_slice.slice } });
        if (ind_has_style) try commands.append(allocator, .reset_attributes);

        var used: usize = radio_slice.cols;
        const opt = self.options[idx];
        if (used < max_cols and opt.len > 0) {
            const lbl_st = self.labelStyleFor(idx);
            const lbl_has_style = !lbl_st.isEmpty();
            if (lbl_has_style) try commands.append(allocator, .{ .set_style = lbl_st });
            try commands.append(allocator, .{ .draw_text = .{ .text = " " } });
            used += 1;
            if (used < max_cols) {
                const lbl_slice = layout.sliceToCols(opt, max_cols - used);
                if (lbl_slice.slice.len > 0) {
                    try commands.append(allocator, .{ .draw_text = .{ .text = lbl_slice.slice } });
                    used += lbl_slice.cols;
                }
            }
            if (lbl_has_style) try commands.append(allocator, .reset_attributes);
        }

        return used;
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const self: *const RadioGroup = @ptrCast(@alignCast(ptr));
        var commands: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer commands.deinit(allocator);

        if (size.w == 0 or size.h == 0 or self.options.len == 0) {
            return commands.toOwnedSlice(allocator);
        }

        switch (self.orientation) {
            .vertical => {
                const rows = @min(self.options.len, @as(usize, size.h));
                for (0..rows) |idx| {
                    try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = @intCast(idx) } });
                    _ = try self.renderOption(idx, size.w, allocator, &commands);
                }
            },
            .horizontal => {
                var col: usize = 0;
                try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = 0 } });
                for (0..self.options.len) |idx| {
                    if (col >= size.w) break;
                    if (idx > 0 and self.gap > 0) {
                        const gap_cols = @min(@as(usize, self.gap), size.w - col);
                        if (gap_cols == 0) break;
                        const spaces = try allocator.alloc(u8, gap_cols);
                        @memset(spaces, ' ');
                        try commands.append(allocator, .{ .draw_text = .{ .text = spaces } });
                        col += gap_cols;
                        if (col >= size.w) break;
                    }
                    const used = try self.renderOption(idx, size.w - col, allocator, &commands);
                    col += used;
                }
            },
        }

        return commands.toOwnedSlice(allocator);
    }
};

// ─────────────────────────────────────────────────────────────
// Tests
// ─────────────────────────────────────────────────────────────

test "RadioGroup navigation, confirmation, and disabled state" {
    const opts = [_][]const u8{ "Small", "Medium", "Large" };
    var rg = RadioGroup.init(&opts, .{ .focused = true });

    try std.testing.expectEqual(@as(usize, 0), rg.selected);
    try std.testing.expectEqualStrings("Small", rg.selectedOption().?);
    try std.testing.expectEqual(@as(u16, 10), rg.measureWidth()); // "(●) Medium"
    try std.testing.expectEqual(@as(u16, 3), rg.measureHeight());

    // Down / Right / Up / Left / End / Home
    try std.testing.expectEqual(RadioGroup.Action{ .changed = 1 }, rg.handleKey(.down));
    try std.testing.expectEqual(RadioGroup.Action{ .changed = 2 }, rg.handleKey(.right));
    try std.testing.expectEqual(RadioGroup.Action.none, rg.handleKey(.down)); // clamped
    try std.testing.expectEqual(RadioGroup.Action{ .changed = 1 }, rg.handleKey(.left));
    try std.testing.expectEqual(RadioGroup.Action{ .changed = 0 }, rg.handleKey(.home));
    try std.testing.expectEqual(RadioGroup.Action{ .changed = 2 }, rg.handleKey(.end));

    // Enter & Space confirm current selection
    try std.testing.expectEqual(RadioGroup.Action{ .confirmed = 2 }, rg.handleKey(.enter));
    try std.testing.expectEqual(RadioGroup.Action{ .confirmed = 2 }, rg.handleKey(.{ .char = ' ' }));

    // Disabled blocks all keys and clicks
    rg.disabled = true;
    try std.testing.expectEqual(RadioGroup.Action.none, rg.handleKey(.up));
    try std.testing.expectEqual(RadioGroup.Action.none, rg.handleKey(.enter));
    try std.testing.expectEqual(RadioGroup.Action.none, rg.handleClick(0, 0));
    try std.testing.expectEqual(@as(usize, 2), rg.selected);
}

test "RadioGroup optionAtLocalPos works for vertical and horizontal orientations" {
    const opts = [_][]const u8{ "Red", "Green", "Blue" };

    // Vertical: row index maps directly to option
    const v_rg = RadioGroup.init(&opts, .{ .orientation = .vertical });
    try std.testing.expectEqual(@as(?usize, 0), v_rg.optionAtLocalPos(0, 0));
    try std.testing.expectEqual(@as(?usize, 1), v_rg.optionAtLocalPos(4, 1));
    try std.testing.expectEqual(@as(?usize, 2), v_rg.optionAtLocalPos(2, 2));
    try std.testing.expectEqual(@as(?usize, null), v_rg.optionAtLocalPos(0, 3));

    // Horizontal: "(●) Red" (7) + gap(2) + "( ) Green" (9) + gap(2) + "( ) Blue" (8) = 28
    var h_rg = RadioGroup.init(&opts, .{ .orientation = .horizontal, .gap = 2 });
    try std.testing.expectEqual(@as(u16, 28), h_rg.measureWidth());
    try std.testing.expectEqual(@as(u16, 1), h_rg.measureHeight());
    try std.testing.expectEqual(@as(?usize, 0), h_rg.optionAtLocalPos(0, 0));
    try std.testing.expectEqual(@as(?usize, 0), h_rg.optionAtLocalPos(6, 0));
    try std.testing.expectEqual(@as(?usize, null), h_rg.optionAtLocalPos(7, 0)); // gap
    try std.testing.expectEqual(@as(?usize, null), h_rg.optionAtLocalPos(8, 0)); // gap
    try std.testing.expectEqual(@as(?usize, 1), h_rg.optionAtLocalPos(9, 0));
    try std.testing.expectEqual(@as(?usize, 1), h_rg.optionAtLocalPos(17, 0));
    try std.testing.expectEqual(@as(?usize, 2), h_rg.optionAtLocalPos(20, 0));
    try std.testing.expectEqual(@as(?usize, null), h_rg.optionAtLocalPos(0, 1)); // wrong row

    // Click selects via HitMap coords
    try std.testing.expectEqual(RadioGroup.Action{ .changed = 1 }, h_rg.handleClick(10, 0));
    try std.testing.expectEqual(@as(usize, 1), h_rg.selected);
}

test "RadioGroup renders cleanly and survives degenerate sizes and empty options" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const opts = [_][]const u8{ "Alpha", "Beta" };
    const v_rg = RadioGroup.init(&opts, .{ .selected = 1, .focused = true });
    const cmds = try v_rg.localWidget().view(.{ .w = 20, .h = 2 }, alloc);

    var saw_unselected = false;
    var saw_selected = false;
    for (cmds) |cmd| {
        if (cmd == .draw_text) {
            if (std.mem.eql(u8, cmd.draw_text.text, "( )")) saw_unselected = true;
            if (std.mem.eql(u8, cmd.draw_text.text, "(●)")) saw_selected = true;
        }
    }
    try std.testing.expect(saw_unselected);
    try std.testing.expect(saw_selected);

    // Degenerate sizes for both orientations
    const h_rg = RadioGroup.init(&opts, .{ .orientation = .horizontal, .selected = 0 });
    const sizes = [_]LayoutSize{
        .{ .w = 0, .h = 0 },
        .{ .w = 1, .h = 1 },
        .{ .w = 2, .h = 2 },
        .{ .w = 3, .h = 3 },
    };
    for (sizes) |sz| {
        const cv = try v_rg.localWidget().view(sz, alloc);
        const ch = try h_rg.localWidget().view(sz, alloc);
        if (sz.w == 0 or sz.h == 0) {
            try std.testing.expectEqual(@as(usize, 0), cv.len);
            try std.testing.expectEqual(@as(usize, 0), ch.len);
        } else {
            try std.testing.expect(cv.len > 0);
            try std.testing.expect(ch.len > 0);
        }
    }

    // Empty options
    const empty_opts = [_][]const u8{};
    var empty_rg = RadioGroup.init(&empty_opts, .{ .focused = true });
    try std.testing.expectEqual(@as(?[]const u8, null), empty_rg.selectedOption());
    try std.testing.expectEqual(@as(?usize, null), empty_rg.optionAtLocalPos(0, 0));
    try std.testing.expectEqual(RadioGroup.Action.none, empty_rg.handleKey(.down));
    const empty_cmds = try empty_rg.localWidget().view(.{ .w = 10, .h = 3 }, alloc);
    try std.testing.expectEqual(@as(usize, 0), empty_cmds.len);
}

test "RadioGroup.nodeSized applies custom sizing" {
    const opts = [_][]const u8{ "A", "B" };
    const rg = RadioGroup.init(&opts, .{});
    const custom: layout.Sizing = .{ .w = .{ .fixed = 16 }, .h = .{ .fixed = 2 } };
    const n = rg.nodeSized(custom);
    try std.testing.expectEqual(custom, n.sizing);
    try std.testing.expect(n.content == .local_widget);
}
