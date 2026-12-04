//! Pure 24-bit RGB color and multi-stop gradient ramp utilities.
//!
//! Zero heap allocations: all built-in palettes are backed by static stop slices.

const std = @import("std");
const render_commands = @import("render_commands.zig");

/// 24-bit sRGB color.
pub const Rgb = struct {
    r: u8,
    g: u8,
    b: u8,

    /// Unpack a 24-bit `0x00RRGGBB` integer into an `Rgb` struct.
    pub fn fromHex(hex: u32) Rgb {
        return .{
            .r = @truncate((hex >> 16) & 0xFF),
            .g = @truncate((hex >> 8) & 0xFF),
            .b = @truncate(hex & 0xFF),
        };
    }

    /// Pack into a 24-bit `0x00RRGGBB` integer.
    pub fn toHex(self: Rgb) u32 {
        return (@as(u32, self.r) << 16) | (@as(u32, self.g) << 8) | @as(u32, self.b);
    }

    /// Pack into a 32-bit `0xRRGGBBAA` integer (matching `thermite.Sprite` pixel format).
    pub fn toRgba(self: Rgb, a: u8) u32 {
        return (@as(u32, self.r) << 24) |
            (@as(u32, self.g) << 16) |
            (@as(u32, self.b) << 8) |
            @as(u32, a);
    }

    /// Convert to a `render_commands.StyleColor` 24-bit RGB variant.
    pub fn toStyleColor(self: Rgb) render_commands.StyleColor {
        return .{ .rgb = self.toHex() };
    }
};

/// Linearly interpolate between two `Rgb` colors. Input `t` is clamped to `[0, 1]`.
pub fn lerpRgb(a: Rgb, b: Rgb, t: f32) Rgb {
    const clamped = if (std.math.isNan(t)) @as(f32, 0.0) else std.math.clamp(t, 0.0, 1.0);
    return .{
        .r = lerpChannel(a.r, b.r, clamped),
        .g = lerpChannel(a.g, b.g, clamped),
        .b = lerpChannel(a.b, b.b, clamped),
    };
}

fn lerpChannel(a: u8, b: u8, t: f32) u8 {
    const af: f32 = @floatFromInt(a);
    const bf: f32 = @floatFromInt(b);
    const v = @round(af + (bf - af) * t);
    return @intFromFloat(std.math.clamp(v, 0.0, 255.0));
}

/// Multi-stop color gradient evaluated over normalized `t` in `[0, 1]`.
pub const Gradient = struct {
    stops: []const Rgb,

    /// Sample the gradient at normalized position `t` (clamped to `[0, 1]`).
    /// Safe on 0 stops (returns black) and 1 stop (returns that stop).
    pub fn sample(self: Gradient, t: f32) Rgb {
        if (self.stops.len == 0) return .{ .r = 0, .g = 0, .b = 0 };
        if (self.stops.len == 1) return self.stops[0];

        const clamped = if (std.math.isNan(t)) @as(f32, 0.0) else std.math.clamp(t, 0.0, 1.0);
        if (clamped <= 0.0) return self.stops[0];
        if (clamped >= 1.0) return self.stops[self.stops.len - 1];

        const last_idx = self.stops.len - 1;
        const scaled = clamped * @as(f32, @floatFromInt(last_idx));
        const idx: usize = @intFromFloat(@floor(scaled));
        if (idx >= last_idx) return self.stops[last_idx];

        const local_t = scaled - @as(f32, @floatFromInt(idx));
        return lerpRgb(self.stops[idx], self.stops[idx + 1], local_t);
    }

    /// Sample the gradient at `t` and return a packed `0x00RRGGBB` hex value.
    pub fn sampleHex(self: Gradient, t: f32) u32 {
        return self.sample(t).toHex();
    }
};

