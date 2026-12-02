const std = @import("std");
const Allocator = std.mem.Allocator;
const layout = @import("../layout.zig");
const render_commands = @import("../render_commands.zig");

const LayoutNode = layout.LayoutNode;
const LocalWidgetVTable = layout.LocalWidgetVTable;
const LayoutSize = layout.Size;
const Sizing = layout.Sizing;
const DrawCommand = render_commands.DrawCommand;
const Style = render_commands.Style;
const StyleColor = render_commands.StyleColor;

/// Minimalist vertical or horizontal scrollbar widget driven by
/// `(total, visible, offset)` metrics.
pub const Scrollbar = struct {
    orientation: Orientation = .vertical,
    total: usize = 0,
    visible: usize = 0,
    offset: usize = 0,
    /// When true, emits nothing if `total <= visible`. When false, draws full track.
    hide_when_fits: bool = false,
    /// Optional custom track glyph (defaults to "│" for vertical, "─" for horizontal).
    track_char: ?[]const u8 = null,
    /// Optional custom thumb glyph (defaults to "┃" for vertical, "━" for horizontal).
    thumb_char: ?[]const u8 = null,
    track_style: Style = .{ .dim = true },
    thumb_style: Style = .{},

    pub const Orientation = enum {
        vertical,
        horizontal,
    };

    pub const Options = struct {
        orientation: Orientation = .vertical,
        total: usize = 0,
        visible: usize = 0,
        offset: usize = 0,
        hide_when_fits: bool = false,
        track_char: ?[]const u8 = null,
        thumb_char: ?[]const u8 = null,
        track_style: Style = .{ .dim = true },
        thumb_style: Style = .{},
    };

    pub const ThumbMetrics = struct {
        /// Start cell along the track `[0..track_len)`.
        start: usize,
        /// Length of the thumb in cells `[0..track_len]`.
        len: usize,
        /// True when content exceeds visible area (`total > visible`) and `track_len > 0`.
        scrollable: bool,
    };

    pub fn init(opts: Options) Scrollbar {
        return .{
            .orientation = opts.orientation,
            .total = opts.total,
            .visible = opts.visible,
            .offset = opts.offset,
            .hide_when_fits = opts.hide_when_fits,
            .track_char = opts.track_char,
            .thumb_char = opts.thumb_char,
            .track_style = opts.track_style,
            .thumb_style = opts.thumb_style,
        };
    }

    pub fn maxOffset(self: *const Scrollbar) usize {
        return self.total -| self.visible;
    }

    pub fn clampedOffset(self: *const Scrollbar) usize {
        return @min(self.offset, self.maxOffset());
    }

    pub fn setMetrics(self: *Scrollbar, total: usize, visible: usize, offset: usize) void {
        self.total = total;
        self.visible = visible;
        self.offset = @min(offset, total -| visible);
    }

    pub fn effectiveTrackChar(self: *const Scrollbar) []const u8 {
        if (self.track_char) |ch| return ch;
        return switch (self.orientation) {
            .vertical => "│",
            .horizontal => "─",
        };
    }

    pub fn effectiveThumbChar(self: *const Scrollbar) []const u8 {
        if (self.thumb_char) |ch| return ch;
        return switch (self.orientation) {
            .vertical => "┃",
            .horizontal => "━",
        };
    }

    /// Compute thumb start and length along a track of `track_len` cells.
    pub fn computeThumb(self: *const Scrollbar, track_len: usize) ThumbMetrics {
        if (track_len == 0 or self.total == 0) {
            return .{ .start = 0, .len = 0, .scrollable = false };
        }
        if (self.visible >= self.total) {
            return .{ .start = 0, .len = track_len, .scrollable = false };
        }

        const max_off = self.total - self.visible;
        const clamped_off = @min(self.offset, max_off);

        const raw_len: usize = if (self.visible == 0)
            1
        else
            @intCast((@as(u128, self.visible) * track_len + self.total / 2) / self.total);

        const max_thumb: usize = if (track_len >= 2) track_len - 1 else 1;
        const thumb_len: usize = std.math.clamp(raw_len, 1, max_thumb);
        const travel: usize = track_len - thumb_len;

        const start: usize = if (travel == 0)
            0
        else
            @min(
                @as(usize, @intCast((@as(u128, clamped_off) * travel + max_off / 2) / max_off)),
                travel,
            );

        return .{
            .start = start,
            .len = thumb_len,
            .scrollable = true,
        };
    }

    pub fn localWidget(self: *const Scrollbar) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
        };
    }

    pub fn node(self: *const Scrollbar) LayoutNode {
        const sizing: Sizing = switch (self.orientation) {
            .vertical => .{ .w = .{ .fixed = 1 }, .h = .{ .grow = .{} } },
            .horizontal => .{ .w = .{ .grow = .{} }, .h = .{ .fixed = 1 } },
        };
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn nodeSized(self: *const Scrollbar, sizing: Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    fn getPreferredWidth(ptr: *anyopaque) u16 {
        const self: *const Scrollbar = @ptrCast(@alignCast(ptr));
        return switch (self.orientation) {
            .vertical => 1,
            .horizontal => 10,
        };
    }

    fn getPreferredHeight(ptr: *anyopaque, _: u16) u16 {
        const self: *const Scrollbar = @ptrCast(@alignCast(ptr));
        return switch (self.orientation) {
            .vertical => 1,
            .horizontal => 1,
        };
    }

    fn applyStyle(
        commands: *std.ArrayListUnmanaged(DrawCommand),
        allocator: Allocator,
        style: Style,
        active: *?Style,
    ) !void {
        if (active.*) |cur| {
            if (std.meta.eql(cur, style)) return;
        }
        if (style.isEmpty()) {
            if (active.* != null) {
                try commands.append(allocator, .reset_attributes);
                active.* = null;
            }
        } else {
            try commands.append(allocator, .{ .set_style = style });
            active.* = style;
        }
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const self: *const Scrollbar = @ptrCast(@alignCast(ptr));
        var commands: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer commands.deinit(allocator);

        if (size.w == 0 or size.h == 0 or self.total == 0) {
            return commands.toOwnedSlice(allocator);
        }

        const track_len: usize = switch (self.orientation) {
            .vertical => size.h,
            .horizontal => size.w,
        };

        const metrics = self.computeThumb(track_len);
        if (!metrics.scrollable and self.hide_when_fits) {
            return commands.toOwnedSlice(allocator);
        }

        const track_ch = self.effectiveTrackChar();
        const thumb_ch = self.effectiveThumbChar();
        var active_style: ?Style = null;

        switch (self.orientation) {
            .vertical => {
                var y: u16 = 0;
                while (y < size.h) : (y += 1) {
                    const is_thumb = metrics.scrollable and y >= metrics.start and y < metrics.start + metrics.len;
                    const st = if (is_thumb) self.thumb_style else self.track_style;
                    const ch = if (is_thumb) thumb_ch else track_ch;
                    try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = y } });
                    try applyStyle(&commands, allocator, st, &active_style);
                    try commands.append(allocator, .{ .draw_text = .{ .text = ch } });
                }
            },
            .horizontal => {
                try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = 0 } });
                var x: u16 = 0;
                while (x < size.w) : (x += 1) {
                    const is_thumb = metrics.scrollable and x >= metrics.start and x < metrics.start + metrics.len;
                    const st = if (is_thumb) self.thumb_style else self.track_style;
                    const ch = if (is_thumb) thumb_ch else track_ch;
                    try applyStyle(&commands, allocator, st, &active_style);
                    try commands.append(allocator, .{ .draw_text = .{ .text = ch } });
                }
            },
        }

        if (active_style != null) {
            try commands.append(allocator, .reset_attributes);
        }

        return commands.toOwnedSlice(allocator);
    }
};

