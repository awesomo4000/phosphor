//! 24-bit RGB theme definitions for the Phosphor widgets showcase demo.
//!
//! Built directly on top of `phosphor.Theme` presets, plus demo-only themes
//! expressed as `phosphor.Theme` values and wrapped with comptime-derived hex
//! strings for the preview table.

const phosphor = @import("phosphor");
pub const PhosphorTheme = phosphor.Theme;

fn hexDigit(nibble: u4) u8 {
    return if (nibble < 10) '0' + @as(u8, nibble) else 'A' + @as(u8, nibble - 10);
}

fn formatHex(comptime rgb: u32) *const [7]u8 {
    const v = rgb & 0x00FFFFFF;
    return &.{
        '#',
        hexDigit(@intCast((v >> 20) & 0xF)),
        hexDigit(@intCast((v >> 16) & 0xF)),
        hexDigit(@intCast((v >> 12) & 0xF)),
        hexDigit(@intCast((v >> 8) & 0xF)),
        hexDigit(@intCast((v >> 4) & 0xF)),
        hexDigit(@intCast(v & 0xF)),
    };
}

/// Demo theme view derived from a canonical `phosphor.Theme`, adding
/// precomputed `#RRGGBB` strings used by the Themes tab swatch table.
pub const Theme = struct {
    base: PhosphorTheme,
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
    hex_primary: []const u8,
    hex_accent: []const u8,
    hex_muted: []const u8,

    pub fn fromPhosphor(comptime base: PhosphorTheme) Theme {
        return .{
            .base = base,
            .name = base.name,
            .short_name = base.short_name,
            .tagline = base.tagline,
            .border = base.border,
            .accent = base.accent,
            .secondary = base.secondary,
            .text = base.text,
            .muted = base.muted,
            .surface_hover = base.surface_hover,
            .surface_active = base.surface_active,
            .bar_filled = base.bar_filled,
            .bar_empty = base.bar_empty,
            .hex_primary = formatHex(base.accent),
            .hex_accent = formatHex(base.secondary),
            .hex_muted = formatHex(base.muted),
        };
    }

    pub fn toPhosphor(self: Theme) PhosphorTheme {
        return self.base;
    }

    pub fn apply(self: Theme, widget_ptr: anytype) void {
        self.base.apply(widget_ptr);
    }
};

// Demo-only extra themes expressed as first-class `phosphor.Theme` values.
pub const monochrome_white: PhosphorTheme = .{
    .name = "Monochrome White",
    .short_name = "Mono",
    .tagline = "High-contrast studio CRT white with cool slate grays.",
    .border = 0x4A5564,
    .accent = 0xF0F6FC,
    .secondary = 0xBCC8D6,
    .text = 0xDFE8F2,
    .muted = 0x6E7B8B,
    .surface_hover = 0x1A1A1A,
    .surface_active = 0x262626,
    .bar_filled = 0xE2ECF5,
    .bar_empty = 0x2A323C,
    .success = 0xA7F3D0,
    .warning = 0xFDE68A,
    .danger = 0xFCA5A5,
};

pub const cyberpunk_cyan: PhosphorTheme = .{
    .name = "Cyberpunk Cyan",
    .short_name = "Cyber",
    .tagline = "Electric neon cyan paired with razor-sharp magenta.",
    .border = 0x1C5D70,
    .accent = 0x00E5FF,
    .secondary = 0xFF4D94,
    .text = 0xDCF6FC,
    .muted = 0x4C7685,
    .surface_hover = 0x181818,
    .surface_active = 0x242424,
    .bar_filled = 0xFF4D94,
    .bar_empty = 0x1C323E,
    .success = 0x00F5A0,
    .warning = 0xFFE066,
    .danger = 0xFF4D94,
};

pub const synthwave_sunset: PhosphorTheme = .{
    .name = "Synthwave Sunset",
    .short_name = "Synth",
    .tagline = "80s outrun horizon: hot pink, ultraviolet, and gold.",
    .border = 0x6A326E,
    .accent = 0xFF66CC,
    .secondary = 0xFFD166,
    .text = 0xF8E4F4,
    .muted = 0x8D6196,
    .surface_hover = 0x1C1C1C,
    .surface_active = 0x282828,
    .bar_filled = 0xFFD166,
    .bar_empty = 0x361E42,
    .success = 0x72F1B8,
    .warning = 0xFFD166,
    .danger = 0xFE4450,
};

pub const dracula: PhosphorTheme = .{
    .name = "Dracula",
    .short_name = "Dracula",
    .tagline = "Vibrant violet, neon mint, and crisp vampire contrast.",
    .border = 0x524873,
    .accent = 0xBD93F9,
    .secondary = 0x50FA7B,
    .text = 0xF4F4EE,
    .muted = 0x6D78A3,
    .surface_hover = 0x1C1C1C,
    .surface_active = 0x262626,
    .bar_filled = 0x50FA7B,
    .bar_empty = 0x36394D,
    .success = 0x50FA7B,
    .warning = 0xF1FA8C,
    .danger = 0xFF5555,
};

pub const phosphor_themes = PhosphorTheme.all ++ [_]PhosphorTheme{
    monochrome_white,
    cyberpunk_cyan,
    synthwave_sunset,
    dracula,
};

pub const themes = blk: {
    var list: [phosphor_themes.len]Theme = undefined;
    for (phosphor_themes, 0..) |base, i| {
        list[i] = Theme.fromPhosphor(base);
    }
    break :blk list;
};

pub const theme_names = blk: {
    var names: [themes.len][]const u8 = undefined;
    for (themes, 0..) |t, i| {
        names[i] = t.name;
    }
    break :blk names;
};
