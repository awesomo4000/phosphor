//! Built-in framework-level mouse text selection, Copy FX shaders & OSC 52 extraction.
//!
//! Features:
//!   - **Pane-confined selection**: captures the smallest leaf widget `Rect` from `HitMap`
//!     on mouse press so multi-line drags stay strictly inside that widget (never crossing
//!     `SplitPane` dividers or `Box` borders).
//!   - **6 On-Select styles** (`.tinted`, `.reverse`, `.neon_edge`, `.gradient_sweep`,
//!     `.aurora`, `.crt_scan`) plus a custom `SelectionShaderFn` callback.
//!   - **6 On-Copy release effects** (`.shimmer`, `.pulse`, `.ripple`, `.sparkle`,
//!     `.dissolve`, `.wipe_right`) that animate smoothly on mouse release and auto-stop
//!     to 0% idle CPU.

const std = @import("std");
const Allocator = std.mem.Allocator;
const thermite = @import("thermite");
const subs_mod = @import("subs.zig");
const hit_test = @import("hit_test.zig");
const anim = @import("anim.zig");

const Plane = thermite.Plane;
const MouseEvent = subs_mod.MouseEvent;
const Rect = hit_test.Rect;

pub const DEFAULT_COLOR: u32 = 0xFFFFFFFF;

pub const SelectionMode = enum {
    /// Subtle RGB-tinted background highlight that preserves readable syntax colors.
    tinted,
    /// Classic terminal reverse-video attribute inversion.
    reverse,
    /// Glowing accent edge rails with a deep glass interior.
    neon_edge,
    /// Smooth horizontal accent -> secondary RGB gradient across selected cells.
    gradient_sweep,
    /// Multi-hue aurora gradient wash across the selection.
    aurora,
    /// Retro CRT alternating scanline highlight (even/odd row contrast).
    crt_scan,
};

pub const CopyFx = enum {
    /// Luminous diagonal specular shimmer wave sweeping across copied cells.
    shimmer,
    /// Whole-selection bloom flash that eases smoothly back to calm.
    pulse,
    /// Radial shockwave expanding outward from the center of the selection.
    ripple,
    /// Deterministic glinting starfield sparkles across the copied cells.
    sparkle,
    /// Crisp pixelated cell-by-cell dissolve fade-out.
    dissolve,
    /// Fast horizontal laser wipe left-to-right.
    wipe_right,
};

/// Custom per-cell selection shader hook.
/// `u` is the normalized horizontal position `[0..1]` within the selection,
/// `shimmer_t` is `null` while dragging or `[0..1]` during the post-copy FX.
pub const SelectionShaderFn = *const fn (
    x: u16,
    y: u16,
    u: f32,
    shimmer_t: ?f32,
    fg: *u32,
    bg: *u32,
) void;

/// Visual styling for active text selection and the post-copy release effect.
pub const SelectionStyle = struct {
    mode: SelectionMode = .tinted,
    copy_fx: CopyFx = .shimmer,
    /// Background highlight color for `.tinted` mode (subtle dark accent surface).
    tint_bg: u32 = 0x1A3D2E,
    /// Optional foreground override for `.tinted` mode (`null` preserves cell fg).
    tint_fg: ?u32 = null,
    /// Primary luminous accent color for copy FX and edge highlights.
    shimmer_rgb: u32 = 0x33FF88,
    /// Secondary accent color for gradients, aurora, and sparkle highlights.
    secondary_rgb: u32 = 0x64B4FF,
    /// Duration of the post-copy effect in seconds.
    shimmer_duration_s: f32 = 0.42,
    /// Duration to expose `lastCopyNotice()` for status bars.
    notice_duration_s: f32 = 2.6,
    /// Optional custom per-cell shader callback (runs on every selected cell).
    shader_fn: ?SelectionShaderFn = null,

    /// Derive a cohesive selection + copy FX style from accent + optional secondary RGB.
    pub fn fromAccent(accent_rgb: u32) SelectionStyle {
        return fromColors(accent_rgb, 0x64B4FF);
    }

    pub fn fromColors(accent_rgb: u32, secondary_rgb: u32) SelectionStyle {
        const r = (accent_rgb >> 16) & 0xFF;
        const g = (accent_rgb >> 8) & 0xFF;
        const b = accent_rgb & 0xFF;
        const bg_r = (r * 24) / 100 + 12;
        const bg_g = (g * 24) / 100 + 14;
        const bg_b = (b * 24) / 100 + 16;
        return .{
            .mode = global_style.mode,
            .copy_fx = global_style.copy_fx,
            .tint_bg = (bg_r << 16) | (bg_g << 8) | bg_b,
            .tint_fg = null,
            .shimmer_rgb = accent_rgb & 0x00FFFFFF,
            .secondary_rgb = secondary_rgb & 0x00FFFFFF,
            .shader_fn = global_style.shader_fn,
        };
    }
};

