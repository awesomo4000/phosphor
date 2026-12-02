const std = @import("std");
const Allocator = std.mem.Allocator;
const layout = @import("../layout.zig");
const render_commands = @import("../render_commands.zig");
const effect_mod = @import("../effect.zig");
const Key = @import("thermite").terminal.Key;

const LayoutNode = layout.LayoutNode;
const LocalWidgetVTable = layout.LocalWidgetVTable;
const LayoutSize = layout.Size;
const Sizing = layout.Sizing;
const DrawCommand = render_commands.DrawCommand;
const Style = render_commands.Style;
const StyleColor = render_commands.StyleColor;
const Effect = effect_mod.Effect;

/// A styled segment of text inside a `Paragraph`.
pub const Span = struct {
    text: []const u8,
    style: Style = .{},
};

/// Horizontal text alignment within the paragraph viewport.
pub const Align = enum {
    left,
    center,
    right,
};

/// Rich, word-wrapping, scrollable text widget supporting plain text or
/// inline styled `Span`s with per-span style preservation across wrapped lines.
pub const Paragraph = struct {
    spans: []const Span = &.{},
    text: ?[]const u8 = null,
    alignment: Align = .left,
    wrap: bool = true,
    scroll_offset: usize = 0,
    /// Viewport height hint used for page_up / page_down / scroll clamping.
    page_size: usize = 10,
    /// Optional viewport width hint used for accurate wrapped scroll clamping in `handleKey`.
    viewport_width: u16 = 0,
    focused: bool = true,
    /// Base style applied to plain text and inherited by spans where fields are unset.
    style: Style = .{},

    pub const Options = struct {
        alignment: Align = .left,
        wrap: bool = true,
        scroll_offset: usize = 0,
        page_size: usize = 10,
        viewport_width: u16 = 0,
        focused: bool = true,
        style: Style = .{},
    };

    pub const Action = union(enum) {
        none,
        scrolled: usize,
    };

    /// Create a paragraph from a slice of styled `Span`s.
    pub fn init(spans: []const Span, opts: Options) Paragraph {
        return .{
            .spans = spans,
            .text = null,
            .alignment = opts.alignment,
            .wrap = opts.wrap,
            .scroll_offset = opts.scroll_offset,
            .page_size = @max(opts.page_size, 1),
            .viewport_width = opts.viewport_width,
            .focused = opts.focused,
            .style = opts.style,
        };
    }

    /// Create a paragraph from a plain UTF-8 string.
    pub fn fromText(text: []const u8, opts: Options) Paragraph {
        return .{
            .spans = &.{},
            .text = text,
            .alignment = opts.alignment,
            .wrap = opts.wrap,
            .scroll_offset = opts.scroll_offset,
            .page_size = @max(opts.page_size, 1),
            .viewport_width = opts.viewport_width,
            .focused = opts.focused,
            .style = opts.style,
        };
    }

    /// Update viewport height (call on init/resize so page scrolling matches the pane).
    pub fn setViewportHeight(self: *Paragraph, rows: usize) void {
        self.page_size = @max(rows, 1);
        const max_s = self.currentMaxScroll();
        if (self.scroll_offset > max_s) self.scroll_offset = max_s;
    }

    /// Update full viewport size so `handleKey` clamps against exact wrapped line count.
    pub fn setViewportSize(self: *Paragraph, size: LayoutSize) void {
        self.viewport_width = size.w;
        self.page_size = @max(@as(usize, size.h), 1);
        const max_s = self.maxScroll(size);
        if (self.scroll_offset > max_s) self.scroll_offset = max_s;
    }

    /// Maximum valid `scroll_offset` for the given viewport `size`.
    pub fn maxScroll(self: *const Paragraph, size: LayoutSize) usize {
        if (size.w == 0 or size.h == 0) return 0;
        const total: usize = self.measureHeight(size.w);
        return total -| @as(usize, size.h);
    }

    fn currentMaxScroll(self: *const Paragraph) usize {
        const w: u16 = if (self.viewport_width > 0) self.viewport_width else 65535;
        const total: usize = self.measureHeight(w);
        return total -| self.page_size;
    }

    /// Pure key handler for vertical paragraph scrolling.
    pub fn handleKey(self: *Paragraph, key: Key) Action {
        if (!self.focused) return .none;

        const max_s = self.currentMaxScroll();
        const prev = self.scroll_offset;

        switch (key) {
            .up => {
                self.scroll_offset -|= 1;
            },
            .down => {
                self.scroll_offset = @min(self.scroll_offset + 1, max_s);
            },
            .page_up => {
                self.scroll_offset -|= self.page_size;
            },
            .page_down => {
                self.scroll_offset = @min(self.scroll_offset + self.page_size, max_s);
            },
            .home => {
                self.scroll_offset = 0;
            },
            .end => {
                self.scroll_offset = max_s;
            },
            else => return .none,
        }

        if (self.scroll_offset != prev) {
            return .{ .scrolled = self.scroll_offset };
        }
        return .none;
    }

    /// TEA helper returning `Effect(Msg)` when scroll offset changes.
    pub fn handleKeyEffect(
        self: *Paragraph,
        comptime Msg: type,
        key: Key,
        on_scroll: ?*const fn (usize) Msg,
    ) Effect(Msg) {
        return switch (self.handleKey(key)) {
            .none => .none,
            .scrolled => |offset| if (on_scroll) |f| .{ .dispatch = f(offset) } else .none,
        };
    }

    pub fn localWidget(self: *const Paragraph) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
        };
    }

    /// LayoutNode with grow width and fit height (reflows automatically on Clay Pass 2).
    pub fn node(self: *const Paragraph) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .fit = .{} } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    /// LayoutNode with explicit sizing (e.g., `.grow` height for a scrollable viewport).
    pub fn nodeSized(self: *const Paragraph, sizing: Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    /// Preferred unwrapped width (longest line in UTF-8 columns).
    pub fn measureWidth(self: *const Paragraph) u16 {
        var single_buf: [1]Span = undefined;
        const active_spans = self.effectiveSpans(&single_buf);
        if (active_spans.len == 0) return 0;

        var max_cols: usize = 0;
        var cur_cols: usize = 0;
        for (active_spans) |sp| {
            var i: usize = 0;
            while (i < sp.text.len) {
                if (sp.text[i] == '\n') {
                    max_cols = @max(max_cols, cur_cols);
                    cur_cols = 0;
                    i += 1;
                    continue;
                }
                const cp_len = std.unicode.utf8ByteSequenceLength(sp.text[i]) catch 1;
                if (i + cp_len > sp.text.len) break;
                i += cp_len;
                cur_cols += 1;
            }
        }
        max_cols = @max(max_cols, cur_cols);
        return @intCast(@min(max_cols, 65535));
    }

    /// Exact wrapped line count at `available_width` (for Clay Pass 2 reflow).
    pub fn measureHeight(self: *const Paragraph, available_width: u16) u16 {
        if (available_width == 0) return 0;

        var single_buf: [1]Span = undefined;
        const active_spans = self.effectiveSpans(&single_buf);
        if (active_spans.len == 0) return 0;

        if (!self.wrap) {
            var line_count: usize = 1;
            for (active_spans) |sp| {
                for (sp.text) |b| {
                    if (b == '\n') line_count += 1;
                }
            }
            return @intCast(@min(line_count, 65535));
        }

        // Fast path for single span (including Paragraph.fromText): zero copy needed
        if (active_spans.len == 1) {
            return countWrappedLinesSlice(active_spans[0].text, available_width);
        }

        // Multi-span: concatenate into a stack buffer (with page_allocator fallback for very large text)
        var total_len: usize = 0;
        for (active_spans) |sp| total_len += sp.text.len;
        if (total_len == 0) return 1;

        var stack_buf: [4096]u8 = undefined;
        var heap_buf: ?[]u8 = null;
        defer if (heap_buf) |hb| std.heap.page_allocator.free(hb);

        const joined: []u8 = if (total_len <= stack_buf.len)
            stack_buf[0..total_len]
        else blk: {
            heap_buf = std.heap.page_allocator.alloc(u8, total_len) catch return 1;
            break :blk heap_buf.?;
        };

        var pos: usize = 0;
        for (active_spans) |sp| {
            @memcpy(joined[pos .. pos + sp.text.len], sp.text);
            pos += sp.text.len;
        }

        return countWrappedLinesSlice(joined, available_width);
    }

    fn getPreferredWidth(ptr: *anyopaque) u16 {
        const self: *const Paragraph = @ptrCast(@alignCast(ptr));
        return self.measureWidth();
    }

    fn getPreferredHeight(ptr: *anyopaque, width: u16) u16 {
        const self: *const Paragraph = @ptrCast(@alignCast(ptr));
        return self.measureHeight(width);
    }

    fn effectiveSpans(self: *const Paragraph, buf: *[1]Span) []const Span {
        if (self.spans.len > 0) return self.spans;
        if (self.text) |t| {
            buf[0] = .{ .text = t, .style = .{} };
            return buf[0..1];
        }
        return &.{};
    }

    const SpanRange = struct {
        start: usize,
        end: usize,
        style: Style,
    };

    fn mergeStyle(base: Style, over: Style) Style {
        return .{
            .fg = over.fg orelse base.fg,
            .bg = over.bg orelse base.bg,
            .bold = over.bold or base.bold,
            .dim = over.dim or base.dim,
            .italic = over.italic or base.italic,
            .underline = over.underline or base.underline,
            .reverse = over.reverse or base.reverse,
        };
    }

    fn utf8ColumnCount(str: []const u8) u16 {
        var cols: usize = 0;
        var i: usize = 0;
        while (i < str.len) {
            const cp_len = std.unicode.utf8ByteSequenceLength(str[i]) catch 1;
            if (i + cp_len > str.len) break;
            i += cp_len;
            cols += 1;
        }
        return @intCast(@min(cols, 65535));
    }

    fn utf8BytesForColumns(str: []const u8, max_cols: u16) usize {
        var cols: u16 = 0;
        var bytes: usize = 0;
        while (bytes < str.len and cols < max_cols) {
            const cp_len = std.unicode.utf8ByteSequenceLength(str[bytes]) catch 1;
            if (bytes + cp_len > str.len) break;
            bytes += cp_len;
            cols += 1;
        }
        return bytes;
    }

    /// Exact zero-allocation line count matching `layout.wrapText`.
    fn countWrappedLinesSlice(text: []const u8, max_cols: u16) u16 {
        if (max_cols == 0) return 0;
        if (text.len == 0) return 1;

        var count: usize = 0;
        var para_iter = std.mem.splitScalar(u8, text, '\n');
        while (para_iter.next()) |para| {
            if (para.len == 0) {
                count += 1;
                continue;
            }
            var rem = para;
            while (rem.len > 0) {
                const fit = utf8BytesForColumns(rem, max_cols);
                if (fit == 0) break;
                if (fit >= rem.len) {
                    count += 1;
                    break;
                }
                var cut = fit;
                if (rem[fit] != ' ') {
                    if (std.mem.lastIndexOfScalar(u8, rem[0..fit], ' ')) |sp| {
                        if (sp > 0) cut = sp;
                    }
                }
                count += 1;
                rem = rem[cut..];
                while (rem.len > 0 and rem[0] == ' ') {
                    rem = rem[1..];
                }
            }
        }
        return @intCast(@min(count, 65535));
    }

    fn splitUnwrappedLines(allocator: Allocator, text: []const u8, max_cols: u16) ![]const []const u8 {
        var lines: std.ArrayList([]const u8) = .empty;
        errdefer lines.deinit(allocator);
        if (max_cols == 0) return lines.toOwnedSlice(allocator);
        var iter = std.mem.splitScalar(u8, text, '\n');
        while (iter.next()) |raw| {
            const fit = utf8BytesForColumns(raw, max_cols);
            try lines.append(allocator, raw[0..fit]);
        }
        return lines.toOwnedSlice(allocator);
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const self: *const Paragraph = @ptrCast(@alignCast(ptr));
        var commands: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer commands.deinit(allocator);

        if (size.w == 0 or size.h == 0) {
            return commands.toOwnedSlice(allocator);
        }

        var single_buf: [1]Span = undefined;
        const active_spans = self.effectiveSpans(&single_buf);
        if (active_spans.len == 0) {
            return commands.toOwnedSlice(allocator);
        }

        // Build contiguous full_text and span byte ranges.
        // For single span we can borrow its slice directly; for multiple spans we allocate
        // full_text from `allocator` (frame arena) so DrawCommand slices remain valid.
        var ranges = try allocator.alloc(SpanRange, active_spans.len);
        defer allocator.free(ranges);

        var total_len: usize = 0;
        for (active_spans, 0..) |sp, i| {
            ranges[i] = .{
                .start = total_len,
                .end = total_len + sp.text.len,
                .style = mergeStyle(self.style, sp.style),
            };
            total_len += sp.text.len;
        }

        const full_text: []const u8 = if (active_spans.len == 1)
            active_spans[0].text
        else blk: {
            const buf = try allocator.alloc(u8, total_len);
            var pos: usize = 0;
            for (active_spans) |sp| {
                @memcpy(buf[pos .. pos + sp.text.len], sp.text);
                pos += sp.text.len;
            }
            break :blk buf;
        };

        const lines = if (self.wrap)
            try layout.wrapText(allocator, full_text, size.w)
        else
            try splitUnwrappedLines(allocator, full_text, size.w);
        defer allocator.free(lines);

        if (lines.len == 0) {
            return commands.toOwnedSlice(allocator);
        }

        const visible_rows: usize = size.h;
        const max_start = lines.len -| visible_rows;
        const start = @min(self.scroll_offset, max_start);
        const end = @min(start + visible_rows, lines.len);

        const base_addr: usize = @intFromPtr(full_text.ptr);

        for (start..end, 0..) |line_idx, row| {
            const line = lines[line_idx];
            if (line.len == 0) continue;

            const line_cols = utf8ColumnCount(line);
            const x_offset: u16 = switch (self.alignment) {
                .left => 0,
                .center => (size.w -| line_cols) / 2,
                .right => size.w -| line_cols,
            };

            try commands.append(allocator, .{ .move_cursor = .{
                .x = x_offset,
                .y = @intCast(row),
            } });

            const line_start: usize = @intFromPtr(line.ptr) - base_addr;
            const line_end: usize = line_start + line.len;

            for (ranges) |r| {
                if (r.end <= line_start) continue;
                if (r.start >= line_end) break;

                const seg_start = @max(line_start, r.start);
                const seg_end = @min(line_end, r.end);
                if (seg_start >= seg_end) continue;

                const seg = full_text[seg_start..seg_end];
                const has_style = !r.style.isEmpty();
                if (has_style) {
                    try commands.append(allocator, .{ .set_style = r.style });
                }
                try commands.append(allocator, .{ .draw_text = .{ .text = seg } });
                if (has_style) {
                    try commands.append(allocator, .reset_attributes);
                }
            }
        }

        return commands.toOwnedSlice(allocator);
    }
};

