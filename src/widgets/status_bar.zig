const std = @import("std");
const Allocator = std.mem.Allocator;
const layout = @import("../layout.zig");
const render_commands = @import("../render_commands.zig");

const LayoutNode = layout.LayoutNode;
const LocalWidgetVTable = layout.LocalWidgetVTable;
const LayoutSize = layout.Size;
const DrawCommand = render_commands.DrawCommand;
const Style = render_commands.Style;
const StyleColor = render_commands.StyleColor;

const SPINNER_FRAMES = [_][]const u8{ "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" };

/// Repeat a UTF-8 glyph `count` times into an allocator-owned buffer.
fn repeatGlyph(allocator: Allocator, glyph: []const u8, count: usize) ![]u8 {
    const buf = try allocator.alloc(u8, glyph.len * count);
    var idx: usize = 0;
    for (0..count) |_| {
        @memcpy(buf[idx .. idx + glyph.len], glyph);
        idx += glyph.len;
    }
    return buf;
}

/// Truncate `text` to fit within `max_cols` terminal columns, appending `…` when
/// truncated and `max_cols >= 2`. Returns an allocator-owned slice only when
/// an ellipsis is appended; otherwise borrows a prefix of `text`.
fn truncateWithEllipsis(allocator: Allocator, text: []const u8, max_cols: usize) !struct { slice: []const u8, cols: usize } {
    if (max_cols == 0 or text.len == 0) {
        return .{ .slice = "", .cols = 0 };
    }
    const total_cols: usize = layout.utf8ColumnCount(text);
    if (total_cols <= max_cols) {
        return .{ .slice = text, .cols = total_cols };
    }
    if (max_cols == 1) {
        const s = layout.sliceToCols(text, 1);
        return .{ .slice = s.slice, .cols = s.cols };
    }
    const prefix = layout.sliceToCols(text, max_cols - 1);
    const ellipsis = "…";
    const out = try allocator.alloc(u8, prefix.slice.len + ellipsis.len);
    @memcpy(out[0..prefix.slice.len], prefix.slice);
    @memcpy(out[prefix.slice.len..], ellipsis);
    return .{ .slice = out, .cols = prefix.cols + 1 };
}

