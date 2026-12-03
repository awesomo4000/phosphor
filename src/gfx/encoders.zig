const std = @import("std");
const Allocator = std.mem.Allocator;
const surface_mod = @import("surface.zig");
const render_commands = @import("../render_commands.zig");
const layout = @import("../layout.zig");

const Rgba = surface_mod.Rgba;
const Surface = surface_mod.Surface;
const DrawCommand = render_commands.DrawCommand;
const Style = render_commands.Style;
const StyleColor = render_commands.StyleColor;
const LayoutNode = layout.LayoutNode;
const LocalWidgetVTable = layout.LocalWidgetVTable;
const LayoutSize = layout.Size;
const Sizing = layout.Sizing;

/// Swappable terminal cell encoder for rendering a `Surface` into `DrawCommand`s.
pub const Encoder = enum {
    half_block,
    quadrant,
    sextant,
    octant,
    braille,
    shade,
    ascii,

    pub fn name(self: Encoder) []const u8 {
        return switch (self) {
            .half_block => "Half-Block",
            .quadrant => "Quadrant",
            .sextant => "Sextant",
            .octant => "Octant",
            .braille => "Braille",
            .shade => "Shade",
            .ascii => "ASCII",
        };
    }

    pub fn next(self: Encoder) Encoder {
        return switch (self) {
            .half_block => .quadrant,
            .quadrant => .sextant,
            .sextant => .octant,
            .octant => .braille,
            .braille => .shade,
            .shade => .ascii,
            .ascii => .half_block,
        };
    }

    pub fn prev(self: Encoder) Encoder {
        return switch (self) {
            .half_block => .ascii,
            .quadrant => .half_block,
            .sextant => .quadrant,
            .octant => .sextant,
            .braille => .octant,
            .shade => .braille,
            .ascii => .shade,
        };
    }

    pub fn pixelsPerCell(self: Encoder) struct { x: u16, y: u16 } {
        return switch (self) {
            .half_block => .{ .x = 1, .y = 2 },
            .quadrant => .{ .x = 2, .y = 2 },
            .sextant => .{ .x = 2, .y = 3 },
            .octant => .{ .x = 2, .y = 4 },
            .braille => .{ .x = 2, .y = 4 },
            .shade => .{ .x = 1, .y = 1 },
            .ascii => .{ .x = 1, .y = 1 },
        };
    }
};

const EncodedCell = struct {
    glyph: []const u8,
    fg: StyleColor,
    bg: StyleColor,
};

/// 16 Unicode quadrant block characters indexed by 4-bit mask:
/// bit 0 = top-left, bit 1 = top-right, bit 2 = bottom-left, bit 3 = bottom-right.
const QUADRANT_GLYPHS = [16][]const u8{
    " ",
    "▘",
    "▝",
    "▀",
    "▖",
    "▌",
    "▞",
    "▛",
    "▗",
    "▚",
    "▐",
    "▜",
    "▄",
    "▙",
    "▟",
    "█",
};

const SHADE_GLYPHS = [5][]const u8{
    " ",
    "░",
    "▒",
    "▓",
    "█",
};

const ASCII_RAMP = " .:-=+*#%@";

/// Precomputed UTF-8 encodings for all 256 Braille Patterns (`U+2800`..`U+28FF`).
const BRAILLE_TABLE: [256][3]u8 = blk: {
    var table: [256][3]u8 = undefined;
    for (0..256) |i| {
        const cp: u21 = 0x2800 + @as(u21, @intCast(i));
        table[i] = .{
            @intCast(0xE0 | (cp >> 12)),
            @intCast(0x80 | ((cp >> 6) & 0x3F)),
            @intCast(0x80 | (cp & 0x3F)),
        };
    }
    break :blk table;
};

const BRAILLE_LUMINANCE_THRESHOLD: f32 = 0.2;

const Utf8Entry = struct {
    bytes: [4]u8,
    len: u8,
};

fn encodeComptimeUtf8(comptime cp: u21) Utf8Entry {
    var bytes: [4]u8 = .{ 0, 0, 0, 0 };
    const len: u8 = @intCast(std.unicode.utf8Encode(cp, &bytes) catch unreachable);
    return .{ .bytes = bytes, .len = len };
}

/// Precomputed UTF-8 encodings for all 64 Unicode 13.0 Sextant Patterns (`2×3`, `U+1FB00`..`U+1FB3B`).
/// Bit layout: bit 0=(0,0), bit 1=(1,0), bit 2=(0,1), bit 3=(1,1), bit 4=(0,2), bit 5=(1,2).
const SEXTANT_TABLE: [64]Utf8Entry = blk: {
    var table: [64]Utf8Entry = undefined;
    for (0..64) |m| {
        const cp: u21 = switch (m) {
            0 => ' ',
            21 => 0x258C, // ▌ LEFT HALF BLOCK
            42 => 0x2590, // ▐ RIGHT HALF BLOCK
            63 => 0x2588, // █ FULL BLOCK
            else => blk2: {
                var idx: u21 = @intCast(m - 1);
                if (m > 21) idx -= 1;
                if (m > 42) idx -= 1;
                break :blk2 0x1FB00 + idx;
            },
        };
        table[m] = encodeComptimeUtf8(cp);
    }
    break :blk table;
};