/// Curated built-in color palettes.
pub const Palette = enum {
    phosphor,
    inferno,
    plasma,
    cyberpunk,
    ocean,
    monochrome,
    zebra_bands,
    neon_bands,
    fire_bands,
    emerald_bands,
    gold_bands,
    synth_bands,
    porcelain,
    obsidian_ivory,
    cobalt_alabaster,
    prismatic_relief,
    ultra_fractal,
    pastel_terrace,

    const phosphor_stops = [_]Rgb{
        Rgb.fromHex(0x04140A),
        Rgb.fromHex(0x0A3D1F),
        Rgb.fromHex(0x1CE06B),
        Rgb.fromHex(0x7BFFB2),
        Rgb.fromHex(0xE8FFF0),
    };

    const inferno_stops = [_]Rgb{
        Rgb.fromHex(0x000004),
        Rgb.fromHex(0x420A68),
        Rgb.fromHex(0x932667),
        Rgb.fromHex(0xDD513A),
        Rgb.fromHex(0xFCA50A),
        Rgb.fromHex(0xFCFFA4),
    };

    const plasma_stops = [_]Rgb{
        Rgb.fromHex(0x0D0887),
        Rgb.fromHex(0x6A00A8),
        Rgb.fromHex(0xB12A90),
        Rgb.fromHex(0xE16462),
        Rgb.fromHex(0xFCA636),
        Rgb.fromHex(0xF0F921),
    };

    const cyberpunk_stops = [_]Rgb{
        Rgb.fromHex(0x0D0221),
        Rgb.fromHex(0x541388),
        Rgb.fromHex(0xD90368),
        Rgb.fromHex(0xFF2E93),
        Rgb.fromHex(0x00F5D4),
    };

    const ocean_stops = [_]Rgb{
        Rgb.fromHex(0x03045E),
        Rgb.fromHex(0x0077B6),
        Rgb.fromHex(0x00B4D8),
        Rgb.fromHex(0x90E0EF),
        Rgb.fromHex(0xCAF0F8),
    };

    const monochrome_stops = [_]Rgb{
        Rgb.fromHex(0x000000),
        Rgb.fromHex(0x404040),
        Rgb.fromHex(0x808080),
        Rgb.fromHex(0xC0C0C0),
        Rgb.fromHex(0xFFFFFF),
    };

    const zebra_bands_stops = [_]Rgb{
        Rgb.fromHex(0x05080D),
        Rgb.fromHex(0xF2FAFF),
        Rgb.fromHex(0x081018),
        Rgb.fromHex(0x66F0FF),
        Rgb.fromHex(0x05080D),
        Rgb.fromHex(0xFFFFFF),
        Rgb.fromHex(0x0A1420),
        Rgb.fromHex(0x88FFE0),
    };

    const neon_bands_stops = [_]Rgb{
        Rgb.fromHex(0x070412),
        Rgb.fromHex(0xFF2E93),
        Rgb.fromHex(0x0A0618),
        Rgb.fromHex(0x00F5D4),
        Rgb.fromHex(0x0E0820),
        Rgb.fromHex(0xFFD166),
        Rgb.fromHex(0x070412),
        Rgb.fromHex(0xA855F7),
    };

    const fire_bands_stops = [_]Rgb{
        Rgb.fromHex(0x080304),
        Rgb.fromHex(0xC81D25),
        Rgb.fromHex(0x0A0404),
        Rgb.fromHex(0xFF6B1A),
        Rgb.fromHex(0x0C0504),
        Rgb.fromHex(0xFFD93D),
        Rgb.fromHex(0x080304),
        Rgb.fromHex(0xFFF6CC),
    };

    const emerald_bands_stops = [_]Rgb{
        Rgb.fromHex(0x020A05),
        Rgb.fromHex(0x10B981),
        Rgb.fromHex(0x030E07),
        Rgb.fromHex(0x33FF88),
        Rgb.fromHex(0x020A05),
        Rgb.fromHex(0xA7F3D0),
        Rgb.fromHex(0x030E07),
        Rgb.fromHex(0xF0FFF4),
    };

    const gold_bands_stops = [_]Rgb{
        Rgb.fromHex(0x090704),
        Rgb.fromHex(0x9A6B2F),
        Rgb.fromHex(0x0B0804),
        Rgb.fromHex(0xF5B942),
        Rgb.fromHex(0x090704),
        Rgb.fromHex(0xFFE8A3),
        Rgb.fromHex(0x0B0804),
        Rgb.fromHex(0xFFFDF2),
    };

    const synth_bands_stops = [_]Rgb{
        Rgb.fromHex(0x070314),
        Rgb.fromHex(0x7B2CBF),
        Rgb.fromHex(0x070314),
        Rgb.fromHex(0xFF007F),
        Rgb.fromHex(0x060A18),
        Rgb.fromHex(0x00E5FF),
        Rgb.fromHex(0x070314),
        Rgb.fromHex(0xF8F9FA),
    };

    const porcelain_stops = [_]Rgb{
        Rgb.fromHex(0xF5F2EB),
        Rgb.fromHex(0xE8BE78),
        Rgb.fromHex(0xA86438),
        Rgb.fromHex(0x6AB4E0),
        Rgb.fromHex(0x2B4D78),
        Rgb.fromHex(0xE6EBF0),
    };

    const obsidian_ivory_stops = [_]Rgb{
        Rgb.fromHex(0x16171A),
        Rgb.fromHex(0x56544F),
        Rgb.fromHex(0xA8A6A0),
        Rgb.fromHex(0xF4F2EC),
    };

    const cobalt_alabaster_stops = [_]Rgb{
        Rgb.fromHex(0x061844),
        Rgb.fromHex(0x0B4CC8),
        Rgb.fromHex(0x28A8E8),
        Rgb.fromHex(0xDCE6F0),
        Rgb.fromHex(0xF4EFE8),
        Rgb.fromHex(0x4A4E58),
    };

    const prismatic_relief_stops = [_]Rgb{
        Rgb.fromHex(0x221D42),
        Rgb.fromHex(0x7E3B8A),
        Rgb.fromHex(0xE87584),
        Rgb.fromHex(0xF2D874),
        Rgb.fromHex(0x68C4B0),
        Rgb.fromHex(0x3A669E),
    };

    const ultra_fractal_stops = [_]Rgb{
        Rgb.fromHex(0x1A1B72),
        Rgb.fromHex(0x3258C8),
        Rgb.fromHex(0xC44618),
        Rgb.fromHex(0xF5A84B),
        Rgb.fromHex(0x8BA0F2),
        Rgb.fromHex(0xFFF6E8),
    };

    const pastel_terrace_stops = [_]Rgb{
        Rgb.fromHex(0xE8B2A4),
        Rgb.fromHex(0x88D8D2),
        Rgb.fromHex(0xEDF6F5),
        Rgb.fromHex(0xB892E6),
        Rgb.fromHex(0x828AE0),
        Rgb.fromHex(0xE4C89E),
    };

    /// Return the multi-stop `Gradient` for this palette.
    pub fn gradient(self: Palette) Gradient {
        return switch (self) {
            .phosphor => .{ .stops = &phosphor_stops },
            .inferno => .{ .stops = &inferno_stops },
            .plasma => .{ .stops = &plasma_stops },
            .cyberpunk => .{ .stops = &cyberpunk_stops },
            .ocean => .{ .stops = &ocean_stops },
            .monochrome => .{ .stops = &monochrome_stops },
            .zebra_bands => .{ .stops = &zebra_bands_stops },
            .neon_bands => .{ .stops = &neon_bands_stops },
            .fire_bands => .{ .stops = &fire_bands_stops },
            .emerald_bands => .{ .stops = &emerald_bands_stops },
            .gold_bands => .{ .stops = &gold_bands_stops },
            .synth_bands => .{ .stops = &synth_bands_stops },
            .porcelain => .{ .stops = &porcelain_stops },
            .obsidian_ivory => .{ .stops = &obsidian_ivory_stops },
            .cobalt_alabaster => .{ .stops = &cobalt_alabaster_stops },
            .prismatic_relief => .{ .stops = &prismatic_relief_stops },
            .ultra_fractal => .{ .stops = &ultra_fractal_stops },
            .pastel_terrace => .{ .stops = &pastel_terrace_stops },
        };
    }

    /// Human-readable display name for this palette.
    pub fn name(self: Palette) []const u8 {
        return switch (self) {
            .phosphor => "Phosphor",
            .inferno => "Inferno",
            .plasma => "Plasma",
            .cyberpunk => "Cyberpunk",
            .ocean => "Ocean",
            .monochrome => "Monochrome",
            .zebra_bands => "ZebraBands",
            .neon_bands => "NeonBands",
            .fire_bands => "FireBands",
            .emerald_bands => "EmeraldBnd",
            .gold_bands => "GoldBands",
            .synth_bands => "SynthBands",
            .porcelain => "Porcelain",
            .obsidian_ivory => "IvoryScale",
            .cobalt_alabaster => "Cobalt",
            .prismatic_relief => "Prismatic",
            .ultra_fractal => "UltraFrac",
            .pastel_terrace => "PastelCanyon",
        };
    }

    /// Cycle to the next palette (wraps around).
    pub fn next(self: Palette) Palette {
        return switch (self) {
            .phosphor => .inferno,
            .inferno => .plasma,
            .plasma => .cyberpunk,
            .cyberpunk => .ocean,
            .ocean => .monochrome,
            .monochrome => .zebra_bands,
            .zebra_bands => .neon_bands,
            .neon_bands => .fire_bands,
            .fire_bands => .emerald_bands,
            .emerald_bands => .gold_bands,
            .gold_bands => .synth_bands,
            .synth_bands => .porcelain,
            .porcelain => .obsidian_ivory,
            .obsidian_ivory => .cobalt_alabaster,
            .cobalt_alabaster => .prismatic_relief,
            .prismatic_relief => .ultra_fractal,
            .ultra_fractal => .pastel_terrace,
            .pastel_terrace => .phosphor,
        };
    }

    /// Cycle to the previous palette (wraps around).
    pub fn prev(self: Palette) Palette {
        return switch (self) {
            .phosphor => .pastel_terrace,
            .inferno => .phosphor,
            .plasma => .inferno,
            .cyberpunk => .plasma,
            .ocean => .cyberpunk,
            .monochrome => .ocean,
            .zebra_bands => .monochrome,
            .neon_bands => .zebra_bands,
            .fire_bands => .neon_bands,
            .emerald_bands => .fire_bands,
            .gold_bands => .emerald_bands,
            .synth_bands => .gold_bands,
            .porcelain => .synth_bands,
            .obsidian_ivory => .porcelain,
            .cobalt_alabaster => .obsidian_ivory,
            .prismatic_relief => .cobalt_alabaster,
            .ultra_fractal => .prismatic_relief,
            .pastel_terrace => .ultra_fractal,
        };
    }
};

