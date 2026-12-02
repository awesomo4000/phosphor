//! Tier-1 cell chart widget: inline Sparkline (`▁▂▃▄▅▆▇█` eighth-blocks or 2×4 braille).
//!
//! Renders a borrowed slice of `f64` values across `1..N` terminal rows with
//! 8 vertical levels per row (blocks) or 4 dot rows × 2 dot columns per cell
//! (braille), optional TrueColor `gradient.Palette` value ramp, and full
//! handling of NaN/Inf/empty data and degenerate `0x0..3x3` sizes.

const std = @import("std");
const Allocator = std.mem.Allocator;
const layout = @import("../layout.zig");
const render_commands = @import("../render_commands.zig");
const gradient = @import("../gradient.zig");

const LayoutNode = layout.LayoutNode;
const LocalWidgetVTable = layout.LocalWidgetVTable;
const LayoutSize = layout.Size;
const Sizing = layout.Sizing;
const DrawCommand = render_commands.DrawCommand;
const Style = render_commands.Style;
const StyleColor = render_commands.StyleColor;

/// Lower eighth-block glyphs representing 1/8 through 8/8 vertical fill.
const LOWER_BLOCKS = [8][]const u8{
    "▁", "▂", "▃", "▄", "▅", "▆", "▇", "█",
};