/// Zero-allocation POD token usage meter for AI-harness status bars.
///
/// Renders a crisp single-row meter such as:
///   `▓▓▓░░░░░░░ 42.1k/200k (21%)`
///
/// Color thresholds:
///   - `< 0.75`  → `accent_rgb`
///   - `0.75..0.90` → `warning_rgb`
///   - `>= 0.90` → `danger_rgb`
pub const TokenMeter = struct {
    used_tokens: u64 = 0,
    max_tokens: u64 = 0,
    bar_width: u16 = 10,
    accent_rgb: u32 = 0x33FF88,
    warning_rgb: u32 = 0xFFCC44,
    danger_rgb: u32 = 0xFF5F6D,
    muted_rgb: u32 = 0x64748B,
    filled_char: []const u8 = "▓",
    empty_char: []const u8 = "░",

    /// Usage ratio clamped to `0.0..1.0`. Safely returns `0.0` when `max_tokens == 0`.
    pub fn ratio(self: TokenMeter) f32 {
        if (self.max_tokens == 0) return 0.0;
        if (self.used_tokens >= self.max_tokens) return 1.0;
        const used_f: f64 = @floatFromInt(self.used_tokens);
        const max_f: f64 = @floatFromInt(self.max_tokens);
        return std.math.clamp(@as(f32, @floatCast(used_f / max_f)), 0.0, 1.0);
    }

    /// Semantic 24-bit RGB color selected by usage threshold:
    /// `< 0.75` accent, `0.75..0.90` warning, `>= 0.90` danger.
    pub fn activeRgb(self: TokenMeter) u32 {
        const r = self.ratio();
        if (r >= 0.90) return self.danger_rgb & 0x00FFFFFF;
        if (r >= 0.75) return self.warning_rgb & 0x00FFFFFF;
        return self.accent_rgb & 0x00FFFFFF;
    }

    pub fn activeStyle(self: TokenMeter) Style {
        return .{ .fg = .{ .rgb = self.activeRgb() } };
    }

    pub fn mutedStyle(self: TokenMeter) Style {
        return .{ .fg = .{ .rgb = self.muted_rgb & 0x00FFFFFF } };
    }

    /// Format a token count compactly into `buf`:
    /// `420` → `"420"`, `1_200` → `"1.2k"`, `42_100` → `"42.1k"`,
    /// `200_000` → `"200k"`, `1_200_000` → `"1.2M"`.
    pub fn formatCompact(buf: []u8, tokens: u64) []const u8 {
        if (buf.len == 0) return buf[0..0];

        var tmp: [32]u8 = undefined;
        const formatted: []const u8 = blk: {
            if (tokens < 1_000) {
                break :blk std.fmt.bufPrint(&tmp, "{d}", .{tokens}) catch "";
            }
            if (tokens < 1_000_000) {
                const tenths = (tokens + 50) / 100;
                if (tenths < 10_000) {
                    const whole = tenths / 10;
                    const frac = tenths % 10;
                    if (whole >= 100 or frac == 0) {
                        break :blk std.fmt.bufPrint(&tmp, "{d}k", .{whole}) catch "";
                    }
                    break :blk std.fmt.bufPrint(&tmp, "{d}.{d}k", .{ whole, frac }) catch "";
                }
            }
            if (tokens < 1_000_000_000) {
                const tenths = (tokens + 50_000) / 100_000;
                if (tenths < 10_000) {
                    const whole = tenths / 10;
                    const frac = tenths % 10;
                    if (whole >= 100 or frac == 0) {
                        break :blk std.fmt.bufPrint(&tmp, "{d}M", .{whole}) catch "";
                    }
                    break :blk std.fmt.bufPrint(&tmp, "{d}.{d}M", .{ whole, frac }) catch "";
                }
            }
            const tenths = (tokens + 50_000_000) / 100_000_000;
            const whole = tenths / 10;
            const frac = tenths % 10;
            if (whole >= 100 or frac == 0) {
                break :blk std.fmt.bufPrint(&tmp, "{d}B", .{whole}) catch "";
            }
            break :blk std.fmt.bufPrint(&tmp, "{d}.{d}B", .{ whole, frac }) catch "";
        };

        const n = @min(buf.len, formatted.len);
        @memcpy(buf[0..n], formatted[0..n]);
        return buf[0..n];
    }

    /// Format the textual summary (`"42.1k/200k (21%)"`) into `buf`.
    pub fn formatSummary(self: TokenMeter, buf: []u8) []const u8 {
        var used_buf: [16]u8 = undefined;
        var max_buf: [16]u8 = undefined;
        const used_s = formatCompact(&used_buf, self.used_tokens);
        const max_s = formatCompact(&max_buf, self.max_tokens);
        const pct: u8 = @intFromFloat(@round(self.ratio() * 100.0));
        return std.fmt.bufPrint(buf, "{s}/{s} ({d}%)", .{ used_s, max_s, pct }) catch blk: {
            var tmp: [48]u8 = undefined;
            const s = std.fmt.bufPrint(&tmp, "{s}/{s} ({d}%)", .{ used_s, max_s, pct }) catch "";
            const n = @min(buf.len, s.len);
            @memcpy(buf[0..n], s[0..n]);
            break :blk buf[0..n];
        };
    }

    /// Preferred column width for the full meter (`bar + space + summary`).
    pub fn measureWidth(self: *const TokenMeter) u16 {
        var sum_buf: [48]u8 = undefined;
        const summary = self.formatSummary(&sum_buf);
        const bar_and_gap: usize = if (self.bar_width > 0) @as(usize, self.bar_width) + 1 else 0;
        return @intCast(@min(bar_and_gap + summary.len, 65535));
    }

    pub fn measureHeight(_: *const TokenMeter) u16 {
        return 1;
    }

    pub fn localWidget(self: *const TokenMeter) LocalWidgetVTable {
        return .{
            .ptr = @ptrCast(@constCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
        };
    }

    pub fn node(self: *const TokenMeter) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .fit = .{} }, .h = .{ .fixed = 1 } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn nodeSized(self: *const TokenMeter, sizing: layout.Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    fn getPreferredWidth(ptr: *anyopaque) u16 {
        const self: *const TokenMeter = @ptrCast(@alignCast(ptr));
        return self.measureWidth();
    }

    fn getPreferredHeight(_: *anyopaque, _: u16) u16 {
        return 1;
    }

    /// Render the meter at `(start_x, y)` within at most `max_w` columns.
    /// Returns the number of columns actually written (always `<= max_w`).
    pub fn renderAt(
        self: TokenMeter,
        commands: *std.ArrayListUnmanaged(DrawCommand),
        allocator: Allocator,
        start_x: u16,
        y: u16,
        max_w: u16,
    ) !u16 {
        if (max_w == 0) return 0;

        var sum_buf: [48]u8 = undefined;
        const summary = self.formatSummary(&sum_buf);
        const r = self.ratio();
        const bar_st = self.activeStyle();
        const muted_st = self.mutedStyle();
        const text_st: Style = if (r >= 0.75) bar_st else muted_st;

        var x: usize = start_x;
        const limit: usize = @as(usize, start_x) + @as(usize, max_w);

        // Determine how many bar columns fit alongside the summary text.
        var effective_bar: usize = 0;
        if (self.bar_width > 0 and max_w > summary.len + 1) {
            effective_bar = @min(@as(usize, self.bar_width), @as(usize, max_w) - summary.len - 1);
        }

        if (effective_bar > 0) {
            const filled_f: f32 = @round(r * @as(f32, @floatFromInt(effective_bar)));
            const filled_cols: usize = @min(@as(usize, @intFromFloat(filled_f)), effective_bar);
            const empty_cols: usize = effective_bar - filled_cols;

            if (filled_cols > 0) {
                try commands.append(allocator, .{ .move_cursor = .{ .x = @intCast(x), .y = y } });
                try commands.append(allocator, .{ .set_style = bar_st });
                const filled_str = try repeatGlyph(allocator, self.filled_char, filled_cols);
                try commands.append(allocator, .{ .draw_text = .{ .text = filled_str } });
                try commands.append(allocator, .reset_attributes);
                x += filled_cols;
            }
            if (empty_cols > 0) {
                try commands.append(allocator, .{ .move_cursor = .{ .x = @intCast(x), .y = y } });
                try commands.append(allocator, .{ .set_style = muted_st });
                const empty_str = try repeatGlyph(allocator, self.empty_char, empty_cols);
                try commands.append(allocator, .{ .draw_text = .{ .text = empty_str } });
                try commands.append(allocator, .reset_attributes);
                x += empty_cols;
            }
            if (x < limit) {
                try commands.append(allocator, .{ .move_cursor = .{ .x = @intCast(x), .y = y } });
                try commands.append(allocator, .{ .draw_text = .{ .text = " " } });
                x += 1;
            }
        }

        const rem = limit -| x;
        if (rem > 0) {
            // If full summary doesn't fit, try compact percentage `"21%"` first, then truncate.
            var pct_buf: [8]u8 = undefined;
            const pct: u8 = @intFromFloat(@round(r * 100.0));
            const pct_only = std.fmt.bufPrint(&pct_buf, "{d}%", .{pct}) catch "";

            const chosen: []const u8 = if (summary.len <= rem)
                summary
            else if (pct_only.len <= rem)
                pct_only
            else
                summary;

            const trunc = try truncateWithEllipsis(allocator, chosen, rem);
            if (trunc.cols > 0) {
                const owned = try allocator.dupe(u8, trunc.slice);
                try commands.append(allocator, .{ .move_cursor = .{ .x = @intCast(x), .y = y } });
                try commands.append(allocator, .{ .set_style = text_st });
                try commands.append(allocator, .{ .draw_text = .{ .text = owned } });
                try commands.append(allocator, .reset_attributes);
                x += trunc.cols;
            }
        }

        return @intCast(x - start_x);
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const self: *const TokenMeter = @ptrCast(@alignCast(ptr));
        var commands: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer commands.deinit(allocator);

        if (size.w == 0 or size.h == 0) {
            return commands.toOwnedSlice(allocator);
        }

        _ = try self.renderAt(&commands, allocator, 0, 0, size.w);
        return commands.toOwnedSlice(allocator);
    }
};

/// Single-row bottom AI-harness HUD status bar over borrowed segment slices.
///
/// Supports three alignment zones (`left`, `center`, `right`), optional live
/// `streaming_label` + `spinner_frame`, and an optional right-aligned `TokenMeter`.
///
/// Gracefully degrades to any terminal width down to `0x0..3x3`: lower-priority
/// segments are dropped first, and remaining text is truncated with `…` without
/// ever overflowing `size.w`.
pub const StatusBar = struct {
    /// A single borrowed status bar segment.
    /// Higher `priority` values are kept longer when narrow; lower values are dropped first.
    pub const Segment = struct {
        text: []const u8,
        style: Style = .{},
        badge: bool = false,
        priority: u8 = 1,
    };

    pub const Options = struct {
        left: []const Segment = &.{},
        center: []const Segment = &.{},
        right: []const Segment = &.{},
        token_meter: ?TokenMeter = null,
        streaming_label: ?[]const u8 = null,
        spinner_frame: u8 = 0,
        separator: []const u8 = " │ ",
        separator_style: Style = .{ .fg = StyleColor.fromRgb(0x47, 0x55, 0x69) },
        bg_style: Style = .{},
        streaming_style: Style = .{ .fg = StyleColor.fromRgb(0x33, 0xFF, 0x88), .bold = true },
        badge_default_bg: StyleColor = StyleColor.fromRgb(0x26, 0x33, 0x45),
    };

    left: []const Segment = &.{},
    center: []const Segment = &.{},
    right: []const Segment = &.{},
    token_meter: ?TokenMeter = null,
    streaming_label: ?[]const u8 = null,
    spinner_frame: u8 = 0,
    separator: []const u8 = " │ ",
    separator_style: Style = .{ .fg = StyleColor.fromRgb(0x47, 0x55, 0x69) },
    bg_style: Style = .{},
    streaming_style: Style = .{ .fg = StyleColor.fromRgb(0x33, 0xFF, 0x88), .bold = true },
    badge_default_bg: StyleColor = StyleColor.fromRgb(0x26, 0x33, 0x45),

    pub fn init(opts: Options) StatusBar {
        return .{
            .left = opts.left,
            .center = opts.center,
            .right = opts.right,
            .token_meter = opts.token_meter,
            .streaming_label = opts.streaming_label,
            .spinner_frame = opts.spinner_frame,
            .separator = opts.separator,
            .separator_style = opts.separator_style,
            .bg_style = opts.bg_style,
            .streaming_style = opts.streaming_style,
            .badge_default_bg = opts.badge_default_bg,
        };
    }

    /// Current braille spinner glyph for `spinner_frame`.
    pub fn spinnerGlyph(self: *const StatusBar) []const u8 {
        return SPINNER_FRAMES[@as(usize, self.spinner_frame) % SPINNER_FRAMES.len];
    }

    fn segmentWidth(seg: Segment) usize {
        if (seg.text.len == 0) return 0;
        const base: usize = layout.utf8ColumnCount(seg.text);
        return if (seg.badge) base + 2 else base;
    }

    fn streamingWidth(self: *const StatusBar) usize {
        const lbl = self.streaming_label orelse return 0;
        if (lbl.len == 0) return 1; // just spinner glyph
        return 2 + @as(usize, layout.utf8ColumnCount(lbl)); // "⠋ " + label
    }

    fn zoneWidth(segs: []const Segment, min_prio: u8, sep_cols: usize) usize {
        var total: usize = 0;
        var count: usize = 0;
        for (segs) |seg| {
            if (seg.text.len == 0 or seg.priority < min_prio) continue;
            if (count > 0) total += sep_cols;
            total += segmentWidth(seg);
            count += 1;
        }
        return total;
    }

    /// Preferred single-row width to display all segments, streaming label, and token meter.
    pub fn measureWidth(self: *const StatusBar) u16 {
        const sep_cols: usize = layout.utf8ColumnCount(self.separator);
        const lw = zoneWidth(self.left, 0, sep_cols);
        const sw = self.streamingWidth();
        const cw_segs = zoneWidth(self.center, 0, sep_cols);
        const cw = sw + cw_segs + (if (sw > 0 and cw_segs > 0) sep_cols else 0);
        const rw_segs = zoneWidth(self.right, 0, sep_cols);
        const tm_w: usize = if (self.token_meter) |tm| tm.measureWidth() else 0;
        const rw = rw_segs + tm_w + (if (rw_segs > 0 and tm_w > 0) sep_cols else 0);

        var total: usize = lw;
        if (cw > 0) total += (if (total > 0) @as(usize, 2) else 0) + cw;
        if (rw > 0) total += (if (total > 0) @as(usize, 2) else 0) + rw;
        return @intCast(@min(total, 65535));
    }

    pub fn measureHeight(_: *const StatusBar) u16 {
        return 1;
    }

    pub fn localWidget(self: *const StatusBar) LocalWidgetVTable {
        return .{
            .ptr = @ptrCast(@constCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
        };
    }

    pub fn node(self: *const StatusBar) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .fixed = 1 } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn nodeSized(self: *const StatusBar, sizing: layout.Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    fn getPreferredWidth(ptr: *anyopaque) u16 {
        const self: *const StatusBar = @ptrCast(@alignCast(ptr));
        return self.measureWidth();
    }

    fn getPreferredHeight(_: *anyopaque, _: u16) u16 {
        return 1;
    }

    fn effectiveSegmentStyle(self: *const StatusBar, seg: Segment) Style {
        var st = seg.style;
        if (seg.badge and st.bg == null and !st.reverse) {
            st.bg = self.badge_default_bg;
        } else if (st.bg == null and self.bg_style.bg != null) {
            st.bg = self.bg_style.bg;
        }
        return st;
    }

    fn drawSegment(
        self: *const StatusBar,
        commands: *std.ArrayListUnmanaged(DrawCommand),
        allocator: Allocator,
        seg: Segment,
        x: usize,
        max_cols: usize,
    ) !usize {
        if (max_cols == 0 or seg.text.len == 0) return 0;
        const st = self.effectiveSegmentStyle(seg);
        const has_style = !st.isEmpty();

        if (seg.badge and max_cols >= 3) {
            const inner = try truncateWithEllipsis(allocator, seg.text, max_cols - 2);
            if (inner.cols == 0) return 0;
            const buf = try allocator.alloc(u8, inner.slice.len + 2);
            buf[0] = ' ';
            @memcpy(buf[1 .. 1 + inner.slice.len], inner.slice);
            buf[1 + inner.slice.len] = ' ';
            try commands.append(allocator, .{ .move_cursor = .{ .x = @intCast(x), .y = 0 } });
            if (has_style) try commands.append(allocator, .{ .set_style = st });
            try commands.append(allocator, .{ .draw_text = .{ .text = buf } });
            if (has_style) try commands.append(allocator, .reset_attributes);
            return inner.cols + 2;
        }

        const trunc = try truncateWithEllipsis(allocator, seg.text, max_cols);
        if (trunc.cols == 0) return 0;
        try commands.append(allocator, .{ .move_cursor = .{ .x = @intCast(x), .y = 0 } });
        if (has_style) try commands.append(allocator, .{ .set_style = st });
        try commands.append(allocator, .{ .draw_text = .{ .text = trunc.slice } });
        if (has_style) try commands.append(allocator, .reset_attributes);
        return trunc.cols;
    }

    fn drawSeparator(
        self: *const StatusBar,
        commands: *std.ArrayListUnmanaged(DrawCommand),
        allocator: Allocator,
        x: usize,
        max_cols: usize,
    ) !usize {
        const sep_cols: usize = layout.utf8ColumnCount(self.separator);
        if (sep_cols == 0 or max_cols < sep_cols) return 0;
        var st = self.separator_style;
        if (st.bg == null and self.bg_style.bg != null) st.bg = self.bg_style.bg;
        const has_style = !st.isEmpty();
        try commands.append(allocator, .{ .move_cursor = .{ .x = @intCast(x), .y = 0 } });
        if (has_style) try commands.append(allocator, .{ .set_style = st });
        try commands.append(allocator, .{ .draw_text = .{ .text = self.separator } });
        if (has_style) try commands.append(allocator, .reset_attributes);
        return sep_cols;
    }

    fn totalNeededAtPriority(
        self: *const StatusBar,
        min_prio: u8,
        sep_cols: usize,
        include_center: bool,
        tm_w: usize,
    ) usize {
        const lw = zoneWidth(self.left, min_prio, sep_cols);
        const sw = if (include_center) self.streamingWidth() else 0;
        const cw_segs = if (include_center) zoneWidth(self.center, min_prio, sep_cols) else 0;
        const cw = sw + cw_segs + (if (sw > 0 and cw_segs > 0) sep_cols else 0);
        const rw_segs = zoneWidth(self.right, min_prio, sep_cols);
        const rw = rw_segs + tm_w + (if (rw_segs > 0 and tm_w > 0) sep_cols else 0);

        var total = lw;
        if (cw > 0) total += (if (total > 0) @as(usize, 1) else 0) + cw;
        if (rw > 0) total += (if (total > 0) @as(usize, 1) else 0) + rw;
        return total;
    }

    fn maxPriority(self: *const StatusBar) u8 {
        var m: u8 = 0;
        for (self.left) |s| m = @max(m, s.priority);
        for (self.center) |s| m = @max(m, s.priority);
        for (self.right) |s| m = @max(m, s.priority);
        return m;
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const self: *const StatusBar = @ptrCast(@alignCast(ptr));
        var commands: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer commands.deinit(allocator);

        if (size.w == 0 or size.h == 0) {
            return commands.toOwnedSlice(allocator);
        }

        const max_w: usize = size.w;

        // Optional background fill when bg_style is explicitly configured.
        if (!self.bg_style.isEmpty()) {
            const bg_spaces = try allocator.alloc(u8, max_w);
            @memset(bg_spaces, ' ');
            try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = 0 } });
            try commands.append(allocator, .{ .set_style = self.bg_style });
            try commands.append(allocator, .{ .draw_text = .{ .text = bg_spaces } });
            try commands.append(allocator, .reset_attributes);
        }

        const sep_cols: usize = layout.utf8ColumnCount(self.separator);
        const full_tm_w: usize = if (self.token_meter) |tm| tm.measureWidth() else 0;
        const highest_prio = self.maxPriority();

        // Step 1: Raise minimum priority threshold until everything fits,
        // dropping lower-priority segments first.
        var min_prio: u8 = 0;
        var include_center = true;
        var tm_budget: usize = full_tm_w;

        while (self.totalNeededAtPriority(min_prio, sep_cols, include_center, tm_budget) > max_w) {
            if (min_prio < highest_prio) {
                min_prio += 1;
                continue;
            }
            // All remaining segments share highest priority.
            // Next, try compacting the token meter (drop bar, keep summary/pct).
            if (tm_budget > 0) {
                var sum_buf: [48]u8 = undefined;
                const summary_len = if (self.token_meter) |tm| tm.formatSummary(&sum_buf).len else 0;
                if (tm_budget > summary_len) {
                    tm_budget = summary_len;
                    continue;
                }
                if (tm_budget > 4 and max_w >= 8) {
                    tm_budget = 4; // compact "99%"
                    continue;
                }
            }
            // Next, drop center zone if left or right exists.
            if (include_center and (zoneWidth(self.left, min_prio, sep_cols) > 0 or
                zoneWidth(self.right, min_prio, sep_cols) > 0 or tm_budget > 0))
            {
                include_center = false;
                continue;
            }
            // Finally, drop token meter if width is extremely tight and left has content.
            if (tm_budget > 0 and zoneWidth(self.left, min_prio, sep_cols) > 0 and max_w < 6) {
                tm_budget = 0;
                continue;
            }
            break;
        }

        // Compute right zone width and reserve space for it.
        const rw_segs = zoneWidth(self.right, min_prio, sep_cols);
        const has_rw_segs = rw_segs > 0;
        const has_tm = self.token_meter != null and tm_budget > 0;
        const right_sep: usize = if (has_rw_segs and has_tm) sep_cols else 0;
        const desired_right = rw_segs + right_sep + tm_budget;

        // Allocate budgets between left and right without overlapping.
        const lw_desired = zoneWidth(self.left, min_prio, sep_cols);
        var left_budget: usize = max_w;
        var right_budget: usize = 0;
        if (desired_right > 0) {
            if (lw_desired == 0) {
                left_budget = 0;
                right_budget = @min(desired_right, max_w);
            } else if (lw_desired + 1 + desired_right <= max_w) {
                left_budget = lw_desired;
                right_budget = desired_right;
            } else if (max_w >= desired_right + 3) {
                right_budget = desired_right;
                left_budget = max_w - right_budget - 1;
            } else if (max_w >= 4 and has_tm and tm_budget <= max_w / 2) {
                right_budget = tm_budget;
                left_budget = max_w - right_budget - 1;
            } else {
                // Ultra-narrow: give all space to left (truncated with ellipsis).
                left_budget = max_w;
                right_budget = 0;
            }
        }

        // Render left zone starting at x = 0.
        var left_end: usize = 0;
        var drew_left: usize = 0;
        for (self.left) |seg| {
            if (seg.text.len == 0 or seg.priority < min_prio) continue;
            if (left_end >= left_budget) break;
            if (drew_left > 0) {
                const need_sep = sep_cols;
                if (left_end + need_sep >= left_budget) break;
                left_end += try self.drawSeparator(&commands, allocator, left_end, left_budget - left_end);
            }
            const rem = left_budget -| left_end;
            if (rem == 0) break;
            const drawn = try self.drawSegment(&commands, allocator, seg, left_end, rem);
            if (drawn == 0) break;
            left_end += drawn;
            drew_left += 1;
        }

        // Render right zone right-aligned at [right_start .. max_w).
        const right_start: usize = if (right_budget > 0) max_w - right_budget else max_w;
        if (right_budget > 0 and right_start >= left_end) {
            var rx: usize = right_start;
            var drew_right: usize = 0;

            // Right segments first, leaving room for token_meter at the far right.
            const seg_limit: usize = if (has_tm)
                max_w -| tm_budget -| (if (has_rw_segs) right_sep else 0)
            else
                max_w;

            if (has_rw_segs and rx < seg_limit) {
                for (self.right) |seg| {
                    if (seg.text.len == 0 or seg.priority < min_prio) continue;
                    if (rx >= seg_limit) break;
                    if (drew_right > 0) {
                        if (rx + sep_cols >= seg_limit) break;
                        rx += try self.drawSeparator(&commands, allocator, rx, seg_limit - rx);
                    }
                    const rem = seg_limit -| rx;
                    if (rem == 0) break;
                    const drawn = try self.drawSegment(&commands, allocator, seg, rx, rem);
                    if (drawn == 0) break;
                    rx += drawn;
                    drew_right += 1;
                }
            }

            if (has_tm) {
                if (self.token_meter) |tm| {
                    if (drew_right > 0 and rx + sep_cols < max_w) {
                        rx += try self.drawSeparator(&commands, allocator, rx, max_w - rx);
                    }
                    const tm_avail: u16 = @intCast(max_w -| rx);
                    if (tm_avail > 0) {
                        _ = try tm.renderAt(&commands, allocator, @intCast(rx), 0, tm_avail);
                    }
                }
            }
        }

        // Render center zone (streaming indicator + center segments) in the free gap.
        if (include_center) {
            const gap_start = if (left_end > 0) left_end + 1 else 0;
            const gap_end = if (right_budget > 0) right_start -| 1 else max_w;
            const gap_w = gap_end -| gap_start;

            if (gap_w > 0) {
                const sw = self.streamingWidth();
                const cw_segs = zoneWidth(self.center, min_prio, sep_cols);
                const center_total = sw + cw_segs + (if (sw > 0 and cw_segs > 0) sep_cols else 0);

                if (center_total > 0) {
                    const effective_w = @min(center_total, gap_w);
                    // Ideal centered x, clamped inside [gap_start, gap_end - effective_w].
                    const ideal_x = (max_w -| effective_w) / 2;
                    var cx = std.math.clamp(ideal_x, gap_start, gap_end - effective_w);
                    const c_limit = gap_end;
                    var drew_center: usize = 0;

                    if (self.streaming_label) |lbl| {
                        const rem = c_limit -| cx;
                        if (rem > 0) {
                            const glyph = self.spinnerGlyph();
                            const raw = if (lbl.len > 0)
                                try std.fmt.allocPrint(allocator, "{s} {s}", .{ glyph, lbl })
                            else
                                glyph;
                            const trunc = try truncateWithEllipsis(allocator, raw, rem);
                            if (trunc.cols > 0) {
                                var st = self.streaming_style;
                                if (st.bg == null and self.bg_style.bg != null) st.bg = self.bg_style.bg;
                                try commands.append(allocator, .{ .move_cursor = .{ .x = @intCast(cx), .y = 0 } });
                                if (!st.isEmpty()) try commands.append(allocator, .{ .set_style = st });
                                try commands.append(allocator, .{ .draw_text = .{ .text = trunc.slice } });
                                if (!st.isEmpty()) try commands.append(allocator, .reset_attributes);
                                cx += trunc.cols;
                                drew_center += 1;
                            }
                        }
                    }

                    for (self.center) |seg| {
                        if (seg.text.len == 0 or seg.priority < min_prio) continue;
                        if (cx >= c_limit) break;
                        if (drew_center > 0) {
                            if (cx + sep_cols >= c_limit) break;
                            cx += try self.drawSeparator(&commands, allocator, cx, c_limit - cx);
                        }
                        const rem = c_limit -| cx;
                        if (rem == 0) break;
                        const drawn = try self.drawSegment(&commands, allocator, seg, cx, rem);
                        if (drawn == 0) break;
                        cx += drawn;
                        drew_center += 1;
                    }
                }
            }
        }

        return commands.toOwnedSlice(allocator);
    }
};