/// Precomputed UTF-8 encodings for all 256 Unicode 16.0 Block Octant Patterns (`2×4`, `U+1CD00`..`U+1CDE5`
/// plus the 26 pre-existing Unicode block/quadrant/eighth characters).
/// Bit layout: bit 0=(0,0), 1=(1,0), 2=(0,1), 3=(1,1), 4=(0,2), 5=(1,2), 6=(0,3), 7=(1,3).
const OCTANT_TABLE: [256]Utf8Entry = blk: {
    @setEvalBranchQuota(20_000);
    var table: [256]Utf8Entry = undefined;
    var next_oct: u21 = 0x1CD00;
    for (0..256) |m| {
        const cp: u21 = switch (m) {
            0x00 => ' ',
            0x01 => 0x1CEA8, // LEFT HALF UPPER ONE QUARTER BLOCK
            0x02 => 0x1CEAB, // RIGHT HALF UPPER ONE QUARTER BLOCK
            0x03 => 0x1FB82, // UPPER ONE QUARTER BLOCK
            0x05 => 0x2598, // ▘ QUADRANT UPPER LEFT
            0x0A => 0x259D, // ▝ QUADRANT UPPER RIGHT
            0x0F => 0x2580, // ▀ UPPER HALF BLOCK
            0x14 => 0x1FBE6, // MIDDLE LEFT ONE QUARTER BLOCK
            0x28 => 0x1FBE7, // MIDDLE RIGHT ONE QUARTER BLOCK
            0x3F => 0x1FB85, // UPPER THREE QUARTERS BLOCK
            0x40 => 0x1CEA3, // LEFT HALF LOWER ONE QUARTER BLOCK
            0x50 => 0x2596, // ▖ QUADRANT LOWER LEFT
            0x55 => 0x258C, // ▌ LEFT HALF BLOCK
            0x5A => 0x259E, // ▞ QUADRANT UPPER RIGHT AND LOWER LEFT
            0x5F => 0x259B, // ▛ QUADRANT UPPER LEFT AND UPPER RIGHT AND LOWER LEFT
            0x80 => 0x1CEA0, // RIGHT HALF LOWER ONE QUARTER BLOCK
            0xA0 => 0x2597, // ▗ QUADRANT LOWER RIGHT
            0xA5 => 0x259A, // ▚ QUADRANT UPPER LEFT AND LOWER RIGHT
            0xAA => 0x2590, // ▐ RIGHT HALF BLOCK
            0xAF => 0x259C, // ▜ QUADRANT UPPER LEFT AND UPPER RIGHT AND LOWER RIGHT
            0xC0 => 0x2582, // ▂ LOWER ONE QUARTER BLOCK
            0xF0 => 0x2584, // ▄ LOWER HALF BLOCK
            0xF5 => 0x2599, // ▙ QUADRANT UPPER LEFT AND LOWER LEFT AND LOWER RIGHT
            0xFA => 0x259F, // ▟ QUADRANT UPPER RIGHT AND LOWER LEFT AND LOWER RIGHT
            0xFC => 0x2586, // ▆ LOWER THREE QUARTERS BLOCK
            0xFF => 0x2588, // █ FULL BLOCK
            else => blk2: {
                const c = next_oct;
                next_oct += 1;
                break :blk2 c;
            },
        };
        table[m] = encodeComptimeUtf8(cp);
    }
    if (next_oct != 0x1CDE6) @compileError("Octant table mismatch with Unicode 16.0 U+1CD00..U+1CDE5");
    break :blk table;
};