// ─────────────────────────────────────────────────────────────
// Tests
// ─────────────────────────────────────────────────────────────

test "Scrollbar thumb math across boundaries and offsets" {
    // 100 total, 25 visible, track_len = 20 -> thumb_len = 5, travel = 15
    var sb = Scrollbar.init(.{ .total = 100, .visible = 25, .offset = 0 });
    const top = sb.computeThumb(20);
    try std.testing.expect(top.scrollable);
    try std.testing.expectEqual(@as(usize, 0), top.start);
    try std.testing.expectEqual(@as(usize, 5), top.len);

    // Midpoint offset (37/75 ~ 0.5)
    sb.offset = 37;
    const mid = sb.computeThumb(20);
    try std.testing.expect(mid.start > 0 and mid.start < 15);
    try std.testing.expectEqual(@as(usize, 5), mid.len);

    // Bottom offset -> thumb pinned to end of track
    sb.offset = 75;
    const bot = sb.computeThumb(20);
    try std.testing.expectEqual(@as(usize, 15), bot.start);
    try std.testing.expectEqual(@as(usize, 5), bot.len);

    // Over-scrolled offset clamps to maxOffset
    sb.offset = 9999;
    const clamped = sb.computeThumb(20);
    try std.testing.expectEqual(@as(usize, 15), clamped.start);
    try std.testing.expectEqual(@as(usize, 5), clamped.len);

    // Almost-fits content still leaves at least 1 cell of travel when track_len >= 2
    sb = Scrollbar.init(.{ .total = 100, .visible = 99, .offset = 1 });
    const tight = sb.computeThumb(10);
    try std.testing.expect(tight.scrollable);
    try std.testing.expectEqual(@as(usize, 9), tight.len);
    try std.testing.expectEqual(@as(usize, 1), tight.start);
}