/// Lightweight status snapshot of the most recent clipboard copy (for status bars).
pub const CopyNotice = struct {
    bytes: usize,
    remaining_s: f32,
};

const PendingPreview = struct {
    clip: Rect,
    hold_s: f32,
};

threadlocal var drag_suppressed: bool = false;
threadlocal var global_style: SelectionStyle = .{};
threadlocal var global_notice: ?CopyNotice = null;
threadlocal var pending_preview: ?PendingPreview = null;

/// Suppress plain left-drag text selection for the current mouse drag gesture.
pub fn suppressForDrag() void {
    drag_suppressed = true;
}

/// Clear the per-drag suppression flag (called automatically on press/release).
pub fn clearDragSuppression() void {
    drag_suppressed = false;
}

/// Configure the active `SelectionStyle` (on-select mode, on-copy FX, colors, optional shader).
pub fn setStyle(style: SelectionStyle) void {
    global_style = style;
}

/// Read the active `SelectionStyle`.
pub fn getStyle() SelectionStyle {
    return global_style;
}

/// Request an automatic live "select -> pause -> copy FX release" preview inside `clip`
/// (e.g. when switching copy/selection styles in a theme/style playground).
pub fn requestPreview(clip: Rect, hold_s: f32) void {
    if (clip.w < 4 or clip.h < 1) return;
    pending_preview = .{
        .clip = clip,
        .hold_s = @max(0.05, hold_s),
    };
}

/// Read the active post-copy notice (`{ bytes, remaining_s }`) for displaying
/// `"✓ 142 bytes copied"` in any status bar, or `null` once expired.
pub fn lastCopyNotice() ?CopyNotice {
    return global_notice;
}

/// Clear the global copy notice (primarily for deterministic tests).
pub fn clearCopyNotice() void {
    global_notice = null;
    pending_preview = null;
}

pub const NormalizedRange = struct {
    start_x: u16,
    start_y: u16,
    end_x: u16,
    end_y: u16,
};

pub const EventResult = struct {
    needs_render: bool = false,
    consumed: bool = false,
    copy_ready: bool = false,
};

fn blendRgb(a: u32, b: u32, t: f32) u32 {
    const tc = std.math.clamp(t, 0.0, 1.0);
    const ar: f32 = @floatFromInt((a >> 16) & 0xFF);
    const ag: f32 = @floatFromInt((a >> 8) & 0xFF);
    const ab: f32 = @floatFromInt(a & 0xFF);
    const br: f32 = @floatFromInt((b >> 16) & 0xFF);
    const bg: f32 = @floatFromInt((b >> 8) & 0xFF);
    const bb: f32 = @floatFromInt(b & 0xFF);
    const nr: u32 = @intFromFloat(@round(ar + (br - ar) * tc));
    const ng: u32 = @intFromFloat(@round(ag + (bg - ag) * tc));
    const nb: u32 = @intFromFloat(@round(ab + (bb - ab) * tc));
    return (std.math.clamp(nr, 0, 255) << 16) |
        (std.math.clamp(ng, 0, 255) << 8) |
        std.math.clamp(nb, 0, 255);
}

