const std = @import("std");

/// Pure data structure representing drawing operations
pub const DrawCommand = union(enum) {
    move_cursor: struct { x: u16, y: u16 },
    draw_text: struct { text: []const u8 },
    draw_box: struct { 
        x: u16, 
        y: u16, 
        width: u16, 
        height: u16, 
        style: BoxStyle,
    },
    draw_line: struct {
        x: u16,
        y: u16,
        length: u16,
        direction: Direction,
        style: LineStyle,
    },
    set_color: struct { fg: ?Color, bg: ?Color },
    set_style: Style,
    reset_attributes,
    clear_screen,
    clear_line,
    flush,
    show_cursor: struct { visible: bool },
    /// Alpha-blend already-rendered cells inside a rectangle toward `color`
    /// (`alpha` in `0.0..1.0`). When `clear_glyphs` is true, replaces underlying
    /// block/text glyphs with spaces on top of the blended background for a
    /// frosted-glass translucent panel.
    tint_rect: struct {
        x: u16,
        y: u16,
        width: u16,
        height: u16,
        color: u32 = 0x0A0E14,
        alpha: f32 = 0.62,
        clear_glyphs: bool = true,
    },
    /// When `true`, `draw_text` with default `bg` preserves the existing cell `bg`
    /// so text and borders float cleanly over a `tint_rect` frosted-glass backdrop.
    set_preserve_bg: bool,
};

/// Linearly blend two 24-bit RGB colors (`0xRRGGBB`) by `alpha` in `[0, 1]`.
pub fn blendRgb(src: u32, dst: u32, alpha: f32) u32 {
    const a = std.math.clamp(alpha, 0.0, 1.0);
    const inv = 1.0 - a;
    const sr: f32 = @floatFromInt((src >> 16) & 0xFF);
    const sg: f32 = @floatFromInt((src >> 8) & 0xFF);
    const sb: f32 = @floatFromInt(src & 0xFF);
    const dr: f32 = @floatFromInt((dst >> 16) & 0xFF);
    const dg: f32 = @floatFromInt((dst >> 8) & 0xFF);
    const db: f32 = @floatFromInt(dst & 0xFF);
    const r: u32 = @intFromFloat(std.math.clamp(sr * inv + dr * a, 0.0, 255.0));
    const g: u32 = @intFromFloat(std.math.clamp(sg * inv + dg * a, 0.0, 255.0));
    const b: u32 = @intFromFloat(std.math.clamp(sb * inv + db * a, 0.0, 255.0));
    return (r << 16) | (g << 8) | b;
}

/// Extract the effective visual RGB of an already-rendered cell for frosted-glass
/// compositing (blending `fg` and `bg` 50/50 when a non-space glyph like `▀`/octant
/// is present so high-res fractal pixels melt smoothly into the glass).
pub fn cellEffectiveRgb(ch: u32, fg: u32, bg: u32, fallback: u32) u32 {
    const has_fg = (fg != DEFAULT_COLOR_U32);
    const has_bg = (bg != DEFAULT_COLOR_U32);
    const has_glyph = (ch != 0 and ch != ' ');
    if (has_glyph and has_fg and has_bg) {
        return blendRgb(bg, fg, 0.5);
    }
    if (has_bg) return bg;
    if (has_glyph and has_fg) return fg;
    return fallback;
}

pub const Direction = enum {
    horizontal,
    vertical,
};

pub const LineStyle = enum {
    single,
    double,
    dotted,
    heavy,
};

pub const BoxStyle = enum {
    square,
    rounded,
    single,
    double,
    dotted,
    heavy,
};

pub const Color = enum(u8) {
    black = 0,
    blue = 1,
    green = 2,
    cyan = 3,
    red = 4,
    magenta = 5,
    brown = 6,
    light_gray = 7,
    dark_gray = 8,
    light_blue = 9,
    light_green = 10,
    light_cyan = 11,
    light_red = 12,
    light_magenta = 13,
    yellow = 14,
    white = 15,
};

/// Sentinel value matching thermite.DEFAULT_COLOR ("use terminal's default color")
pub const DEFAULT_COLOR_U32: u32 = 0xFFFFFFFF;

/// Rich color value supporting terminal default, 24-bit RGB, or 16-color ANSI palette
pub const StyleColor = union(enum) {
    default,
    rgb: u32,
    ansi: Color,

    pub fn fromRgb(r: u8, g: u8, b: u8) StyleColor {
        return .{ .rgb = (@as(u32, r) << 16) | (@as(u32, g) << 8) | @as(u32, b) };
    }

    pub fn toU32(self: StyleColor) u32 {
        return switch (self) {
            .default => DEFAULT_COLOR_U32,
            .rgb => |v| v & 0x00FFFFFF,
            .ansi => |c| switch (c) {
                .black => 0x000000,
                .blue => 0x0000AA,
                .green => 0x00AA00,
                .cyan => 0x00AAAA,
                .red => 0xAA0000,
                .magenta => 0xAA00AA,
                .brown => 0xAA5500,
                .light_gray => 0xAAAAAA,
                .dark_gray => 0x555555,
                .light_blue => 0x5555FF,
                .light_green => 0x55FF55,
                .light_cyan => 0x55FFFF,
                .light_red => 0xFF5555,
                .light_magenta => 0xFF55FF,
                .yellow => 0xFFFF55,
                .white => 0xFFFFFF,
            },
        };
    }
};

/// Rich text/cell style combining foreground/background colors and SGR attributes
pub const Style = struct {
    fg: ?StyleColor = null,
    bg: ?StyleColor = null,
    bold: bool = false,
    dim: bool = false,
    italic: bool = false,
    underline: bool = false,
    reverse: bool = false,

    pub fn isEmpty(self: Style) bool {
        return self.fg == null and
            self.bg == null and
            !self.bold and
            !self.dim and
            !self.italic and
            !self.underline and
            !self.reverse;
    }
};

/// Convert widgets to draw commands (pure function)
pub fn widgetToCommands(widget: anytype, allocator: std.mem.Allocator) ![]DrawCommand {
    _ = widget;
    var commands: std.ArrayListUnmanaged(DrawCommand) = .empty;
    errdefer commands.deinit(allocator);

    // This will be expanded to handle different widget types
    // For now, just a placeholder
    try commands.append(allocator, .clear_screen);

    return commands.toOwnedSlice(allocator);
}

test "StyleColor conversions" {
    try std.testing.expectEqual(@as(u32, 0xFFFFFFFF), (StyleColor{ .default = {} }).toU32());
    try std.testing.expectEqual(@as(u32, 0x123456), StyleColor.fromRgb(0x12, 0x34, 0x56).toU32());
    try std.testing.expectEqual(@as(u32, 0xFF5555), (StyleColor{ .ansi = .light_red }).toU32());
    try std.testing.expectEqual(@as(u32, 0xFFFFFF), (StyleColor{ .ansi = .white }).toU32());
}

test "Style defaults and DrawCommand.set_style" {
    const empty_style: Style = .{};
    try std.testing.expect(empty_style.isEmpty());

    const bold_red: Style = .{
        .fg = StyleColor.fromRgb(255, 0, 0),
        .bold = true,
    };
    try std.testing.expect(!bold_red.isEmpty());

    const cmd: DrawCommand = .{ .set_style = bold_red };
    try std.testing.expect(cmd == .set_style);
    try std.testing.expect(cmd.set_style.bold);
}