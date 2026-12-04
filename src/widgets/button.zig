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
const StyleColor = render_commands.StyleColor;
const Effect = effect_mod.Effect;

/// Interactive button widget supporting multiple visual styles (`compact`, `pill`,
/// `ghost`, `rounded`, `textual`), semantic variants, and focused/hovered/pressed/disabled states.
pub const Button = struct {
    /// Visual presentation style of the button.
    pub const Kind = enum {
        /// Classic 1-row inline button: `[ Label ]` (default, 100% backward-compatible).
        compact,
        /// 1-row solid pill button with half-block endcaps: `▐ Label ▌`.
        pill,
        /// 1-row borderless minimalist button that highlights on hover/focus.
        ghost,
        /// 3-row minimalist transparent-background button with thin rounded borders (`╭─╮` / `│ │` / `╰─╯`).
        rounded,
        /// 3-row Textual-style beveled block button with top highlight (`▀`), solid body, and bottom shadow (`▄`).
        textual,
    };

    /// Semantic color variant used by `textual`, `rounded`, and `pill` styles.
    pub const Variant = enum {
        default,
        primary,
        success,
        warning,
        danger,

        pub fn baseRgb(self: Variant) u32 {
            return switch (self) {
                .default => 0x3A4150,
                .primary => 0x2463EB,
                .success => 0x1E8E5A,
                .warning => 0xC98218,
                .danger => 0xC93648,
            };
        }

        pub fn accentRgb(self: Variant) u32 {
            return switch (self) {
                .default => 0x94A3B8,
                .primary => 0x60A5FA,
                .success => 0x34D399,
                .warning => 0xFBBF24,
                .danger => 0xFB7185,
            };
        }
    };

    label: []const u8,
    kind: Kind = .compact,
    variant: Variant = .default,
    /// Optional custom RGB accent override (0xRRGGBB) for `textual` / `rounded` / `pill`.
    color: ?u32 = null,
    /// Optional minimum width in columns (0 = auto-fit label).
    min_width: u16 = 0,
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
        kind: Kind = .compact,
        variant: Variant = .default,
        color: ?u32 = null,
        min_width: u16 = 0,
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
            .kind = opts.kind,
            .variant = opts.variant,
            .color = opts.color,
            .min_width = opts.min_width,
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
            .sizing = .{ .w = .{ .fit = .{} }, .h = .{ .fixed = self.measureHeight() } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn nodeSized(self: *const Button, sizing: layout.Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn measureWidth(self: *const Button) u16 {
        const label_cols: usize = unicode.strWidth(self.label);
        const pad: usize = switch (self.kind) {
            .compact, .pill, .ghost => 4, // "[ " + label + " ]" or "▐ " + label + " ▌"
            .rounded => 6, // "╭  " + label + "  ╮"
            .textual => 6, // "   " + label + "   "
        };
        const min_w: usize = if (self.min_width > 0)
            self.min_width
        else if (self.kind == .textual)
            12
        else
            0;
        return @intCast(@min(@max(label_cols + pad, min_w), 65535));
    }

    pub fn measureHeight(self: *const Button) u16 {
        return switch (self.kind) {
            .compact, .pill, .ghost => 1,
            .rounded, .textual => 3,
        };
    }

    fn getPreferredWidth(ptr: *anyopaque) u16 {
        const self: *const Button = @ptrCast(@alignCast(ptr));
        return self.measureWidth();
    }

    fn getPreferredHeight(ptr: *anyopaque, _: u16) u16 {
        const self: *const Button = @ptrCast(@alignCast(ptr));
        return self.measureHeight();
    }

    fn adjustRgb(rgb: u32, delta: i16) u32 {
        const r: i16 = @intCast((rgb >> 16) & 0xFF);
        const g: i16 = @intCast((rgb >> 8) & 0xFF);
        const b: i16 = @intCast(rgb & 0xFF);
        const nr: u32 = @intCast(std.math.clamp(r + delta, 0, 255));
        const ng: u32 = @intCast(std.math.clamp(g + delta, 0, 255));
        const nb: u32 = @intCast(std.math.clamp(b + delta, 0, 255));
        return (nr << 16) | (ng << 8) | nb;
    }

    fn blendDark(rgb: u32, factor_num: u32, factor_den: u32) u32 {
        const r = (((rgb >> 16) & 0xFF) * factor_num) / factor_den;
        const g = (((rgb >> 8) & 0xFF) * factor_num) / factor_den;
        const b = ((rgb & 0xFF) * factor_num) / factor_den;
        return (r << 16) | (g << 8) | b;
    }

    fn blendTowardWhite(rgb: u32, amount_num: u32, amount_den: u32) u32 {
        const r = (rgb >> 16) & 0xFF;
        const g = (rgb >> 8) & 0xFF;
        const b = rgb & 0xFF;
        const nr = r + ((255 - r) * amount_num) / amount_den;
        const ng = g + ((255 - g) * amount_num) / amount_den;
        const nb = b + ((255 - b) * amount_num) / amount_den;
        return (nr << 16) | (ng << 8) | nb;
    }

    fn isLightRgb(rgb: u32) bool {
        const r = (rgb >> 16) & 0xFF;
        const g = (rgb >> 8) & 0xFF;
        const b = rgb & 0xFF;
        // Perceived luminance (Rec. 601 integer approximation)
        return (r * 299 + g * 587 + b * 114) > 155_000;
    }

    fn resolvedBaseRgb(self: *const Button) u32 {
        return self.color orelse self.variant.baseRgb();
    }

    fn resolvedAccentRgb(self: *const Button) u32 {
        return self.color orelse self.variant.accentRgb();
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const self: *const Button = @ptrCast(@alignCast(ptr));
        var commands: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer commands.deinit(allocator);

        if (size.w == 0 or size.h == 0) {
            return commands.toOwnedSlice(allocator);
        }

        switch (self.kind) {
            .compact => try self.renderCompact(size, allocator, &commands),
            .pill => try self.renderPill(size, allocator, &commands),
            .ghost => try self.renderGhost(size, allocator, &commands),
            .rounded => {
                if (size.h < 3 or size.w < 4) {
                    try self.renderCompact(size, allocator, &commands);
                } else {
                    try self.renderRounded(size, allocator, &commands);
                }
            },
            .textual => {
                if (size.h < 3 or size.w < 4) {
                    try self.renderPill(size, allocator, &commands);
                } else {
                    try self.renderTextual(size, allocator, &commands);
                }
            },
        }

        return commands.toOwnedSlice(allocator);
    }

    fn renderCompact(self: *const Button, size: LayoutSize, allocator: Allocator, commands: *std.ArrayListUnmanaged(DrawCommand)) !void {
        const text = try std.fmt.allocPrint(allocator, "[ {s} ]", .{self.label});
        const shown = layout.sliceToCols(text, size.w).slice;
        const st = self.activeStyle();
        const has_style = !st.isEmpty();

        try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = 0 } });
        if (has_style) try commands.append(allocator, .{ .set_style = st });
        try commands.append(allocator, .{ .draw_text = .{ .text = shown } });
        if (has_style) try commands.append(allocator, .reset_attributes);
    }

    fn renderGhost(self: *const Button, size: LayoutSize, allocator: Allocator, commands: *std.ArrayListUnmanaged(DrawCommand)) !void {
        const accent = self.resolvedAccentRgb();
        const text = if (self.focused or self.pressed)
            try std.fmt.allocPrint(allocator, "▸ {s} ◂", .{self.label})
        else
            try std.fmt.allocPrint(allocator, "  {s}  ", .{self.label});
        const shown = layout.sliceToCols(text, size.w).slice;

        const st: Style = if (self.disabled)
            .{ .fg = .{ .rgb = blendDark(accent, 1, 2) }, .dim = true }
        else if (self.pressed)
            .{ .fg = .{ .rgb = adjustRgb(accent, 45) }, .bold = true, .underline = true }
        else if (self.focused)
            .{ .fg = .{ .rgb = accent }, .bold = true }
        else if (self.hovered)
            .{ .fg = .{ .rgb = adjustRgb(accent, 30) }, .underline = true }
        else
            .{ .fg = .{ .rgb = accent } };

        try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = 0 } });
        try commands.append(allocator, .{ .set_style = st });
        try commands.append(allocator, .{ .draw_text = .{ .text = shown } });
        try commands.append(allocator, .reset_attributes);
    }

    fn renderPill(self: *const Button, size: LayoutSize, allocator: Allocator, commands: *std.ArrayListUnmanaged(DrawCommand)) !void {
        const base = self.resolvedBaseRgb();
        const body_rgb: u32 = if (self.disabled)
            blendDark(base, 1, 2)
        else if (self.pressed)
            adjustRgb(base, -22)
        else if (self.focused)
            adjustRgb(base, 26)
        else if (self.hovered)
            adjustRgb(base, 16)
        else
            base;

        const fg_rgb: u32 = if (self.disabled)
            0x7A828E
        else if (isLightRgb(body_rgb))
            0x0E1117
        else
            0xF8FAFC;

        const w: usize = size.w;
        if (w <= 2) {
            try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = 0 } });
            try commands.append(allocator, .{ .set_style = .{ .fg = .{ .rgb = fg_rgb }, .bg = .{ .rgb = body_rgb }, .bold = true } });
            try commands.append(allocator, .{ .draw_text = .{ .text = layout.sliceToCols(self.label, size.w).slice } });
            try commands.append(allocator, .reset_attributes);
            return;
        }

        const inner_w: usize = w - 2;
        const body = try centeredText(allocator, self.label, inner_w);

        try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = 0 } });
        try commands.append(allocator, .{ .set_style = .{ .fg = .{ .rgb = body_rgb } } });
        try commands.append(allocator, .{ .draw_text = .{ .text = "▐" } });
        try commands.append(allocator, .{ .set_style = .{
            .fg = .{ .rgb = fg_rgb },
            .bg = .{ .rgb = body_rgb },
            .bold = !self.disabled,
            .dim = self.disabled,
            .underline = self.focused and !self.disabled,
        } });
        try commands.append(allocator, .{ .draw_text = .{ .text = body } });
        try commands.append(allocator, .{ .set_style = .{ .fg = .{ .rgb = body_rgb } } });
        try commands.append(allocator, .{ .draw_text = .{ .text = "▌" } });
        try commands.append(allocator, .reset_attributes);
    }

    fn renderRounded(self: *const Button, size: LayoutSize, allocator: Allocator, commands: *std.ArrayListUnmanaged(DrawCommand)) !void {
        const accent = self.resolvedAccentRgb();
        const border_rgb: u32 = if (self.disabled)
            blendDark(accent, 1, 2)
        else if (self.pressed)
            adjustRgb(accent, 50)
        else if (self.focused)
            adjustRgb(accent, 35)
        else if (self.hovered)
            adjustRgb(accent, 18)
        else
            blendDark(accent, 3, 4);

        const text_rgb: u32 = if (self.disabled)
            0x6E7681
        else if (self.focused or self.hovered or self.pressed)
            0xF8FAFC
        else
            accent;

        const inner_w: usize = @as(usize, size.w) - 2;
        const top_line = try buildBorderLine(allocator, "╭", "─", "╮", inner_w);
        const bot_line = try buildBorderLine(allocator, "╰", "─", "╯", inner_w);
        const mid_text = try centeredText(allocator, self.label, inner_w);

        const border_style: Style = .{
            .fg = .{ .rgb = border_rgb },
            .bold = (self.focused or self.pressed) and !self.disabled,
            .dim = self.disabled,
        };
        const label_style: Style = .{
            .fg = .{ .rgb = text_rgb },
            .bold = (self.focused or self.hovered or self.pressed) and !self.disabled,
            .dim = self.disabled,
            .underline = self.pressed and !self.disabled,
        };

        // Row 0: ╭────────╮
        try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = 0 } });
        try commands.append(allocator, .{ .set_style = border_style });
        try commands.append(allocator, .{ .draw_text = .{ .text = top_line } });

        // Row 1: │ Label  │
        try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = 1 } });
        try commands.append(allocator, .{ .set_style = border_style });
        try commands.append(allocator, .{ .draw_text = .{ .text = "│" } });
        try commands.append(allocator, .{ .set_style = label_style });
        try commands.append(allocator, .{ .draw_text = .{ .text = mid_text } });
        try commands.append(allocator, .{ .set_style = border_style });
        try commands.append(allocator, .{ .draw_text = .{ .text = "│" } });

        // Row 2: ╰────────╯
        try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = 2 } });
        try commands.append(allocator, .{ .set_style = border_style });
        try commands.append(allocator, .{ .draw_text = .{ .text = bot_line } });
        try commands.append(allocator, .reset_attributes);
    }

    fn renderTextual(self: *const Button, size: LayoutSize, allocator: Allocator, commands: *std.ArrayListUnmanaged(DrawCommand)) !void {
        const base = self.resolvedBaseRgb();
        const body_rgb: u32 = if (self.disabled)
            blendDark(base, 1, 2)
        else if (self.pressed)
            adjustRgb(base, -24)
        else if (self.focused)
            adjustRgb(base, 24)
        else if (self.hovered)
            adjustRgb(base, 14)
        else
            base;

        // Textual `tall` thin 3D bevel: razor-thin 1/8-block upper highlight (`▔`, U+2594)
        // and lower shadow lip (`▁`, U+2581), inverting on press for tactile push-in feel!
        // Blend toward white for specular highlight and darken proportionally for shadow so
        // neutral/dark surfaces (like `.default` slate) pop with crisp 3D depth.
        const hi_rgb = if (self.disabled)
            adjustRgb(body_rgb, 24)
        else
            blendTowardWhite(body_rgb, 36, 100);
        const lo_rgb = if (self.disabled)
            blendDark(body_rgb, 55, 100)
        else
            blendDark(body_rgb, 42, 100);
        const top_bevel = if (self.pressed and !self.disabled) lo_rgb else hi_rgb;
        const bot_bevel = if (self.pressed and !self.disabled) hi_rgb else lo_rgb;

        const fg_rgb: u32 = if (self.disabled)
            0x8B949E
        else if (isLightRgb(body_rgb))
            0x0B0F14
        else
            0xFFFFFF;

        const w: usize = size.w;
        const top_row = try repeatGlyph(allocator, "▔", w);
        const bot_row = try repeatGlyph(allocator, "▁", w);
        const mid_row = try centeredText(allocator, self.label, w);

        // Row 0: upper specular bevel
        try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = 0 } });
        try commands.append(allocator, .{ .set_style = .{
            .fg = .{ .rgb = top_bevel },
            .bg = .{ .rgb = body_rgb },
        } });
        try commands.append(allocator, .{ .draw_text = .{ .text = top_row } });

        // Row 1: solid body with centered bold label
        try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = 1 } });
        try commands.append(allocator, .{ .set_style = .{
            .fg = .{ .rgb = fg_rgb },
            .bg = .{ .rgb = body_rgb },
            .bold = !self.disabled,
            .dim = self.disabled,
            .underline = self.focused and !self.disabled,
        } });
        try commands.append(allocator, .{ .draw_text = .{ .text = mid_row } });

        // Row 2: lower shadow lip
        try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = 2 } });
        try commands.append(allocator, .{ .set_style = .{
            .fg = .{ .rgb = bot_bevel },
            .bg = .{ .rgb = body_rgb },
        } });
        try commands.append(allocator, .{ .draw_text = .{ .text = bot_row } });
        try commands.append(allocator, .reset_attributes);
    }
};