// ─────────────────────────────────────────────────────────────
// Tests
// ─────────────────────────────────────────────────────────────

test "Paragraph plain text word wrapping and exact preferred height" {
    const text = "Hello world from Phosphor TUI";
    const p = Paragraph.fromText(text, .{});

    // Compare measureHeight against layout.wrapText across widths
    const widths = [_]u16{ 1, 3, 5, 10, 12, 20, 80 };
    for (widths) |w| {
        const wrapped = try layout.wrapText(std.testing.allocator, text, w);
        defer std.testing.allocator.free(wrapped);
        try std.testing.expectEqual(@as(u16, @intCast(wrapped.len)), p.measureHeight(w));
        try std.testing.expectEqual(@as(u16, @intCast(wrapped.len)), p.localWidget().getPreferredHeight(w));
    }

    try std.testing.expectEqual(@as(u16, @intCast(text.len)), p.measureWidth());
    try std.testing.expectEqual(@as(u16, 0), p.measureHeight(0));
}

test "Paragraph styled spans preserve styles across wrapped lines" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const accent: Style = .{ .fg = .{ .ansi = .light_cyan }, .bold = true };
    const muted: Style = .{ .dim = true };
    const spans = [_]Span{
        .{ .text = "Alpha ", .style = accent },
        .{ .text = "Beta Gamma", .style = muted },
    };

    const p = Paragraph.init(&spans, .{});
    // Width 10 wraps "Alpha Beta Gamma" into:
    // Line 0: "Alpha Beta" ("Alpha " accent + "Beta" muted)
    // Line 1: "Gamma" ("Gamma" muted)
    try std.testing.expectEqual(@as(u16, 2), p.measureHeight(10));

    const cmds = try p.localWidget().view(.{ .w = 10, .h = 4 }, alloc);

    var saw_alpha_accent = false;
    var saw_beta_muted = false;
    var saw_gamma_muted = false;
    var current_style: Style = .{};

    for (cmds) |cmd| {
        switch (cmd) {
            .set_style => |s| current_style = s,
            .reset_attributes => current_style = .{},
            .draw_text => |t| {
                if (std.mem.eql(u8, t.text, "Alpha ") and current_style.bold and current_style.fg != null) {
                    saw_alpha_accent = true;
                }
                if (std.mem.eql(u8, t.text, "Beta") and current_style.dim) {
                    saw_beta_muted = true;
                }
                if (std.mem.eql(u8, t.text, "Gamma") and current_style.dim) {
                    saw_gamma_muted = true;
                }
            },
            else => {},
        }
    }

    try std.testing.expect(saw_alpha_accent);
    try std.testing.expect(saw_beta_muted);
    try std.testing.expect(saw_gamma_muted);
}