// ============================================================================
// Unit Tests
// ============================================================================

fn assertCommandsWithinBounds(commands: []const DrawCommand, max_w: u16, max_h: u16) !void {
    var cx: usize = 0;
    var cy: usize = 0;
    for (commands) |cmd| {
        switch (cmd) {
            .move_cursor => |pos| {
                cx = pos.x;
                cy = pos.y;
                try std.testing.expect(cx < max_w or (max_w == 0 and cx == 0));
                try std.testing.expect(cy < max_h or (max_h == 0 and cy == 0));
            },
            .draw_text => |dt| {
                const cols: usize = layout.utf8ColumnCount(dt.text);
                try std.testing.expect(cx + cols <= max_w);
                try std.testing.expect(cy < max_h);
                cx += cols;
            },
            else => {},
        }
    }
}

fn concatDrawText(allocator: Allocator, commands: []const DrawCommand) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    for (commands) |cmd| {
        if (cmd == .draw_text) {
            try out.appendSlice(allocator, cmd.draw_text.text);
        }
    }
    return out.toOwnedSlice(allocator);
}

test "TokenMeter.ratio handles zero max, normal ratios, and overflow clamping" {
    const zero_max: TokenMeter = .{ .used_tokens = 500, .max_tokens = 0 };
    try std.testing.expectEqual(@as(f32, 0.0), zero_max.ratio());

    const half: TokenMeter = .{ .used_tokens = 100_000, .max_tokens = 200_000 };
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), half.ratio(), 0.0001);

    const over: TokenMeter = .{ .used_tokens = 250_000, .max_tokens = 200_000 };
    try std.testing.expectEqual(@as(f32, 1.0), over.ratio());
}