/// Fast two-color clustering for N-pixel sub-cell blocks (N=6 sextant, N=8 octant):
/// splits along the highest-range RGB channel around the midpoint, then runs 1 k-means
/// refinement pass to minimize squared RGB error.
fn clusterTwoColors(comptime N: usize, pixels: [N]Rgba) struct { mask: u8, fg: StyleColor, bg: StyleColor } {
    var min_r: u8 = 255;
    var max_r: u8 = 0;
    var min_g: u8 = 255;
    var max_g: u8 = 0;
    var min_b: u8 = 255;
    var max_b: u8 = 0;
    var sum_r: u32 = 0;
    var sum_g: u32 = 0;
    var sum_b: u32 = 0;

    inline for (0..N) |i| {
        const p = pixels[i];
        if (p.r < min_r) min_r = p.r;
        if (p.r > max_r) max_r = p.r;
        if (p.g < min_g) min_g = p.g;
        if (p.g > max_g) max_g = p.g;
        if (p.b < min_b) min_b = p.b;
        if (p.b > max_b) max_b = p.b;
        sum_r += p.r;
        sum_g += p.g;
        sum_b += p.b;
    }

    const span_r = max_r - min_r;
    const span_g = max_g - min_g;
    const span_b = max_b - min_b;
    if (span_r == 0 and span_g == 0 and span_b == 0) {
        const c = StyleColor.fromRgb(min_r, min_g, min_b);
        return .{ .mask = (@as(u16, 1) << N) - 1, .fg = c, .bg = c };
    }

    // Initial split along the dominant color axis
    const axis: u2 = if (span_g >= span_r and span_g >= span_b) 1 else if (span_r >= span_b) 0 else 2;
    const thresh: u16 = switch (axis) {
        0 => (@as(u16, min_r) + @as(u16, max_r)) / 2,
        1 => (@as(u16, min_g) + @as(u16, max_g)) / 2,
        else => (@as(u16, min_b) + @as(u16, max_b)) / 2,
    };

    var mask: u8 = 0;
    var fg_r: u32 = 0;
    var fg_g: u32 = 0;
    var fg_b: u32 = 0;
    var fg_n: u32 = 0;
    var bg_r: u32 = 0;
    var bg_g: u32 = 0;
    var bg_b: u32 = 0;
    var bg_n: u32 = 0;

    inline for (0..N) |i| {
        const val: u16 = switch (axis) {
            0 => pixels[i].r,
            1 => pixels[i].g,
            else => pixels[i].b,
        };
        if (val > thresh) {
            mask |= @as(u8, 1) << @intCast(i);
            fg_r += pixels[i].r;
            fg_g += pixels[i].g;
            fg_b += pixels[i].b;
            fg_n += 1;
        } else {
            bg_r += pixels[i].r;
            bg_g += pixels[i].g;
            bg_b += pixels[i].b;
            bg_n += 1;
        }
    }

    if (fg_n == 0 or bg_n == 0) {
        const avg = StyleColor.fromRgb(@intCast(sum_r / N), @intCast(sum_g / N), @intCast(sum_b / N));
        return .{ .mask = (@as(u16, 1) << N) - 1, .fg = avg, .bg = avg };
    }

    // 1-step k-means refinement in full 3D RGB space
    var fmr: i32 = @intCast(fg_r / fg_n);
    var fmg: i32 = @intCast(fg_g / fg_n);
    var fmb: i32 = @intCast(fg_b / fg_n);
    var bmr: i32 = @intCast(bg_r / bg_n);
    var bmg: i32 = @intCast(bg_g / bg_n);
    var bmb: i32 = @intCast(bg_b / bg_n);

    var refined_mask: u8 = 0;
    fg_r = 0;
    fg_g = 0;
    fg_b = 0;
    fg_n = 0;
    bg_r = 0;
    bg_g = 0;
    bg_b = 0;
    bg_n = 0;

    inline for (0..N) |i| {
        const dr1 = @as(i32, pixels[i].r) - fmr;
        const dg1 = @as(i32, pixels[i].g) - fmg;
        const db1 = @as(i32, pixels[i].b) - fmb;
        const d1 = dr1 * dr1 + dg1 * dg1 + db1 * db1;

        const dr2 = @as(i32, pixels[i].r) - bmr;
        const dg2 = @as(i32, pixels[i].g) - bmg;
        const db2 = @as(i32, pixels[i].b) - bmb;
        const d2 = dr2 * dr2 + dg2 * dg2 + db2 * db2;

        if (d1 <= d2) {
            refined_mask |= @as(u8, 1) << @intCast(i);
            fg_r += pixels[i].r;
            fg_g += pixels[i].g;
            fg_b += pixels[i].b;
            fg_n += 1;
        } else {
            bg_r += pixels[i].r;
            bg_g += pixels[i].g;
            bg_b += pixels[i].b;
            bg_n += 1;
        }
    }

    if (fg_n == 0 or bg_n == 0) {
        return .{
            .mask = mask,
            .fg = StyleColor.fromRgb(@intCast(fmr), @intCast(fmg), @intCast(fmb)),
            .bg = StyleColor.fromRgb(@intCast(bmr), @intCast(bmg), @intCast(bmb)),
        };
    }

    fmr = @intCast(fg_r / fg_n);
    fmg = @intCast(fg_g / fg_n);
    fmb = @intCast(fg_b / fg_n);
    bmr = @intCast(bg_r / bg_n);
    bmg = @intCast(bg_g / bg_n);
    bmb = @intCast(bg_b / bg_n);

    return .{
        .mask = refined_mask,
        .fg = StyleColor.fromRgb(@intCast(fmr), @intCast(fmg), @intCast(fmb)),
        .bg = StyleColor.fromRgb(@intCast(bmr), @intCast(bmg), @intCast(bmb)),
    };
}

fn encodeSextant(
    surface: *const Surface,
    cx: usize,
    cy: usize,
    target_w: usize,
    target_h: usize,
) EncodedCell {
    const px = cx * 2;
    const py = cy * 3;
    const p = [6]Rgba{
        samplePixel(surface, px, py, target_w, target_h),
        samplePixel(surface, px + 1, py, target_w, target_h),
        samplePixel(surface, px, py + 1, target_w, target_h),
        samplePixel(surface, px + 1, py + 1, target_w, target_h),
        samplePixel(surface, px, py + 2, target_w, target_h),
        samplePixel(surface, px + 1, py + 2, target_w, target_h),
    };

    var opaque_mask: u8 = 0;
    var opaque_count: u32 = 0;
    var or_sum: u32 = 0;
    var og_sum: u32 = 0;
    var ob_sum: u32 = 0;
    inline for (0..6) |i| {
        if (p[i].a != 0) {
            opaque_mask |= @as(u8, 1) << @intCast(i);
            opaque_count += 1;
            or_sum += p[i].r;
            og_sum += p[i].g;
            ob_sum += p[i].b;
        }
    }

    if (opaque_count == 0) {
        return .{ .glyph = " ", .fg = .default, .bg = .default };
    }
    if (opaque_count < 6) {
        const entry = &SEXTANT_TABLE[opaque_mask];
        return .{
            .glyph = entry.bytes[0..entry.len],
            .fg = StyleColor.fromRgb(@intCast(or_sum / opaque_count), @intCast(og_sum / opaque_count), @intCast(ob_sum / opaque_count)),
            .bg = .default,
        };
    }

    const res = clusterTwoColors(6, p);
    const entry = &SEXTANT_TABLE[res.mask & 0x3F];
    return .{ .glyph = entry.bytes[0..entry.len], .fg = res.fg, .bg = res.bg };
}