/// Precomputed UTF-8 encodings for all 256 Unicode Braille patterns (U+2800..U+28FF).
const BRAILLE_GLYPHS: [256][3]u8 = blk: {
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

/// Braille dot bit masks indexed by `[sub_x][sub_y]` where `sub_x` is 0..1 and `sub_y` is 0..3 (top to bottom).
const BRAILLE_DOTS = [2][4]u8{
    .{ 0x01, 0x02, 0x04, 0x40 }, // left column
    .{ 0x08, 0x10, 0x20, 0x80 }, // right column
};

pub const SparklineStyle = enum {
    blocks,
    braille,
};

pub const Baseline = enum {
    zero,
    min,
};

/// Inline trend sparkline widget operating on a borrowed `[]const f64` slice.
pub const Sparkline = struct {
    values: []const f64 = &.{},
    style: SparklineStyle = .blocks,
    baseline: Baseline = .zero,
    min: ?f64 = null,
    max: ?f64 = null,
    color: StyleColor = .{ .rgb = 0x33FF88 },
    palette: ?gradient.Palette = null,

    pub const Options = struct {
        values: []const f64 = &.{},
        style: SparklineStyle = .blocks,
        baseline: Baseline = .zero,
        min: ?f64 = null,
        max: ?f64 = null,
        color: StyleColor = .{ .rgb = 0x33FF88 },
        palette: ?gradient.Palette = null,
    };

    pub fn init(opts: Options) Sparkline {
        return .{
            .values = opts.values,
            .style = opts.style,
            .baseline = opts.baseline,
            .min = opts.min,
            .max = opts.max,
            .color = opts.color,
            .palette = opts.palette,
        };
    }

    pub fn localWidget(self: *const Sparkline) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
        };
    }

    pub fn node(self: *const Sparkline) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .fixed = 1 } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn nodeSized(self: *const Sparkline, sizing: Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    fn getPreferredWidth(ptr: *anyopaque) u16 {
        const self: *const Sparkline = @ptrCast(@alignCast(ptr));
        if (self.values.len == 0) return 10;
        const cols: usize = switch (self.style) {
            .blocks => self.values.len,
            .braille => (self.values.len + 1) / 2,
        };
        return @intCast(@min(@max(cols, 1), 65535));
    }

    fn getPreferredHeight(_: *anyopaque, _: u16) u16 {
        return 1;
    }

    const Domain = struct {
        lo: f64,
        hi: f64,
        constant_mid: bool,
    };

    /// Compute the finite `[lo, hi]` value domain. Returns `null` if no finite values exist.
    fn computeDomain(self: *const Sparkline) ?Domain {
        var data_min: f64 = std.math.inf(f64);
        var data_max: f64 = -std.math.inf(f64);
        var found = false;

        for (self.values) |v| {
            if (!std.math.isFinite(v)) continue;
            if (!found) {
                data_min = v;
                data_max = v;
                found = true;
            } else {
                if (v < data_min) data_min = v;
                if (v > data_max) data_max = v;
            }
        }
        if (!found) return null;

        const lo: f64 = if (self.min) |m|
            (if (std.math.isFinite(m)) m else data_min)
        else switch (self.baseline) {
            .zero => @min(0.0, data_min),
            .min => data_min,
        };

        const hi: f64 = if (self.max) |m|
            (if (std.math.isFinite(m)) m else data_max)
        else
            data_max;

        if (hi <= lo) {
            // Flat / degenerate range: show mid-line for `.min` baseline, flat 0 for all-zero `.zero` baseline.
            const mid = (self.baseline == .min) or (data_max != 0.0 and hi == lo);
            return .{ .lo = lo, .hi = lo, .constant_mid = mid };
        }
        return .{ .lo = lo, .hi = hi, .constant_mid = false };
    }

    /// Sample the `slot`-th bucket out of `total_slots` from `values`.
    /// When `values.len <= total_slots`, maps 1:1 (slots >= values.len return null).
    /// When `values.len > total_slots`, averages finite values in the bucket.
    fn sampleSlot(values: []const f64, slot: usize, total_slots: usize) ?f64 {
        if (values.len == 0 or total_slots == 0) return null;
        if (values.len <= total_slots) {
            if (slot >= values.len) return null;
            const v = values[slot];
            return if (std.math.isFinite(v)) v else null;
        }

        const start = (slot * values.len) / total_slots;
        const end = @max(start + 1, ((slot + 1) * values.len) / total_slots);
        const clamped_end = @min(end, values.len);

        var sum: f64 = 0.0;
        var count: usize = 0;
        for (values[start..clamped_end]) |v| {
            if (std.math.isFinite(v)) {
                sum += v;
                count += 1;
            }
        }
        if (count == 0) return null;
        return sum / @as(f64, @floatFromInt(count));
    }

    fn normalize(v: f64, domain: Domain) f64 {
        if (domain.hi <= domain.lo) {
            return if (domain.constant_mid) 0.5 else 0.0;
        }
        const t = (v - domain.lo) / (domain.hi - domain.lo);
        return std.math.clamp(t, 0.0, 1.0);
    }

    fn colorFor(self: *const Sparkline, t: f64) StyleColor {
        if (self.palette) |pal| {
            const tf: f32 = @floatCast(std.math.clamp(t, 0.0, 1.0));
            return pal.gradient().sample(tf).toStyleColor();
        }
        return self.color;
    }

    fn colorsEqual(a: StyleColor, b: StyleColor) bool {
        return std.meta.eql(a, b);
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const self: *const Sparkline = @ptrCast(@alignCast(ptr));
        var commands: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer commands.deinit(allocator);

        if (size.w == 0 or size.h == 0 or self.values.len == 0) {
            return commands.toOwnedSlice(allocator);
        }

        const domain = self.computeDomain() orelse {
            return commands.toOwnedSlice(allocator);
        };

        switch (self.style) {
            .blocks => try self.renderBlocks(&commands, size, domain, allocator),
            .braille => try self.renderBraille(&commands, size, domain, allocator),
        }

        return commands.toOwnedSlice(allocator);
    }

    fn renderBlocks(
        self: *const Sparkline,
        commands: *std.ArrayListUnmanaged(DrawCommand),
        size: LayoutSize,
        domain: Domain,
        allocator: Allocator,
    ) !void {
        const w: usize = size.w;
        const h: usize = size.h;
        const total_levels: usize = h * 8;
        const total_levels_f: f64 = @floatFromInt(total_levels);

        // Precompute normalized value and level per column (freed before returning).
        const levels = try allocator.alloc(u16, w);
        defer allocator.free(levels);
        const norms = try allocator.alloc(f64, w);
        defer allocator.free(norms);
        const valid = try allocator.alloc(bool, w);
        defer allocator.free(valid);

        for (0..w) |col| {
            if (sampleSlot(self.values, col, w)) |v| {
                const t = normalize(v, domain);
                norms[col] = t;
                const raw = @round(t * total_levels_f);
                const clamped: usize = @min(@as(usize, @intFromFloat(@max(0.0, raw))), total_levels);
                levels[col] = @intCast(clamped);
                valid[col] = true;
            } else {
                norms[col] = 0.0;
                levels[col] = 0;
                valid[col] = false;
            }
        }

        for (0..h) |row| {
            const row_from_bottom = h - 1 - row;
            const row_base: usize = row_from_bottom * 8;
            var active_color: ?StyleColor = null;
            var cursor_x: usize = std.math.maxInt(usize);

            for (0..w) |col| {
                if (!valid[col]) continue;
                const filled: usize = levels[col];
                if (filled <= row_base) continue;

                const rem = @min(filled - row_base, 8);
                const glyph = LOWER_BLOCKS[rem - 1];
                const fg = self.colorFor(norms[col]);

                if (cursor_x != col) {
                    try commands.append(allocator, .{ .move_cursor = .{
                        .x = @intCast(col),
                        .y = @intCast(row),
                    } });
                }
                if (active_color == null or !colorsEqual(active_color.?, fg)) {
                    try commands.append(allocator, .{ .set_style = .{ .fg = fg } });
                    active_color = fg;
                }
                try commands.append(allocator, .{ .draw_text = .{ .text = glyph } });
                cursor_x = col + 1;
            }

            if (active_color != null) {
                try commands.append(allocator, .reset_attributes);
            }
        }
    }

    fn renderBraille(
        self: *const Sparkline,
        commands: *std.ArrayListUnmanaged(DrawCommand),
        size: LayoutSize,
        domain: Domain,
        allocator: Allocator,
    ) !void {
        const w: usize = size.w;
        const h: usize = size.h;
        const dots_w: usize = w * 2;
        const dots_h: usize = h * 4;
        const max_dot_y: usize = dots_h - 1;
        const max_dot_y_f: f64 = @floatFromInt(max_dot_y);

        const cell_count = w * h;
        const masks = try allocator.alloc(u8, cell_count);
        defer allocator.free(masks);
        @memset(masks, 0);

        const cell_t = try allocator.alloc(f64, cell_count);
        defer allocator.free(cell_t);
        @memset(cell_t, 0.0);

        var prev_y: ?usize = null;

        for (0..dots_w) |sx| {
            const sample = sampleSlot(self.values, sx, dots_w);
            if (sample == null) {
                prev_y = null;
                continue;
            }

            const t = normalize(sample.?, domain);
            const from_bottom: usize = @min(
                @as(usize, @intFromFloat(@round(t * max_dot_y_f))),
                max_dot_y,
            );
            const dot_y: usize = max_dot_y - from_bottom;

            const cell_x = sx / 2;
            const sub_x = sx % 2;

            // Plot the point and connect vertically from previous sub-column for continuity.
            const y_lo = if (prev_y) |py| @min(py, dot_y) else dot_y;
            const y_hi = if (prev_y) |py| @max(py, dot_y) else dot_y;

            var y = y_lo;
            while (y <= y_hi) : (y += 1) {
                const cell_y = y / 4;
                const sub_y = y % 4;
                const idx = cell_y * w + cell_x;
                masks[idx] |= BRAILLE_DOTS[sub_x][sub_y];
                if (t > cell_t[idx]) cell_t[idx] = t;
            }

            prev_y = dot_y;
        }

        for (0..h) |row| {
            var active_color: ?StyleColor = null;
            var cursor_x: usize = std.math.maxInt(usize);

            for (0..w) |col| {
                const idx = row * w + col;
                const mask = masks[idx];
                if (mask == 0) continue;

                const fg = self.colorFor(cell_t[idx]);
                if (cursor_x != col) {
                    try commands.append(allocator, .{ .move_cursor = .{
                        .x = @intCast(col),
                        .y = @intCast(row),
                    } });
                }
                if (active_color == null or !colorsEqual(active_color.?, fg)) {
                    try commands.append(allocator, .{ .set_style = .{ .fg = fg } });
                    active_color = fg;
                }
                try commands.append(allocator, .{ .draw_text = .{ .text = &BRAILLE_GLYPHS[mask] } });
                cursor_x = col + 1;
            }

            if (active_color != null) {
                try commands.append(allocator, .reset_attributes);
            }
        }
    }
};