test "Paragraph horizontal alignment left, center, right" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const p_left = Paragraph.fromText("Hi", .{ .alignment = .left });
    const p_center = Paragraph.fromText("Hi", .{ .alignment = .center });
    const p_right = Paragraph.fromText("Hi", .{ .alignment = .right });

    const c_left = try p_left.localWidget().view(.{ .w = 10, .h = 1 }, alloc);
    const c_center = try p_center.localWidget().view(.{ .w = 10, .h = 1 }, alloc);
    const c_right = try p_right.localWidget().view(.{ .w = 10, .h = 1 }, alloc);

    try std.testing.expectEqual(@as(u16, 0), c_left[0].move_cursor.x);
    try std.testing.expectEqual(@as(u16, 4), c_center[0].move_cursor.x);
    try std.testing.expectEqual(@as(u16, 8), c_right[0].move_cursor.x);
}

test "Paragraph scrolling, maxScroll, and handleKey navigation" {
    const text = "L0\nL1\nL2\nL3\nL4\nL5\nL6\nL7";
    var p = Paragraph.fromText(text, .{ .page_size = 3 });
    p.setViewportSize(.{ .w = 20, .h = 3 });

    try std.testing.expectEqual(@as(usize, 5), p.maxScroll(.{ .w = 20, .h = 3 }));
    try std.testing.expectEqual(@as(usize, 0), p.maxScroll(.{ .w = 20, .h = 10 }));

    try std.testing.expectEqual(Paragraph.Action{ .scrolled = 1 }, p.handleKey(.down));
    try std.testing.expectEqual(Paragraph.Action{ .scrolled = 4 }, p.handleKey(.page_down));
    try std.testing.expectEqual(Paragraph.Action{ .scrolled = 5 }, p.handleKey(.end));
    try std.testing.expectEqual(Paragraph.Action.none, p.handleKey(.down)); // clamped at maxScroll
    try std.testing.expectEqual(Paragraph.Action{ .scrolled = 2 }, p.handleKey(.page_up));
    try std.testing.expectEqual(Paragraph.Action{ .scrolled = 1 }, p.handleKey(.up));
    try std.testing.expectEqual(Paragraph.Action{ .scrolled = 0 }, p.handleKey(.home));
    try std.testing.expectEqual(Paragraph.Action.none, p.handleKey(.up)); // clamped at 0

    // Render scrolled window and verify visible lines
    _ = p.handleKey(.end); // scroll_offset = 5 -> shows L5, L6, L7
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const cmds = try p.localWidget().view(.{ .w = 20, .h = 3 }, arena.allocator());

    var saw_l5 = false;
    var saw_l7 = false;
    var saw_l0 = false;
    for (cmds) |cmd| {
        if (cmd == .draw_text) {
            if (std.mem.eql(u8, cmd.draw_text.text, "L5")) saw_l5 = true;
            if (std.mem.eql(u8, cmd.draw_text.text, "L7")) saw_l7 = true;
            if (std.mem.eql(u8, cmd.draw_text.text, "L0")) saw_l0 = true;
        }
    }
    try std.testing.expect(saw_l5);
    try std.testing.expect(saw_l7);
    try std.testing.expect(!saw_l0);
}

