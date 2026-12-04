//! Stateless cell-shader FX pipeline for Phosphor.
//!
//! Composes transparently with any existing `LayoutNode` subtree (`Box`, `Modal`,
//! `CommandPalette`, `TextArea`, `Button`, etc.) without modifying existing widgets.
//! Child `WidgetPosition` entries always bubble up through `FxNode.renderWithPositions`
//! so `HitMap` mouse hit-testing continues to work identically during and after FX.

const std = @import("std");
const Allocator = std.mem.Allocator;
const layout = @import("layout.zig");
const render_commands = @import("render_commands.zig");

pub const LayoutNode = layout.LayoutNode;
pub const LocalWidgetVTable = layout.LocalWidgetVTable;
pub const LayoutSize = layout.Size;
pub const Rect = layout.Rect;
pub const Sizing = layout.Sizing;
pub const RenderResult = layout.RenderResult;
pub const WidgetPosition = layout.WidgetPosition;
pub const DrawCommand = render_commands.DrawCommand;
pub const BoxStyle = render_commands.BoxStyle;
pub const LineStyle = render_commands.LineStyle;
pub const Style = render_commands.Style;
pub const StyleColor = render_commands.StyleColor;

/// Single terminal cell passed to cell shaders.
pub const Cell = struct {
    pub const MAX_MARKS: usize = 6;

    cp: u21 = ' ',
    fg: StyleColor = .default,
    bg: StyleColor = .default,
    bold: bool = false,
    dim: bool = false,
    italic: bool = false,
    underline: bool = false,
    /// Optional Unicode combining diacritical marks (e.g., Zalgo tendrils) attached to `cp`.
    marks: [MAX_MARKS]u16 = .{ 0, 0, 0, 0, 0, 0 },
    mark_len: u8 = 0,

    pub fn pushMark(self: *Cell, mark: u16) void {
        if (self.mark_len < MAX_MARKS) {
            self.marks[self.mark_len] = mark;
            self.mark_len += 1;
        }
    }
};

/// Directional sweep axis for directional shaders (`sweep_in`, `decrypt`).
pub const Direction = enum {
    left,
    right,
    top,
    bottom,
};

/// Per-cell context passed into `Fx.applyCell` and custom shader callbacks.
pub const ShaderContext = struct {
    x: u16,
    y: u16,
    width: u16,
    height: u16,
    progress: f32,
    seed: u64,
    direction: Direction = .left,
    accent: StyleColor = .default,
};

/// Built-in and custom cell shader kinds.
pub const EffectKind = enum {
    none,
    fade_in,
    fade_out,
    coalesce,
    dissolve,
    decrypt,
    sweep_in,
    glitch,
    pulse,
    zalgo,
    custom,
};

/// User-supplied pure cell shader callback.
pub const CustomShaderFn = *const fn (cell: *Cell, ctx: ShaderContext) void;

/// Stateless cell-shader effect specification (time-as-data).
pub const Fx = struct {
    kind: EffectKind = .none,
    duration_s: f32 = 0.35,
    elapsed_s: f32 = 0.0,
    seed: u64 = 0x9e3779b97f4a7c15,
    direction: Direction = .left,
    accent: StyleColor = .default,
    custom_fn: ?CustomShaderFn = null,

    // ─────────────────────────────────────────────────────────────
    // Constructors
    // ─────────────────────────────────────────────────────────────

    pub fn fadeIn(duration_s: f32, elapsed_s: f32) Fx {
        return .{ .kind = .fade_in, .duration_s = duration_s, .elapsed_s = elapsed_s };
    }

    pub fn fadeOut(duration_s: f32, elapsed_s: f32) Fx {
        return .{ .kind = .fade_out, .duration_s = duration_s, .elapsed_s = elapsed_s };
    }

    pub fn coalesce(duration_s: f32, elapsed_s: f32) Fx {
        return .{ .kind = .coalesce, .duration_s = duration_s, .elapsed_s = elapsed_s };
    }

    pub fn dissolve(duration_s: f32, elapsed_s: f32) Fx {
        return .{ .kind = .dissolve, .duration_s = duration_s, .elapsed_s = elapsed_s };
    }

    pub fn decrypt(duration_s: f32, elapsed_s: f32) Fx {
        return .{ .kind = .decrypt, .duration_s = duration_s, .elapsed_s = elapsed_s };
    }

    pub fn sweepIn(dir: Direction, duration_s: f32, elapsed_s: f32) Fx {
        return .{
            .kind = .sweep_in,
            .direction = dir,
            .duration_s = duration_s,
            .elapsed_s = elapsed_s,
        };
    }

    pub fn glitch(duration_s: f32, elapsed_s: f32) Fx {
        return .{ .kind = .glitch, .duration_s = duration_s, .elapsed_s = elapsed_s };
    }

    pub fn pulse(period_s: f32, elapsed_s: f32) Fx {
        return .{ .kind = .pulse, .duration_s = period_s, .elapsed_s = elapsed_s };
    }

    /// Looping wiggling Zalgo combining-mark text effect (from Phosphor's zalgo experiments).
    pub fn zalgo(period_s: f32, elapsed_s: f32) Fx {
        return .{ .kind = .zalgo, .duration_s = period_s, .elapsed_s = elapsed_s };
    }

    pub fn custom(fn_ptr: CustomShaderFn, duration_s: f32, elapsed_s: f32) Fx {
        return .{
            .kind = .custom,
            .custom_fn = fn_ptr,
            .duration_s = duration_s,
            .elapsed_s = elapsed_s,
        };
    }

    // ─────────────────────────────────────────────────────────────
    // Fluent modifiers
    // ─────────────────────────────────────────────────────────────

    pub fn withSeed(self: Fx, seed: u64) Fx {
        var copy = self;
        copy.seed = seed;
        return copy;
    }

    pub fn withAccent(self: Fx, accent: StyleColor) Fx {
        var copy = self;
        copy.accent = accent;
        return copy;
    }

    pub fn withDirection(self: Fx, dir: Direction) Fx {
        var copy = self;
        copy.direction = dir;
        return copy;
    }

    // ─────────────────────────────────────────────────────────────
    // Pure progress & lifecycle helpers
    // ─────────────────────────────────────────────────────────────

    /// Normalized progress in `[0.0, 1.0]`.
    /// For `.pulse`, wraps periodically via `@mod(elapsed_s, duration_s) / duration_s`
    /// so pulsing loops smoothly.
    pub fn progress(self: Fx) f32 {
        if (self.kind == .none) return 1.0;
        if (!std.math.isFinite(self.elapsed_s)) return 0.0;
        if (!std.math.isFinite(self.duration_s) or self.duration_s <= 0.0) {
            return if (self.kind == .pulse or self.kind == .zalgo) 0.0 else 1.0;
        }
        if (self.kind == .pulse or self.kind == .zalgo) {
            const wrapped = @mod(self.elapsed_s, self.duration_s) / self.duration_s;
            return std.math.clamp(wrapped, 0.0, 1.0);
        }
        return std.math.clamp(self.elapsed_s / self.duration_s, 0.0, 1.0);
    }

    /// Returns `true` while the effect needs per-frame ticks/shading.
    /// Non-looping effects return `false` once `elapsed_s >= duration_s` so callers
    /// (e.g. `Modal`, `CommandPalette`) drop to 0% idle CPU when finished.
    /// `.pulse` and `.zalgo` loop continuously while `duration_s > 0`.
    pub fn isActive(self: Fx) bool {
        if (self.kind == .none) return false;
        if (!std.math.isFinite(self.duration_s) or self.duration_s <= 0.0) return false;
        if (!std.math.isFinite(self.elapsed_s)) return false;
        if (self.kind == .pulse or self.kind == .zalgo) return true;
        if (self.kind == .custom and self.custom_fn == null) return false;
        return self.elapsed_s < self.duration_s;
    }

    // ─────────────────────────────────────────────────────────────
    // Pure deterministic cell shader
    // ─────────────────────────────────────────────────────────────

    /// Apply this effect's cell shader to `cell` at `ctx`.
    pub fn applyCell(self: Fx, cell: *Cell, ctx: ShaderContext) void {
        const p: f32 = if (std.math.isNan(ctx.progress)) 0.0 else std.math.clamp(ctx.progress, 0.0, 1.0);

        switch (self.kind) {
            .none => {},
            .fade_in => applyFade(cell, p),
            .fade_out => applyFade(cell, 1.0 - p),
            .coalesce => applyCoalesce(cell, ctx, p),
            .dissolve => applyDissolve(cell, ctx, p),
            .decrypt => applyDecrypt(cell, ctx, p),
            .sweep_in => applySweepIn(cell, ctx, p),
            .glitch => applyGlitch(cell, ctx, p),
            .pulse => applyPulse(cell, ctx, p),
            .zalgo => applyZalgo(cell, ctx, p),
            .custom => {
                if (self.custom_fn) |f| {
                    var clamped_ctx = ctx;
                    clamped_ctx.progress = p;
                    f(cell, clamped_ctx);
                }
            },
        }
    }
};