// =============================================================================
// Unit Tests
// =============================================================================

test "Rgb hex, rgba, and StyleColor conversions" {
    const c = Rgb.fromHex(0x12AB34);
    try std.testing.expectEqual(@as(u8, 0x12), c.r);
    try std.testing.expectEqual(@as(u8, 0xAB), c.g);
    try std.testing.expectEqual(@as(u8, 0x34), c.b);
    try std.testing.expectEqual(@as(u32, 0x12AB34), c.toHex());
    try std.testing.expectEqual(@as(u32, 0x12AB34FF), c.toRgba(0xFF));
    try std.testing.expectEqual(@as(u32, 0x12AB3480), c.toRgba(0x80));

    const sc = c.toStyleColor();
    try std.testing.expectEqual(render_commands.StyleColor{ .rgb = 0x12AB34 }, sc);
    try std.testing.expectEqual(@as(u32, 0x12AB34), sc.toU32());
}

test "lerpRgb endpoints, midpoint, and clamping" {
    const black = Rgb.fromHex(0x000000);
    const white = Rgb.fromHex(0xFFFFFF);
    const red = Rgb.fromHex(0xFF0000);
    const blue = Rgb.fromHex(0x0000FF);

    try std.testing.expectEqual(black, lerpRgb(black, white, 0.0));
    try std.testing.expectEqual(black, lerpRgb(black, white, -0.5));
    try std.testing.expectEqual(white, lerpRgb(black, white, 1.0));
    try std.testing.expectEqual(white, lerpRgb(black, white, 2.0));
    try std.testing.expectEqual(black, lerpRgb(black, white, std.math.nan(f32)));

    const mid = lerpRgb(red, blue, 0.5);
    try std.testing.expectEqual(@as(u8, 128), mid.r);
    try std.testing.expectEqual(@as(u8, 0), mid.g);
    try std.testing.expectEqual(@as(u8, 128), mid.b);
}

