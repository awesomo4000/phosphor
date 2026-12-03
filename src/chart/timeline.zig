//! Tier-1 cell chart widget: Gantt / Trace Span `Timeline`.
//!
//! Renders named horizontal lanes on the left, eighth-block precision span bars
//! (`▏▎▍▌▋▊▉█`) with inline truncated labels when space permits, and a formatted
//! bottom time axis (`scale.zig`) with unit suffix. Safely ignores non-finite
//! (`NaN`/`±Inf`), inverted (`end < start`), and out-of-range lane spans.

const std = @import("std");
const Allocator = std.mem.Allocator;
const layout = @import("../layout.zig");
const render_commands = @import("../render_commands.zig");
const scale_mod = @import("scale.zig");

const LayoutNode = layout.LayoutNode;
const LocalWidgetVTable = layout.LocalWidgetVTable;
const LayoutSize = layout.Size;
const Sizing = layout.Sizing;
const DrawCommand = render_commands.DrawCommand;
const Style = render_commands.Style;
const StyleColor = render_commands.StyleColor;
const Scale = scale_mod.Scale;

/// Left eighth-block glyphs representing 1/8 through 8/8 horizontal fill.
const LEFT_BLOCKS = [8][]const u8{
    "▏", "▎", "▍", "▌", "▋", "▊", "▉", "█",
};

/// Default high-contrast lane palette matching Phosphor's chart theme.
const DEFAULT_PALETTE = [_]StyleColor{
    .{ .rgb = 0x33FF88 }, // phosphor green
    .{ .rgb = 0x38BDF8 }, // sky cyan
    .{ .rgb = 0xF59E0B }, // amber
    .{ .rgb = 0xC084FC }, // violet
    .{ .rgb = 0xFB7185 }, // rose
    .{ .rgb = 0x2DD4BF }, // teal
};

/// A single horizontal span positioned on a named lane.
pub const TimelineSpan = struct {
    lane: u16,
    start: f64,
    end: f64,
    label: []const u8 = "",
    color: ?StyleColor = null,
};