fn encodeOctant(
    surface: *const Surface,
    cx: usize,
    cy: usize,
    target_w: usize,
    target_h: usize,
) EncodedCell {
    const px = cx * 2;
    const py = cy * 4;
    const p = [8]Rgba{
        samplePixel(surface, px, py, target_w, target_h),
        samplePixel(surface, px + 1, py, target_w, target_h),
        samplePixel(surface, px, py + 1, target_w, target_h),
        samplePixel(surface, px + 1, py + 1, target_w, target_h),
        samplePixel(surface, px, py + 2, target_w, target_h),
        samplePixel(surface, px + 1, py + 2, target_w, target_h),
        samplePixel(surface, px, py + 3, target_w, target_h),
        samplePixel(surface, px + 1, py + 3, target_w, target_h),
    };

    var opaque_mask: u8 = 0;
    var opaque_count: u32 = 0;
    var or_sum: u32 = 0;
    var og_sum: u32 = 0;
    var ob_sum: u32 = 0;
    inline for (0..8) |i| {
        if (p[i].a != 0) {
            opaque_mask |= @as(u8, 1) << @intCast(i);
            opaque_count += 1;
            or_sum += p[i].r;
            og_sum += p[i].g;
            ob_sum += p[i].b;
        }
    }

    if (opaque_count == 0) {
        return .{ .glyph = " ", .fg = .default, .bg = .default };
    }
    if (opaque_count < 8) {
        const entry = &OCTANT_TABLE[opaque_mask];
        return .{
            .glyph = entry.bytes[0..entry.len],
            .fg = StyleColor.fromRgb(@intCast(or_sum / opaque_count), @intCast(og_sum / opaque_count), @intCast(ob_sum / opaque_count)),
            .bg = .default,
        };
    }

    const res = clusterTwoColors(8, p);
    const entry = &OCTANT_TABLE[res.mask];
    return .{ .glyph = entry.bytes[0..entry.len], .fg = res.fg, .bg = res.bg };
}

inline fn samplePixel(
    surface: *const Surface,
    px: usize,
    py: usize,
    target_w: usize,
    target_h: usize,
) Rgba {
    const sx: u16 = @intCast((px * @as(usize, surface.width)) / target_w);
    const sy: u16 = @intCast((py * @as(usize, surface.height)) / target_h);
    return surface.getPixel(sx, sy);
}

fn encodeHalfBlock(
    surface: *const Surface,
    cx: usize,
    cy: usize,
    target_w: usize,
    target_h: usize,
) EncodedCell {
    const top = samplePixel(surface, cx, cy * 2, target_w, target_h);
    const bot = samplePixel(surface, cx, cy * 2 + 1, target_w, target_h);

    if (top.a == 0 and bot.a == 0) {
        return .{ .glyph = " ", .fg = .default, .bg = .default };
    }
    if (top.a == 0) {
        return .{
            .glyph = "▄",
            .fg = StyleColor.fromRgb(bot.r, bot.g, bot.b),
            .bg = .default,
        };
    }
    if (bot.a == 0) {
        return .{
            .glyph = "▀",
            .fg = StyleColor.fromRgb(top.r, top.g, top.b),
            .bg = .default,
        };
    }
    return .{
        .glyph = "▀",
        .fg = StyleColor.fromRgb(top.r, top.g, top.b),
        .bg = StyleColor.fromRgb(bot.r, bot.g, bot.b),
    };
}

fn encodeQuadrant(
    surface: *const Surface,
    cx: usize,
    cy: usize,
    target_w: usize,
    target_h: usize,
) EncodedCell {
    const px = cx * 2;
    const py = cy * 2;
    const p = [4]Rgba{
        samplePixel(surface, px, py, target_w, target_h),
        samplePixel(surface, px + 1, py, target_w, target_h),
        samplePixel(surface, px, py + 1, target_w, target_h),
        samplePixel(surface, px + 1, py + 1, target_w, target_h),
    };

    var opaque_mask: u4 = 0;
    var opaque_count: u32 = 0;
    var or_sum: u32 = 0;
    var og_sum: u32 = 0;
    var ob_sum: u32 = 0;
    inline for (0..4) |i| {
        if (p[i].a != 0) {
            opaque_mask |= @as(u4, 1) << @intCast(i);
            opaque_count += 1;
            or_sum += p[i].r;
            og_sum += p[i].g;
            ob_sum += p[i].b;
        }
    }

    if (opaque_count == 0) {
        return .{ .glyph = " ", .fg = .default, .bg = .default };
    }

    if (opaque_count < 4) {
        const fg = StyleColor.fromRgb(
            @intCast(or_sum / opaque_count),
            @intCast(og_sum / opaque_count),
            @intCast(ob_sum / opaque_count),
        );
        return .{ .glyph = QUADRANT_GLYPHS[opaque_mask], .fg = fg, .bg = .default };
    }

    // All 4 pixels opaque: exact 2-color clustering over the 7 non-trivial bipartitions + uniform.
    const ur: i32 = @intCast(or_sum / 4);
    const ug: i32 = @intCast(og_sum / 4);
    const ub: i32 = @intCast(ob_sum / 4);

    var best_err: u64 = 0;
    for (p) |pix| {
        const dr = @as(i32, pix.r) - ur;
        const dg = @as(i32, pix.g) - ug;
        const db = @as(i32, pix.b) - ub;
        best_err += @intCast(dr * dr + dg * dg + db * db);
    }

    if (best_err == 0) {
        const uniform_color = StyleColor.fromRgb(@intCast(ur), @intCast(ug), @intCast(ub));
        return .{ .glyph = QUADRANT_GLYPHS[15], .fg = uniform_color, .bg = uniform_color };
    }

    var best_mask: u4 = 15;
    var best_fg = StyleColor.fromRgb(@intCast(ur), @intCast(ug), @intCast(ub));
    var best_bg = best_fg;

    // Masks 1..7 cover all 7 unique 2-set partitions (mask m is symmetric to ~m).
    var mask: u4 = 1;
    while (mask <= 7) : (mask += 1) {
        var fg_r: u32 = 0;
        var fg_g: u32 = 0;
        var fg_b: u32 = 0;
        var fg_n: u32 = 0;
        var bg_r: u32 = 0;
        var bg_g: u32 = 0;
        var bg_b: u32 = 0;
        var bg_n: u32 = 0;

        inline for (0..4) |i| {
            if ((mask & (@as(u4, 1) << @intCast(i))) != 0) {
                fg_r += p[i].r;
                fg_g += p[i].g;
                fg_b += p[i].b;
                fg_n += 1;
            } else {
                bg_r += p[i].r;
                bg_g += p[i].g;
                bg_b += p[i].b;
                bg_n += 1;
            }
        }

        const fmr: i32 = @intCast(fg_r / fg_n);
        const fmg: i32 = @intCast(fg_g / fg_n);
        const fmb: i32 = @intCast(fg_b / fg_n);
        const bmr: i32 = @intCast(bg_r / bg_n);
        const bmg: i32 = @intCast(bg_g / bg_n);
        const bmb: i32 = @intCast(bg_b / bg_n);

        var err: u64 = 0;
        inline for (0..4) |i| {
            const is_fg = (mask & (@as(u4, 1) << @intCast(i))) != 0;
            const dr = @as(i32, p[i].r) - (if (is_fg) fmr else bmr);
            const dg = @as(i32, p[i].g) - (if (is_fg) fmg else bmg);
            const db = @as(i32, p[i].b) - (if (is_fg) fmb else bmb);
            err += @intCast(dr * dr + dg * dg + db * db);
        }

        if (err < best_err) {
            best_err = err;
            best_mask = mask;
            best_fg = StyleColor.fromRgb(@intCast(fmr), @intCast(fmg), @intCast(fmb));
            best_bg = StyleColor.fromRgb(@intCast(bmr), @intCast(bmg), @intCast(bmb));
        }
    }

    return .{ .glyph = QUADRANT_GLYPHS[best_mask], .fg = best_fg, .bg = best_bg };
}

