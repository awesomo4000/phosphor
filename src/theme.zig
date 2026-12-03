const std = @import("std");
const render_commands = @import("render_commands.zig");
const syntax = @import("syntax.zig");

const Style = render_commands.Style;
const SyntaxTheme = syntax.SyntaxTheme;

/// First-class zero-allocation POD color theme for Phosphor applications and widgets.
///
/// All color fields are 24-bit RGB values (`0xRRGGBB`). Helper methods produce
/// ready-to-use `Style` values for text, borders, inputs, and syntax highlighting.
pub const Theme = struct {
    name: []const u8,
    short_name: []const u8,
    tagline: []const u8,

    border: u32,
    accent: u32,
    secondary: u32,
    text: u32,
    muted: u32,
    surface_hover: u32,
    surface_active: u32,
    bar_filled: u32,
    bar_empty: u32,
    success: u32,
    warning: u32,
    danger: u32,

    /// Standard foreground text style.
    pub fn textStyle(self: Theme) Style {
        return .{ .fg = .{ .rgb = self.text & 0x00FFFFFF } };
    }

    /// Muted / secondary metadata text style.
    pub fn mutedStyle(self: Theme) Style {
        return .{ .fg = .{ .rgb = self.muted & 0x00FFFFFF } };
    }

    /// Bold primary accent style for headings, active tabs, and highlights.
    pub fn accentStyle(self: Theme) Style {
        return .{ .fg = .{ .rgb = self.accent & 0x00FFFFFF }, .bold = true };
    }

    /// Secondary accent foreground style.
    pub fn secondaryStyle(self: Theme) Style {
        return .{ .fg = .{ .rgb = self.secondary & 0x00FFFFFF } };
    }

    /// Default unfocused border style.
    pub fn borderStyle(self: Theme) Style {
        return .{ .fg = .{ .rgb = self.border & 0x00FFFFFF } };
    }

    /// Focused / active border style using the theme accent color.
    pub fn focusBorderStyle(self: Theme) Style {
        return .{ .fg = .{ .rgb = self.accent & 0x00FFFFFF } };
    }

    /// Unfocused text-input surface style.
    pub fn inputStyle(self: Theme) Style {
        return .{
            .fg = .{ .rgb = self.text & 0x00FFFFFF },
            .bg = .{ .rgb = self.surface_hover & 0x00FFFFFF },
        };
    }

    /// Focused text-input surface style.
    pub fn inputFocusedStyle(self: Theme) Style {
        return .{
            .fg = .{ .rgb = self.text & 0x00FFFFFF },
            .bg = .{ .rgb = self.surface_active & 0x00FFFFFF },
        };
    }

    /// Derive a cohesive syntax highlighting palette from this theme.
    pub fn toSyntaxTheme(self: Theme) SyntaxTheme {
        return SyntaxTheme.fromAccent(self.accent, self.secondary, self.text, self.muted);
    }

    // ─────────────────────────────────────────────────────────────
    // Built-in Presets
    // ─────────────────────────────────────────────────────────────

    pub const green_phosphor: Theme = .{
        .name = "Green Phosphor",
        .short_name = "Green",
        .tagline = "Classic oscilloscope CRT glow with crisp emerald luminance.",
        .border = 0x26583E,
        .accent = 0x33FF88,
        .secondary = 0x88E8B0,
        .text = 0xD8F8E6,
        .muted = 0x568068,
        .surface_hover = 0x1A1A1A,
        .surface_active = 0x242424,
        .bar_filled = 0x33FF88,
        .bar_empty = 0x1A3324,
        .success = 0x33FF88,
        .warning = 0xFFCC44,
        .danger = 0xFF5F6D,
    };

    pub const amber_phosphor: Theme = .{
        .name = "Amber Phosphor",
        .short_name = "Amber",
        .tagline = "Warm vintage terminal amber easy on late-night eyes.",
        .border = 0x6B481E,
        .accent = 0xFFBB33,
        .secondary = 0xF0CE78,
        .text = 0xF8EBD0,
        .muted = 0x8F6D42,
        .surface_hover = 0x1A1A1A,
        .surface_active = 0x242424,
        .bar_filled = 0xFFAA22,
        .bar_empty = 0x382610,
        .success = 0x8CE071,
        .warning = 0xFFBB33,
        .danger = 0xFF6B5A,
    };

    pub const ice_blue: Theme = .{
        .name = "Ice Blue",
        .short_name = "Ice",
        .tagline = "Crisp glacial cyan and cool slate blue with high legibility.",
        .border = 0x2B4C6F,
        .accent = 0x38BDF8,
        .secondary = 0x7DD3FC,
        .text = 0xE2F1FF,
        .muted = 0x5E7A96,
        .surface_hover = 0x162230,
        .surface_active = 0x1E3044,
        .bar_filled = 0x38BDF8,
        .bar_empty = 0x1B2F45,
        .success = 0x34D399,
        .warning = 0xFBBF24,
        .danger = 0xFB7185,
    };

    pub const nord: Theme = .{
        .name = "Nord",
        .short_name = "Nord",
        .tagline = "Calm arctic palette inspired by polar twilight.",
        .border = 0x434C5E,
        .accent = 0x88C0D0,
        .secondary = 0xA3BE8C,
        .text = 0xE5E9F0,
        .muted = 0x67748C,
        .surface_hover = 0x2E3440,
        .surface_active = 0x3B4252,
        .bar_filled = 0x88C0D0,
        .bar_empty = 0x333B4A,
        .success = 0xA3BE8C,
        .warning = 0xEBCB8B,
        .danger = 0xBF616A,
    };

    pub const tokyo_night: Theme = .{
        .name = "Tokyo Night",
        .short_name = "Tokyo",
        .tagline = "Deep indigo midnight accented with luminous blue and violet.",
        .border = 0x3B4261,
        .accent = 0x7AA2F7,
        .secondary = 0xBB9AF7,
        .text = 0xC0CAF5,
        .muted = 0x565F89,
        .surface_hover = 0x1F2335,
        .surface_active = 0x292E42,
        .bar_filled = 0x7AA2F7,
        .bar_empty = 0x24283B,
        .success = 0x9ECE6A,
        .warning = 0xE0AF68,
        .danger = 0xF7768E,
    };

    pub const catppuccin_mocha: Theme = .{
        .name = "Catppuccin Mocha",
        .short_name = "Mocha",
        .tagline = "Soothing pastel mauve and sapphire over warm espresso darks.",
        .border = 0x45475A,
        .accent = 0xCBA6F7,
        .secondary = 0x89B4FA,
        .text = 0xCDD6F4,
        .muted = 0x6C7086,
        .surface_hover = 0x1E1E2E,
        .surface_active = 0x313244,
        .bar_filled = 0xCBA6F7,
        .bar_empty = 0x313244,
        .success = 0xA6E3A1,
        .warning = 0xF9E2AF,
        .danger = 0xF38BA8,
    };

    pub const presets = [_]Theme{
        Theme.green_phosphor,
        Theme.amber_phosphor,
        Theme.ice_blue,
        Theme.nord,
        Theme.tokyo_night,
        Theme.catppuccin_mocha,
    };
};