// ─────────────────────────────────────────────────────────────
// Unit Tests
// ─────────────────────────────────────────────────────────────

test "Sparkline degenerate sizes 0x0, 1x1, 3x3 and empty/NaN slices" {
    const alloc = std.testing.allocator;

    // Empty slice
    const empty = Sparkline.init(.{ .values = &.{} });
    const empty_cmds = try empty.localWidget().view(.{ .w = 20, .h = 2 }, alloc);
    defer alloc.free(empty_cmds);
    try std.testing.expectEqual(@as(usize, 0), empty_cmds.len);

    // All NaN / Inf slice
    const bad_vals = [_]f64{ std.math.nan(f64), std.math.inf(f64), -std.math.inf(f64) };
    const bad = Sparkline.init(.{ .values = &bad_vals });
    const bad_cmds = try bad.localWidget().view(.{ .w = 10, .h = 2 }, alloc);
    defer alloc.free(bad_cmds);
    try std.testing.expectEqual(@as(usize, 0), bad_cmds.len);

    // Degenerate sizes for both blocks and braille
    const vals = [_]f64{ 1.0, 5.0, 3.0, 8.0, 2.0 };
    const styles = [_]SparklineStyle{ .blocks, .braille };
    const sizes = [_]LayoutSize{
        .{ .w = 0, .h = 0 },
        .{ .w = 0, .h = 5 },
        .{ .w = 5, .h = 0 },
        .{ .w = 1, .h = 1 },
        .{ .w = 2, .h = 2 },
        .{ .w = 3, .h = 3 },
    };

    for (styles) |st| {
        const sp = Sparkline.init(.{ .values = &vals, .style = st });
        for (sizes) |sz| {
            const cmds = try sp.localWidget().view(sz, alloc);
            defer alloc.free(cmds);
            if (sz.w == 0 or sz.h == 0) {
                try std.testing.expectEqual(@as(usize, 0), cmds.len);
            } else {
                // Ensure all cursor moves are strictly inside bounds
                for (cmds) |cmd| {
                    if (cmd == .move_cursor) {
                        try std.testing.expect(cmd.move_cursor.x < sz.w);
                        try std.testing.expect(cmd.move_cursor.y < sz.h);
                    }
                }
            }
        }
    }
}