fn encodeBraille(
    surface: *const Surface,
    cx: usize,
    cy: usize,
    target_w: usize,
    target_h: usize,
) EncodedCell {
    const px = cx * 2;
    const py = cy * 4;

    const offsets = [8]struct { dx: usize, dy: usize, bit: u8 }{
        .{ .dx = 0, .dy = 0, .bit = 0x01 },
        .{ .dx = 0, .dy = 1, .bit = 0x02 },
        .{ .dx = 0, .dy = 2, .bit = 0x04 },
        .{ .dx = 1, .dy = 0, .bit = 0x08 },
        .{ .dx = 1, .dy = 1, .bit = 0x10 },
        .{ .dx = 1, .dy = 2, .bit = 0x20 },
        .{ .dx = 0, .dy = 3, .bit = 0x40 },
        .{ .dx = 1, .dy = 3, .bit = 0x80 },
    };

    var bits: u8 = 0;
    var lit_count: u32 = 0;
    var r_sum: u32 = 0;
    var g_sum: u32 = 0;
    var b_sum: u32 = 0;

    inline for (offsets) |o| {
        const p = samplePixel(surface, px + o.dx, py + o.dy, target_w, target_h);
        if (p.a > 0 and p.luminance() >= BRAILLE_LUMINANCE_THRESHOLD) {
            bits |= o.bit;
            lit_count += 1;
            r_sum += p.r;
            g_sum += p.g;
            b_sum += p.b;
        }
    }

    if (lit_count == 0) {
        return .{ .glyph = &BRAILLE_TABLE[0], .fg = .default, .bg = .default };
    }

    // Gentle brightness lift compensates for braille dots' low (~20%) cell fill area.
    const r_avg: u32 = r_sum / lit_count;
    const g_avg: u32 = g_sum / lit_count;
    const b_avg: u32 = b_sum / lit_count;
    return .{
        .glyph = &BRAILLE_TABLE[bits],
        .fg = StyleColor.fromRgb(
            @intCast(@min(255, (r_avg * 4 + 2) / 3)),
            @intCast(@min(255, (g_avg * 4 + 2) / 3)),
            @intCast(@min(255, (b_avg * 4 + 2) / 3)),
        ),
        .bg = .default,
    };
}

fn encodeShade(
    surface: *const Surface,
    cx: usize,
    cy: usize,
    target_w: usize,
    target_h: usize,
) EncodedCell {
    const p = samplePixel(surface, cx, cy, target_w, target_h);
    if (p.a == 0) {
        return .{ .glyph = " ", .fg = .default, .bg = .default };
    }
    const lum = std.math.clamp(p.luminance(), 0.0, 1.0);
    const idx: usize = @min(@as(usize, @intFromFloat(@round(lum * 4.0))), SHADE_GLYPHS.len - 1);
    return .{
        .glyph = SHADE_GLYPHS[idx],
        .fg = StyleColor.fromRgb(p.r, p.g, p.b),
        .bg = .default,
    };
}