pub const green_phosphor = Theme.green_phosphor;
pub const amber_phosphor = Theme.amber_phosphor;
pub const ice_blue = Theme.ice_blue;
pub const nord = Theme.nord;
pub const tokyo_night = Theme.tokyo_night;
pub const catppuccin_mocha = Theme.catppuccin_mocha;
pub const presets = Theme.presets;

// ─────────────────────────────────────────────────────────────
// Tests
// ─────────────────────────────────────────────────────────────

test "Theme presets are complete, distinct, and valid 24-bit RGB" {
    try std.testing.expectEqual(@as(usize, 6), Theme.presets.len);
    try std.testing.expectEqual(@as(usize, 6), presets.len);

    // Top-level aliases match Theme constants
    try std.testing.expectEqualStrings(Theme.green_phosphor.name, green_phosphor.name);
    try std.testing.expectEqualStrings(Theme.amber_phosphor.name, amber_phosphor.name);
    try std.testing.expectEqualStrings(Theme.ice_blue.name, ice_blue.name);
    try std.testing.expectEqualStrings(Theme.nord.name, nord.name);
    try std.testing.expectEqualStrings(Theme.tokyo_night.name, tokyo_night.name);
    try std.testing.expectEqualStrings(Theme.catppuccin_mocha.name, catppuccin_mocha.name);

    for (Theme.presets, 0..) |t, i| {
        try std.testing.expect(t.name.len > 0);
        try std.testing.expect(t.short_name.len > 0);
        try std.testing.expect(t.tagline.len > 0);

        // Verify all RGB fields stay within 24-bit bounds
        try std.testing.expect(t.border <= 0xFFFFFF);
        try std.testing.expect(t.accent <= 0xFFFFFF);
        try std.testing.expect(t.secondary <= 0xFFFFFF);
        try std.testing.expect(t.text <= 0xFFFFFF);
        try std.testing.expect(t.muted <= 0xFFFFFF);
        try std.testing.expect(t.surface_hover <= 0xFFFFFF);
        try std.testing.expect(t.surface_active <= 0xFFFFFF);
        try std.testing.expect(t.bar_filled <= 0xFFFFFF);
        try std.testing.expect(t.bar_empty <= 0xFFFFFF);
        try std.testing.expect(t.success <= 0xFFFFFF);
        try std.testing.expect(t.warning <= 0xFFFFFF);
        try std.testing.expect(t.danger <= 0xFFFFFF);

        // Verify unique names across presets
        for (Theme.presets[i + 1 ..]) |other| {
            try std.testing.expect(!std.mem.eql(u8, t.name, other.name));
        }
    }
}

test "Theme helper style methods and toSyntaxTheme" {
    const t = Theme.tokyo_night;

    try std.testing.expectEqual(Style{ .fg = .{ .rgb = t.text } }, t.textStyle());
    try std.testing.expectEqual(Style{ .fg = .{ .rgb = t.muted } }, t.mutedStyle());
    try std.testing.expectEqual(Style{ .fg = .{ .rgb = t.accent }, .bold = true }, t.accentStyle());
    try std.testing.expectEqual(Style{ .fg = .{ .rgb = t.secondary } }, t.secondaryStyle());
    try std.testing.expectEqual(Style{ .fg = .{ .rgb = t.border } }, t.borderStyle());
    try std.testing.expectEqual(Style{ .fg = .{ .rgb = t.accent } }, t.focusBorderStyle());
    try std.testing.expectEqual(
        Style{ .fg = .{ .rgb = t.text }, .bg = .{ .rgb = t.surface_hover } },
        t.inputStyle(),
    );
    try std.testing.expectEqual(
        Style{ .fg = .{ .rgb = t.text }, .bg = .{ .rgb = t.surface_active } },
        t.inputFocusedStyle(),
    );

    const syn = t.toSyntaxTheme();
    try std.testing.expectEqual(t.text, syn.plain);
    try std.testing.expectEqual(t.accent, syn.keyword);
    try std.testing.expectEqual(t.secondary, syn.type_name);
    try std.testing.expectEqual(t.muted, syn.comment);
}