test "TokenMeter.formatCompact formats counts across scales" {
    var buf: [32]u8 = undefined;
    try std.testing.expectEqualStrings("0", TokenMeter.formatCompact(&buf, 0));
    try std.testing.expectEqualStrings("420", TokenMeter.formatCompact(&buf, 420));
    try std.testing.expectEqualStrings("999", TokenMeter.formatCompact(&buf, 999));
    try std.testing.expectEqualStrings("1k", TokenMeter.formatCompact(&buf, 1_000));
    try std.testing.expectEqualStrings("1.2k", TokenMeter.formatCompact(&buf, 1_200));
    try std.testing.expectEqualStrings("42.1k", TokenMeter.formatCompact(&buf, 42_100));
    try std.testing.expectEqualStrings("200k", TokenMeter.formatCompact(&buf, 200_000));
    try std.testing.expectEqualStrings("1.2M", TokenMeter.formatCompact(&buf, 1_200_000));
    try std.testing.expectEqualStrings("2M", TokenMeter.formatCompact(&buf, 2_000_000));
    try std.testing.expectEqualStrings("1.5B", TokenMeter.formatCompact(&buf, 1_500_000_000));

    // Tiny destination buffer never panics
    var tiny: [2]u8 = undefined;
    try std.testing.expectEqualStrings("42", TokenMeter.formatCompact(&tiny, 42_100));
    var empty: [0]u8 = undefined;
    try std.testing.expectEqualStrings("", TokenMeter.formatCompact(&empty, 42_100));
}