test "Scrollbar clamps cleanly when total <= visible or total == 0" {
    const empty = Scrollbar.init(.{ .total = 0, .visible = 10, .offset = 5 });
    const m0 = empty.computeThumb(10);
    try std.testing.expect(!m0.scrollable);
    try std.testing.expectEqual(@as(usize, 0), m0.len);

    const fits = Scrollbar.init(.{ .total = 10, .visible = 20, .offset = 5 });
    const m1 = fits.computeThumb(10);
    try std.testing.expect(!m1.scrollable);
    try std.testing.expectEqual(@as(usize, 10), m1.len);

    const exact = Scrollbar.init(.{ .total = 10, .visible = 10, .offset = 0 });
    const m2 = exact.computeThumb(10);
    try std.testing.expect(!m2.scrollable);

    // Degenerate 1-cell track
    const tiny = Scrollbar.init(.{ .total = 100, .visible = 10, .offset = 50 });
    const m3 = tiny.computeThumb(1);
    try std.testing.expect(m3.scrollable);
    try std.testing.expectEqual(@as(usize, 0), m3.start);
    try std.testing.expectEqual(@as(usize, 1), m3.len);
}

test "Scrollbar renders vertical and horizontal without leaks under testing allocator" {
    const alloc = std.testing.allocator;

    const vsb = Scrollbar.init(.{
        .orientation = .vertical,
        .total = 40,
        .visible = 10,
        .offset = 0,
        .track_style = .{ .fg = StyleColor.fromRgb(80, 80, 80) },
        .thumb_style = .{ .fg = StyleColor.fromRgb(200, 200, 200) },
    });
    const vcmds = try vsb.localWidget().view(.{ .w = 1, .h = 8 }, alloc);
    defer alloc.free(vcmds);

    var thumb_count: usize = 0;
    var track_count: usize = 0;
    for (vcmds) |cmd| {
        if (cmd == .draw_text) {
            if (std.mem.eql(u8, cmd.draw_text.text, "┃")) thumb_count += 1;
            if (std.mem.eql(u8, cmd.draw_text.text, "│")) track_count += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 2), thumb_count);
    try std.testing.expectEqual(@as(usize, 6), track_count);

    const hsb = Scrollbar.init(.{
        .orientation = .horizontal,
        .total = 40,
        .visible = 10,
        .offset = 30,
        .track_char = " ",
        .thumb_char = "█",
    });
    const hcmds = try hsb.localWidget().view(.{ .w = 8, .h = 1 }, alloc);
    defer alloc.free(hcmds);

    var h_thumb: usize = 0;
    var h_track: usize = 0;
    for (hcmds) |cmd| {
        if (cmd == .draw_text) {
            if (std.mem.eql(u8, cmd.draw_text.text, "█")) h_thumb += 1;
            if (std.mem.eql(u8, cmd.draw_text.text, " ")) h_track += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 2), h_thumb);
    try std.testing.expectEqual(@as(usize, 6), h_track);
}

test "Scrollbar handles degenerate sizes and hide_when_fits cleanly" {
    const alloc = std.testing.allocator;

    const sizes = [_]LayoutSize{
        .{ .w = 0, .h = 0 },
        .{ .w = 0, .h = 5 },
        .{ .w = 5, .h = 0 },
        .{ .w = 1, .h = 1 },
        .{ .w = 2, .h = 2 },
        .{ .w = 3, .h = 3 },
    };

    const vsb = Scrollbar.init(.{ .orientation = .vertical, .total = 50, .visible = 10, .offset = 20 });
    for (sizes) |sz| {
        const cmds = try vsb.localWidget().view(sz, alloc);
        defer alloc.free(cmds);
        if (sz.w == 0 or sz.h == 0) {
            try std.testing.expectEqual(@as(usize, 0), cmds.len);
        } else {
            try std.testing.expect(cmds.len > 0);
        }
    }

    const hidden = Scrollbar.init(.{ .total = 5, .visible = 10, .hide_when_fits = true });
    const hcmds = try hidden.localWidget().view(.{ .w = 1, .h = 10 }, alloc);
    defer alloc.free(hcmds);
    try std.testing.expectEqual(@as(usize, 0), hcmds.len);

    const zero_total = Scrollbar.init(.{ .total = 0, .visible = 10 });
    const zcmds = try zero_total.localWidget().view(.{ .w = 1, .h = 10 }, alloc);
    defer alloc.free(zcmds);
    try std.testing.expectEqual(@as(usize, 0), zcmds.len);
}