fn encodeAscii(
    surface: *const Surface,
    cx: usize,
    cy: usize,
    target_w: usize,
    target_h: usize,
) EncodedCell {
    const p = samplePixel(surface, cx, cy, target_w, target_h);
    if (p.a == 0) {
        return .{ .glyph = " ", .fg = .default, .bg = .default };
    }
    const lum = std.math.clamp(p.luminance(), 0.0, 1.0);
    const idx: usize = @min(@as(usize, @intFromFloat(@round(lum * @as(f32, @floatFromInt(ASCII_RAMP.len - 1))))), ASCII_RAMP.len - 1);
    return .{
        .glyph = ASCII_RAMP[idx .. idx + 1],
        .fg = StyleColor.fromRgb(p.r, p.g, p.b),
        .bg = .default,
    };
}

/// Encode `surface` into 24-bit TrueColor `DrawCommand`s strictly within `[0..cell_w) x [0..cell_h)`.
/// All emitted `.draw_text` slices reference static comptime strings, so freeing the returned
/// slice with `allocator.free(commands)` releases 100% of allocated memory.
pub fn encodeToCommands(
    surface: *const Surface,
    encoder: Encoder,
    cell_w: u16,
    cell_h: u16,
    allocator: Allocator,
) ![]DrawCommand {
    var commands: std.ArrayList(DrawCommand) = .empty;
    errdefer commands.deinit(allocator);

    if (cell_w == 0 or cell_h == 0 or surface.width == 0 or surface.height == 0) {
        return commands.toOwnedSlice(allocator);
    }

    const ppc = encoder.pixelsPerCell();
    const target_w: usize = @as(usize, cell_w) * @as(usize, ppc.x);
    const target_h: usize = @as(usize, cell_h) * @as(usize, ppc.y);

    var last_fg: ?StyleColor = null;
    var last_bg: ?StyleColor = null;

    var cy: u16 = 0;
    while (cy < cell_h) : (cy += 1) {
        try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = cy } });

        var cx: u16 = 0;
        while (cx < cell_w) : (cx += 1) {
            const cell: EncodedCell = switch (encoder) {
                .half_block => encodeHalfBlock(surface, cx, cy, target_w, target_h),
                .quadrant => encodeQuadrant(surface, cx, cy, target_w, target_h),
                .sextant => encodeSextant(surface, cx, cy, target_w, target_h),
                .octant => encodeOctant(surface, cx, cy, target_w, target_h),
                .braille => encodeBraille(surface, cx, cy, target_w, target_h),
                .shade => encodeShade(surface, cx, cy, target_w, target_h),
                .ascii => encodeAscii(surface, cx, cy, target_w, target_h),
            };

            const style_changed = last_fg == null or last_bg == null or
                !std.meta.eql(last_fg.?, cell.fg) or
                !std.meta.eql(last_bg.?, cell.bg);
            if (style_changed) {
                try commands.append(allocator, .{ .set_style = Style{
                    .fg = cell.fg,
                    .bg = cell.bg,
                    .bold = (encoder == .braille),
                } });
                last_fg = cell.fg;
                last_bg = cell.bg;
            }

            try commands.append(allocator, .{ .draw_text = .{ .text = cell.glyph } });
        }
    }

    try commands.append(allocator, .reset_attributes);
    return commands.toOwnedSlice(allocator);
}

/// Lightweight `LocalWidgetVTable` wrapper that renders a `Surface` inside any `LayoutNode` `Rect`.
pub const PixelView = struct {
    surface: *const Surface,
    encoder: Encoder = .half_block,

    pub fn init(surface: *const Surface, encoder: Encoder) PixelView {
        return .{
            .surface = surface,
            .encoder = encoder,
        };
    }

    pub fn localWidget(self: *const PixelView) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
        };
    }

    pub fn node(self: *const PixelView) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn nodeSized(self: *const PixelView, sizing: Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    fn getPreferredWidth(ptr: *anyopaque) u16 {
        const self: *const PixelView = @ptrCast(@alignCast(ptr));
        if (self.surface.width == 0) return 0;
        const ppc = self.encoder.pixelsPerCell();
        const w: u32 = (@as(u32, self.surface.width) + ppc.x - 1) / ppc.x;
        return @intCast(@min(w, 65535));
    }

    fn getPreferredHeight(ptr: *anyopaque, _: u16) u16 {
        const self: *const PixelView = @ptrCast(@alignCast(ptr));
        if (self.surface.height == 0) return 0;
        const ppc = self.encoder.pixelsPerCell();
        const h: u32 = (@as(u32, self.surface.height) + ppc.y - 1) / ppc.y;
        return @intCast(@min(h, 65535));
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const self: *const PixelView = @ptrCast(@alignCast(ptr));
        return encodeToCommands(self.surface, self.encoder, size.w, size.h, allocator);
    }
};

// ─────────────────────────────────────────────────────────────────────────────
// Unit Tests
// ─────────────────────────────────────────────────────────────────────────────

fn verifyCommandsInBounds(commands: []const DrawCommand, cell_w: u16, cell_h: u16) !void {
    if (cell_w == 0 or cell_h == 0) {
        try std.testing.expectEqual(@as(usize, 0), commands.len);
        return;
    }

    var cur_x: u16 = 0;
    var cur_y: u16 = 0;
    var drawn_cells: usize = 0;
    var saw_reset = false;

    for (commands) |cmd| {
        switch (cmd) {
            .move_cursor => |pos| {
                try std.testing.expect(pos.x < cell_w);
                try std.testing.expect(pos.y < cell_h);
                cur_x = pos.x;
                cur_y = pos.y;
            },
            .draw_text => |t| {
                const cols = layout.utf8ColumnCount(t.text);
                try std.testing.expect(cols > 0);
                try std.testing.expect(cur_x + cols <= cell_w);
                try std.testing.expect(cur_y < cell_h);
                cur_x += cols;
                drawn_cells += cols;
            },
            .set_style => {},
            .reset_attributes => {
                saw_reset = true;
            },
            else => return error.UnexpectedDrawCommand,
        }
    }

    try std.testing.expectEqual(@as(usize, cell_w) * @as(usize, cell_h), drawn_cells);
    try std.testing.expect(saw_reset);
}