fn repeatGlyph(allocator: Allocator, glyph: []const u8, count: usize) ![]u8 {
    const out = try allocator.alloc(u8, glyph.len * count);
    for (0..count) |i| {
        @memcpy(out[i * glyph.len .. (i + 1) * glyph.len], glyph);
    }
    return out;
}

fn buildBorderLine(allocator: Allocator, left: []const u8, mid: []const u8, right: []const u8, inner_w: usize) ![]u8 {
    const out = try allocator.alloc(u8, left.len + mid.len * inner_w + right.len);
    var pos: usize = 0;
    @memcpy(out[pos .. pos + left.len], left);
    pos += left.len;
    for (0..inner_w) |_| {
        @memcpy(out[pos .. pos + mid.len], mid);
        pos += mid.len;
    }
    @memcpy(out[pos .. pos + right.len], right);
    return out;
}

fn centeredText(allocator: Allocator, text: []const u8, width: usize) ![]u8 {
    const sliced = layout.sliceToCols(text, @intCast(@min(width, 65535)));
    const shown = sliced.slice;
    const cols = sliced.cols;
    const pad_total = width -| cols;
    const pad_left = pad_total / 2;
    const pad_right = pad_total - pad_left;

    const out = try allocator.alloc(u8, pad_left + shown.len + pad_right);
    @memset(out[0..pad_left], ' ');
    @memcpy(out[pad_left .. pad_left + shown.len], shown);
    @memset(out[pad_left + shown.len ..], ' ');
    return out;
}