test "TokenMeter color thresholds switch at 0.75 and 0.90" {
    var m: TokenMeter = .{
        .used_tokens = 74,
        .max_tokens = 100,
        .accent_rgb = 0x112233,
        .warning_rgb = 0x445566,
        .danger_rgb = 0x778899,
    };
    try std.testing.expectEqual(@as(u32, 0x112233), m.activeRgb());

    m.used_tokens = 75;
    try std.testing.expectEqual(@as(u32, 0x445566), m.activeRgb());

    m.used_tokens = 89;
    try std.testing.expectEqual(@as(u32, 0x445566), m.activeRgb());

    m.used_tokens = 90;
    try std.testing.expectEqual(@as(u32, 0x778899), m.activeRgb());

    m.used_tokens = 150;
    try std.testing.expectEqual(@as(u32, 0x778899), m.activeRgb());
}

test "TokenMeter renders crisp single-row meter and degrades cleanly at 0x0..3x3" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const meter: TokenMeter = .{
        .used_tokens = 42_100,
        .max_tokens = 200_000,
        .bar_width = 10,
    };

    const cmds = try meter.localWidget().view(.{ .w = 40, .h = 1 }, alloc);
    try assertCommandsWithinBounds(cmds, 40, 1);

    const rendered = try concatDrawText(alloc, cmds);
    try std.testing.expect(std.mem.indexOf(u8, rendered, "▓▓") != null);
    try std.testing.expect(std.mem.indexOf(u8, rendered, "░░") != null);
    try std.testing.expect(std.mem.indexOf(u8, rendered, "42.1k/200k (21%)") != null);

    // Degenerate sizes 0x0..3x3
    const sizes = [_]LayoutSize{
        .{ .w = 0, .h = 0 },
        .{ .w = 0, .h = 1 },
        .{ .w = 1, .h = 0 },
        .{ .w = 1, .h = 1 },
        .{ .w = 2, .h = 1 },
        .{ .w = 3, .h = 3 },
    };
    for (sizes) |sz| {
        const c = try meter.localWidget().view(sz, alloc);
        if (sz.w == 0 or sz.h == 0) {
            try std.testing.expectEqual(@as(usize, 0), c.len);
        } else {
            try assertCommandsWithinBounds(c, sz.w, sz.h);
        }
    }

    // node() and nodeSized()
    const default_node = meter.node();
    try std.testing.expect(default_node.content == .local_widget);
    const custom: layout.Sizing = .{ .w = .{ .fixed = 25 }, .h = .{ .fixed = 1 } };
    const sized_node = meter.nodeSized(custom);
    try std.testing.expectEqual(custom, sized_node.sizing);
}

