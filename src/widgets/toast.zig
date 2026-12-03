const std = @import("std");
const Allocator = std.mem.Allocator;
const layout = @import("../layout.zig");
const render_commands = @import("../render_commands.zig");
const anim = @import("../anim.zig");

const LayoutNode = layout.LayoutNode;
const LocalWidgetVTable = layout.LocalWidgetVTable;
const LayoutSize = layout.Size;
const Rect = layout.Rect;
const Sizing = layout.Sizing;
const DrawCommand = render_commands.DrawCommand;
const Style = render_commands.Style;

/// Semantic severity level for a toast notification.
pub const ToastLevel = enum {
    info,
    success,
    warning,
    danger,

    /// Semantic 24-bit RGB accent color for borders and icons.
    pub fn accentRgb(self: ToastLevel) u32 {
        return switch (self) {
            .info => 0x60A5FA,
            .success => 0x34D399,
            .warning => 0xFBBF24,
            .danger => 0xFB7185,
        };
    }

    /// Crisp single-column semantic icon glyph.
    pub fn icon(self: ToastLevel) []const u8 {
        return switch (self) {
            .info => "ℹ",
            .success => "✓",
            .warning => "⚠",
            .danger => "✕",
        };
    }
};

/// Fixed-size POD toast entry (zero heap allocations).
pub const Toast = struct {
    msg_buf: [96]u8 = @splat(0),
    msg_len: u8 = 0,
    level: ToastLevel = .info,
    elapsed_s: f32 = 0.0,
    duration_s: f32 = 3.0,
    active: bool = false,

    /// Return the stored message slice.
    pub fn message(self: *const Toast) []const u8 {
        const len = @min(@as(usize, self.msg_len), self.msg_buf.len);
        return self.msg_buf[0..len];
    }

    /// Populate a `Toast` from a message slice, truncating cleanly on a UTF-8 boundary.
    pub fn init(level: ToastLevel, msg: []const u8, duration_s: f32) Toast {
        var t: Toast = .{
            .level = level,
            .elapsed_s = 0.0,
            .duration_s = sanitizeDuration(duration_s),
            .active = true,
        };
        const copy_len = utf8TruncateBytes(msg, t.msg_buf.len);
        for (0..copy_len) |i| {
            const b = msg[i];
            t.msg_buf[i] = if (b == '\n' or b == '\r' or b == '\t') ' ' else b;
        }
        t.msg_len = @intCast(copy_len);
        return t;
    }

    fn sanitizeDuration(d: f32) f32 {
        if (!std.math.isFinite(d)) return 3.0;
        if (d < 0.0) return 0.0;
        return d;
    }
};