/// Gantt / trace span timeline widget.
pub const Timeline = struct {
    lanes: []const []const u8 = &.{},
    spans: []const TimelineSpan = &.{},
    title: ?[]const u8 = null,
    unit: []const u8 = "ms",
    show_axis: bool = true,
    show_labels: bool = true,
    min_time: ?f64 = null,
    max_time: ?f64 = null,
    preferred_height: u16 = 10,

    // Optional minimalist styling overrides
    title_style: Style = .{ .bold = true },
    lane_style: Style = .{},
    axis_style: Style = .{ .dim = true },
    inline_text_fg: StyleColor = .{ .rgb = 0x0D1117 },

    pub fn init(opts: Timeline) Timeline {
        return opts;
    }

    pub fn localWidget(self: *const Timeline) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
        };
    }

    pub fn node(self: *const Timeline) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn nodeSized(self: *const Timeline, sizing: Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    fn getPreferredWidth(ptr: *anyopaque) u16 {
        const self: *const Timeline = @ptrCast(@alignCast(ptr));
        var max_lbl: usize = 0;
        if (self.show_labels) {
            for (self.lanes) |lane| {
                const cols: usize = layout.utf8ColumnCount(lane);
                if (cols > max_lbl) max_lbl = cols;
            }
        }
        const gutter: usize = if (max_lbl > 0) max_lbl + 2 else 0;
        return @intCast(@min(@max(gutter + 30, 16), 65535));
    }

    fn getPreferredHeight(ptr: *anyopaque, _: u16) u16 {
        const self: *const Timeline = @ptrCast(@alignCast(ptr));
        return self.preferred_height;
    }

    fn isSpanValid(self: *const Timeline, span: TimelineSpan) bool {
        return @as(usize, span.lane) < self.lanes.len and
            std.math.isFinite(span.start) and
            std.math.isFinite(span.end) and
            span.end >= span.start;
    }

    fn spanColor(span: TimelineSpan) StyleColor {
        return span.color orelse DEFAULT_PALETTE[@as(usize, span.lane) % DEFAULT_PALETTE.len];
    }

    fn resolveTimeDomain(self: *const Timeline) [2]f64 {
        var found = false;
        var lo: f64 = 0.0;
        var hi: f64 = 1.0;

        for (self.spans) |sp| {
            if (!self.isSpanValid(sp)) continue;
            if (!found) {
                lo = sp.start;
                hi = sp.end;
                found = true;
            } else {
                if (sp.start < lo) lo = sp.start;
                if (sp.end > hi) hi = sp.end;
            }
        }

        if (self.min_time) |mt| {
            if (std.math.isFinite(mt)) lo = mt;
        }
        if (self.max_time) |mt| {
            if (std.math.isFinite(mt)) hi = mt;
        }

        if (lo > hi) {
            const tmp = lo;
            lo = hi;
            hi = tmp;
        }

        if (hi - lo <= 1e-12) {
            hi = lo + 1.0;
        }

        return .{ lo, hi };
    }

    fn emitStyledText(
        commands: *std.ArrayListUnmanaged(DrawCommand),
        allocator: Allocator,
        x: u16,
        y: u16,
        text: []const u8,
        style: Style,
    ) !void {
        if (text.len == 0) return;
        try commands.append(allocator, .{ .move_cursor = .{ .x = x, .y = y } });
        const has_style = !style.isEmpty();
        if (has_style) try commands.append(allocator, .{ .set_style = style });
        try commands.append(allocator, .{ .draw_text = .{ .text = text } });
        if (has_style) try commands.append(allocator, .reset_attributes);
    }

    fn repeatGlyph(allocator: Allocator, glyph: []const u8, count: usize) ![]u8 {
        const buf = try allocator.alloc(u8, glyph.len * count);
        var off: usize = 0;
        for (0..count) |_| {
            @memcpy(buf[off .. off + glyph.len], glyph);
            off += glyph.len;
        }
        return buf;
    }

    fn mapClampedCol(t_val: f64, t_min: f64, t_span: f64, track_x: usize, track_w: usize) usize {
        if (track_w <= 1) return track_x;
        const frac = std.math.clamp((t_val - t_min) / t_span, 0.0, 1.0);
        const offset: usize = @intFromFloat(@round(frac * @as(f64, @floatFromInt(track_w - 1))));
        return track_x + @min(offset, track_w - 1);
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const self: *const Timeline = @ptrCast(@alignCast(ptr));
        var commands: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer commands.deinit(allocator);

        if (size.w == 0 or size.h == 0 or self.lanes.len == 0) {
            return commands.toOwnedSlice(allocator);
        }

        const w: usize = size.w;
        const h: usize = size.h;

        // 1. Optional title row
        const has_title = self.title != null and h >= 3;
        const top_y: usize = if (has_title) 1 else 0;
        if (has_title) {
            const sliced = layout.sliceToCols(self.title.?, w);
            try emitStyledText(&commands, allocator, 0, 0, sliced.slice, self.title_style);
        }

        // 2. Reserve bottom time axis rows
        const avail_h = h - top_y;
        const axis_rows: usize = if (!self.show_axis or avail_h < 2)
            0
        else if (avail_h >= 3)
            2
        else
            1;
        const track_h = avail_h - axis_rows;
        if (track_h == 0) return commands.toOwnedSlice(allocator);

        const visible_lanes = @min(self.lanes.len, track_h);

        // 3. Left lane-name gutter
        var raw_lane_w: usize = 0;
        if (self.show_labels) {
            for (self.lanes[0..visible_lanes]) |lane| {
                const cols: usize = layout.utf8ColumnCount(lane);
                if (cols > raw_lane_w) raw_lane_w = cols;
            }
        }
        const show_lane_lbls = self.show_labels and raw_lane_w > 0 and w >= 6;
        const lane_w: usize = if (show_lane_lbls) @min(raw_lane_w, @max(@as(usize, 1), w / 3)) else 0;
        const has_sep = lane_w > 0 and w >= lane_w + 4;
        const sep_x: usize = lane_w;
        const track_x: usize = if (has_sep) lane_w + 2 else if (lane_w > 0) lane_w + 1 else 0;
        if (track_x >= w) return commands.toOwnedSlice(allocator);
        const track_w = w - track_x;

        // 4. Draw lane names and subtle separator gutter
        for (0..visible_lanes) |li| {
            const row_y = top_y + li;
            if (lane_w > 0 and self.lanes[li].len > 0) {
                const sliced = layout.sliceToCols(self.lanes[li], lane_w);
                const pad = lane_w - sliced.cols;
                try emitStyledText(&commands, allocator, @intCast(pad), @intCast(row_y), sliced.slice, self.lane_style);
            }
            if (has_sep) {
                try emitStyledText(&commands, allocator, @intCast(sep_x), @intCast(row_y), "│", self.axis_style);
            }
        }

        // 5. Render valid spans with eighth-block precision and optional inline label
        const dom = self.resolveTimeDomain();
        const t_min = dom[0];
        const t_max = dom[1];
        const t_span = t_max - t_min;
        const track_w_f: f64 = @floatFromInt(track_w);

        for (self.spans) |sp| {
            if (!self.isSpanValid(sp)) continue;
            if (@as(usize, sp.lane) >= visible_lanes) continue;
            if (sp.end < t_min or sp.start > t_max) continue;

            const c_start = std.math.clamp(sp.start, t_min, t_max);
            const c_end = std.math.clamp(sp.end, t_min, t_max);

            const x0_f = ((c_start - t_min) / t_span) * track_w_f;
            const x1_f = ((c_end - t_min) / t_span) * track_w_f;

            const start_col_raw: usize = @intFromFloat(@floor(x0_f));
            const start_col = @min(start_col_raw, track_w - 1);
            const max_cells = track_w - start_col;
            const max_eighths = max_cells * 8;

            const span_cells_f = @max(x1_f - @as(f64, @floatFromInt(start_col)), 0.0);
            const raw_eighths: usize = @intFromFloat(@round(span_cells_f * 8.0));
            const filled_eighths: usize = std.math.clamp(@max(raw_eighths, 1), 1, max_eighths);

            const full_cells = filled_eighths / 8;
            const partial_rem = filled_eighths % 8;

            const fg = spanColor(sp);
            const row_y: u16 = @intCast(top_y + sp.lane);
            const draw_x: u16 = @intCast(track_x + start_col);

            if (sp.label.len > 0 and full_cells >= 3) {
                // Render solid bar with inline truncated label on colored background
                const max_text_cols = full_cells - 1;
                const sliced = layout.sliceToCols(sp.label, max_text_cols);
                const pad_right = full_cells - sliced.cols;

                const bar_buf = try allocator.alloc(u8, sliced.slice.len + pad_right);
                @memcpy(bar_buf[0..sliced.slice.len], sliced.slice);
                @memset(bar_buf[sliced.slice.len..], ' ');

                const inline_style: Style = .{
                    .fg = self.inline_text_fg,
                    .bg = fg,
                    .bold = true,
                };
                try emitStyledText(&commands, allocator, draw_x, row_y, bar_buf, inline_style);

                if (partial_rem > 0 and start_col + full_cells < track_w) {
                    const partial_x: u16 = @intCast(track_x + start_col + full_cells);
                    try emitStyledText(&commands, allocator, partial_x, row_y, LEFT_BLOCKS[partial_rem - 1], .{ .fg = fg });
                }
            } else {
                // Pure eighth-block bar
                const full_glyph = "█";
                const partial_len: usize = if (partial_rem > 0) LEFT_BLOCKS[partial_rem - 1].len else 0;
                const buf = try allocator.alloc(u8, full_cells * full_glyph.len + partial_len);
                var off: usize = 0;
                for (0..full_cells) |_| {
                    @memcpy(buf[off .. off + full_glyph.len], full_glyph);
                    off += full_glyph.len;
                }
                if (partial_rem > 0) {
                    const pg = LEFT_BLOCKS[partial_rem - 1];
                    @memcpy(buf[off .. off + pg.len], pg);
                }
                try emitStyledText(&commands, allocator, draw_x, row_y, buf, .{ .fg = fg });
            }
        }

        // 6. Bottom formatted time axis
        if (axis_rows > 0) {
            const val_scale: Scale = .{ .linear = .{
                .domain = dom,
                .nice = false,
                .zero = false,
            } };
            const max_ticks: u8 = @intCast(std.math.clamp(track_w / 10 + 1, 2, 16));
            const tick_list = val_scale.ticks(max_ticks, .auto);
            const ticks = tick_list.slice();

            const axis_line_y: ?usize = if (axis_rows >= 2) top_y + track_h else null;
            const tick_lbl_y: usize = if (axis_line_y) |ay| ay + 1 else top_y + track_h;

            if (axis_line_y) |ay| {
                if (has_sep) {
                    try emitStyledText(&commands, allocator, @intCast(sep_x), @intCast(ay), "└", self.axis_style);
                }
                const bar = try repeatGlyph(allocator, "─", track_w);
                try emitStyledText(&commands, allocator, @intCast(track_x), @intCast(ay), bar, self.axis_style);
                for (ticks) |*t| {
                    const tx = mapClampedCol(t.value, t_min, t_span, track_x, track_w);
                    try emitStyledText(&commands, allocator, @intCast(tx), @intCast(ay), "┬", self.axis_style);
                }
            }

            var next_free_x: usize = track_x;
            for (ticks) |*t| {
                const raw_lbl = t.label();
                if (raw_lbl.len == 0) continue;
                const full_lbl = if (self.unit.len > 0)
                    try std.fmt.allocPrint(allocator, "{s}{s}", .{ raw_lbl, self.unit })
                else
                    try allocator.dupe(u8, raw_lbl);

                const lbl_cols: usize = layout.utf8ColumnCount(full_lbl);
                const tx = mapClampedCol(t.value, t_min, t_span, track_x, track_w);
                var lx: usize = tx -| (lbl_cols / 2);
                if (lx < track_x) lx = track_x;
                if (lx + lbl_cols > w) lx = w -| lbl_cols;
                if (lx < next_free_x) continue;

                const sliced = layout.sliceToCols(full_lbl, w - lx);
                try emitStyledText(&commands, allocator, @intCast(lx), @intCast(tick_lbl_y), sliced.slice, self.axis_style);
                next_free_x = lx + sliced.cols + 1;
            }
        }

        return commands.toOwnedSlice(allocator);
    }
};

