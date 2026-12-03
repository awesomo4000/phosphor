const std = @import("std");
const Allocator = std.mem.Allocator;
const layout = @import("../layout.zig");
const render_commands = @import("../render_commands.zig");

const LayoutNode = layout.LayoutNode;
const LocalWidgetVTable = layout.LocalWidgetVTable;
const LayoutSize = layout.Size;
const DrawCommand = render_commands.DrawCommand;
const Style = render_commands.Style;

/// Horizontal progress bar widget with ratio (0.0..1.0), optional label,
/// configurable filled/empty glyphs, and colors/styles.
pub const ProgressBar = struct {
    ratio: f32 = 0.0,
    label: ?[]const u8 = null,
    show_percent: bool = true,
    filled_char: []const u8 = "█",
    empty_char: []const u8 = "░",
    filled_style: Style = .{ .fg = .{ .ansi = .light_green } },
    empty_style: Style = .{ .dim = true },
    label_style: Style = .{},

    pub const Options = struct {
        ratio: f32 = 0.0,
        label: ?[]const u8 = null,
        show_percent: bool = true,
        filled_char: []const u8 = "█",
        empty_char: []const u8 = "░",
        filled_style: Style = .{ .fg = .{ .ansi = .light_green } },
        empty_style: Style = .{ .dim = true },
        label_style: Style = .{},
    };

    pub fn init(opts: Options) ProgressBar {
        return .{
            .ratio = std.math.clamp(opts.ratio, 0.0, 1.0),
            .label = opts.label,
            .show_percent = opts.show_percent,
            .filled_char = opts.filled_char,
            .empty_char = opts.empty_char,
            .filled_style = opts.filled_style,
            .empty_style = opts.empty_style,
            .label_style = opts.label_style,
        };
    }

    pub fn setRatio(self: *ProgressBar, ratio: f32) void {
        self.ratio = std.math.clamp(ratio, 0.0, 1.0);
    }

    pub fn clampedRatio(self: *const ProgressBar) f32 {
        return std.math.clamp(self.ratio, 0.0, 1.0);
    }

    pub fn localWidget(self: *const ProgressBar) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
        };
    }

    pub fn node(self: *const ProgressBar) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .fixed = 1 } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn nodeSized(self: *const ProgressBar, sizing: layout.Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn measureWidth(self: *const ProgressBar) u16 {
        var total: usize = 10; // minimum bar width
        if (self.label) |lbl| total += lbl.len + 1;
        if (self.show_percent) total += 5; // " 100%"
        return @intCast(@min(total, 65535));
    }

    fn getPreferredWidth(ptr: *anyopaque) u16 {
        const self: *const ProgressBar = @ptrCast(@alignCast(ptr));
        return self.measureWidth();
    }

    fn getPreferredHeight(_: *anyopaque, _: u16) u16 {
        return 1;
    }

    fn repeatGlyph(allocator: Allocator, glyph: []const u8, count: usize) ![]u8 {
        const buf = try allocator.alloc(u8, glyph.len * count);
        var idx: usize = 0;
        for (0..count) |_| {
            @memcpy(buf[idx .. idx + glyph.len], glyph);
            idx += glyph.len;
        }
        return buf;
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const self: *const ProgressBar = @ptrCast(@alignCast(ptr));
        var commands: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer commands.deinit(allocator);

        if (size.w == 0 or size.h == 0) {
            return commands.toOwnedSlice(allocator);
        }

        const r = self.clampedRatio();
        const percent: u8 = @intFromFloat(@round(r * 100.0));
        const pct_text: ?[]u8 = if (self.show_percent)
            try std.fmt.allocPrint(allocator, " {d: >3}%", .{percent})
        else
            null;

        var x: usize = 0;
        const max_w: usize = size.w;

        // Optional leading label
        if (self.label) |lbl| {
            if (lbl.len > 0 and x < max_w) {
                const shown = lbl[0..@min(lbl.len, max_w - x)];
                try commands.append(allocator, .{ .move_cursor = .{ .x = @intCast(x), .y = 0 } });
                const has_lbl_style = !self.label_style.isEmpty();
                if (has_lbl_style) try commands.append(allocator, .{ .set_style = self.label_style });
                try commands.append(allocator, .{ .draw_text = .{ .text = shown } });
                if (has_lbl_style) try commands.append(allocator, .reset_attributes);
                x += shown.len;
                if (x < max_w) {
                    x += 1; // space between label and bar
                }
            }
        }

        const pct_w: usize = if (pct_text) |pt| pt.len else 0;
        const bar_w: usize = if (max_w > x + pct_w) max_w - x - pct_w else 0;

        if (bar_w > 0) {
            const filled_f: f32 = @round(r * @as(f32, @floatFromInt(bar_w)));
            const filled_cols: usize = @min(@as(usize, @intFromFloat(filled_f)), bar_w);
            const empty_cols: usize = bar_w - filled_cols;

            if (filled_cols > 0) {
                try commands.append(allocator, .{ .move_cursor = .{ .x = @intCast(x), .y = 0 } });
                const has_f = !self.filled_style.isEmpty();
                if (has_f) try commands.append(allocator, .{ .set_style = self.filled_style });
                const filled_str = try repeatGlyph(allocator, self.filled_char, filled_cols);
                try commands.append(allocator, .{ .draw_text = .{ .text = filled_str } });
                if (has_f) try commands.append(allocator, .reset_attributes);
                x += filled_cols;
            }

            if (empty_cols > 0) {
                try commands.append(allocator, .{ .move_cursor = .{ .x = @intCast(x), .y = 0 } });
                const has_e = !self.empty_style.isEmpty();
                if (has_e) try commands.append(allocator, .{ .set_style = self.empty_style });
                const empty_str = try repeatGlyph(allocator, self.empty_char, empty_cols);
                try commands.append(allocator, .{ .draw_text = .{ .text = empty_str } });
                if (has_e) try commands.append(allocator, .reset_attributes);
                x += empty_cols;
            }
        }

        if (pct_text) |pt| {
            if (x < max_w) {
                const shown = pt[0..@min(pt.len, max_w - x)];
                try commands.append(allocator, .{ .move_cursor = .{ .x = @intCast(x), .y = 0 } });
                const has_lbl_style = !self.label_style.isEmpty();
                if (has_lbl_style) try commands.append(allocator, .{ .set_style = self.label_style });
                try commands.append(allocator, .{ .draw_text = .{ .text = shown } });
                if (has_lbl_style) try commands.append(allocator, .reset_attributes);
            }
        }

        return commands.toOwnedSlice(allocator);
    }
};