test "Paragraph degenerate sizes 0x0, 1x1, 3x3 and empty content without leaks" {
    const sizes = [_]LayoutSize{
        .{ .w = 0, .h = 0 },
        .{ .w = 1, .h = 0 },
        .{ .w = 0, .h = 1 },
        .{ .w = 1, .h = 1 },
        .{ .w = 3, .h = 3 },
    };

    const spans = [_]Span{
        .{ .text = "Longword ", .style = .{ .bold = true } },
        .{ .text = "with UTF-8 → arrows", .style = .{ .dim = true } },
    };
    const p_spans = Paragraph.init(&spans, .{ .alignment = .center });
    const p_empty = Paragraph.init(&.{}, .{});
    const p_blank = Paragraph.fromText("", .{});

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    for (sizes) |sz| {
        const c1 = try p_spans.localWidget().view(sz, arena.allocator());
        const c2 = try p_empty.localWidget().view(sz, arena.allocator());
        const c3 = try p_blank.localWidget().view(sz, arena.allocator());
        if (sz.w == 0 or sz.h == 0) {
            try std.testing.expectEqual(@as(usize, 0), c1.len);
        }
        try std.testing.expectEqual(@as(usize, 0), c2.len);
        try std.testing.expectEqual(@as(usize, 0), c3.len);
    }

    // Verify direct std.testing.allocator on single-span render (zero leaks!)
    const p_plain = Paragraph.fromText("Hello\nWorld", .{});
    const cmds = try p_plain.localWidget().view(.{ .w = 10, .h = 2 }, std.testing.allocator);
    defer std.testing.allocator.free(cmds);
    try std.testing.expect(cmds.len > 0);
}

test "Paragraph Clay Pass 2 reflow height inside vbox layout" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    // Wraps to 3 lines at width 10 ("one two", "three four", "five")
    const para = Paragraph.fromText("one two three four five", .{});
    const footer = LayoutNode.text("FOOTER");
    const children = [_]LayoutNode{ para.node(), footer };
    const root = LayoutNode.vbox(&children);

    const res = try layout.renderTreeWithPositions(&root, .{ .x = 0, .y = 0, .w = 10, .h = 10 }, arena.allocator());
    try std.testing.expectEqual(@as(usize, 1), res.widget_positions.len);
    try std.testing.expectEqual(@as(u16, 3), res.widget_positions[0].bounds.h);

    // Footer must be positioned right after the 3 wrapped lines (y = 3)
    var footer_y: ?u16 = null;
    var last_y: u16 = 0;
    for (res.commands) |cmd| {
        switch (cmd) {
            .move_cursor => |pos| last_y = pos.y,
            .draw_text => |t| {
                if (std.mem.eql(u8, t.text, "FOOTER")) footer_y = last_y;
            },
            else => {},
        }
    }
    try std.testing.expectEqual(@as(?u16, 3), footer_y);
}