// ─────────────────────────────────────────────────────────────
// Tests
// ─────────────────────────────────────────────────────────────

test "Button activation via key and click" {
    const Msg = enum { submit };

    var btn = Button.init("Submit", .{ .focused = true });
    try std.testing.expectEqual(@as(u16, 10), btn.measureWidth());
    try std.testing.expectEqual(@as(u16, 1), btn.measureHeight());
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

test "Button kinds (textual, rounded, pill, ghost) render cleanly with zero panics on degenerate sizes" {
    const kinds = [_]Button.Kind{ .compact, .pill, .ghost, .rounded, .textual };
    const variants = [_]Button.Variant{ .default, .primary, .success, .warning, .danger };
    const sizes = [_]LayoutSize{
        .{ .w = 0, .h = 0 },
        .{ .w = 1, .h = 1 },
        .{ .w = 2, .h = 2 },
        .{ .w = 3, .h = 3 },
        .{ .w = 18, .h = 3 },
    };

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    for (kinds) |k| {
        for (variants) |v| {
            const btn = Button.init("Deploy", .{ .kind = k, .variant = v, .hovered = true });
            const expected_h: u16 = if (k == .rounded or k == .textual) 3 else 1;
            try std.testing.expectEqual(expected_h, btn.measureHeight());
            try std.testing.expect(btn.measureWidth() >= 10);

            for (sizes) |sz| {
                const cmds = try btn.localWidget().view(sz, arena.allocator());
                if (sz.w == 0 or sz.h == 0) {
                    try std.testing.expectEqual(@as(usize, 0), cmds.len);
                } else {
                    try std.testing.expect(cmds.len > 0);
                }
            }
        }
    }
}

test "Button.nodeSized applies custom sizing" {
    const btn = Button.init("Run", .{});
    const custom: layout.Sizing = .{ .w = .{ .fixed = 14 }, .h = .{ .fixed = 1 } };
    const n = btn.nodeSized(custom);
    try std.testing.expectEqual(custom, n.sizing);
    try std.testing.expect(n.content == .local_widget);
}