/// Tick-driven animated spinner widget (braille, dots, or ASCII line frames).
pub const Spinner = struct {
    frame: usize = 0,
    kind: Kind = .braille,
    label: ?[]const u8 = null,
    style: Style = .{ .fg = .{ .ansi = .light_cyan } },
    label_style: Style = .{},

    pub const Kind = enum {
        braille,
        dots,
        line,
        arc,
        pulse,
        bar,
        quadrant,
        circle,

        pub fn frames(self: Kind) []const []const u8 {
            return switch (self) {
                .braille => &.{ "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" },
                .dots => &.{ "⣾", "⣽", "⣻", "⢿", "⡿", "⣟", "⣯", "⣷" },
                .line => &.{ "|", "/", "-", "\\" },
                .arc => &.{ "◜", "◠", "◝", "◞", "◡", "◟" },
                .pulse => &.{ "·", "∘", "○", "◎", "●", "◎", "○", "∘" },
                .bar => &.{ "▏", "▎", "▍", "▌", "▋", "▊", "▉", "█", "▉", "▊", "▋", "▌", "▍", "▎" },
                .quadrant => &.{ "▖", "▘", "▝", "▗" },
                .circle => &.{ "◐", "◓", "◑", "◒" },
            };
        }
    };

    pub const Options = struct {
        kind: Kind = .braille,
        label: ?[]const u8 = null,
        style: Style = .{ .fg = .{ .ansi = .light_cyan } },
        label_style: Style = .{},
    };

    pub fn init(opts: Options) Spinner {
        return .{
            .frame = 0,
            .kind = opts.kind,
            .label = opts.label,
            .style = opts.style,
            .label_style = opts.label_style,
        };
    }

    /// Advance spinner by one frame (pure state transition for tick messages).
    pub fn tick(self: *Spinner) void {
        const f = self.kind.frames();
        self.frame = (self.frame + 1) % f.len;
    }

    pub fn currentFrame(self: *const Spinner) []const u8 {
        const f = self.kind.frames();
        return f[self.frame % f.len];
    }

    pub fn localWidget(self: *const Spinner) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
        };
    }

    pub fn node(self: *const Spinner) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .fit = .{} }, .h = .{ .fixed = 1 } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn nodeSized(self: *const Spinner, sizing: layout.Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn measureWidth(self: *const Spinner) u16 {
        const base: usize = 1; // 1 column for spinner glyph
        const extra: usize = if (self.label) |lbl| lbl.len + 1 else 0;
        return @intCast(@min(base + extra, 65535));
    }

    fn getPreferredWidth(ptr: *anyopaque) u16 {
        const self: *const Spinner = @ptrCast(@alignCast(ptr));
        return self.measureWidth();
    }

    fn getPreferredHeight(_: *anyopaque, _: u16) u16 {
        return 1;
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const self: *const Spinner = @ptrCast(@alignCast(ptr));
        var commands: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer commands.deinit(allocator);

        if (size.w == 0 or size.h == 0) {
            return commands.toOwnedSlice(allocator);
        }

        try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = 0 } });
        const has_style = !self.style.isEmpty();
        if (has_style) try commands.append(allocator, .{ .set_style = self.style });
        try commands.append(allocator, .{ .draw_text = .{ .text = self.currentFrame() } });
        if (has_style) try commands.append(allocator, .reset_attributes);

        if (self.label) |lbl| {
            if (lbl.len > 0 and size.w > 2) {
                const shown = lbl[0..@min(lbl.len, size.w - 2)];
                try commands.append(allocator, .{ .move_cursor = .{ .x = 2, .y = 0 } });
                const has_lbl = !self.label_style.isEmpty();
                if (has_lbl) try commands.append(allocator, .{ .set_style = self.label_style });
                try commands.append(allocator, .{ .draw_text = .{ .text = shown } });
                if (has_lbl) try commands.append(allocator, .reset_attributes);
            }
        }

        return commands.toOwnedSlice(allocator);
    }
};