test "Encoder metadata, cycling, and pixelsPerCell" {
    try std.testing.expectEqualStrings("Half-Block", Encoder.half_block.name());
    try std.testing.expectEqualStrings("Quadrant", Encoder.quadrant.name());
    try std.testing.expectEqualStrings("Sextant", Encoder.sextant.name());
    try std.testing.expectEqualStrings("Octant", Encoder.octant.name());
    try std.testing.expectEqualStrings("Braille", Encoder.braille.name());
    try std.testing.expectEqualStrings("Shade", Encoder.shade.name());
    try std.testing.expectEqualStrings("ASCII", Encoder.ascii.name());

    // Full forward and reverse cycle
    var enc: Encoder = .half_block;
    for (0..7) |_| {
        try std.testing.expectEqual(enc, enc.next().prev());
        try std.testing.expectEqual(enc, enc.prev().next());
        enc = enc.next();
    }
    try std.testing.expectEqual(Encoder.half_block, enc);

    try std.testing.expectEqual(@as(u16, 1), Encoder.half_block.pixelsPerCell().x);
    try std.testing.expectEqual(@as(u16, 2), Encoder.half_block.pixelsPerCell().y);
    try std.testing.expectEqual(@as(u16, 2), Encoder.quadrant.pixelsPerCell().x);
    try std.testing.expectEqual(@as(u16, 2), Encoder.quadrant.pixelsPerCell().y);
    try std.testing.expectEqual(@as(u16, 2), Encoder.sextant.pixelsPerCell().x);
    try std.testing.expectEqual(@as(u16, 3), Encoder.sextant.pixelsPerCell().y);
    try std.testing.expectEqual(@as(u16, 2), Encoder.octant.pixelsPerCell().x);
    try std.testing.expectEqual(@as(u16, 4), Encoder.octant.pixelsPerCell().y);
    try std.testing.expectEqual(@as(u16, 2), Encoder.braille.pixelsPerCell().x);
    try std.testing.expectEqual(@as(u16, 4), Encoder.braille.pixelsPerCell().y);
    try std.testing.expectEqual(@as(u16, 1), Encoder.shade.pixelsPerCell().x);
    try std.testing.expectEqual(@as(u16, 1), Encoder.shade.pixelsPerCell().y);
    try std.testing.expectEqual(@as(u16, 1), Encoder.ascii.pixelsPerCell().x);
    try std.testing.expectEqual(@as(u16, 1), Encoder.ascii.pixelsPerCell().y);
}

test "All 7 encoders across 0x0, 1x1, 3x3, 20x10 and mismatched sizes with zero leaks" {
    const encoders = [_]Encoder{ .half_block, .quadrant, .sextant, .octant, .braille, .shade, .ascii };
    const sizes = [_]struct { w: u16, h: u16 }{
        .{ .w = 0, .h = 0 },
        .{ .w = 1, .h = 1 },
        .{ .w = 3, .h = 3 },
        .{ .w = 20, .h = 10 },
    };

    var surf = Surface.init(std.testing.allocator);
    defer surf.deinit();

    for (encoders) |enc| {
        const ppc = enc.pixelsPerCell();
        for (sizes) |sz| {
            // Exact matched surface dimensions
            try surf.resize(sz.w * ppc.x, sz.h * ppc.y);
            for (0..surf.height) |y| {
                for (0..surf.width) |x| {
                    const r: u8 = @intCast((x * 17) % 256);
                    const g: u8 = @intCast((y * 29) % 256);
                    const b: u8 = @intCast(((x + y) * 37) % 256);
                    surf.setPixel(@intCast(x), @intCast(y), Rgba.rgb(r, g, b));
                }
            }

            const cmds = try encodeToCommands(&surf, enc, sz.w, sz.h, std.testing.allocator);
            defer std.testing.allocator.free(cmds);
            try verifyCommandsInBounds(cmds, sz.w, sz.h);

            // Mismatched surface dimensions (smaller & larger)
            try surf.resize(5, 7);
            surf.fillRect(0, 0, 5, 7, Rgba.fromHex(0x33CC99));
            surf.drawLine(0, 0, 4, 6, Rgba.white);

            const mismatch_cmds = try encodeToCommands(&surf, enc, sz.w, sz.h, std.testing.allocator);
            defer std.testing.allocator.free(mismatch_cmds);
            try verifyCommandsInBounds(mismatch_cmds, sz.w, sz.h);
        }
    }
}