/// Fixed-capacity POD stack of animated floating toast notification cards.
///
/// Zero heap allocations in state; compose directly with `ui.overlay(base, model.toasts.node())`.
pub const ToastStack = struct {
    pub const MAX_TOASTS: usize = 6;
    pub const SLIDE_IN_S: f32 = 0.25;
    pub const SLIDE_OUT_S: f32 = 0.22;

    pub const Position = enum {
        top_right,
        bottom_right,
    };

    pub const Options = struct {
        position: Position = .top_right,
        max_width: u16 = 42,
        bg_rgb: ?u32 = 0x161B22,
        text_rgb: u32 = 0xF8FAFC,
    };

    items: [MAX_TOASTS]Toast = @splat(.{}),
    position: Position = .top_right,
    max_width: u16 = 42,
    bg_rgb: ?u32 = 0x161B22,
    text_rgb: u32 = 0xF8FAFC,

    pub fn init(opts: Options) ToastStack {
        return .{
            .position = opts.position,
            .max_width = opts.max_width,
            .bg_rgb = opts.bg_rgb,
            .text_rgb = opts.text_rgb,
        };
    }

    /// Push a new toast onto the stack. When full (`MAX_TOASTS`), evicts the oldest entry.
    pub fn push(self: *ToastStack, level: ToastLevel, msg: []const u8, duration_s: f32) void {
        const entry = Toast.init(level, msg, duration_s);
        // Compact first so active entries occupy [0..n)
        const n = self.compact();
        if (n < MAX_TOASTS) {
            self.items[n] = entry;
        } else {
            // Ring-style eviction of oldest toast (index 0)
            for (0..MAX_TOASTS - 1) |i| {
                self.items[i] = self.items[i + 1];
            }
            self.items[MAX_TOASTS - 1] = entry;
        }
    }

    /// Advance active toast timers by `dt` seconds and expire finished toasts.
    /// Safe against NaN, infinity, and negative `dt`.
    pub fn tick(self: *ToastStack, dt: f32) void {
        if (!std.math.isFinite(dt) or dt < 0.0) return;

        for (&self.items) |*t| {
            if (!t.active) continue;
            t.elapsed_s += dt;
            if (!std.math.isFinite(t.elapsed_s) or t.elapsed_s >= t.duration_s) {
                t.active = false;
            }
        }
        _ = self.compact();
    }

    /// Returns `true` if at least one toast is currently active.
    pub fn hasActive(self: *const ToastStack) bool {
        for (self.items) |t| {
            if (t.active) return true;
        }
        return false;
    }

    /// Number of currently active toasts.
    pub fn activeCount(self: *const ToastStack) usize {
        var count: usize = 0;
        for (self.items) |t| {
            if (t.active) count += 1;
        }
        return count;
    }

    /// Immediately dismiss all active toasts.
    pub fn dismissAll(self: *ToastStack) void {
        for (&self.items) |*t| {
            t.* = .{};
        }
    }

    /// Compute horizontal slide offset (in terminal columns) for a toast card of width `card_w`.
    /// Uses `anim.Easing.out_back` during the first `SLIDE_IN_S` (0.25s) and smoothly
    /// slides out to the right edge during the final `SLIDE_OUT_S` (0.22s).
    pub fn slideOffsetCols(toast: *const Toast, travel_cols: u16) i32 {
        if (travel_cols == 0) return 0;
        const travel: f32 = @floatFromInt(travel_cols);

        const elapsed = if (std.math.isFinite(toast.elapsed_s)) @max(0.0, toast.elapsed_s) else 0.0;
        const duration = if (std.math.isFinite(toast.duration_s)) @max(0.0, toast.duration_s) else 0.0;

        const remaining = @max(0.0, duration - elapsed);

        // Slide-out during the final SLIDE_OUT_S (0.22s)
        if (duration > 0.0 and remaining < SLIDE_OUT_S and elapsed >= @min(SLIDE_IN_S, duration * 0.5)) {
            const out_span = @min(SLIDE_OUT_S, duration);
            const t_out = if (out_span > 0.0) std.math.clamp(1.0 - (remaining / out_span), 0.0, 1.0) else 1.0;
            const eased_out = anim.Easing.in_cubic.apply(t_out);
            return @intFromFloat(@round(eased_out * travel));
        }

        // Slide-in during the first SLIDE_IN_S (0.25s) using out_back
        if (elapsed < SLIDE_IN_S) {
            const t_in = std.math.clamp(elapsed / SLIDE_IN_S, 0.0, 1.0);
            const eased_in = anim.Easing.out_back.apply(t_in);
            return @intFromFloat(@round((1.0 - eased_in) * travel));
        }

        return 0;
    }

    pub fn localWidget(self: *const ToastStack) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
        };
    }

    pub fn node(self: *const ToastStack) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn nodeSized(self: *const ToastStack, sizing: Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    fn compact(self: *ToastStack) usize {
        var write_idx: usize = 0;
        for (0..MAX_TOASTS) |read_idx| {
            if (self.items[read_idx].active) {
                if (write_idx != read_idx) {
                    self.items[write_idx] = self.items[read_idx];
                    self.items[read_idx] = .{};
                }
                write_idx += 1;
            }
        }
        for (write_idx..MAX_TOASTS) |i| {
            self.items[i] = .{};
        }
        return write_idx;
    }

    fn getPreferredWidth(ptr: *anyopaque) u16 {
        const self: *const ToastStack = @ptrCast(@alignCast(ptr));
        return self.max_width;
    }

    fn getPreferredHeight(ptr: *anyopaque, _: u16) u16 {
        const self: *const ToastStack = @ptrCast(@alignCast(ptr));
        const n = self.activeCount();
        if (n == 0) return 0;
        return @intCast(@min(n * 3, 65535));
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const self: *const ToastStack = @ptrCast(@alignCast(ptr));
        var raw_cmds: std.ArrayListUnmanaged(DrawCommand) = .empty;
        defer raw_cmds.deinit(allocator);

        if (size.w == 0 or size.h == 0 or !self.hasActive()) {
            return allocator.alloc(DrawCommand, 0);
        }

        // Collect active toast indices in chronological order (oldest -> newest)
        var active_indices: [MAX_TOASTS]usize = undefined;
        var active_n: usize = 0;
        for (0..MAX_TOASTS) |i| {
            if (self.items[i].active) {
                active_indices[active_n] = i;
                active_n += 1;
            }
        }
        if (active_n == 0) {
            return allocator.alloc(DrawCommand, 0);
        }

        const compact_mode = size.h < 3 or size.w < 6;
        const card_h: u16 = if (compact_mode) 1 else 3;
        const margin_x: u16 = if (size.w >= 12) 1 else 0;
        const margin_y: u16 = if (size.h >= card_h + 2) 1 else 0;
        const max_card_w: u16 = @min(self.max_width, size.w -| margin_x);
        if (max_card_w == 0) {
            return allocator.alloc(DrawCommand, 0);
        }

        const usable_h: u16 = size.h -| (margin_y * 2);
        const max_visible_cards: usize = @max(@as(usize, 1), @as(usize, usable_h / card_h));

        // Stack newest toast closest to the anchor edge so latest feedback is always visible
        var drawn: usize = 0;
        var rev_idx: usize = active_n;
        while (rev_idx > 0 and drawn < max_visible_cards) {
            rev_idx -= 1;
            const toast = &self.items[active_indices[rev_idx]];
            const msg = toast.message();
            const msg_cols: u16 = layout.utf8ColumnCount(msg);

            const card_w: u16 = if (compact_mode)
                @min(max_card_w, @max(@as(u16, 1), msg_cols +| 3))
            else
                @min(max_card_w, @max(@as(u16, 10), msg_cols +| 6)); // "│ " + icon + " " + msg + " │"

            const clamped_w: u16 = @min(card_w, size.w);
            if (clamped_w == 0) continue;

            const target_x: i32 = @intCast(size.w -| clamped_w -| margin_x);
            const travel: u16 = clamped_w +| margin_x;
            const slide_dx = slideOffsetCols(toast, travel);
            const raw_x: i32 = target_x + slide_dx;

            // Completely off-screen to the right
            if (raw_x >= @as(i32, size.w)) {
                drawn += 1;
                continue;
            }
            const card_x: u16 = if (raw_x < 0) 0 else @intCast(raw_x);

            const card_y: u16 = switch (self.position) {
                .top_right => margin_y +| @as(u16, @intCast(drawn)) *| card_h,
                .bottom_right => blk: {
                    const bottom_edge = size.h -| margin_y;
                    const stack_offset = @as(u16, @intCast(drawn + 1)) *| card_h;
                    if (stack_offset > bottom_edge) break :blk 0;
                    break :blk bottom_edge - stack_offset;
                },
            };

            if (card_y >= size.h) break;

            if (compact_mode) {
                try self.renderCompactToast(&raw_cmds, toast, card_x, card_y, clamped_w, allocator);
            } else {
                try self.renderCardToast(&raw_cmds, toast, card_x, card_y, clamped_w, allocator);
            }

            drawn += 1;
        }

        // Scissor-clip all emitted commands cleanly to the viewport bounds (handles right-edge slide clipping)
        return layout.clipCommands(raw_cmds.items, .{ .x = 0, .y = 0, .w = size.w, .h = size.h }, allocator);
    }

    fn renderCompactToast(
        self: *const ToastStack,
        commands: *std.ArrayListUnmanaged(DrawCommand),
        toast: *const Toast,
        x: u16,
        y: u16,
        w: u16,
        allocator: Allocator,
    ) !void {
        const accent = toast.level.accentRgb();
        const bg: ?render_commands.StyleColor = if (self.bg_rgb) |b| .{ .rgb = b } else null;
        const text = try std.fmt.allocPrint(allocator, "{s} {s}", .{ toast.level.icon(), toast.message() });
        const sliced = layout.sliceToCols(text, w);

        try commands.append(allocator, .{ .move_cursor = .{ .x = x, .y = y } });
        try commands.append(allocator, .{ .set_style = .{
            .fg = .{ .rgb = accent },
            .bg = bg,
            .bold = true,
        } });
        try commands.append(allocator, .{ .draw_text = .{ .text = sliced.slice } });
        try commands.append(allocator, .reset_attributes);
    }

    fn renderCardToast(
        self: *const ToastStack,
        commands: *std.ArrayListUnmanaged(DrawCommand),
        toast: *const Toast,
        x: u16,
        y: u16,
        w: u16,
        allocator: Allocator,
    ) !void {
        const accent = toast.level.accentRgb();
        const bg: ?render_commands.StyleColor = if (self.bg_rgb) |b| .{ .rgb = b } else null;
        const inner_w: usize = @as(usize, w) -| 2;

        const border_style: Style = .{
            .fg = .{ .rgb = accent },
            .bg = bg,
        };
        const icon_style: Style = .{
            .fg = .{ .rgb = accent },
            .bg = bg,
            .bold = true,
        };
        const text_style: Style = .{
            .fg = .{ .rgb = self.text_rgb },
            .bg = bg,
        };

        // Row 0: ╭──────────╮
        const top_line = try buildBorderLine(allocator, "╭", "─", "╮", inner_w);
        try commands.append(allocator, .{ .move_cursor = .{ .x = x, .y = y } });
        try commands.append(allocator, .{ .set_style = border_style });
        try commands.append(allocator, .{ .draw_text = .{ .text = top_line } });

        // Row 1: │ ℹ message  │
        const msg_max_cols: usize = inner_w -| 4; // " " + icon(1) + " " + msg + " "
        const sliced = layout.sliceToCols(toast.message(), msg_max_cols);
        const pad_right: usize = inner_w -| (3 + sliced.cols); // " " + icon + " " + msg + pad_right

        const pad_buf = try allocator.alloc(u8, pad_right);
        @memset(pad_buf, ' ');

        try commands.append(allocator, .{ .move_cursor = .{ .x = x, .y = y +| 1 } });
        try commands.append(allocator, .{ .set_style = border_style });
        try commands.append(allocator, .{ .draw_text = .{ .text = "│" } });
        try commands.append(allocator, .{ .set_style = icon_style });
        try commands.append(allocator, .{ .draw_text = .{ .text = " " } });
        try commands.append(allocator, .{ .draw_text = .{ .text = toast.level.icon() } });
        try commands.append(allocator, .{ .set_style = text_style });
        try commands.append(allocator, .{ .draw_text = .{ .text = " " } });
        if (sliced.slice.len > 0) {
            try commands.append(allocator, .{ .draw_text = .{ .text = sliced.slice } });
        }
        if (pad_buf.len > 0) {
            try commands.append(allocator, .{ .draw_text = .{ .text = pad_buf } });
        }
        try commands.append(allocator, .{ .set_style = border_style });
        try commands.append(allocator, .{ .draw_text = .{ .text = "│" } });

        // Row 2: ╰━━━━──────╯ (subtle remaining-time progress bar along bottom edge)
        const rem_ratio: f32 = if (toast.duration_s > 0.0 and std.math.isFinite(toast.elapsed_s))
            std.math.clamp(1.0 - (toast.elapsed_s / toast.duration_s), 0.0, 1.0)
        else
            0.0;
        const filled_cols: usize = @min(inner_w, @as(usize, @intFromFloat(@round(rem_ratio * @as(f32, @floatFromInt(inner_w))))));
        const empty_cols: usize = inner_w -| filled_cols;

        const bot_line = try buildProgressBottomLine(allocator, filled_cols, empty_cols);
        try commands.append(allocator, .{ .move_cursor = .{ .x = x, .y = y +| 2 } });
        try commands.append(allocator, .{ .set_style = border_style });
        try commands.append(allocator, .{ .draw_text = .{ .text = bot_line } });
        try commands.append(allocator, .reset_attributes);
    }
};