// ─────────────────────────────────────────────────────────────
// Tests
// ─────────────────────────────────────────────────────────────

test "ProgressBar clamping, measurement, and rendering" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var bar = ProgressBar.init(.{
        .ratio = 1.5, // clamps to 1.0
        .label = "Build",
        .filled_char = "#",
        .empty_char = "-",
    });
    try std.testing.expectEqual(@as(f32, 1.0), bar.clampedRatio());

    bar.setRatio(0.5);
    try std.testing.expectEqual(@as(f32, 0.5), bar.clampedRatio());
    try std.testing.expect(bar.measureWidth() >= 15);

    const cmds = try bar.localWidget().view(.{ .w = 21, .h = 1 }, alloc);

    // Width 21: "Build" (5) + space (1) + bar (10) + "  50%" (5) = 21
    var saw_label = false;
    var saw_filled = false;
    var saw_empty = false;
    var saw_percent = false;

    for (cmds) |cmd| {
        if (cmd == .draw_text) {
            if (std.mem.eql(u8, cmd.draw_text.text, "Build")) saw_label = true;
            if (std.mem.eql(u8, cmd.draw_text.text, "#####")) saw_filled = true;
            if (std.mem.eql(u8, cmd.draw_text.text, "-----")) saw_empty = true;
            if (std.mem.eql(u8, cmd.draw_text.text, "  50%")) saw_percent = true;
        }
    }

    try std.testing.expect(saw_label);
    try std.testing.expect(saw_filled);
    try std.testing.expect(saw_empty);
    try std.testing.expect(saw_percent);
}

test "Spinner tick cycles frames and renders with label" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var spinner = Spinner.init(.{ .kind = .braille, .label = "Loading" });
    try std.testing.expectEqual(@as(u16, 9), spinner.measureWidth());
    try std.testing.expectEqualStrings("⠋", spinner.currentFrame());

    spinner.tick();
    try std.testing.expectEqualStrings("⠙", spinner.currentFrame());

    // Full cycle wraps back to frame 0
    for (0..9) |_| spinner.tick();
    try std.testing.expectEqualStrings("⠋", spinner.currentFrame());

    const cmds = try spinner.localWidget().view(.{ .w = 20, .h = 1 }, alloc);
    var saw_frame = false;
    var saw_label = false;
    for (cmds) |cmd| {
        if (cmd == .draw_text) {
            if (std.mem.eql(u8, cmd.draw_text.text, "⠋")) saw_frame = true;
            if (std.mem.eql(u8, cmd.draw_text.text, "Loading")) saw_label = true;
        }
    }
    try std.testing.expect(saw_frame);
    try std.testing.expect(saw_label);
}

test "ProgressBar.nodeSized and Spinner.nodeSized apply custom sizing" {
    const pb = ProgressBar.init(.{ .ratio = 0.5 });
    const pb_sizing: layout.Sizing = .{ .w = .{ .fixed = 20 }, .h = .{ .fixed = 1 } };
    const pb_node = pb.nodeSized(pb_sizing);
    try std.testing.expectEqual(pb_sizing, pb_node.sizing);
    try std.testing.expect(pb_node.content == .local_widget);

    const sp = Spinner.init(.{ .label = "Work" });
    const sp_sizing: layout.Sizing = .{ .w = .{ .fixed = 12 }, .h = .{ .fixed = 1 } };
    const sp_node = sp.nodeSized(sp_sizing);
    try std.testing.expectEqual(sp_sizing, sp_node.sizing);
    try std.testing.expect(sp_node.content == .local_widget);
}