fn cellHash(x: u16, y: u16) f32 {
    var h: u32 = @as(u32, x) *% 374761393 +% @as(u32, y) *% 668265263;
    h = (h ^ (h >> 13)) *% 1274126177;
    h = h ^ (h >> 16);
    return @as(f32, @floatFromInt(h & 0xFFFF)) / 65535.0;
}

pub const TextSelection = struct {
    active: bool = false,
    dragging: bool = false,
    forced: bool = false,
    moved: bool = false,
    anchor_x: u16 = 0,
    anchor_y: u16 = 0,
    head_x: u16 = 0,
    head_y: u16 = 0,
    clip_rect: ?Rect = null,

    // Preview hold -> auto-release shimmer state (for style playgrounds)
    preview_hold_remaining: f32 = 0.0,

    // Post-copy FX state (auto-stops at shimmer_duration_s for 0% idle CPU)
    shimmer_active: bool = false,
    shimmer_elapsed: f32 = 0.0,
    last_copied_bytes: usize = 0,
    notice_remaining: f32 = 0.0,

    pub fn clear(self: *TextSelection) bool {
        const was_active = self.active or self.shimmer_active or self.preview_hold_remaining > 0.0;
        self.active = false;
        self.dragging = false;
        self.forced = false;
        self.moved = false;
        self.clip_rect = null;
        self.preview_hold_remaining = 0.0;
        self.shimmer_active = false;
        self.shimmer_elapsed = 0.0;
        return was_active;
    }

    /// Consume any queued `requestPreview()` so the preview animates on the next frame.
    pub fn consumePendingPreview(self: *TextSelection) bool {
        const req = pending_preview orelse return false;
        pending_preview = null;
        const c = req.clip;
        if (c.w < 4 or c.h < 1) return false;
        const start_y = c.y + @min(@as(u16, 1), c.h - 1);
        const end_y = c.y + @min(@as(u16, 4), c.h - 1);
        self.clip_rect = c;
        self.anchor_x = c.x;
        self.anchor_y = start_y;
        self.head_x = c.x +| (c.w - 1);
        self.head_y = end_y;
        self.active = true;
        self.moved = true;
        self.dragging = false;
        self.forced = false;
        self.shimmer_active = false;
        self.shimmer_elapsed = 0.0;
        self.preview_hold_remaining = req.hold_s;
        return true;
    }

    /// True while a preview hold or post-copy FX is actively animating.
    pub fn isAnimating(self: *const TextSelection) bool {
        return self.shimmer_active or self.preview_hold_remaining > 0.0 or pending_preview != null;
    }

    /// Trigger the configured `CopyFx` animation and publish the `"N bytes copied"` notice.
    pub fn triggerCopyShimmer(self: *TextSelection, bytes: usize) void {
        const st = global_style;
        self.last_copied_bytes = bytes;
        self.preview_hold_remaining = 0.0;
        self.shimmer_active = self.active and self.moved and st.shimmer_duration_s > 0.0;
        self.shimmer_elapsed = 0.0;
        self.notice_remaining = st.notice_duration_s;
        global_notice = .{
            .bytes = bytes,
            .remaining_s = st.notice_duration_s,
        };
    }

    /// Advance preview hold, copy FX, and notice timers by `dt` seconds.
    pub fn tick(self: *TextSelection, dt: f32) bool {
        var changed = self.consumePendingPreview();
        if (!std.math.isFinite(dt) or dt <= 0.0) return changed;
        const st = global_style;

        if (self.preview_hold_remaining > 0.0) {
            self.preview_hold_remaining -= dt;
            changed = true;
            if (self.preview_hold_remaining <= 0.0) {
                self.preview_hold_remaining = 0.0;
                // Transition smoothly from paused selection into the on-copy FX!
                self.shimmer_active = self.active and self.moved and st.shimmer_duration_s > 0.0;
                self.shimmer_elapsed = 0.0;
            }
        } else if (self.shimmer_active) {
            self.shimmer_elapsed += dt;
            changed = true;
            if (self.shimmer_elapsed >= st.shimmer_duration_s) {
                self.shimmer_active = false;
                self.shimmer_elapsed = 0.0;
                self.active = false;
                self.moved = false;
                self.clip_rect = null;
            }
        }

        if (self.notice_remaining > 0.0) {
            self.notice_remaining = @max(0.0, self.notice_remaining - dt);
            if (self.notice_remaining <= 0.0) {
                global_notice = null;
                changed = true;
            } else {
                global_notice = .{
                    .bytes = self.last_copied_bytes,
                    .remaining_s = self.notice_remaining,
                };
            }
        }
        return changed;
    }

    fn clampPoint(self: *const TextSelection, x: u16, y: u16) struct { x: u16, y: u16 } {
        const c = self.clip_rect orelse return .{ .x = x, .y = y };
        if (c.w == 0 or c.h == 0) return .{ .x = x, .y = y };
        const max_x = c.x +| (c.w - 1);
        const max_y = c.y +| (c.h - 1);
        return .{
            .x = std.math.clamp(x, c.x, max_x),
            .y = std.math.clamp(y, c.y, max_y),
        };
    }

    pub fn normalized(self: *const TextSelection) ?NormalizedRange {
        if (!self.active or !self.moved) return null;
        if (self.anchor_y < self.head_y or (self.anchor_y == self.head_y and self.anchor_x <= self.head_x)) {
            return .{
                .start_x = self.anchor_x,
                .start_y = self.anchor_y,
                .end_x = self.head_x,
                .end_y = self.head_y,
            };
        }
        return .{
            .start_x = self.head_x,
            .start_y = self.head_y,
            .end_x = self.anchor_x,
            .end_y = self.anchor_y,
        };
    }

    pub fn containsCell(self: *const TextSelection, x: u16, y: u16) bool {
        const r = self.normalized() orelse return false;
        if (y < r.start_y or y > r.end_y) return false;
        if (r.start_y == r.end_y) {
            return x >= r.start_x and x <= r.end_x;
        }
        if (y == r.start_y) return x >= r.start_x;
        if (y == r.end_y) return x <= r.end_x;
        return true;
    }

    pub fn onMouseBeforeApp(self: *TextSelection, ev: MouseEvent) EventResult {
        switch (ev.kind) {
            .press => {
                if (ev.button == .left) {
                    clearDragSuppression();
                    const had = self.clear();
                    self.clip_rect = hit_test.current().smallestBoundsAt(ev.x, ev.y);
                    self.anchor_x = ev.x;
                    self.anchor_y = ev.y;
                    self.head_x = ev.x;
                    self.head_y = ev.y;
                    self.dragging = true;
                    self.forced = ev.mods.shift or ev.mods.alt;
                    return .{
                        .needs_render = had,
                        .consumed = self.forced,
                    };
                }
                return .{};
            },
            .drag => {
                if (self.dragging and self.forced) {
                    const p = self.clampPoint(ev.x, ev.y);
                    self.head_x = p.x;
                    self.head_y = p.y;
                    if (p.x != self.anchor_x or p.y != self.anchor_y) {
                        self.moved = true;
                        self.active = true;
                    }
                    return .{ .needs_render = true, .consumed = true };
                }
                return .{};
            },
            .release => {
                if (self.dragging and self.forced) {
                    const ready = self.active and self.moved;
                    self.dragging = false;
                    self.forced = false;
                    clearDragSuppression();
                    return .{
                        .needs_render = true,
                        .consumed = true,
                        .copy_ready = ready,
                    };
                }
                return .{};
            },
            else => return .{},
        }
    }

    pub fn onMouseAfterApp(self: *TextSelection, ev: MouseEvent) EventResult {
        if (self.forced) return .{};
        switch (ev.kind) {
            .drag => {
                if (!self.dragging) return .{};
                if (drag_suppressed) {
                    const had = self.clear();
                    return .{ .needs_render = had };
                }
                const p = self.clampPoint(ev.x, ev.y);
                self.head_x = p.x;
                self.head_y = p.y;
                if (p.x != self.anchor_x or p.y != self.anchor_y) {
                    self.moved = true;
                    self.active = true;
                    return .{ .needs_render = true };
                }
                return .{};
            },
            .release => {
                if (!self.dragging) return .{};
                const ready = self.active and self.moved and !drag_suppressed;
                self.dragging = false;
                if (drag_suppressed) {
                    _ = self.clear();
                }
                clearDragSuppression();
                return .{
                    .needs_render = true,
                    .copy_ready = ready,
                };
            },
            else => return .{},
        }
    }

    fn rowSpan(self: *const TextSelection, r: NormalizedRange, y: u16, max_x: u16) struct { x0: u16, x1: u16 } {
        const min_col: u16 = if (self.clip_rect) |c| @min(c.x, max_x) else 0;
        const max_col: u16 = if (self.clip_rect) |c|
            if (c.w > 0) @min(c.x +| (c.w - 1), max_x) else min_col
        else
            max_x;
        const x0: u16 = if (y == r.start_y) std.math.clamp(r.start_x, min_col, max_col) else min_col;
        const x1: u16 = if (y == r.end_y) std.math.clamp(r.end_x, min_col, max_col) else max_col;
        return .{ .x0 = x0, .x1 = x1 };
    }

    fn computeSelectBg(st: SelectionStyle, x: u16, y: u16, x0: u16, x1: u16, u_norm: f32, v_norm: f32) u32 {
        return switch (st.mode) {
            .tinted, .reverse => st.tint_bg,
            .neon_edge => blk: {
                if (x == x0 or x == x1) break :blk blendRgb(st.tint_bg, st.shimmer_rgb, 0.65);
                break :blk blendRgb(0x0E1211, st.tint_bg, 0.72);
            },
            .gradient_sweep => blk: {
                const dark_sec = blendRgb(0x0E1211, st.secondary_rgb, 0.34);
                break :blk blendRgb(st.tint_bg, dark_sec, u_norm);
            },
            .aurora => blk: {
                const wave = 0.5 + 0.5 * @sin(u_norm * 5.2 + v_norm * 2.8);
                const c1 = blendRgb(0x0E1211, st.shimmer_rgb, 0.32);
                const c2 = blendRgb(0x0E1211, st.secondary_rgb, 0.38);
                const c3: u32 = 0x2E1A47; // subtle violet aurora band
                const mid = blendRgb(c1, c2, wave);
                break :blk blendRgb(mid, c3, 0.25 * (1.0 - wave));
            },
            .crt_scan => blk: {
                if ((y & 1) == 0) break :blk blendRgb(st.tint_bg, st.shimmer_rgb, 0.22);
                break :blk blendRgb(0x0E1211, st.tint_bg, 0.55);
            },
        };
    }

    /// Apply styled selection highlight (and configured `CopyFx` when active)
    /// onto any cell slice (`[]thermite.Cell` or `[]HostCell`).
    pub fn applyHighlightCells(self: *const TextSelection, cells: anytype, width: u32, height: u32) void {
        const r = self.normalized() orelse return;
        if (width == 0 or height == 0) return;

        const st = global_style;
        const max_y: u16 = @intCast(@min(@as(u32, r.end_y), height - 1));
        const max_x: u16 = @intCast(@min(width - 1, std.math.maxInt(u16)));
        const min_col: u16 = if (self.clip_rect) |c| @min(c.x, max_x) else 0;
        const max_col: u16 = if (self.clip_rect) |c|
            if (c.w > 0) @min(c.x +| (c.w - 1), max_x) else min_col
        else
            max_x;
        const span_w: f32 = @floatFromInt(@max(@as(u16, 1), max_col -| min_col + 1));
        const span_h: f32 = @floatFromInt(@max(@as(u16, 1), max_y -| r.start_y + 1));

        const shimmer_progress: ?f32 = if (self.shimmer_active and st.shimmer_duration_s > 0.0)
            anim.Easing.out_cubic.apply(std.math.clamp(self.shimmer_elapsed / st.shimmer_duration_s, 0.0, 1.0))
        else
            null;

        const CellType = std.meta.Elem(@TypeOf(cells));
        const has_packed_attrs = @TypeOf(@as(CellType, undefined).attrs) != u8;

        var y: u16 = r.start_y;
        while (y <= max_y) : (y += 1) {
            const span = self.rowSpan(r, y, max_x);
            if (span.x0 > span.x1) continue;
            const v_norm: f32 = @as(f32, @floatFromInt(y - r.start_y)) / span_h;

            var x: u16 = span.x0;
            while (x <= span.x1) : (x += 1) {
                const idx = @as(usize, y) * @as(usize, width) + @as(usize, x);
                if (idx >= cells.len) continue;
                const cell = &cells[idx];
                const u_norm: f32 = @as(f32, @floatFromInt(x -| min_col)) / span_w;

                if (st.shader_fn) |shader| {
                    shader(x, y, u_norm, shimmer_progress, &cell.fg, &cell.bg);
                    continue;
                }

                const sel_bg = computeSelectBg(st, x, y, span.x0, span.x1, u_norm, v_norm);

                if (shimmer_progress) |prog| {
                    const fade = 1.0 - prog * 0.80;
                    const base_bg = blendRgb(0x0E1211, sel_bg, fade);

                    switch (st.copy_fx) {
                        .shimmer => {
                            const diag = u_norm * 0.78 + v_norm * 0.22;
                            const wave_center = prog * 1.45 - 0.22;
                            const dist = @abs(diag - wave_center);
                            const band = @max(0.0, 1.0 - dist * 4.2);
                            const intensity = band * band * (1.0 - prog * 0.30);
                            cell.bg = blendRgb(base_bg, st.shimmer_rgb, intensity * 0.82);
                            if (intensity > 0.45) cell.fg = 0x0B0F14;
                        },
                        .pulse => {
                            const flash = @sin(prog * std.math.pi);
                            const intensity = flash * flash;
                            cell.bg = blendRgb(base_bg, st.shimmer_rgb, intensity * 0.75);
                            if (intensity > 0.55) cell.fg = 0x0B0F14;
                        },
                        .ripple => {
                            const dx = (u_norm - 0.5) * 1.35;
                            const dy = (v_norm - 0.5) * 1.35;
                            const rad = @sqrt(dx * dx + dy * dy);
                            const ring_r = prog * 1.15;
                            const band = @max(0.0, 1.0 - @abs(rad - ring_r) * 5.2);
                            const intensity = band * band * (1.0 - prog * 0.35);
                            cell.bg = blendRgb(base_bg, st.shimmer_rgb, intensity * 0.85);
                            if (intensity > 0.48) cell.fg = 0x0B0F14;
                        },
                        .sparkle => {
                            const h = cellHash(x, y);
                            const spark_t = @abs(prog - h * 0.75);
                            const glint = @max(0.0, 1.0 - spark_t * 6.5);
                            const glow_col = if (h > 0.5) st.shimmer_rgb else st.secondary_rgb;
                            cell.bg = blendRgb(base_bg, glow_col, glint * 0.88);
                            if (glint > 0.55) cell.fg = 0x0B0F14;
                        },
                        .dissolve => {
                            const h = cellHash(x, y);
                            if (h < prog) {
                                // Already dissolved back to clean background
                                continue;
                            }
                            const edge = @max(0.0, 1.0 - (h - prog) * 8.0);
                            cell.bg = blendRgb(sel_bg, st.shimmer_rgb, edge * 0.70);
                        },
                        .wipe_right => {
                            const front = prog * 1.25 - 0.1;
                            if (u_norm < front - 0.12) {
                                continue;
                            }
                            const dist = @abs(u_norm - front);
                            const laser = @max(0.0, 1.0 - dist * 7.5);
                            cell.bg = blendRgb(sel_bg, st.shimmer_rgb, laser * 0.90);
                            if (laser > 0.5) cell.fg = 0x0B0F14;
                        },
                    }
                } else switch (st.mode) {
                    .reverse => {
                        if (has_packed_attrs) {
                            cell.attrs.reverse = !cell.attrs.reverse;
                        } else {
                            cell.attrs ^= (@as(u8, 1) << 4);
                        }
                    },
                    else => {
                        cell.bg = sel_bg;
                        if (st.tint_fg) |tfg| {
                            cell.fg = tfg;
                        }
                    },
                }
            }
        }
    }

    pub fn applyHighlight(self: *const TextSelection, plane: *Plane) void {
        self.applyHighlightCells(plane.cells, plane.width, plane.height);
    }

    pub fn extractCellsAlloc(self: *const TextSelection, cells: anytype, width: u32, height: u32, allocator: Allocator) ![]u8 {
        const r = self.normalized() orelse return allocator.alloc(u8, 0);
        if (width == 0 or height == 0) return allocator.alloc(u8, 0);

        var out: std.ArrayListUnmanaged(u8) = .empty;
        errdefer out.deinit(allocator);

        const max_y: u16 = @intCast(@min(@as(u32, r.end_y), height - 1));
        const max_x: u16 = @intCast(@min(width - 1, std.math.maxInt(u16)));
        var utf8_buf: [4]u8 = undefined;

        var y: u16 = r.start_y;
        while (y <= max_y) : (y += 1) {
            if (y > r.start_y) {
                try out.append(allocator, '\n');
            }
            const line_start = out.items.len;
            const span = self.rowSpan(r, y, max_x);
            if (span.x0 <= span.x1) {
                var x: u16 = span.x0;
                while (x <= span.x1) : (x += 1) {
                    const idx = @as(usize, y) * @as(usize, width) + @as(usize, x);
                    if (idx >= cells.len) break;
                    const cell = cells[idx];
                    if (cell.ch == 0 or cell.ch > 0x10FFFF) continue;
                    const n = std.unicode.utf8Encode(@intCast(cell.ch), &utf8_buf) catch continue;
                    try out.appendSlice(allocator, utf8_buf[0..n]);
                    const clen: usize = @min(@as(usize, cell.combining_len), cell.combining.len);
                    for (cell.combining[0..clen]) |comb| {
                        if (comb == 0 or comb > 0x10FFFF) continue;
                        const cn = std.unicode.utf8Encode(@intCast(comb), &utf8_buf) catch continue;
                        try out.appendSlice(allocator, utf8_buf[0..cn]);
                    }
                }
            }
            while (out.items.len > line_start and out.items[out.items.len - 1] == ' ') {
                _ = out.pop();
            }
        }

        return out.toOwnedSlice(allocator);
    }

    pub fn extractTextAlloc(self: *const TextSelection, plane: *const Plane, allocator: Allocator) ![]u8 {
        return self.extractCellsAlloc(plane.cells, plane.width, plane.height, allocator);
    }
};