fn utf8TruncateBytes(str: []const u8, max_bytes: usize) usize {
    if (str.len <= max_bytes) return str.len;
    var i: usize = 0;
    while (i < str.len) {
        const cp_len = std.unicode.utf8ByteSequenceLength(str[i]) catch 1;
        if (i + cp_len > max_bytes or i + cp_len > str.len) break;
        i += cp_len;
    }
    return i;
}

fn buildBorderLine(allocator: Allocator, left: []const u8, mid: []const u8, right: []const u8, inner_w: usize) ![]u8 {
    const out = try allocator.alloc(u8, left.len + mid.len * inner_w + right.len);
    var pos: usize = 0;
    @memcpy(out[pos .. pos + left.len], left);
    pos += left.len;
    for (0..inner_w) |_| {
        @memcpy(out[pos .. pos + mid.len], mid);
        pos += mid.len;
    }
    @memcpy(out[pos .. pos + right.len], right);
    return out;
}

fn buildProgressBottomLine(allocator: Allocator, filled: usize, empty: usize) ![]u8 {
    const left = "╰";
    const fill_g = "━";
    const empty_g = "─";
    const right = "╯";
    const total = left.len + fill_g.len * filled + empty_g.len * empty + right.len;
    const out = try allocator.alloc(u8, total);
    var pos: usize = 0;
    @memcpy(out[pos .. pos + left.len], left);
    pos += left.len;
    for (0..filled) |_| {
        @memcpy(out[pos .. pos + fill_g.len], fill_g);
        pos += fill_g.len;
    }
    for (0..empty) |_| {
        @memcpy(out[pos .. pos + empty_g.len], empty_g);
        pos += empty_g.len;
    }
    @memcpy(out[pos .. pos + right.len], right);
    return out;
}