// ─────────────────────────────────────────────────────────────
// Unit Tests
// ─────────────────────────────────────────────────────────────

test "Timeline renders named lanes, eighth-block bars, inline labels, and unit time axis" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const lanes = [_][]const u8{ "Parse", "Compile", "Link" };
    const spans = [_]TimelineSpan{
        .{ .lane = 0, .start = 0.0, .end = 25.0, .label = "lex+ast", .color = .{ .rgb = 0x38BDF8 } },
        .{ .lane = 1, .start = 25.0, .end = 85.0, .label = "codegen" },
        .{ .lane = 2, .start = 85.0, .end = 100.0, .label = "lld" },
    };

    const tl = Timeline{
        .lanes = &lanes,
        .spans = &spans,
        .title = "Build Trace",
        .unit = "ms",
        .show_axis = true,
        .show_labels = true,
    };

    const cmds = try tl.localWidget().view(.{ .w = 60, .h = 8 }, alloc);

    var saw_title = false;
    var saw_parse = false;
    var saw_compile = false;
    var saw_link = false;
    var saw_codegen_inline = false;
    var saw_ms_tick = false;
    var saw_axis_sep = false;

    for (cmds) |cmd| {
        if (cmd == .draw_text) {
            const t = cmd.draw_text.text;
            if (std.mem.eql(u8, t, "Build Trace")) saw_title = true;
            if (std.mem.eql(u8, t, "Parse")) saw_parse = true;
            if (std.mem.eql(u8, t, "Compile")) saw_compile = true;
            if (std.mem.eql(u8, t, "Link")) saw_link = true;
            if (std.mem.indexOf(u8, t, "codegen") != null) saw_codegen_inline = true;
            if (std.mem.endsWith(u8, t, "ms")) saw_ms_tick = true;
            if (std.mem.eql(u8, t, "┬")) saw_axis_sep = true;
        }
    }

    try std.testing.expect(saw_title);
    try std.testing.expect(saw_parse);
    try std.testing.expect(saw_compile);
    try std.testing.expect(saw_link);
    try std.testing.expect(saw_codegen_inline);
    try std.testing.expect(saw_ms_tick);
    try std.testing.expect(saw_axis_sep);
}