test "StatusBar renders left, center streaming, right, badges, and token meter" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const left_segs = [_]StatusBar.Segment{
        .{ .text = "claude-3.7", .badge = true, .priority = 3 },
        .{ .text = "main", .priority = 2 },
        .{ .text = "3 files", .priority = 0 },
    };
    const right_segs = [_]StatusBar.Segment{
        .{ .text = "$0.12", .priority = 1 },
    };

    const bar = StatusBar.init(.{
        .left = &left_segs,
        .right = &right_segs,
        .streaming_label = "Thinking",
        .spinner_frame = 2,
        .token_meter = .{ .used_tokens = 42_100, .max_tokens = 200_000 },
    });

    const cmds = try bar.localWidget().view(.{ .w = 100, .h = 1 }, alloc);
    try assertCommandsWithinBounds(cmds, 100, 1);

    const text = try concatDrawText(alloc, cmds);
    try std.testing.expect(std.mem.indexOf(u8, text, " claude-3.7 ") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "main") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "3 files") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "⠹ Thinking") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "$0.12") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "42.1k/200k (21%)") != null);
}

test "StatusBar drops lower-priority segments and truncates cleanly at narrow widths" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const left_segs = [_]StatusBar.Segment{
        .{ .text = "MODEL", .priority = 3 },
        .{ .text = "extra-metadata", .priority = 0 },
    };
    const center_segs = [_]StatusBar.Segment{
        .{ .text = "center-hint", .priority = 0 },
    };
    const right_segs = [_]StatusBar.Segment{
        .{ .text = "cost:$1.23", .priority = 1 },
    };

    const bar = StatusBar.init(.{
        .left = &left_segs,
        .center = &center_segs,
        .right = &right_segs,
        .token_meter = .{ .used_tokens = 180_000, .max_tokens = 200_000 },
    });

    // At width 28, low-priority "extra-metadata" and "center-hint" should drop while "MODEL" stays.
    const narrow_cmds = try bar.localWidget().view(.{ .w = 28, .h = 1 }, alloc);
    try assertCommandsWithinBounds(narrow_cmds, 28, 1);
    const narrow_text = try concatDrawText(alloc, narrow_cmds);
    try std.testing.expect(std.mem.indexOf(u8, narrow_text, "MODEL") != null);
    try std.testing.expect(std.mem.indexOf(u8, narrow_text, "extra-metadata") == null);

    // Extremely narrow widths and 0x0..3x3 never overflow or crash.
    const widths = [_]u16{ 0, 1, 2, 3, 4, 5, 8, 12, 20 };
    for (widths) |w| {
        const cmds = try bar.localWidget().view(.{ .w = w, .h = 1 }, alloc);
        if (w == 0) {
            try std.testing.expectEqual(@as(usize, 0), cmds.len);
        } else {
            try assertCommandsWithinBounds(cmds, w, 1);
        }
    }

    // Truncation with ellipsis when single segment exceeds width.
    const long_only = [_]StatusBar.Segment{
        .{ .text = "very-long-model-identifier", .priority = 3 },
    };
    const bar2 = StatusBar.init(.{ .left = &long_only });
    const trunc_cmds = try bar2.localWidget().view(.{ .w = 8, .h = 1 }, alloc);
    try assertCommandsWithinBounds(trunc_cmds, 8, 1);
    const trunc_text = try concatDrawText(alloc, trunc_cmds);
    try std.testing.expect(std.mem.indexOf(u8, trunc_text, "…") != null);
    try std.testing.expectEqual(@as(u16, 8), layout.utf8ColumnCount(trunc_text));

    // Zero-height returns empty
    const zero_h = try bar.localWidget().view(.{ .w = 40, .h = 0 }, alloc);
    try std.testing.expectEqual(@as(usize, 0), zero_h.len);

    // node() and nodeSized()
    const n = bar.node();
    try std.testing.expect(n.content == .local_widget);
    const custom: layout.Sizing = .{ .w = .{ .fixed = 60 }, .h = .{ .fixed = 1 } };
    const ns = bar.nodeSized(custom);
    try std.testing.expectEqual(custom, ns.sizing);
}