// ─────────────────────────────────────────────────────────────
// Tests
// ─────────────────────────────────────────────────────────────

test "ToastLevel semantic icons and accent RGBs" {
    try std.testing.expectEqualStrings("ℹ", ToastLevel.info.icon());
    try std.testing.expectEqualStrings("✓", ToastLevel.success.icon());
    try std.testing.expectEqualStrings("⚠", ToastLevel.warning.icon());
    try std.testing.expectEqualStrings("✕", ToastLevel.danger.icon());
    try std.testing.expect(ToastLevel.info.accentRgb() != ToastLevel.danger.accentRgb());
    try std.testing.expect(ToastLevel.success.accentRgb() != ToastLevel.warning.accentRgb());
}

test "ToastStack push, ring eviction, tick expiration, NaN safety, and dismissAll" {
    var stack: ToastStack = .{};
    try std.testing.expect(!stack.hasActive());
    try std.testing.expectEqual(@as(usize, 0), stack.activeCount());

    stack.push(.info, "Saved file", 2.0);
    stack.push(.success, "Build passed", 1.0);
    try std.testing.expect(stack.hasActive());
    try std.testing.expectEqual(@as(usize, 2), stack.activeCount());
    try std.testing.expectEqualStrings("Saved file", stack.items[0].message());
    try std.testing.expectEqualStrings("Build passed", stack.items[1].message());

    // NaN / negative / infinite dt are safe no-ops
    stack.tick(std.math.nan(f32));
    stack.tick(-0.5);
    stack.tick(std.math.inf(f32));
    try std.testing.expectEqual(@as(usize, 2), stack.activeCount());

    // Advance 1.1s: "Build passed" (1.0s) expires, "Saved file" (2.0s) remains
    stack.tick(1.1);
    try std.testing.expectEqual(@as(usize, 1), stack.activeCount());
    try std.testing.expectEqualStrings("Saved file", stack.items[0].message());

    // Ring eviction beyond MAX_TOASTS (6)
    var i: usize = 0;
    while (i < 8) : (i += 1) {
        var buf: [32]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "Toast #{d}", .{i}) catch unreachable;
        stack.push(.warning, msg, 3.0);
    }
    try std.testing.expectEqual(ToastStack.MAX_TOASTS, stack.activeCount());
    try std.testing.expectEqualStrings("Toast #2", stack.items[0].message());
    try std.testing.expectEqualStrings("Toast #7", stack.items[ToastStack.MAX_TOASTS - 1].message());

    stack.dismissAll();
    try std.testing.expect(!stack.hasActive());
    try std.testing.expectEqual(@as(usize, 0), stack.activeCount());
}