test "Timeline renders pure eighth-block bars for unlabeled and narrow spans" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const lanes = [_][]const u8{ "T0", "T1" };
    const spans = [_]TimelineSpan{
        .{ .lane = 0, .start = 0.0, .end = 50.0 },
        .{ .lane = 1, .start = 50.0, .end = 50.0 }, // zero-duration point span
    };

    const tl = Timeline{
        .lanes = &lanes,
        .spans = &spans,
        .min_time = 0.0,
        .max_time = 100.0,
        .unit = "s",
    };

    const cmds = try tl.localWidget().view(.{ .w = 40, .h = 6 }, alloc);

    var saw_full_block = false;
    var saw_thin_block = false;
    for (cmds) |cmd| {
        if (cmd == .draw_text) {
            if (std.mem.indexOf(u8, cmd.draw_text.text, "█") != null) saw_full_block = true;
            if (std.mem.indexOf(u8, cmd.draw_text.text, "▏") != null) saw_thin_block = true;
        }
    }
    try std.testing.expect(saw_full_block);
    try std.testing.expect(saw_thin_block);
}

test "Timeline degenerate sizes 0x0..3x3, empty, NaN/Inf/inverted/out-of-range spans, and node helpers" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // Empty lanes
    const empty = Timeline{ .lanes = &.{}, .spans = &.{} };
    const empty_cmds = try empty.localWidget().view(.{ .w = 40, .h = 8 }, alloc);
    try std.testing.expectEqual(@as(usize, 0), empty_cmds.len);

    // Invalid spans: NaN, Inf, inverted (end < start), out-of-range lane
    const lanes = [_][]const u8{ "Main", "Worker" };
    const weird_spans = [_]TimelineSpan{
        .{ .lane = 0, .start = std.math.nan(f64), .end = 10.0, .label = "nan" },
        .{ .lane = 0, .start = 0.0, .end = std.math.inf(f64), .label = "inf" },
        .{ .lane = 1, .start = 50.0, .end = 10.0, .label = "inverted" },
        .{ .lane = 99, .start = 0.0, .end = 10.0, .label = "oob" },
        .{ .lane = 0, .start = 10.0, .end = 40.0, .label = "ok" },
    };

    const tl = Timeline{
        .lanes = &lanes,
        .spans = &weird_spans,
        .title = "Edge",
        .preferred_height = 7,
    };

    try std.testing.expectEqual(@as(u16, 7), tl.localWidget().getPreferredHeight(80));
    const n = tl.node();
    try std.testing.expect(n.content == .local_widget);
    const ns = tl.nodeSized(.{ .w = .{ .fixed = 32 }, .h = .{ .fixed = 6 } });
    try std.testing.expectEqual(@as(u16, 32), ns.sizing.w.fixed);
    try std.testing.expectEqual(@as(u16, 6), ns.sizing.h.fixed);

    // 0x0 through 3x3 viewports must never panic or draw out of bounds
    for (0..4) |w| {
        for (0..4) |h| {
            const cmds = try tl.localWidget().view(.{ .w = @intCast(w), .h = @intCast(h) }, alloc);
            if (w == 0 or h == 0) {
                try std.testing.expectEqual(@as(usize, 0), cmds.len);
            } else {
                for (cmds) |cmd| {
                    if (cmd == .move_cursor) {
                        try std.testing.expect(cmd.move_cursor.x < w);
                        try std.testing.expect(cmd.move_cursor.y < h);
                    }
                }
            }
        }
    }

    // Empty spans with valid lanes must not panic
    const no_spans = Timeline{ .lanes = &lanes, .spans = &.{} };
    const no_span_cmds = try no_spans.localWidget().view(.{ .w = 30, .h = 6 }, alloc);
    try std.testing.expect(no_span_cmds.len > 0);
}