test "Gradient sampling with 0, 1, and multiple stops" {
    // 0 stops -> black
    const empty: Gradient = .{ .stops = &.{} };
    try std.testing.expectEqual(Rgb{ .r = 0, .g = 0, .b = 0 }, empty.sample(0.5));
    try std.testing.expectEqual(@as(u32, 0x000000), empty.sampleHex(0.5));

    // 1 stop -> constant color
    const single_stops = [_]Rgb{Rgb.fromHex(0x112233)};
    const single: Gradient = .{ .stops = &single_stops };
    try std.testing.expectEqual(@as(u32, 0x112233), single.sampleHex(0.0));
    try std.testing.expectEqual(@as(u32, 0x112233), single.sampleHex(0.5));
    try std.testing.expectEqual(@as(u32, 0x112233), single.sampleHex(1.0));

    // 3 stops: red -> green -> blue
    const rgb_stops = [_]Rgb{
        Rgb.fromHex(0xFF0000),
        Rgb.fromHex(0x00FF00),
        Rgb.fromHex(0x0000FF),
    };
    const grad: Gradient = .{ .stops = &rgb_stops };
    try std.testing.expectEqual(@as(u32, 0xFF0000), grad.sampleHex(-0.2));
    try std.testing.expectEqual(@as(u32, 0xFF0000), grad.sampleHex(0.0));
    try std.testing.expectEqual(@as(u32, 0x808000), grad.sampleHex(0.25));
    try std.testing.expectEqual(@as(u32, 0x00FF00), grad.sampleHex(0.5));
    try std.testing.expectEqual(@as(u32, 0x008080), grad.sampleHex(0.75));
    try std.testing.expectEqual(@as(u32, 0x0000FF), grad.sampleHex(1.0));
    try std.testing.expectEqual(@as(u32, 0x0000FF), grad.sampleHex(1.5));
}

test "Palette gradients, names, and cycling" {
    const all = [_]Palette{
        .phosphor,
        .inferno,
        .plasma,
        .cyberpunk,
        .ocean,
        .monochrome,
        .zebra_bands,
        .neon_bands,
        .fire_bands,
        .emerald_bands,
        .gold_bands,
        .synth_bands,
        .porcelain,
        .obsidian_ivory,
        .cobalt_alabaster,
        .prismatic_relief,
        .ultra_fractal,
        .pastel_terrace,
    };

    for (all) |p| {
        const g = p.gradient();
        try std.testing.expect(g.stops.len >= 2);
        try std.testing.expect(p.name().len > 0);
        // Endpoints match first and last stops
        try std.testing.expectEqual(g.stops[0], g.sample(0.0));
        try std.testing.expectEqual(g.stops[g.stops.len - 1], g.sample(1.0));
        // next().prev() and prev().next() round-trip
        try std.testing.expectEqual(p, p.next().prev());
        try std.testing.expectEqual(p, p.prev().next());
    }

    // Full wrap-around cycle
    var cur: Palette = .phosphor;
    for (0..all.len) |_| {
        cur = cur.next();
    }
    try std.testing.expectEqual(Palette.phosphor, cur);
}