test "Toast truncates long UTF-8 messages cleanly within 96 bytes" {
    const emoji = "🔥"; // 4 bytes
    var long_msg: [120]u8 = undefined;
    for (0..30) |i| {
        @memcpy(long_msg[i * 4 .. (i + 1) * 4], emoji);
    }
    const t = Toast.init(.info, &long_msg, 3.0);
    try std.testing.expect(t.message().len <= 96);
    try std.testing.expectEqual(@as(usize, 0), t.message().len % 4);
    try std.testing.expect(std.unicode.utf8ValidateSlice(t.message()));
}

test "ToastStack slideOffsetCols animates slide-in with out_back and slide-out" {
    var t = Toast.init(.success, "Deployed!", 3.0);
    // At t=0: starts off-screen right (+travel)
    try std.testing.expectEqual(@as(i32, 30), ToastStack.slideOffsetCols(&t, 30));

    // Mid slide-in (~0.15s -> t=0.6): out_back overshoots past 0 (slightly negative)
    t.elapsed_s = 0.15;
    try std.testing.expect(ToastStack.slideOffsetCols(&t, 30) < 0);

    // Settled in middle of lifetime
    t.elapsed_s = 1.0;
    try std.testing.expectEqual(@as(i32, 0), ToastStack.slideOffsetCols(&t, 30));

    // Near end (final 0.22s): slides smoothly back toward +30
    t.elapsed_s = 2.95;
    try std.testing.expect(ToastStack.slideOffsetCols(&t, 30) > 10);
}