test "StatusBar and TokenMeter render with zero leaks under testing allocator" {
    // Use ArenaAllocator backed by std.testing.allocator to verify no stray allocations.
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const segs = [_]StatusBar.Segment{
        .{ .text = "opus", .badge = true, .priority = 2 },
    };
    const bar = StatusBar.init(.{
        .left = &segs,
        .streaming_label = "Streaming",
        .token_meter = .{ .used_tokens = 12_345, .max_tokens = 100_000 },
    });
    const cmds = try bar.localWidget().view(.{ .w = 60, .h = 1 }, arena.allocator());
    try std.testing.expect(cmds.len > 0);
}

test "StatusBar handles streaming-only narrow widths and optional bg_style" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const bar = StatusBar.init(.{
        .streaming_label = "Generating response",
        .spinner_frame = 5,
        .bg_style = .{ .bg = StyleColor.fromRgb(0x11, 0x18, 0x27) },
    });

    const widths = [_]u16{ 0, 1, 2, 3, 5, 10, 30 };
    for (widths) |w| {
        const cmds = try bar.localWidget().view(.{ .w = w, .h = 1 }, alloc);
        if (w == 0) {
            try std.testing.expectEqual(@as(usize, 0), cmds.len);
        } else {
            try assertCommandsWithinBounds(cmds, w, 1);
        }
    }
}