test "Specific encoder glyph accuracy: half_block, quadrant, braille, shade, ascii" {
    var surf = Surface.init(std.testing.allocator);
    defer surf.deinit();

    // 1. Half-block: top red, bottom blue -> "▀" with fg=red, bg=blue
    try surf.resize(1, 2);
    surf.setPixel(0, 0, Rgba.fromHex(0xFF0000));
    surf.setPixel(0, 1, Rgba.fromHex(0x0000FF));
    {
        const cmds = try encodeToCommands(&surf, .half_block, 1, 1, std.testing.allocator);
        defer std.testing.allocator.free(cmds);
        try verifyCommandsInBounds(cmds, 1, 1);
        var found_glyph = false;
        var found_style = false;
        for (cmds) |cmd| {
            switch (cmd) {
                .set_style => |st| {
                    try std.testing.expectEqual(@as(u32, 0xFF0000), st.fg.?.toU32());
                    try std.testing.expectEqual(@as(u32, 0x0000FF), st.bg.?.toU32());
                    found_style = true;
                },
                .draw_text => |t| {
                    try std.testing.expectEqualStrings("▀", t.text);
                    found_glyph = true;
                },
                else => {},
            }
        }
        try std.testing.expect(found_glyph and found_style);
    }

    // 2. Quadrant: top-left white, other 3 transparent -> "▘"
    try surf.resize(2, 2);
    surf.clear(Rgba.transparent);
    surf.setPixel(0, 0, Rgba.white);
    {
        const cmds = try encodeToCommands(&surf, .quadrant, 1, 1, std.testing.allocator);
        defer std.testing.allocator.free(cmds);
        try verifyCommandsInBounds(cmds, 1, 1);
        var saw_upper_left = false;
        for (cmds) |cmd| {
            if (cmd == .draw_text) {
                try std.testing.expectEqualStrings("▘", cmd.draw_text.text);
                saw_upper_left = true;
            }
        }
        try std.testing.expect(saw_upper_left);
    }

    // 3. Braille: all 8 dots lit -> U+28FF ("⣿")
    try surf.resize(2, 4);
    surf.clear(Rgba.white);
    {
        const cmds = try encodeToCommands(&surf, .braille, 1, 1, std.testing.allocator);
        defer std.testing.allocator.free(cmds);
        try verifyCommandsInBounds(cmds, 1, 1);
        var saw_full_braille = false;
        for (cmds) |cmd| {
            if (cmd == .draw_text) {
                try std.testing.expectEqualStrings("⣿", cmd.draw_text.text);
                saw_full_braille = true;
            }
        }
        try std.testing.expect(saw_full_braille);
    }

    // 4. Shade & ASCII: white -> "█" / "@", black -> " " / " "
    try surf.resize(2, 1);
    surf.setPixel(0, 0, Rgba.black);
    surf.setPixel(1, 0, Rgba.white);
    {
        const shade_cmds = try encodeToCommands(&surf, .shade, 2, 1, std.testing.allocator);
        defer std.testing.allocator.free(shade_cmds);
        try verifyCommandsInBounds(shade_cmds, 2, 1);
        var glyphs: [2][]const u8 = undefined;
        var g_idx: usize = 0;
        for (shade_cmds) |cmd| {
            if (cmd == .draw_text) {
                glyphs[g_idx] = cmd.draw_text.text;
                g_idx += 1;
            }
        }
        try std.testing.expectEqualStrings(" ", glyphs[0]);
        try std.testing.expectEqualStrings("█", glyphs[1]);
    }
    {
        const ascii_cmds = try encodeToCommands(&surf, .ascii, 2, 1, std.testing.allocator);
        defer std.testing.allocator.free(ascii_cmds);
        try verifyCommandsInBounds(ascii_cmds, 2, 1);
        var glyphs: [2][]const u8 = undefined;
        var g_idx: usize = 0;
        for (ascii_cmds) |cmd| {
            if (cmd == .draw_text) {
                glyphs[g_idx] = cmd.draw_text.text;
                g_idx += 1;
            }
        }
        try std.testing.expectEqualStrings(" ", glyphs[0]);
        try std.testing.expectEqualStrings("@", glyphs[1]);
    }
}

test "PixelView integrates with LayoutNode.renderTree" {
    var surf = Surface.init(std.testing.allocator);
    defer surf.deinit();
    try surf.resize(8, 8);
    surf.fillRect(0, 0, 8, 8, Rgba.fromHex(0x4488FF));

    const view = PixelView.init(&surf, .quadrant);
    try std.testing.expectEqual(@as(u16, 4), view.localWidget().getPreferredWidth());
    try std.testing.expectEqual(@as(u16, 4), view.localWidget().getPreferredHeight(80));

    // Inside a vbox container, fixed 4x4 sizing constrains bounds to [2..6) x [3..7)
    const children = [_]LayoutNode{
        view.nodeSized(.{ .w = .{ .fixed = 4 }, .h = .{ .fixed = 4 } }),
    };
    const root_node = LayoutNode.vbox(&children);

    const cmds = try layout.renderTree(&root_node, .{ .x = 2, .y = 3, .w = 10, .h = 10 }, std.testing.allocator);
    defer std.testing.allocator.free(cmds);

    var row_count: usize = 0;
    for (cmds) |cmd| {
        if (cmd == .move_cursor) {
            try std.testing.expect(cmd.move_cursor.x >= 2 and cmd.move_cursor.x < 6);
            try std.testing.expect(cmd.move_cursor.y >= 3 and cmd.move_cursor.y < 7);
            row_count += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 4), row_count);

    // Default grow node fills the given rect
    const grow_node = view.node();
    const grow_cmds = try layout.renderTree(&grow_node, .{ .x = 1, .y = 2, .w = 6, .h = 5 }, std.testing.allocator);
    defer std.testing.allocator.free(grow_cmds);
    var grow_rows: usize = 0;
    for (grow_cmds) |cmd| {
        if (cmd == .move_cursor) {
            try std.testing.expect(cmd.move_cursor.x >= 1 and cmd.move_cursor.x < 7);
            try std.testing.expect(cmd.move_cursor.y >= 2 and cmd.move_cursor.y < 7);
            grow_rows += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 5), grow_rows);
}