// ─────────────────────────────────────────────────────────────────────────────
// Tests
// ─────────────────────────────────────────────────────────────────────────────

test "TextSelection supports all 6 SelectionModes, 6 CopyFx, and preview auto-release" {
    const alloc = std.testing.allocator;
    const plane = try Plane.init(alloc, 24, 6);
    defer plane.deinit();
    defer clearCopyNotice();

    for (std.meta.tags(SelectionMode)) |mode| {
        for (std.meta.tags(CopyFx)) |fx| {
            setStyle(.{ .mode = mode, .copy_fx = fx, .tint_bg = 0x1A3D2E, .shimmer_rgb = 0x33FF88 });
            requestPreview(.{ .x = 2, .y = 0, .w = 18, .h = 5 }, 0.25);

            var sel: TextSelection = .{};
            try std.testing.expect(sel.isAnimating());
            try std.testing.expect(sel.tick(0.10)); // consumes preview, still holding
            try std.testing.expect(sel.active);
            sel.applyHighlight(plane);

            try std.testing.expect(sel.tick(0.20)); // hold expires -> enters CopyFx!
            try std.testing.expect(sel.shimmer_active);
            _ = sel.tick(0.15);
            sel.applyHighlight(plane);

            _ = sel.tick(0.50); // CopyFx finishes -> 0% idle CPU!
            try std.testing.expect(!sel.isAnimating());
            try std.testing.expect(!sel.active);
        }
    }
}