test "Sparkline blocks 1-row and multi-row eighth-block levels" {
    const alloc = std.testing.allocator;

    // 8 levels from 1..8 on a 1-row sparkline with baseline=.zero, max=8
    const vals = [_]f64{ 1, 2, 3, 4, 5, 6, 7, 8 };
    const sp = Sparkline.init(.{
        .values = &vals,
        .style = .blocks,
        .baseline = .zero,
        .max = 8.0,
    });

    const cmds = try sp.localWidget().view(.{ .w = 8, .h = 1 }, alloc);
    defer alloc.free(cmds);

    var glyphs: [8][]const u8 = undefined;
    var count: usize = 0;
    for (cmds) |cmd| {
        if (cmd == .draw_text) {
            glyphs[count] = cmd.draw_text.text;
            count += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 8), count);
    try std.testing.expectEqualStrings("▁", glyphs[0]);
    try std.testing.expectEqualStrings("▂", glyphs[1]);
    try std.testing.expectEqualStrings("▃", glyphs[2]);
    try std.testing.expectEqualStrings("▄", glyphs[3]);
    try std.testing.expectEqualStrings("▅", glyphs[4]);
    try std.testing.expectEqualStrings("▆", glyphs[5]);
    try std.testing.expectEqualStrings("▇", glyphs[6]);
    try std.testing.expectEqualStrings("█", glyphs[7]);

    // Multi-row (3 rows = 24 levels): full value fills all 3 rows with █
    const single_full = [_]f64{100.0};
    const sp3 = Sparkline.init(.{ .values = &single_full, .baseline = .zero, .max = 100.0 });
    const cmds3 = try sp3.localWidget().view(.{ .w = 4, .h = 3 }, alloc);
    defer alloc.free(cmds3);

    var full_blocks: usize = 0;
    for (cmds3) |cmd| {
        if (cmd == .draw_text and std.mem.eql(u8, cmd.draw_text.text, "█")) {
            full_blocks += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 3), full_blocks);
}

test "Sparkline braille style, palette mapping, NaN gap, and downsampling" {
    const alloc = std.testing.allocator;

    const vals = [_]f64{ 0.0, 25.0, std.math.nan(f64), 75.0, 100.0, 50.0 };
    const sp = Sparkline.init(.{
        .values = &vals,
        .style = .braille,
        .baseline = .min,
        .palette = .inferno,
    });

    const cmds = try sp.localWidget().view(.{ .w = 4, .h = 2 }, alloc);
    defer alloc.free(cmds);

    var saw_braille = false;
    var saw_rgb = false;
    for (cmds) |cmd| {
        switch (cmd) {
            .draw_text => |dt| {
                // Braille UTF-8 starts with 0xE2 0xA0..0xA3
                try std.testing.expectEqual(@as(usize, 3), dt.text.len);
                try std.testing.expectEqual(@as(u8, 0xE2), dt.text[0]);
                saw_braille = true;
            },
            .set_style => |st| {
                if (st.fg) |fg| {
                    if (fg == .rgb) saw_rgb = true;
                }
            },
            else => {},
        }
    }
    try std.testing.expect(saw_braille);
    try std.testing.expect(saw_rgb);

    // Downsampling: 100 points into 10 cols
    var many: [100]f64 = undefined;
    for (&many, 0..) |*slot, i| {
        slot.* = @floatFromInt(i);
    }
    const sp_many = Sparkline.init(.{ .values = &many, .style = .blocks, .palette = .phosphor });
    const cmds_many = try sp_many.localWidget().view(.{ .w = 10, .h = 2 }, alloc);
    defer alloc.free(cmds_many);
    try std.testing.expect(cmds_many.len > 0);
}

test "Sparkline node and nodeSized integration" {
    const vals = [_]f64{ 10, 20, 30 };
    const sp = Sparkline.init(.{ .values = &vals });

    const n = sp.node();
    try std.testing.expect(n.content == .local_widget);
    try std.testing.expectEqual(@as(u16, 3), sp.localWidget().getPreferredWidth());
    try std.testing.expectEqual(@as(u16, 1), sp.localWidget().getPreferredHeight(20));

    const ns = sp.nodeSized(.{ .w = .{ .fixed = 12 }, .h = .{ .fixed = 3 } });
    try std.testing.expect(ns.sizing.w == .fixed);
    try std.testing.expectEqual(@as(u16, 12), ns.sizing.w.fixed);
    try std.testing.expectEqual(@as(u16, 3), ns.sizing.h.fixed);
}