// ─────────────────────────────────────────────────────────────────
// Shader math & deterministic glyph tables
// ─────────────────────────────────────────────────────────────────

const COALESCE_GLYPHS = [_]u21{
    '░', '▒', '▓', '⠁', '⠃', '⠇', '⠏', '⠟',
    '⠿', '⣿', '·', '∘', '▪', '▫', '◇', '◈',
};

const DISSOLVE_GLYPHS = [_]u21{
    '·', '⠁', '⠂', '⠄', '⠈', '⠐', '░', '∘',
};

const CIPHER_GLYPHS = [_]u21{
    '0', '1', '2', '3', '4', '5', '6', '7',
    '8', '9', 'A', 'B', 'C', 'D', 'E', 'F',
    '#', '$', '%', '&', '*', '+', '=', '?',
    '@', '~', '^', 'ｱ', 'ｲ', 'ｳ', 'ｴ', 'ｵ',
    'ｶ', 'ｷ', 'ｸ', 'ｹ', 'ｺ', 'ｻ', 'ｼ', 'ｽ',
};

const GLITCH_GLYPHS = [_]u21{
    '▓', '▒', '░', '▄', '▀', '/', '\\', '╳',
};

/// Unicode combining diacritical marks extending UPWARD (from Phosphor's zalgo experiments).
const ZALGO_UP = [_]u16{
    0x030D, 0x030E, 0x0300, 0x0301, 0x0302, 0x0303, 0x0304, 0x0305,
    0x0306, 0x0307, 0x0308, 0x030A, 0x030B, 0x030C, 0x033D, 0x033E,
    0x033F, 0x035B,
};

/// Unicode combining diacritical marks extending DOWNWARD.
const ZALGO_DOWN = [_]u16{
    0x0329, 0x0348, 0x0323, 0x0324, 0x0325, 0x0326, 0x0327, 0x0328,
    0x032C, 0x032D, 0x032E, 0x0330, 0x0331, 0x0332, 0x0333,
};

/// Unicode combining diacritical marks overlaying THROUGH the glyph.
const ZALGO_MID = [_]u16{
    0x0334, 0x0335, 0x0336, 0x0337, 0x0338,
};

fn applyZalgo(cell: *Cell, ctx: ShaderContext, p: f32) void {
    // Keep spaces and box-drawing borders crisp so widget frames stay intact while text wiggles.
    if (cell.cp == ' ' or (cell.cp >= 0x2500 and cell.cp <= 0x257F)) return;

    // 12 wiggle frames per period + traveling sinusoidal wave across columns/rows.
    const frame_bucket: u64 = @intFromFloat(@floor(p * 12.0));
    const wave = 0.5 + 0.5 * @sin(p * std.math.tau + @as(f32, @floatFromInt(ctx.x)) * 0.45 - @as(f32, @floatFromInt(ctx.y)) * 0.7);
    const h = hashCell(ctx.x, ctx.y, ctx.seed ^ (frame_bucket *% 0x9e3779b97f4a7c15));

    // Upward tendrils (1..2 marks modulated by the traveling wiggle wave)
    const up_count: usize = if (wave > 0.65) 2 else if ((h & 1) == 0) 1 else 0;
    for (0..up_count) |k| {
        const mh = hashCell(ctx.x +% @as(u16, @intCast(k * 7)), ctx.y, h ^ 0x1111);
        cell.pushMark(ZALGO_UP[mh % ZALGO_UP.len]);
    }

    // Downward tendrils (1..2 marks out of phase with upward marks for organic wiggling)
    const down_count: usize = if (wave < 0.45) 2 else if (((h >> 2) & 1) == 0) 1 else 0;
    for (0..down_count) |k| {
        const mh = hashCell(ctx.x, ctx.y +% @as(u16, @intCast(k * 11 + 3)), h ^ 0x2222);
        cell.pushMark(ZALGO_DOWN[mh % ZALGO_DOWN.len]);
    }

    // Occasional strikethrough/overlay mark + subtle accent flicker on peak wave
    if ((h >> 4) % 5 == 0) {
        cell.pushMark(ZALGO_MID[(h >> 8) % ZALGO_MID.len]);
    }
    if (wave > 0.85 and ctx.accent != .default and ((h >> 12) & 3) == 0) {
        cell.fg = ctx.accent;
    }
}

fn hashCell(x: u16, y: u16, seed: u64) u64 {
    var z: u64 = seed ^
        (@as(u64, x) *% 0x9e3779b97f4a7c15) ^
        (@as(u64, y) *% 0xbf58476d1ce4e5b9);
    z = (z ^ (z >> 30)) *% 0xbf58476d1ce4e5b9;
    z = (z ^ (z >> 27)) *% 0x94d049bb133111eb;
    return z ^ (z >> 31);
}

fn hashFloat(h: u64) f32 {
    const bits: u32 = @truncate(h >> 40);
    return @as(f32, @floatFromInt(bits)) / 16777216.0;
}

fn scaleRgb(rgb: u32, factor: f32) StyleColor {
    const f = std.math.clamp(factor, 0.0, 2.0);
    const r: f32 = @floatFromInt((rgb >> 16) & 0xFF);
    const g: f32 = @floatFromInt((rgb >> 8) & 0xFF);
    const b: f32 = @floatFromInt(rgb & 0xFF);
    const nr: u8 = @intFromFloat(std.math.clamp(@round(r * f), 0.0, 255.0));
    const ng: u8 = @intFromFloat(std.math.clamp(@round(g * f), 0.0, 255.0));
    const nb: u8 = @intFromFloat(std.math.clamp(@round(b * f), 0.0, 255.0));
    return StyleColor.fromRgb(nr, ng, nb);
}

fn isBlankCell(cell: Cell) bool {
    return cell.cp == ' ' and cell.bg == .default;
}

fn applyFade(cell: *Cell, visibility: f32) void {
    if (visibility >= 1.0) return;
    if (visibility <= 0.0 or visibility < 0.15) {
        cell.* = .{};
        return;
    }
    if (isBlankCell(cell.*)) return;

    if (cell.fg == .rgb) {
        cell.fg = scaleRgb(cell.fg.rgb, visibility);
    }
    if (cell.bg == .rgb) {
        cell.bg = scaleRgb(cell.bg.rgb, visibility);
    }

    if (visibility < 0.35) {
        cell.dim = true;
        cell.bold = false;
    } else if (visibility < 0.70) {
        if (cell.fg != .rgb) {
            cell.dim = true;
        }
        cell.bold = false;
    }
}