test "ToastStack renders top_right and bottom_right cards and survives 0x0..3x3 degenerate sizes" {
    var stack = ToastStack.init(.{ .position = .top_right });
    stack.push(.success, "Config saved", 3.0);
    stack.push(.danger, "Disk nearly full", 3.0);
    stack.tick(0.4); // Settled

    const positions = [_]ToastStack.Position{ .top_right, .bottom_right };
    const sizes = [_]LayoutSize{
        .{ .w = 0, .h = 0 },
        .{ .w = 0, .h = 5 },
        .{ .w = 5, .h = 0 },
        .{ .w = 1, .h = 1 },
        .{ .w = 2, .h = 2 },
        .{ .w = 3, .h = 3 },
        .{ .w = 80, .h = 24 },
    };

    for (positions) |pos| {
        stack.position = pos;
        for (sizes) |sz| {
            var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
            defer arena.deinit();
            const cmds = try stack.localWidget().view(sz, arena.allocator());
            if (sz.w == 0 or sz.h == 0) {
                try std.testing.expectEqual(@as(usize, 0), cmds.len);
            } else {
                try std.testing.expect(cmds.len > 0);
            }
            if (sz.w == 80 and sz.h == 24) {
                var saw_icon = false;
                var saw_msg = false;
                for (cmds) |cmd| {
                    if (cmd == .draw_text) {
                        if (std.mem.indexOf(u8, cmd.draw_text.text, "✕") != null) saw_icon = true;
                        if (std.mem.indexOf(u8, cmd.draw_text.text, "Disk nearly full") != null) saw_msg = true;
                    }
                }
                try std.testing.expect(saw_icon);
                try std.testing.expect(saw_msg);
            }
        }
    }
}

test "ToastStack node and nodeSized" {
    const stack: ToastStack = .{};
    const n = stack.node();
    try std.testing.expect(n.content == .local_widget);
    try std.testing.expect(n.sizing.w == .grow);
    try std.testing.expect(n.sizing.h == .grow);

    const custom: Sizing = .{ .w = .{ .fixed = 40 }, .h = .{ .fixed = 12 } };
    const ns = stack.nodeSized(custom);
    try std.testing.expectEqual(custom, ns.sizing);
}