test "TextSelection confines multi-line selection to the clicked widget pane via HitMap" {
    const alloc = std.testing.allocator;
    const plane = try Plane.init(alloc, 26, 4);
    defer plane.deinit();

    const l1 = "LeftLine1";
    const l2 = "LeftLine2";
    const r1 = "RightLog1";
    const r2 = "RightLog2";
    for (l1, 0..) |b, i| plane.cells[1 * 26 + 2 + i].ch = b;
    for (l2, 0..) |b, i| plane.cells[2 * 26 + 2 + i].ch = b;
    plane.cells[1 * 26 + 12].ch = '|';
    plane.cells[2 * 26 + 12].ch = '|';
    for (r1, 0..) |b, i| plane.cells[1 * 26 + 14 + i].ch = b;
    for (r2, 0..) |b, i| plane.cells[2 * 26 + 14 + i].ch = b;

    var outer_id: u8 = 0;
    var left_id: u8 = 0;
    var right_id: u8 = 0;
    const positions = [_]hit_test.WidgetPosition{
        .{ .widget_ptr = &outer_id, .bounds = .{ .x = 0, .y = 0, .w = 26, .h = 4 } },
        .{ .widget_ptr = &left_id, .bounds = .{ .x = 2, .y = 1, .w = 10, .h = 2 } },
        .{ .widget_ptr = &right_id, .bounds = .{ .x = 14, .y = 1, .w = 11, .h = 2 } },
    };
    hit_test.setCurrentPositions(&positions);
    defer hit_test.setCurrentPositions(&.{});

    setStyle(.{ .mode = .tinted, .tint_bg = 0x1A3D2E });
    var sel: TextSelection = .{};
    _ = sel.onMouseBeforeApp(.{ .x = 2, .y = 1, .button = .left, .kind = .press });
    _ = sel.onMouseAfterApp(.{ .x = 22, .y = 2, .button = .left, .kind = .drag });
    const rel = sel.onMouseAfterApp(.{ .x = 22, .y = 2, .button = .left, .kind = .release });
    try std.testing.expect(rel.copy_ready);

    const text = try sel.extractTextAlloc(plane, alloc);
    defer alloc.free(text);
    try std.testing.expectEqualStrings("LeftLine1\nLeftLine2", text);

    sel.applyHighlight(plane);
    try std.testing.expectEqual(@as(u32, 0x1A3D2E), plane.cells[1 * 26 + 2].bg);
    try std.testing.expectEqual(DEFAULT_COLOR, plane.cells[1 * 26 + 12].bg);
    try std.testing.expectEqual(DEFAULT_COLOR, plane.cells[1 * 26 + 14].bg);
}