fn applyCoalesce(cell: *Cell, ctx: ShaderContext, p: f32) void {
    if (p >= 1.0) return;
    if (isBlankCell(cell.*)) return;

    const h = hashCell(ctx.x, ctx.y, ctx.seed);
    const threshold: f32 = 0.05 + hashFloat(h) * 0.90;
    if (p >= threshold) return;

    if (p <= 0.0 or p < threshold * 0.35) {
        cell.* = .{};
        return;
    }

    const step: u64 = @intFromFloat(p * 24.0);
    const gh = hashCell(ctx.x, ctx.y, ctx.seed ^ (step *% 0x517cc1b727220a95));
    cell.cp = COALESCE_GLYPHS[@intCast(gh % COALESCE_GLYPHS.len)];
    cell.dim = true;
    cell.bold = false;
    if (ctx.accent != .default) {
        cell.fg = ctx.accent;
    }
}

fn applyDissolve(cell: *Cell, ctx: ShaderContext, p: f32) void {
    if (p <= 0.0) return;
    if (p >= 1.0) {
        cell.* = .{};
        return;
    }
    if (isBlankCell(cell.*)) return;

    const h = hashCell(ctx.x, ctx.y, ctx.seed);
    const threshold: f32 = 0.05 + hashFloat(h) * 0.90;
    if (p < threshold) return;

    const rem = (p - threshold) / (1.0 - threshold);
    if (rem > 0.55) {
        cell.* = .{};
        return;
    }

    const step: u64 = @intFromFloat(p * 24.0);
    const gh = hashCell(ctx.x, ctx.y, ctx.seed ^ (step *% 0x94d049bb133111eb));
    cell.cp = DISSOLVE_GLYPHS[@intCast(gh % DISSOLVE_GLYPHS.len)];
    cell.dim = true;
    cell.bold = false;
    if (ctx.accent != .default) {
        cell.fg = ctx.accent;
    }
}

fn normalizedAxisCoord(ctx: ShaderContext) f32 {
    return switch (ctx.direction) {
        .left => if (ctx.width <= 1) 0.0 else @as(f32, @floatFromInt(ctx.x)) / @as(f32, @floatFromInt(ctx.width - 1)),
        .right => if (ctx.width <= 1) 0.0 else 1.0 - (@as(f32, @floatFromInt(ctx.x)) / @as(f32, @floatFromInt(ctx.width - 1))),
        .top => if (ctx.height <= 1) 0.0 else @as(f32, @floatFromInt(ctx.y)) / @as(f32, @floatFromInt(ctx.height - 1)),
        .bottom => if (ctx.height <= 1) 0.0 else 1.0 - (@as(f32, @floatFromInt(ctx.y)) / @as(f32, @floatFromInt(ctx.height - 1))),
    };
}

fn applyDecrypt(cell: *Cell, ctx: ShaderContext, p: f32) void {
    if (p >= 1.0) return;
    if (isBlankCell(cell.*)) return;

    const h = hashCell(ctx.x, ctx.y, ctx.seed);
    const coord = normalizedAxisCoord(ctx);
    const jitter = hashFloat(h) * 0.12;
    const front = p * 1.28;
    const band: f32 = 0.16;

    if (coord + jitter <= front - band) {
        return; // Resolved to original cell
    }

    const step: u64 = @intFromFloat(p * 30.0);
    const ch = hashCell(ctx.x, ctx.y, ctx.seed ^ (step *% 0x9e3779b97f4a7c15));
    cell.cp = CIPHER_GLYPHS[@intCast(ch % CIPHER_GLYPHS.len)];

    if (coord + jitter <= front and p > 0.0) {
        // Bright glowing leading edge
        cell.bold = true;
        cell.dim = false;
        cell.fg = if (ctx.accent != .default) ctx.accent else StyleColor.fromRgb(80, 255, 160);
    } else {
        // Ahead of the decode wave
        cell.dim = true;
        cell.bold = false;
        if (ctx.accent != .default) {
            cell.fg = ctx.accent;
        }
    }
}

fn applySweepIn(cell: *Cell, ctx: ShaderContext, p: f32) void {
    if (p >= 1.0) return;
    if (p <= 0.0) {
        cell.* = .{};
        return;
    }

    const span: u16 = switch (ctx.direction) {
        .left, .right => ctx.width,
        .top, .bottom => ctx.height,
    };
    if (span == 0) return;

    const pos: u16 = switch (ctx.direction) {
        .left => ctx.x,
        .right => (ctx.width -| 1) -| ctx.x,
        .top => ctx.y,
        .bottom => (ctx.height -| 1) -| ctx.y,
    };

    const edge_f = p * @as(f32, @floatFromInt(span));
    const pos_f = @as(f32, @floatFromInt(pos));

    if (pos_f >= edge_f) {
        cell.* = .{};
        return;
    }

    if (edge_f - pos_f <= 2.0 and !isBlankCell(cell.*)) {
        cell.bold = true;
        cell.dim = false;
        if (ctx.accent != .default) {
            cell.fg = ctx.accent;
        } else if (cell.fg == .rgb) {
            cell.fg = scaleRgb(cell.fg.rgb, 1.35);
        }
    }
}

fn glitchRowHash(y: u16, p: f32, seed: u64) u64 {
    const bucket: u64 = @intFromFloat(p * 24.0);
    return hashCell(0, y, seed ^ (bucket *% 0x9e3779b97f4a7c15));
}

fn isGlitchRow(y: u16, p: f32, seed: u64) bool {
    return (glitchRowHash(y, p, seed) & 0x7) == 0;
}

fn applyGlitch(cell: *Cell, ctx: ShaderContext, p: f32) void {
    if (p >= 1.0) return;
    if (isBlankCell(cell.*)) return;

    if (!isGlitchRow(ctx.y, p, ctx.seed)) return;

    const bucket: u64 = @intFromFloat(p * 24.0);
    const ch = hashCell(ctx.x, ctx.y, ctx.seed ^ bucket);

    if ((ch & 0x3) == 0) {
        cell.cp = GLITCH_GLYPHS[@intCast((ch >> 8) % GLITCH_GLYPHS.len)];
    }

    if (((ch >> 4) & 0x3) == 0) {
        cell.bold = true;
        cell.dim = false;
        cell.fg = if (ctx.accent != .default)
            ctx.accent
        else if ((ch & 0x100) != 0)
            StyleColor.fromRgb(255, 68, 204)
        else
            StyleColor.fromRgb(68, 255, 255);
    }
}

fn applyPulse(cell: *Cell, ctx: ShaderContext, p: f32) void {
    if (isBlankCell(cell.*)) return;

    const phase: f32 = p * std.math.tau +
        (@as(f32, @floatFromInt(ctx.x)) * 0.18) +
        (@as(f32, @floatFromInt(ctx.y)) * 0.32);
    const wave: f32 = 0.5 + 0.5 * @sin(phase);

    if (cell.fg == .rgb) {
        cell.fg = scaleRgb(cell.fg.rgb, 0.55 + 0.65 * wave);
    }
    if (cell.bg == .rgb) {
        cell.bg = scaleRgb(cell.bg.rgb, 0.75 + 0.35 * wave);
    }

    if (wave > 0.78) {
        cell.bold = true;
        cell.dim = false;
        if (ctx.accent != .default and wave > 0.90) {
            cell.fg = ctx.accent;
        }
    } else if (wave < 0.25) {
        cell.dim = true;
        cell.bold = false;
    }
}

// ─────────────────────────────────────────────────────────────────
// FxNode: LocalWidgetVTable wrapper for any LayoutNode subtree
// ─────────────────────────────────────────────────────────────────

const GridCell = struct {
    cell: Cell = .{},
    reverse: bool = false,
    written: bool = false,
};

fn styleColorsEqual(a: StyleColor, b: StyleColor) bool {
    return std.meta.eql(a, b);
}

fn cellsEqual(a: Cell, b: Cell) bool {
    return a.cp == b.cp and
        styleColorsEqual(a.fg, b.fg) and
        styleColorsEqual(a.bg, b.bg) and
        a.bold == b.bold and
        a.dim == b.dim and
        a.italic == b.italic and
        a.underline == b.underline;
}

fn gridStylesEqual(a: GridCell, b: GridCell) bool {
    return styleColorsEqual(a.cell.fg, b.cell.fg) and
        styleColorsEqual(a.cell.bg, b.cell.bg) and
        a.cell.bold == b.cell.bold and
        a.cell.dim == b.cell.dim and
        a.cell.italic == b.cell.italic and
        a.cell.underline == b.cell.underline and
        a.reverse == b.reverse;
}

/// Transparent layout wrapper that applies an `Fx` cell shader to any child `LayoutNode`
/// while preserving layout measurement and bubbling child `WidgetPosition` entries for `HitMap`.
pub const FxNode = struct {
    child: LayoutNode,
    effect: Fx = .{},

    pub fn init(child: LayoutNode, effect: Fx) FxNode {
        return .{
            .child = child,
            .effect = effect,
        };
    }

    /// Allocate an `*FxNode` in `allocator` (e.g. `Ui`'s per-frame arena) and return a
    /// `LayoutNode` that inherits `child.sizing` and applies `effect`.
    pub fn wrap(allocator: Allocator, child: LayoutNode, effect: Fx) !LayoutNode {
        const ptr = try allocator.create(FxNode);
        ptr.* = FxNode.init(child, effect);
        return ptr.node();
    }

    pub fn localWidget(self: *const FxNode) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
            .renderWithPositionsFn = renderWithPositions,
        };
    }

    pub fn node(self: *const FxNode) LayoutNode {
        return .{
            .sizing = self.child.sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn nodeSized(self: *const FxNode, sizing: Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    fn getPreferredWidth(ptr: *anyopaque) u16 {
        const self: *const FxNode = @ptrCast(@alignCast(ptr));
        return measureNodeWidth(&self.child);
    }

    fn getPreferredHeight(ptr: *anyopaque, width: u16) u16 {
        const self: *const FxNode = @ptrCast(@alignCast(ptr));
        return measureNodeHeight(&self.child, width);
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const res = try renderWithPositions(ptr, size, allocator);
        allocator.free(res.widget_positions);
        return res.commands;
    }

    fn renderWithPositions(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) !RenderResult {
        const self: *const FxNode = @ptrCast(@alignCast(ptr));

        if (size.w == 0 or size.h == 0) {
            return .{
                .commands = try allocator.alloc(DrawCommand, 0),
                .widget_positions = try allocator.alloc(WidgetPosition, 0),
            };
        }

        const child_bounds = Rect{ .x = 0, .y = 0, .w = size.w, .h = size.h };
        const child_res = try layout.renderTreeWithPositions(&self.child, child_bounds, allocator);

        // Identity fast-path: zero shader overhead when finished (except fade_out/dissolve which stay blanked)
        if (!self.effect.isActive() and self.effect.kind != .fade_out and self.effect.kind != .dissolve) {
            return child_res;
        }

        defer allocator.free(child_res.commands);
        errdefer allocator.free(child_res.widget_positions);

        const total_cells: usize = @as(usize, size.w) * @as(usize, size.h);
        const grid = try allocator.alloc(GridCell, total_cells);
        defer allocator.free(grid);
        @memset(grid, GridCell{});

        const cursor_info = rasterizeCommands(child_res.commands, grid, size.w, size.h);

        const p = self.effect.progress();

        // Optional deterministic horizontal row jitter for active `.glitch`
        if (self.effect.kind == .glitch and self.effect.isActive() and size.w >= 4) {
            const row_tmp = try allocator.alloc(GridCell, size.w);
            defer allocator.free(row_tmp);

            var y: u16 = 0;
            while (y < size.h) : (y += 1) {
                if (!isGlitchRow(y, p, self.effect.seed)) continue;
                const rh = glitchRowHash(y, p, self.effect.seed);
                const shift: i32 = @as(i32, @intCast((rh >> 8) % 5)) - 2; // -2..+2
                if (shift == 0) continue;

                const row_start = @as(usize, y) * @as(usize, size.w);
                const row_slice = grid[row_start .. row_start + size.w];
                @memcpy(row_tmp, row_slice);
                @memset(row_slice, GridCell{});

                for (0..size.w) |x| {
                    const dst_i: i32 = @as(i32, @intCast(x)) + shift;
                    if (dst_i >= 0 and dst_i < @as(i32, @intCast(size.w))) {
                        const dst: usize = @intCast(dst_i);
                        row_slice[dst] = row_tmp[x];
                    }
                    if (row_tmp[x].written) {
                        row_slice[x].written = true;
                    }
                }
            }
        }

        // Run cell shader across (0..w, 0..h)
        var y: u16 = 0;
        while (y < size.h) : (y += 1) {
            const row_offset = @as(usize, y) * @as(usize, size.w);
            var x: u16 = 0;
            while (x < size.w) : (x += 1) {
                const gc = &grid[row_offset + x];
                const before = gc.cell;
                self.effect.applyCell(&gc.cell, .{
                    .x = x,
                    .y = y,
                    .width = size.w,
                    .height = size.h,
                    .progress = p,
                    .seed = self.effect.seed,
                    .direction = self.effect.direction,
                    .accent = self.effect.accent,
                });
                if (!cellsEqual(before, gc.cell)) {
                    gc.written = true;
                }
            }
        }

        const out_cmds = try emitGridCommands(grid, size.w, size.h, cursor_info, self.effect, p, allocator);
        return .{
            .commands = out_cmds,
            .widget_positions = child_res.widget_positions,
        };
    }
};

// ─────────────────────────────────────────────────────────────────
// Layout measurement helpers (mirrors layout.zig for transparent sizing)
// ─────────────────────────────────────────────────────────────────

fn measureNodeWidth(node: *const LayoutNode) u16 {
    const pad_h = node.padding.horizontal();
    const content_w: u16 = switch (node.content) {
        .widget => |w| w.getPreferredWidth(),
        .local_widget => |w| w.getPreferredWidth(),
        .children => |children| blk: {
            if (children.len == 0) break :blk 0;
            if (node.direction == .horizontal) {
                var total: u16 = 0;
                for (children) |*child| {
                    total +|= intrinsicWidth(child);
                }
                const gaps = node.gap *| @as(u16, @intCast(@min(children.len -| 1, std.math.maxInt(u16))));
                break :blk total +| gaps;
            } else {
                var max_w: u16 = 0;
                for (children) |*child| {
                    max_w = @max(max_w, intrinsicWidth(child));
                }
                break :blk max_w;
            }
        },
        .empty, .cursor => 0,
        .text => |str| layout.utf8ColumnCount(str),
        .styled => |s| intrinsicWidth(s.child),
        .clip => |c| intrinsicWidth(c),
        .overlay => |ov| @max(intrinsicWidth(ov.base), intrinsicWidth(ov.floating)),
        .canvas => |ref| @intCast(@min(ref.width.*, 65535)),
    };
    return content_w +| pad_h;
}

fn intrinsicWidth(node: *const LayoutNode) u16 {
    return switch (node.sizing.w) {
        .fixed => |size| size,
        .fit => |fit| std.math.clamp(measureNodeWidth(node), fit.min, fit.max),
        .grow, .percent => measureNodeWidth(node),
    };
}

fn measureNodeHeight(node: *const LayoutNode, available_width: u16) u16 {
    const pad_v = node.padding.vertical();
    const inner_w = available_width -| node.padding.horizontal();
    const content_h: u16 = switch (node.content) {
        .widget => |w| w.getPreferredHeight(inner_w),
        .local_widget => |w| w.getPreferredHeight(inner_w),
        .children => |children| blk: {
            if (children.len == 0) break :blk 0;
            if (node.direction == .vertical) {
                var total: u16 = 0;
                for (children) |*child| {
                    const cw: u16 = switch (child.sizing.w) {
                        .fixed => |sz| @min(sz, inner_w),
                        .percent => |pct| @intCast((@as(u32, inner_w) * @min(pct, 100)) / 100),
                        .fit => |fit| @min(std.math.clamp(measureNodeWidth(child), fit.min, fit.max), inner_w),
                        .grow => |grow| @min(std.math.clamp(inner_w, grow.min, grow.max), inner_w),
                    };
                    total +|= intrinsicHeight(child, cw);
                }
                const gaps = node.gap *| @as(u16, @intCast(@min(children.len -| 1, std.math.maxInt(u16))));
                break :blk total +| gaps;
            } else {
                var max_h: u16 = 0;
                for (children) |*child| {
                    max_h = @max(max_h, intrinsicHeight(child, inner_w));
                }
                break :blk max_h;
            }
        },
        .empty, .cursor => 0,
        .text => 1,
        .styled => |s| intrinsicHeight(s.child, inner_w),
        .clip => |c| intrinsicHeight(c, inner_w),
        .overlay => |ov| @max(intrinsicHeight(ov.base, inner_w), intrinsicHeight(ov.floating, inner_w)),
        .canvas => |ref| @intCast(@min(ref.height.*, 65535)),
    };
    return content_h +| pad_v;
}

fn intrinsicHeight(node: *const LayoutNode, available_width: u16) u16 {
    return switch (node.sizing.h) {
        .fixed => |size| size,
        .fit => |fit| std.math.clamp(measureNodeHeight(node, available_width), fit.min, fit.max),
        .grow, .percent => measureNodeHeight(node, available_width),
    };
}

// ─────────────────────────────────────────────────────────────────
// DrawCommand rasterizer & compact run emitter
// ─────────────────────────────────────────────────────────────────

const CursorInfo = struct {
    visible: bool = false,
    x: u16 = 0,
    y: u16 = 0,
};

const RasterState = struct {
    grid: []GridCell,
    width: u16,
    height: u16,
    cur_x: u16 = 0,
    cur_y: u16 = 0,
    fg: StyleColor = .default,
    bg: StyleColor = .default,
    bold: bool = false,
    dim: bool = false,
    italic: bool = false,
    underline: bool = false,
    reverse: bool = false,
    cursor: CursorInfo = .{},

    fn putCell(self: *RasterState, x: u16, y: u16, cp: u21) void {
        if (x >= self.width or y >= self.height) return;
        const idx = @as(usize, y) * @as(usize, self.width) + @as(usize, x);
        self.grid[idx] = .{
            .cell = .{
                .cp = cp,
                .fg = self.fg,
                .bg = self.bg,
                .bold = self.bold,
                .dim = self.dim,
                .italic = self.italic,
                .underline = self.underline,
            },
            .reverse = self.reverse,
            .written = true,
        };
    }

    fn drawText(self: *RasterState, text: []const u8) void {
        var i: usize = 0;
        while (i < text.len) {
            const byte = text[i];
            if (byte == '\n') {
                self.cur_y +|= 1;
                self.cur_x = 0;
                i += 1;
                continue;
            }
            if (byte == '\r') {
                self.cur_x = 0;
                i += 1;
                continue;
            }

            const cp_len = std.unicode.utf8ByteSequenceLength(byte) catch 1;
            const valid_len = if (i + cp_len <= text.len) cp_len else 1;
            const cp: u21 = if (i + cp_len <= text.len)
                std.unicode.utf8Decode(text[i..][0..cp_len]) catch byte
            else
                byte;

            self.putCell(self.cur_x, self.cur_y, cp);
            self.cur_x +|= 1;
            i += valid_len;
        }
    }

    fn drawBox(self: *RasterState, x: u16, y: u16, w: u16, h: u16, style: BoxStyle) void {
        if (w < 2 or h < 2) return;
        const Chars = struct { tl: u21, tr: u21, bl: u21, br: u21, h: u21, v: u21 };
        const chars: Chars = switch (style) {
            .single, .square => .{ .tl = '┌', .tr = '┐', .bl = '└', .br = '┘', .h = '─', .v = '│' },
            .rounded => .{ .tl = '╭', .tr = '╮', .bl = '╰', .br = '╯', .h = '─', .v = '│' },
            .double => .{ .tl = '╔', .tr = '╗', .bl = '╚', .br = '╝', .h = '═', .v = '║' },
            .heavy => .{ .tl = '┏', .tr = '┓', .bl = '┗', .br = '┛', .h = '━', .v = '┃' },
            .dotted => .{ .tl = '┌', .tr = '┐', .bl = '└', .br = '┘', .h = '┄', .v = '┆' },
        };

        const right = x +| (w - 1);
        const bottom = y +| (h - 1);

        self.putCell(x, y, chars.tl);
        self.putCell(right, y, chars.tr);
        self.putCell(x, bottom, chars.bl);
        self.putCell(right, bottom, chars.br);

        var dx: u16 = 1;
        while (dx < w - 1) : (dx += 1) {
            self.putCell(x +| dx, y, chars.h);
            self.putCell(x +| dx, bottom, chars.h);
        }
        var dy: u16 = 1;
        while (dy < h - 1) : (dy += 1) {
            self.putCell(x, y +| dy, chars.v);
            self.putCell(right, y +| dy, chars.v);
        }
    }

    fn drawLine(self: *RasterState, x: u16, y: u16, length: u16, dir: render_commands.Direction, style: LineStyle) void {
        const ch: u21 = switch (dir) {
            .horizontal => switch (style) {
                .single => '─',
                .double => '═',
                .dotted => '┄',
                .heavy => '━',
            },
            .vertical => switch (style) {
                .single => '│',
                .double => '║',
                .dotted => '┆',
                .heavy => '┃',
            },
        };

        var i: u16 = 0;
        while (i < length) : (i += 1) {
            switch (dir) {
                .horizontal => self.putCell(x +| i, y, ch),
                .vertical => self.putCell(x, y +| i, ch),
            }
        }
    }
};

fn rasterizeCommands(commands: []const DrawCommand, grid: []GridCell, w: u16, h: u16) CursorInfo {
    var st = RasterState{
        .grid = grid,
        .width = w,
        .height = h,
    };

    for (commands) |cmd| {
        switch (cmd) {
            .move_cursor => |pos| {
                st.cur_x = pos.x;
                st.cur_y = pos.y;
            },
            .draw_text => |t| {
                st.drawText(t.text);
            },
            .draw_box => |b| {
                st.drawBox(b.x, b.y, b.width, b.height, b.style);
            },
            .draw_line => |l| {
                st.drawLine(l.x, l.y, l.length, l.direction, l.style);
            },
            .set_color => |c| {
                if (c.fg) |fg| st.fg = .{ .ansi = fg };
                if (c.bg) |bg| st.bg = .{ .ansi = bg };
            },
            .set_style => |s| {
                if (s.fg) |fg| st.fg = fg;
                if (s.bg) |bg| st.bg = bg;
                st.bold = s.bold;
                st.dim = s.dim;
                st.italic = s.italic;
                st.underline = s.underline;
                st.reverse = s.reverse;
            },
            .reset_attributes => {
                st.fg = .default;
                st.bg = .default;
                st.bold = false;
                st.dim = false;
                st.italic = false;
                st.underline = false;
                st.reverse = false;
            },
            .clear_screen => {
                @memset(st.grid, GridCell{ .written = true });
                st.cur_x = 0;
                st.cur_y = 0;
            },
            .clear_line => {
                if (st.cur_y < st.height) {
                    const row_offset = @as(usize, st.cur_y) * @as(usize, st.width);
                    var x: u16 = st.cur_x;
                    while (x < st.width) : (x += 1) {
                        st.grid[row_offset + x] = .{ .written = true };
                    }
                }
            },
            .show_cursor => |sc| {
                st.cursor.visible = sc.visible;
                if (sc.visible) {
                    st.cursor.x = st.cur_x;
                    st.cursor.y = st.cur_y;
                }
            },
            .tint_rect, .set_preserve_bg => {},
            .flush => {},
        }
    }

    return st.cursor;
}

fn emitGridCommands(
    grid: []const GridCell,
    w: u16,
    h: u16,
    cursor_info: CursorInfo,
    fx: Fx,
    p: f32,
    allocator: Allocator,
) ![]DrawCommand {
    var out: std.ArrayList(DrawCommand) = .empty;
    errdefer {
        for (out.items) |cmd| {
            if (cmd == .draw_text) allocator.free(cmd.draw_text.text);
        }
        out.deinit(allocator);
    }

    var last_style: ?GridCell = null;
    var emitted_any = false;

    var y: u16 = 0;
    while (y < h) : (y += 1) {
        const row_offset = @as(usize, y) * @as(usize, w);
        var x: u16 = 0;
        while (x < w) {
            const start_gc = grid[row_offset + x];
            if (!start_gc.written) {
                x += 1;
                continue;
            }

            // Merge contiguous written cells on this row with identical style into a single `.draw_text` run
            const run_start_x = x;
            var run_buf: std.ArrayList(u8) = .empty;
            errdefer run_buf.deinit(allocator);

            while (x < w) : (x += 1) {
                const gc = grid[row_offset + x];
                if (!gc.written or !gridStylesEqual(start_gc, gc)) break;
                var utf8_tmp: [4]u8 = undefined;
                const n = std.unicode.utf8Encode(gc.cell.cp, &utf8_tmp) catch blk: {
                    utf8_tmp[0] = ' ';
                    break :blk @as(usize, 1);
                };
                try run_buf.appendSlice(allocator, utf8_tmp[0..n]);
                if (gc.cell.mark_len > 0) {
                    const m_count: usize = @min(gc.cell.mark_len, Cell.MAX_MARKS);
                    for (0..m_count) |m| {
                        const mn = std.unicode.utf8Encode(@intCast(gc.cell.marks[m]), &utf8_tmp) catch continue;
                        try run_buf.appendSlice(allocator, utf8_tmp[0..mn]);
                    }
                }
            }

            if (run_buf.items.len == 0) {
                run_buf.deinit(allocator);
                continue;
            }

            try out.append(allocator, .{ .move_cursor = .{ .x = run_start_x, .y = y } });

            const need_style = if (last_style) |ls| !gridStylesEqual(ls, start_gc) else true;
            if (need_style) {
                try out.append(allocator, .{ .set_style = .{
                    .fg = start_gc.cell.fg,
                    .bg = start_gc.cell.bg,
                    .bold = start_gc.cell.bold,
                    .dim = start_gc.cell.dim,
                    .italic = start_gc.cell.italic,
                    .underline = start_gc.cell.underline,
                    .reverse = start_gc.reverse,
                } });
                last_style = start_gc;
            }

            const owned_text = try run_buf.toOwnedSlice(allocator);
            errdefer allocator.free(owned_text);
            try out.append(allocator, .{ .draw_text = .{ .text = owned_text } });
            emitted_any = true;
        }
    }

    if (emitted_any) {
        try out.append(allocator, .reset_attributes);
    }

    const suppress_cursor = (fx.kind == .fade_out or fx.kind == .dissolve) and p >= 0.8;
    if (cursor_info.visible and !suppress_cursor and cursor_info.x < w and cursor_info.y < h) {
        try out.append(allocator, .{ .move_cursor = .{ .x = cursor_info.x, .y = cursor_info.y } });
        try out.append(allocator, .{ .show_cursor = .{ .visible = true } });
    }

    return out.toOwnedSlice(allocator);
}

// ─────────────────────────────────────────────────────────────────
// Unit Tests
// ─────────────────────────────────────────────────────────────────

test "Fx progress and isActive lifecycle semantics" {
    const testing = std.testing;

    // .none is never active
    const none_fx = Fx{};
    try testing.expect(!none_fx.isActive());
    try testing.expectEqual(@as(f32, 1.0), none_fx.progress());

    // Non-looping effects finish at elapsed_s >= duration_s
    const fi_start = Fx.fadeIn(0.4, 0.0);
    try testing.expect(fi_start.isActive());
    try testing.expectApproxEqAbs(@as(f32, 0.0), fi_start.progress(), 1e-6);

    const fi_mid = Fx.fadeIn(0.4, 0.2);
    try testing.expect(fi_mid.isActive());
    try testing.expectApproxEqAbs(@as(f32, 0.5), fi_mid.progress(), 1e-6);

    const fi_done = Fx.fadeIn(0.4, 0.4);
    try testing.expect(!fi_done.isActive());
    try testing.expectApproxEqAbs(@as(f32, 1.0), fi_done.progress(), 1e-6);

    const fi_over = Fx.fadeIn(0.4, 1.5);
    try testing.expect(!fi_over.isActive());
    try testing.expectApproxEqAbs(@as(f32, 1.0), fi_over.progress(), 1e-6);

    // Zero duration is immediately inactive
    const zero_dur = Fx.coalesce(0.0, 0.0);
    try testing.expect(!zero_dur.isActive());
    try testing.expectApproxEqAbs(@as(f32, 1.0), zero_dur.progress(), 1e-6);

    // .pulse wraps smoothly via @mod and stays active while period_s > 0
    const p1 = Fx.pulse(2.0, 0.5);
    try testing.expect(p1.isActive());
    try testing.expectApproxEqAbs(@as(f32, 0.25), p1.progress(), 1e-6);

    const p2 = Fx.pulse(2.0, 2.5);
    try testing.expect(p2.isActive());
    try testing.expectApproxEqAbs(@as(f32, 0.25), p2.progress(), 1e-6);

    const p_zero = Fx.pulse(0.0, 1.0);
    try testing.expect(!p_zero.isActive());
    try testing.expectApproxEqAbs(@as(f32, 0.0), p_zero.progress(), 1e-6);
}

test "All built-in effects: determinism and identity at progress=1.0" {
    const testing = std.testing;

    const orig = Cell{
        .cp = 'X',
        .fg = StyleColor.fromRgb(200, 120, 60),
        .bg = StyleColor.fromRgb(20, 30, 40),
        .bold = true,
        .dim = false,
        .italic = true,
        .underline = true,
    };

    const identity_effects = [_]Fx{
        Fx.fadeIn(1.0, 1.0),
        Fx.coalesce(1.0, 1.0),
        Fx.decrypt(1.0, 1.0),
        Fx.sweepIn(.left, 1.0, 1.0),
        Fx.sweepIn(.right, 1.0, 1.0),
        Fx.sweepIn(.top, 1.0, 1.0),
        Fx.sweepIn(.bottom, 1.0, 1.0),
        Fx.glitch(1.0, 1.0),
    };

    // Exact identity at progress = 1.0
    for (identity_effects) |fx| {
        var c = orig;
        fx.applyCell(&c, .{
            .x = 3,
            .y = 2,
            .width = 10,
            .height = 5,
            .progress = 1.0,
            .seed = fx.seed,
            .direction = fx.direction,
            .accent = StyleColor.fromRgb(100, 255, 200),
        });
        try testing.expect(cellsEqual(orig, c));
    }

    // fade_out and dissolve are identity at 0.0 and blank at 1.0
    const exit_effects = [_]Fx{
        Fx.fadeOut(1.0, 0.0),
        Fx.dissolve(1.0, 0.0),
    };
    for (exit_effects) |fx| {
        var c0 = orig;
        fx.applyCell(&c0, .{ .x = 2, .y = 1, .width = 10, .height = 5, .progress = 0.0, .seed = fx.seed });
        try testing.expect(cellsEqual(orig, c0));

        var c1 = orig;
        fx.applyCell(&c1, .{ .x = 2, .y = 1, .width = 10, .height = 5, .progress = 1.0, .seed = fx.seed });
        try testing.expect(cellsEqual(Cell{}, c1));
    }

    // Determinism across progress = 0.0, 0.5, 1.0 for every built-in effect
    const all_effects = [_]Fx{
        Fx{},
        Fx.fadeIn(1.0, 0.5),
        Fx.fadeOut(1.0, 0.5),
        Fx.coalesce(1.0, 0.5),
        Fx.dissolve(1.0, 0.5),
        Fx.decrypt(1.0, 0.5),
        Fx.sweepIn(.left, 1.0, 0.5),
        Fx.sweepIn(.right, 1.0, 0.5),
        Fx.sweepIn(.top, 1.0, 0.5),
        Fx.sweepIn(.bottom, 1.0, 0.5),
        Fx.glitch(1.0, 0.5),
        Fx.pulse(1.0, 0.5),
    };

    const progresses = [_]f32{ 0.0, 0.5, 1.0 };
    for (all_effects) |fx| {
        for (progresses) |p| {
            var a = orig;
            var b = orig;
            const ctx = ShaderContext{
                .x = 4,
                .y = 1,
                .width = 12,
                .height = 6,
                .progress = p,
                .seed = fx.seed,
                .direction = fx.direction,
                .accent = StyleColor.fromRgb(80, 220, 255),
            };
            fx.applyCell(&a, ctx);
            fx.applyCell(&b, ctx);
            try testing.expect(cellsEqual(a, b));
        }
    }
}

test "Custom shader callback is invoked with ShaderContext" {
    const testing = std.testing;

    const invertToStar = struct {
        fn shade(cell: *Cell, ctx: ShaderContext) void {
            if (ctx.progress >= 0.5 and cell.cp != ' ') {
                cell.cp = '*';
                cell.bold = true;
            }
        }
    }.shade;

    const fx = Fx.custom(invertToStar, 1.0, 0.5);
    try testing.expect(fx.isActive());

    var cell = Cell{ .cp = 'A' };
    fx.applyCell(&cell, .{ .x = 0, .y = 0, .width = 4, .height = 1, .progress = 0.5, .seed = fx.seed });
    try testing.expectEqual(@as(u21, '*'), cell.cp);
    try testing.expect(cell.bold);
}

test "FxNode wraps Box and bubbles child WidgetPosition into HitMap" {
    const testing = std.testing;
    const Box = @import("widgets/box.zig").Box;
    const hit_test = @import("hit_test.zig");

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var marker = layout.LocalText.init("Click Me");
    const inner_node = LayoutNode.localWidget(marker.localWidget());
    const box = Box.init(&inner_node, .{
        .border = .rounded,
        .title = "FX Box",
        .padding = layout.Padding.xy(1, 2),
    });

    // Active decrypt shader wrapping Box
    const fx_node = try FxNode.wrap(alloc, box.node(), Fx.decrypt(0.5, 0.25).withAccent(StyleColor.fromRgb(0, 255, 180)));

    const res = try layout.renderTreeWithPositions(&fx_node, .{ .x = 5, .y = 3, .w = 24, .h = 8 }, alloc);
    try testing.expect(res.commands.len > 0);

    // Verify HitMap finds the inner LocalText at exact screen coordinates:
    // origin (5, 3) + border (1, 1) + padding (left=2, top=1) = (8, 5), size (18, 4)
    const hm = hit_test.HitMap{ .positions = res.widget_positions };
    const bounds = hm.boundsOf(&marker);
    try testing.expect(bounds != null);
    try testing.expectEqual(Rect{ .x = 8, .y = 5, .w = 18, .h = 4 }, bounds.?);
    try testing.expect(hm.contains(&marker, 9, 6));
    try testing.expect(!hm.contains(&marker, 5, 3));
}

test "FxNode identity fast-path forwards child commands with zero leaks under std.testing.allocator" {
    const testing = std.testing;

    var marker = layout.LocalText.init("Hello");
    const child = LayoutNode.localWidget(marker.localWidget());
    const fx_node = FxNode.init(child, Fx.fadeIn(0.3, 0.5)); // finished -> identity fast-path
    const root = fx_node.node();

    const res = try layout.renderTreeWithPositions(&root, .{ .x = 2, .y = 1, .w = 12, .h = 3 }, testing.allocator);
    defer testing.allocator.free(res.commands);
    defer testing.allocator.free(res.widget_positions);

    var saw_hello = false;
    for (res.commands) |cmd| {
        if (cmd == .draw_text and std.mem.eql(u8, cmd.draw_text.text, "Hello")) {
            saw_hello = true;
        }
    }
    try testing.expect(saw_hello);
    try testing.expect(res.widget_positions.len >= 2); // FxNode + marker
}

test "FxNode shaded path has zero leaks under std.testing.allocator" {
    const testing = std.testing;

    const child = LayoutNode.text("Phosphor FX");
    const fx_node = FxNode.init(child, Fx.coalesce(1.0, 0.5));
    const root = fx_node.node();

    const res = try layout.renderTreeWithPositions(&root, .{ .x = 0, .y = 0, .w = 16, .h = 3 }, testing.allocator);
    defer {
        for (res.commands) |cmd| {
            if (cmd == .draw_text) testing.allocator.free(cmd.draw_text.text);
        }
        testing.allocator.free(res.commands);
        testing.allocator.free(res.widget_positions);
    }

    try testing.expect(res.commands.len > 0);
}

test "FxNode degenerate sizes 0x0, 1x1, 2x2, 3x3 across all effects without panics" {
    const testing = std.testing;
    const Box = @import("widgets/box.zig").Box;

    const sizes = [_]LayoutSize{
        .{ .w = 0, .h = 0 },
        .{ .w = 1, .h = 1 },
        .{ .w = 2, .h = 2 },
        .{ .w = 3, .h = 3 },
    };

    const effects = [_]Fx{
        Fx{},
        Fx.fadeIn(1.0, 0.0),
        Fx.fadeIn(1.0, 0.5),
        Fx.fadeIn(1.0, 1.0),
        Fx.fadeOut(1.0, 0.5),
        Fx.fadeOut(1.0, 1.0),
        Fx.coalesce(1.0, 0.5),
        Fx.dissolve(1.0, 0.5),
        Fx.dissolve(1.0, 1.0),
        Fx.decrypt(1.0, 0.5),
        Fx.sweepIn(.left, 1.0, 0.5),
        Fx.sweepIn(.right, 1.0, 0.5),
        Fx.sweepIn(.top, 1.0, 0.5),
        Fx.sweepIn(.bottom, 1.0, 0.5),
        Fx.glitch(1.0, 0.5),
        Fx.pulse(1.0, 0.35),
    };

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    const child_text = LayoutNode.text("Hi!");
    const box = Box.init(&child_text, .{ .border = .rounded, .title = "T" });

    for (effects) |fx| {
        const fx_node = FxNode.init(box.node(), fx);
        const vtable = fx_node.localWidget();
        for (sizes) |sz| {
            const res = try vtable.renderWithPositionsFn.?(vtable.ptr, sz, arena.allocator());
            if (sz.w == 0 or sz.h == 0) {
                try testing.expectEqual(@as(usize, 0), res.commands.len);
                try testing.expectEqual(@as(usize, 0), res.widget_positions.len);
            }
        }
    }
}

test "FxNode preferred width and height forward child measurements" {
    const testing = std.testing;
    const Box = @import("widgets/box.zig").Box;

    const child_text = LayoutNode.text("Hello");
    const box = Box.init(&child_text, .{
        .border = .single,
        .padding = layout.Padding.xy(1, 2),
    });

    const fx_node = FxNode.init(box.node(), Fx.pulse(1.0, 0.25));
    const vtable = fx_node.localWidget();

    // Matches Box: width = 5 + 4 + 2 = 11, height = 1 + 2 + 2 = 5
    try testing.expectEqual(@as(u16, 11), vtable.getPreferredWidth());
    try testing.expectEqual(@as(u16, 5), vtable.getPreferredHeight(40));
}

test "FxNode fade_out and dissolve stay blanked after elapsed_s >= duration_s" {
    const testing = std.testing;

    const exit_fxs = [_]Fx{
        Fx.fadeOut(0.4, 0.8),
        Fx.dissolve(0.4, 0.8),
    };

    for (exit_fxs) |fx| {
        try testing.expect(!fx.isActive());

        const child = LayoutNode.text("SECRET");
        const fx_node = FxNode.init(child, fx);
        const root = fx_node.node();

        const res = try layout.renderTreeWithPositions(&root, .{ .x = 0, .y = 0, .w = 10, .h = 1 }, testing.allocator);
        defer {
            for (res.commands) |cmd| {
                if (cmd == .draw_text) testing.allocator.free(cmd.draw_text.text);
            }
            testing.allocator.free(res.commands);
            testing.allocator.free(res.widget_positions);
        }

        for (res.commands) |cmd| {
            if (cmd == .draw_text) {
                for (cmd.draw_text.text) |ch| {
                    try testing.expectEqual(@as(u8, ' '), ch);
                }
            }
        }
    }
}

test "FxNode rasterizes draw_box, draw_line, and set_color commands cleanly" {
    const testing = std.testing;

    const PrimWidget = struct {
        fn view(_: *anyopaque, _: LayoutSize, allocator: Allocator) ![]DrawCommand {
            var cmds: std.ArrayList(DrawCommand) = .empty;
            try cmds.append(allocator, .{ .set_color = .{ .fg = .light_cyan, .bg = null } });
            try cmds.append(allocator, .{ .draw_box = .{ .x = 0, .y = 0, .width = 6, .height = 4, .style = .rounded } });
            try cmds.append(allocator, .{ .draw_line = .{ .x = 1, .y = 2, .length = 4, .direction = .horizontal, .style = .single } });
            try cmds.append(allocator, .reset_attributes);
            return cmds.toOwnedSlice(allocator);
        }
    };

    var dummy: u8 = 0;
    const child = LayoutNode.localWidget(.{
        .ptr = &dummy,
        .viewFn = PrimWidget.view,
    });

    const fx_node = FxNode.init(child, Fx.pulse(1.0, 0.25));
    const vtable = fx_node.localWidget();
    const cmds = try vtable.view(.{ .w = 6, .h = 4 }, testing.allocator);
    defer {
        for (cmds) |cmd| {
            if (cmd == .draw_text) testing.allocator.free(cmd.draw_text.text);
        }
        testing.allocator.free(cmds);
    }

    var saw_corner = false;
    var saw_hline = false;
    for (cmds) |cmd| {
        if (cmd == .draw_text) {
            if (std.mem.indexOf(u8, cmd.draw_text.text, "╭") != null) saw_corner = true;
            if (std.mem.indexOf(u8, cmd.draw_text.text, "────") != null) saw_hline = true;
        }
    }
    try testing.expect(saw_corner);
    try testing.expect(saw_hline);
}

test "sweep_in wipes along all four directions" {
    const testing = std.testing;

    const orig = Cell{ .cp = 'Z', .fg = StyleColor.fromRgb(180, 180, 180) };

    // .left at p=0.5: x=0 visible, x=9 blank
    var left_vis = orig;
    Fx.sweepIn(.left, 1.0, 0.5).applyCell(&left_vis, .{ .x = 0, .y = 0, .width = 10, .height = 4, .progress = 0.5, .seed = 1, .direction = .left });
    try testing.expectEqual(@as(u21, 'Z'), left_vis.cp);

    var left_hid = orig;
    Fx.sweepIn(.left, 1.0, 0.5).applyCell(&left_hid, .{ .x = 9, .y = 0, .width = 10, .height = 4, .progress = 0.5, .seed = 1, .direction = .left });
    try testing.expectEqual(@as(u21, ' '), left_hid.cp);

    // .right at p=0.5: x=9 visible, x=0 blank
    var right_vis = orig;
    Fx.sweepIn(.right, 1.0, 0.5).applyCell(&right_vis, .{ .x = 9, .y = 0, .width = 10, .height = 4, .progress = 0.5, .seed = 1, .direction = .right });
    try testing.expectEqual(@as(u21, 'Z'), right_vis.cp);

    var right_hid = orig;
    Fx.sweepIn(.right, 1.0, 0.5).applyCell(&right_hid, .{ .x = 0, .y = 0, .width = 10, .height = 4, .progress = 0.5, .seed = 1, .direction = .right });
    try testing.expectEqual(@as(u21, ' '), right_hid.cp);

    // .top at p=0.5: y=0 visible, y=3 blank
    var top_vis = orig;
    Fx.sweepIn(.top, 1.0, 0.5).applyCell(&top_vis, .{ .x = 0, .y = 0, .width = 10, .height = 4, .progress = 0.5, .seed = 1, .direction = .top });
    try testing.expectEqual(@as(u21, 'Z'), top_vis.cp);

    var top_hid = orig;
    Fx.sweepIn(.top, 1.0, 0.5).applyCell(&top_hid, .{ .x = 0, .y = 3, .width = 10, .height = 4, .progress = 0.5, .seed = 1, .direction = .top });
    try testing.expectEqual(@as(u21, ' '), top_hid.cp);

    // .bottom at p=0.5: y=3 visible, y=0 blank
    var bot_vis = orig;
    Fx.sweepIn(.bottom, 1.0, 0.5).applyCell(&bot_vis, .{ .x = 0, .y = 3, .width = 10, .height = 4, .progress = 0.5, .seed = 1, .direction = .bottom });
    try testing.expectEqual(@as(u21, 'Z'), bot_vis.cp);

    var bot_hid = orig;
    Fx.sweepIn(.bottom, 1.0, 0.5).applyCell(&bot_hid, .{ .x = 0, .y = 0, .width = 10, .height = 4, .progress = 0.5, .seed = 1, .direction = .bottom });
    try testing.expectEqual(@as(u21, ' '), bot_hid.cp);
}

test "Fx zalgo wiggles text with combining marks while preserving spaces and box borders" {
    const testing = std.testing;
    const z = Fx.zalgo(1.2, 0.25);
    try testing.expect(z.isActive());

    // Text cell gets combining marks and keeps its base glyph
    var text_cell = Cell{ .cp = 'P' };
    z.applyCell(&text_cell, .{ .x = 3, .y = 1, .width = 20, .height = 5, .progress = 0.25, .seed = 42 });
    try testing.expectEqual(@as(u21, 'P'), text_cell.cp);
    try testing.expect(text_cell.mark_len > 0);
    try testing.expect(text_cell.mark_len <= Cell.MAX_MARKS);

    // Spaces and box-drawing borders stay crisp with zero marks
    var space_cell = Cell{ .cp = ' ' };
    z.applyCell(&space_cell, .{ .x = 3, .y = 1, .width = 20, .height = 5, .progress = 0.25, .seed = 42 });
    try testing.expectEqual(@as(u8, 0), space_cell.mark_len);

    var border_cell = Cell{ .cp = '─' };
    z.applyCell(&border_cell, .{ .x = 3, .y = 0, .width = 20, .height = 5, .progress = 0.25, .seed = 42 });
    try testing.expectEqual(@as(u8, 0), border_cell.mark_len);

    // Different progress frames produce wiggling variations
    var frame_b = Cell{ .cp = 'P' };
    Fx.zalgo(1.2, 0.65).applyCell(&frame_b, .{ .x = 3, .y = 1, .width = 20, .height = 5, .progress = 0.65, .seed = 42 });
    try testing.expect(frame_b.mark_len > 0);
    try testing.expect(!std.mem.eql(u16, text_cell.marks[0..text_cell.mark_len], frame_b.marks[0..frame_b.mark_len]));

    // End-to-end FxNode emission produces valid UTF-8 with zero leaks
    const child = LayoutNode.text("THE VOID CONSUMES");
    var fx_node = FxNode.init(child, z);
    const cmds = try fx_node.localWidget().view(.{ .w = 20, .h = 2 }, testing.allocator);
    defer {
        for (cmds) |cmd| {
            if (cmd == .draw_text) testing.allocator.free(cmd.draw_text.text);
        }
        testing.allocator.free(cmds);
    }
    var found_combining = false;
    for (cmds) |cmd| {
        if (cmd == .draw_text) {
            try testing.expect(std.unicode.utf8ValidateSlice(cmd.draw_text.text));
            if (cmd.draw_text.text.len > "THE VOID CONSUMES".len) found_combining = true;
        }
    }
    try testing.expect(found_combining);
}
