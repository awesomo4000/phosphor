const std = @import("std");
const Allocator = std.mem.Allocator;
const layout = @import("../layout.zig");
const render_commands = @import("../render_commands.zig");
const markdown_mod = @import("markdown.zig");
const progress_mod = @import("progress.zig");
const scrollbar_mod = @import("scrollbar.zig");
const Key = @import("thermite").terminal.Key;

const LayoutNode = layout.LayoutNode;
const LocalWidgetVTable = layout.LocalWidgetVTable;
const LayoutSize = layout.Size;
const Rect = layout.Rect;
const Sizing = layout.Sizing;
const DrawCommand = render_commands.DrawCommand;
const Style = render_commands.Style;
const Color = render_commands.Color;
const Markdown = markdown_mod.Markdown;
const Spinner = progress_mod.Spinner;
const Scrollbar = scrollbar_mod.Scrollbar;

/// Single message entry in a `ChatView` timeline.
pub const ChatMessage = struct {
    /// Role of a message in a `ChatView` conversation timeline.
    pub const Role = enum {
        user,
        assistant,
        thinking,
        tool,
        system,
    };

    /// Execution status for `.tool` and `.thinking` collapsible blocks.
    pub const ToolStatus = enum {
        pending,
        running,
        ok,
        err,
    };

    role: @This().Role,
    text: []const u8,
    title: ?[]const u8 = null,
    collapsed: bool = false,
    tool_status: @This().ToolStatus = .ok,
    elapsed_s: ?f32 = null,
    spinner_frame: u8 = 0,

    /// Whether this message role renders as a collapsible block.
    pub fn isCollapsible(self: ChatMessage) bool {
        return self.role == .thinking or self.role == .tool;
    }
};

pub const Role = ChatMessage.Role;
pub const ToolStatus = ChatMessage.ToolStatus;

// Static glyphs & pill labels (zero heap allocation).
const USER_BAR_PREFIX = "▎ ";
const USER_BAR_COMPACT = "▎";
const GUIDE_BAR_PREFIX = "│ ";
const CHEVRON_OPEN = "▾";
const CHEVRON_CLOSED = "▸";
const ICON_PENDING = "○";
const ICON_OK = "✓";
const ICON_ERR = "✗";
const PILL_FULL = " ↓ Latest ";
const PILL_FULL_COLS: u16 = 10;
const PILL_COMPACT = " ↓ ";
const PILL_COMPACT_COLS: u16 = 3;

// Comptime static formatting tables for `elapsed_s` so rendering never allocates
// per-command text strings (zero leaks under `std.testing.allocator`).
const ElapsedTenthsTable = struct {
    buf: [1000 * 5]u8,
    lens: [1000]u8,
};

const ELAPSED_TENTHS: ElapsedTenthsTable = blk: {
    @setEvalBranchQuota(20000);
    var t: ElapsedTenthsTable = .{
        .buf = @splat(0),
        .lens = @splat(0),
    };
    for (0..1000) |i| {
        const whole = i / 10;
        const frac = i % 10;
        const base = i * 5;
        var pos: usize = 0;
        if (whole >= 10) {
            t.buf[base + pos] = '0' + @as(u8, @intCast(whole / 10));
            pos += 1;
        }
        t.buf[base + pos] = '0' + @as(u8, @intCast(whole % 10));
        pos += 1;
        t.buf[base + pos] = '.';
        pos += 1;
        t.buf[base + pos] = '0' + @as(u8, @intCast(frac));
        pos += 1;
        t.buf[base + pos] = 's';
        pos += 1;
        t.lens[i] = @intCast(pos);
    }
    break :blk t;
};

const ELAPSED_SECS: [900][4]u8 = blk: {
    @setEvalBranchQuota(20000);
    var arr: [900][4]u8 = undefined;
    for (0..900) |i| {
        const v = i + 100;
        arr[i] = .{
            '0' + @as(u8, @intCast(v / 100)),
            '0' + @as(u8, @intCast((v / 10) % 10)),
            '0' + @as(u8, @intCast(v % 10)),
            's',
        };
    }
    break :blk arr;
};

/// Format a finite non-negative duration in seconds into a static slice like `"1.4s"`.
/// Returns `null` for NaN, +/-Inf, or negative values (never panics).
pub fn formatElapsedStatic(elapsed_s: f32) ?[]const u8 {
    if (!std.math.isFinite(elapsed_s) or elapsed_s < 0.0) return null;
    if (elapsed_s < 99.95) {
        const tenths_f = @round(elapsed_s * 10.0);
        const tenths: usize = @min(@as(usize, @intFromFloat(@max(tenths_f, 0.0))), 999);
        const base = tenths * 5;
        return ELAPSED_TENTHS.buf[base .. base + ELAPSED_TENTHS.lens[tenths]];
    }
    if (elapsed_s < 999.5) {
        const secs: usize = std.math.clamp(@as(usize, @intFromFloat(@round(elapsed_s))), 100, 999);
        return ELAPSED_SECS[secs - 100][0..4];
    }
    return "999+s";
}

/// Streaming conversation timeline widget over a borrowed `[]const ChatMessage`.
///
/// - `.assistant` messages render via `Markdown` (live `syntax.zig` highlighting for fenced code blocks).
/// - `.thinking` and `.tool` messages render as collapsible blocks with chevron (`▾`/`▸`),
///   status icon (`○`/braille spinner/`✓`/`✗`), optional title, and formatted `elapsed_s`.
/// - `.user` messages render with a left accent bar (`▎`) and wrapped text.
/// - `.system` messages render in muted/dim style.
/// - Sticky-bottom auto-scroll keeps the view pinned to the latest output while `sticky_bottom`
///   is enabled, disengages cleanly when scrolling up, shows a floating `↓ Latest` pill when
///   detached above the bottom, and re-engages upon scrolling back to the bottom.
pub const ChatView = struct {
    messages: []const ChatMessage,
    sticky_bottom: bool = true,
    scroll_offset: usize = 0,
    viewport_height: usize = 16,
    total_lines: usize = 0,
    show_scrollbar: bool = true,
    focused: bool = true,

    user_bar_style: Style = default_user_bar_style,
    user_text_style: Style = .{},
    system_style: Style = default_system_style,
    thinking_header_style: Style = default_thinking_header_style,
    thinking_body_style: Style = default_thinking_body_style,
    tool_header_style: Style = default_tool_header_style,
    tool_body_style: Style = default_tool_body_style,
    guide_bar_style: Style = default_guide_bar_style,
    status_pending_style: Style = default_status_pending_style,
    status_running_style: Style = default_status_running_style,
    status_ok_style: Style = default_status_ok_style,
    status_err_style: Style = default_status_err_style,
    elapsed_style: Style = default_elapsed_style,
    pill_style: Style = default_pill_style,
    scrollbar_style: Style = .{ .dim = true },
    scrollbar_thumb_style: Style = .{},
    markdown_options: Markdown.Options = .{},

    pub const default_user_bar_style: Style = .{
        .fg = .{ .rgb = 0x38E8FF },
        .bold = true,
    };
    pub const default_system_style: Style = .{
        .fg = .{ .rgb = 0x7A8899 },
        .dim = true,
        .italic = true,
    };
    pub const default_thinking_header_style: Style = .{
        .fg = .{ .rgb = 0xA78BFA },
        .bold = true,
    };
    pub const default_thinking_body_style: Style = .{
        .fg = .{ .rgb = 0x8B98A8 },
        .dim = true,
        .italic = true,
    };
    pub const default_tool_header_style: Style = .{
        .fg = .{ .rgb = 0xFBBF24 },
        .bold = true,
    };
    pub const default_tool_body_style: Style = .{
        .fg = .{ .rgb = 0x9BAAC0 },
        .dim = true,
    };
    pub const default_guide_bar_style: Style = .{
        .fg = .{ .rgb = 0x475569 },
        .dim = true,
    };
    pub const default_status_pending_style: Style = .{
        .fg = .{ .rgb = 0x6E7F91 },
        .dim = true,
    };
    pub const default_status_running_style: Style = .{
        .fg = .{ .rgb = 0x38E8FF },
        .bold = true,
    };
    pub const default_status_ok_style: Style = .{
        .fg = .{ .rgb = 0x33FF88 },
        .bold = true,
    };
    pub const default_status_err_style: Style = .{
        .fg = .{ .rgb = 0xFF5F6D },
        .bold = true,
    };
    pub const default_elapsed_style: Style = .{
        .fg = .{ .rgb = 0x6E7F91 },
        .dim = true,
    };
    pub const default_pill_style: Style = .{
        .fg = .{ .rgb = 0x0B1220 },
        .bg = .{ .rgb = 0x38E8FF },
        .bold = true,
    };

    pub const Options = struct {
        sticky_bottom: bool = true,
        scroll_offset: usize = 0,
        viewport_height: usize = 16,
        total_lines: usize = 0,
        show_scrollbar: bool = true,
        focused: bool = true,
        user_bar_style: Style = default_user_bar_style,
        user_text_style: Style = .{},
        system_style: Style = default_system_style,
        thinking_header_style: Style = default_thinking_header_style,
        thinking_body_style: Style = default_thinking_body_style,
        tool_header_style: Style = default_tool_header_style,
        tool_body_style: Style = default_tool_body_style,
        guide_bar_style: Style = default_guide_bar_style,
        status_pending_style: Style = default_status_pending_style,
        status_running_style: Style = default_status_running_style,
        status_ok_style: Style = default_status_ok_style,
        status_err_style: Style = default_status_err_style,
        elapsed_style: Style = default_elapsed_style,
        pill_style: Style = default_pill_style,
        scrollbar_style: Style = .{ .dim = true },
        scrollbar_thumb_style: Style = .{},
        markdown_options: Markdown.Options = .{},
    };

    pub const Action = union(enum) {
        none,
        scrolled: usize,
    };

    pub fn init(messages: []const ChatMessage, opts: Options) ChatView {
        return .{
            .messages = messages,
            .sticky_bottom = opts.sticky_bottom,
            .scroll_offset = opts.scroll_offset,
            .viewport_height = opts.viewport_height,
            .total_lines = opts.total_lines,
            .show_scrollbar = opts.show_scrollbar,
            .focused = opts.focused,
            .user_bar_style = opts.user_bar_style,
            .user_text_style = opts.user_text_style,
            .system_style = opts.system_style,
            .thinking_header_style = opts.thinking_header_style,
            .thinking_body_style = opts.thinking_body_style,
            .tool_header_style = opts.tool_header_style,
            .tool_body_style = opts.tool_body_style,
            .guide_bar_style = opts.guide_bar_style,
            .status_pending_style = opts.status_pending_style,
            .status_running_style = opts.status_running_style,
            .status_ok_style = opts.status_ok_style,
            .status_err_style = opts.status_err_style,
            .elapsed_style = opts.elapsed_style,
            .pill_style = opts.pill_style,
            .scrollbar_style = opts.scrollbar_style,
            .scrollbar_thumb_style = opts.scrollbar_thumb_style,
            .markdown_options = opts.markdown_options,
        };
    }

    /// Mutable helper to toggle the collapsed state of a collapsible message on a mutable slice.
    /// Returns `true` if `index` was valid and collapsible (`.thinking` or `.tool`).
    pub fn toggleMessage(messages: []ChatMessage, index: usize) bool {
        if (index >= messages.len) return false;
        if (!messages[index].isCollapsible()) return false;
        messages[index].collapsed = !messages[index].collapsed;
        return true;
    }

    /// Update the borrowed message slice.
    pub fn setMessages(self: *ChatView, messages: []const ChatMessage) void {
        self.messages = messages;
    }

    /// Update the cached viewport height, maintaining sticky-bottom or clamping scroll offset.
    pub fn setViewportHeight(self: *ChatView, height: usize) void {
        self.viewport_height = height;
        if (self.sticky_bottom) {
            self.scroll_offset = self.maxOffset();
        } else {
            self.scroll_offset = @min(self.scroll_offset, self.maxOffset());
        }
    }

    /// Maximum valid vertical scroll offset for the current `total_lines` and `viewport_height`.
    pub fn maxOffset(self: *const ChatView) usize {
        return self.total_lines -| self.viewport_height;
    }

    /// True when scrolled all the way to the bottom.
    pub fn isAtBottom(self: *const ChatView) bool {
        return self.scroll_offset >= self.maxOffset();
    }

    /// Effective content width after reserving 1 column for the vertical scrollbar when enabled.
    pub fn contentWidth(self: *const ChatView, width: u16) u16 {
        if (self.show_scrollbar and width >= 2) return width - 1;
        return width;
    }

    /// Recompute total virtual line count at `width` (exact match with `render`).
    pub fn measureTotalLines(self: *const ChatView, width: u16) usize {
        const content_w = self.contentWidth(width);
        if (content_w == 0 or self.messages.len == 0) return 0;

        var total: usize = 0;
        for (self.messages) |msg| {
            const h = self.measureMessageHeight(msg, content_w);
            if (h == 0) continue;
            if (total > 0) total += 1; // 1-row visual gap between non-empty messages
            total += h;
        }
        return total;
    }

    /// Recompute `total_lines` after streaming or message mutations.
    /// Keeps the viewport pinned to the bottom when `sticky_bottom == true`;
    /// otherwise clamps `scroll_offset` without pulling the user away from their read position.
    pub fn onContentGrown(self: *ChatView, width: u16) void {
        self.total_lines = self.measureTotalLines(width);
        const max_off = self.maxOffset();
        if (self.sticky_bottom) {
            self.scroll_offset = max_off;
        } else {
            self.scroll_offset = @min(self.scroll_offset, max_off);
        }
    }

    /// Recompute `total_lines`, jump immediately to the bottom, and re-engage `sticky_bottom`.
    pub fn scrollToBottom(self: *ChatView, width: u16) void {
        self.total_lines = self.measureTotalLines(width);
        self.scroll_offset = self.maxOffset();
        self.sticky_bottom = true;
    }

    /// Scroll to an absolute virtual line offset. Disengages `sticky_bottom` when
    /// above `maxOffset()`, and re-engages it upon reaching `maxOffset()`.
    pub fn scrollTo(self: *ChatView, y: usize) Action {
        const max_off = self.maxOffset();
        const prev = self.scroll_offset;
        self.scroll_offset = @min(y, max_off);
        self.sticky_bottom = (self.scroll_offset >= max_off);
        if (self.scroll_offset != prev) {
            return .{ .scrolled = self.scroll_offset };
        }
        return .none;
    }

    /// Relative scroll (positive scrolls down, negative scrolls up).
    /// Scrolling up disengages `sticky_bottom`; scrolling back to the bottom re-engages it.
    pub fn scrollBy(self: *ChatView, delta: i32) Action {
        if (delta == 0) return .none;
        const max_off = self.maxOffset();
        const prev = self.scroll_offset;
        const clamped_cur = @min(self.scroll_offset, max_off);
        if (delta > 0) {
            const step: usize = @intCast(delta);
            self.scroll_offset = @min(clamped_cur +| step, max_off);
            if (self.scroll_offset >= max_off) {
                self.sticky_bottom = true;
            }
        } else {
            const step: usize = @intCast(-@as(i64, delta));
            self.scroll_offset = clamped_cur -| step;
            if (self.scroll_offset < max_off) {
                self.sticky_bottom = false;
            }
        }
        if (self.scroll_offset != prev) {
            return .{ .scrolled = self.scroll_offset };
        }
        return .none;
    }

    /// Keyboard navigation handler (`up`, `down`, `page_up`, `page_down`, `home`, `end`).
    pub fn handleKey(self: *ChatView, key: Key) Action {
        if (!self.focused) return .none;
        const page: usize = @max(self.viewport_height, 1);
        return switch (key) {
            .up => self.scrollBy(-1),
            .down => self.scrollBy(1),
            .page_up => self.scrollTo(@min(self.scroll_offset, self.maxOffset()) -| page),
            .page_down => self.scrollTo(@min(self.scroll_offset, self.maxOffset()) +| page),
            .home => self.scrollTo(0),
            .end => self.scrollTo(self.maxOffset()),
            else => .none,
        };
    }

    /// Compute the local bounding rect of the floating `↓ Latest` jump pill when visible,
    /// or `null` when the pill is hidden (at bottom, `sticky_bottom == true`, or too small).
    pub fn jumpPillRect(self: *const ChatView, size: LayoutSize) ?Rect {
        if (size.w == 0 or size.h == 0) return null;
        if (self.sticky_bottom) return null;

        const total = self.measureTotalLines(size.w);
        const max_off = total -| size.h;
        const eff_offset = @min(self.scroll_offset, max_off);
        if (eff_offset >= max_off) return null;

        const content_w = self.contentWidth(size.w);
        const pill_w: u16 = if (content_w >= PILL_FULL_COLS)
            PILL_FULL_COLS
        else if (content_w >= PILL_COMPACT_COLS)
            PILL_COMPACT_COLS
        else
            return null;

        return .{
            .x = content_w - pill_w,
            .y = size.h - 1,
            .w = pill_w,
            .h = 1,
        };
    }

    /// Hit-test whether `(local_x, local_y)` lands on the floating `↓ Latest` pill.
    pub fn isJumpPillAt(self: *const ChatView, local_x: u16, local_y: u16, size: LayoutSize) bool {
        const rect = self.jumpPillRect(size) orelse return false;
        return local_y >= rect.y and local_y < rect.y + rect.h and
            local_x >= rect.x and local_x < rect.x + rect.w;
    }

    /// Hit-test a click at `local_y` (0-based row in the viewport) for a collapsible
    /// `.thinking` or `.tool` header row, returning the message index to toggle or `null`.
    pub fn toggleAtLocalY(self: *const ChatView, local_y: u16, width: u16) ?usize {
        const content_w = self.contentWidth(width);
        if (content_w == 0 or self.messages.len == 0) return null;

        const total = self.measureTotalLines(width);
        const max_off = total -| self.viewport_height;
        const eff_offset = if (self.sticky_bottom) max_off else @min(self.scroll_offset, max_off);
        const target_y = eff_offset + local_y;

        var row: usize = 0;
        for (self.messages, 0..) |msg, idx| {
            const h = self.measureMessageHeight(msg, content_w);
            if (h == 0) continue;
            if (row > 0) row += 1;

            if (msg.isCollapsible() and target_y == row) {
                return idx;
            }
            row += h;
            if (row > target_y) break;
        }
        return null;
    }

    pub fn localWidget(self: *const ChatView) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = null,
            .getPreferredHeightFn = null,
            .viewFn = render,
        };
    }

    /// LayoutNode with grow width and grow height.
    pub fn node(self: *const ChatView) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    /// LayoutNode with explicit sizing.
    pub fn nodeSized(self: *const ChatView, sizing: Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    // -------------------------------------------------------------------------
    // Internal Measurement & Rendering
    // -------------------------------------------------------------------------

    fn measureMessageHeight(self: *const ChatView, msg: ChatMessage, content_w: u16) usize {
        if (content_w == 0) return 0;
        return switch (msg.role) {
            .assistant => blk: {
                var h: usize = 0;
                if (msg.title) |t| {
                    if (firstLine(t).len > 0) h += 1;
                }
                if (msg.text.len > 0) {
                    const md = Markdown.init(msg.text, self.markdown_options);
                    h += md.measureHeight(content_w);
                }
                break :blk h;
            },
            .thinking, .tool => blk: {
                var h: usize = 1; // collapsible header row
                if (!msg.collapsed and msg.text.len > 0) {
                    const body_w: usize = if (content_w > 2) content_w - 2 else content_w;
                    h += countWrappedLines(msg.text, body_w);
                }
                break :blk h;
            },
            .user => blk: {
                var h: usize = 0;
                if (msg.title) |t| {
                    if (firstLine(t).len > 0) h += 1;
                }
                if (msg.text.len > 0) {
                    const text_w: usize = if (content_w > 2) content_w - 2 else content_w;
                    h += countWrappedLines(msg.text, text_w);
                }
                break :blk h;
            },
            .system => blk: {
                var h: usize = 0;
                if (msg.title) |t| {
                    if (firstLine(t).len > 0) h += 1;
                }
                if (msg.text.len > 0) {
                    h += countWrappedLines(msg.text, content_w);
                }
                break :blk h;
            },
        };
    }

    const StyleState = union(enum) {
        none,
        style: Style,
        color: struct { fg: ?Color, bg: ?Color },
    };

    fn syncStyle(
        commands: *std.ArrayListUnmanaged(DrawCommand),
        allocator: Allocator,
        desired: StyleState,
        emitted: *StyleState,
    ) !void {
        if (std.meta.eql(desired, emitted.*)) return;
        switch (desired) {
            .none => try commands.append(allocator, .reset_attributes),
            .style => |st| {
                if (st.isEmpty()) {
                    try commands.append(allocator, .reset_attributes);
                } else {
                    try commands.append(allocator, .{ .set_style = st });
                }
            },
            .color => |c| try commands.append(allocator, .{ .set_color = .{ .fg = c.fg, .bg = c.bg } }),
        }
        emitted.* = desired;
    }

    fn emitStyledSlice(
        commands: *std.ArrayListUnmanaged(DrawCommand),
        allocator: Allocator,
        style: Style,
        text: []const u8,
    ) !void {
        if (text.len == 0) return;
        const has_style = !style.isEmpty();
        if (has_style) try commands.append(allocator, .{ .set_style = style });
        try commands.append(allocator, .{ .draw_text = .{ .text = text } });
        if (has_style) try commands.append(allocator, .reset_attributes);
    }

    fn emitClippedSegment(
        commands: *std.ArrayListUnmanaged(DrawCommand),
        allocator: Allocator,
        col: *usize,
        max_cols: usize,
        style: Style,
        text: []const u8,
    ) !void {
        if (text.len == 0 or col.* >= max_cols) return;
        const fit = layout.sliceToCols(text, max_cols - col.*);
        if (fit.slice.len == 0) return;
        try emitStyledSlice(commands, allocator, style, fit.slice);
        col.* += fit.cols;
    }

    fn statusIconAndStyle(self: *const ChatView, msg: ChatMessage) struct { icon: []const u8, style: Style } {
        return switch (msg.tool_status) {
            .pending => .{ .icon = ICON_PENDING, .style = self.status_pending_style },
            .running => blk: {
                const frames = Spinner.Kind.braille.frames();
                break :blk .{
                    .icon = frames[@as(usize, msg.spinner_frame) % frames.len],
                    .style = self.status_running_style,
                };
            },
            .ok => .{ .icon = ICON_OK, .style = self.status_ok_style },
            .err => .{ .icon = ICON_ERR, .style = self.status_err_style },
        };
    }

    fn emitCollapsibleHeader(
        self: *const ChatView,
        commands: *std.ArrayListUnmanaged(DrawCommand),
        allocator: Allocator,
        msg: ChatMessage,
        screen_y: u16,
        content_w: usize,
    ) !void {
        try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = screen_y } });
        var col: usize = 0;

        const header_style = if (msg.role == .thinking)
            self.thinking_header_style
        else
            self.tool_header_style;

        const chevron = if (msg.collapsed) CHEVRON_CLOSED else CHEVRON_OPEN;
        try emitClippedSegment(commands, allocator, &col, content_w, header_style, chevron);
        try emitClippedSegment(commands, allocator, &col, content_w, .{}, " ");

        const st_info = self.statusIconAndStyle(msg);
        try emitClippedSegment(commands, allocator, &col, content_w, st_info.style, st_info.icon);
        try emitClippedSegment(commands, allocator, &col, content_w, .{}, " ");

        const raw_title: []const u8 = if (msg.title) |t|
            firstLine(t)
        else
            "";
        const title_text: []const u8 = if (raw_title.len > 0)
            raw_title
        else if (msg.role == .thinking)
            "Thinking"
        else
            "Tool";

        const elapsed_opt = if (msg.elapsed_s) |es| formatElapsedStatic(es) else null;
        const elapsed_reserve: usize = if (elapsed_opt) |es| es.len + 1 else 0;

        if (col < content_w) {
            const avail_for_title = if (content_w > col + elapsed_reserve)
                content_w - col - elapsed_reserve
            else
                content_w - col;
            if (avail_for_title > 0) {
                try emitClippedSegment(commands, allocator, &col, col + avail_for_title, header_style, title_text);
            }
        }

        if (elapsed_opt) |es| {
            if (col + 1 < content_w) {
                try emitClippedSegment(commands, allocator, &col, content_w, .{}, " ");
                try emitClippedSegment(commands, allocator, &col, content_w, self.elapsed_style, es);
            }
        }
    }

    fn emitAssistantMarkdown(
        self: *const ChatView,
        commands: *std.ArrayListUnmanaged(DrawCommand),
        allocator: Allocator,
        text: []const u8,
        body_start_y: usize,
        eff_offset: usize,
        view_end: usize,
        content_w: u16,
    ) !void {
        if (text.len == 0 or content_w == 0) return;

        const md = Markdown.init(text, self.markdown_options);
        const md_h = md.measureHeight(content_w);
        if (md_h == 0) return;

        const md_cmds = try md.localWidget().view(.{ .w = content_w, .h = md_h }, allocator);
        defer allocator.free(md_cmds);

        var cursor_visible = false;
        var desired_style: StyleState = .none;
        var emitted_style: StyleState = .none;

        for (md_cmds) |cmd| {
            switch (cmd) {
                .set_style => |st| {
                    desired_style = if (st.isEmpty()) .none else .{ .style = st };
                },
                .set_color => |c| {
                    desired_style = .{ .color = .{ .fg = c.fg, .bg = c.bg } };
                },
                .reset_attributes => {
                    desired_style = .none;
                },
                .move_cursor => |pos| {
                    const abs_y = body_start_y + pos.y;
                    if (abs_y >= eff_offset and abs_y < view_end and pos.x < content_w) {
                        cursor_visible = true;
                        try commands.append(allocator, .{
                            .move_cursor = .{
                                .x = pos.x,
                                .y = @intCast(abs_y - eff_offset),
                            },
                        });
                    } else {
                        cursor_visible = false;
                    }
                },
                .draw_text => |t| {
                    if (cursor_visible) {
                        try syncStyle(commands, allocator, desired_style, &emitted_style);
                        try commands.append(allocator, .{ .draw_text = t });
                    }
                },
                else => {},
            }
        }

        if (emitted_style != .none) {
            try commands.append(allocator, .reset_attributes);
        }
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const self: *const ChatView = @ptrCast(@alignCast(ptr));
        var commands: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer commands.deinit(allocator);

        if (size.w == 0 or size.h == 0) {
            return commands.toOwnedSlice(allocator);
        }

        const content_w = self.contentWidth(size.w);
        if (content_w == 0) {
            return commands.toOwnedSlice(allocator);
        }

        const total = self.measureTotalLines(size.w);
        const view_h: usize = size.h;
        const max_off = total -| view_h;
        const eff_offset = if (self.sticky_bottom) max_off else @min(self.scroll_offset, max_off);
        const view_end = eff_offset + view_h;

        var row: usize = 0;
        for (self.messages) |msg| {
            const msg_h = self.measureMessageHeight(msg, content_w);
            if (msg_h == 0) continue;
            if (row > 0) row += 1; // 1-row visual gap

            const msg_start = row;
            const msg_end = row + msg_h;
            row = msg_end;

            if (msg_end <= eff_offset) continue;
            if (msg_start >= view_end) break;

            var cur_y = msg_start;
            switch (msg.role) {
                .assistant => {
                    if (msg.title) |t| {
                        const tl = firstLine(t);
                        if (tl.len > 0) {
                            if (cur_y >= eff_offset and cur_y < view_end) {
                                try commands.append(allocator, .{
                                    .move_cursor = .{ .x = 0, .y = @intCast(cur_y - eff_offset) },
                                });
                                var col: usize = 0;
                                try emitClippedSegment(
                                    &commands,
                                    allocator,
                                    &col,
                                    content_w,
                                    self.markdown_options.h3_style,
                                    tl,
                                );
                            }
                            cur_y += 1;
                        }
                    }
                    try self.emitAssistantMarkdown(
                        &commands,
                        allocator,
                        msg.text,
                        cur_y,
                        eff_offset,
                        view_end,
                        content_w,
                    );
                },
                .thinking, .tool => {
                    if (cur_y >= eff_offset and cur_y < view_end) {
                        try self.emitCollapsibleHeader(
                            &commands,
                            allocator,
                            msg,
                            @intCast(cur_y - eff_offset),
                            content_w,
                        );
                    }
                    cur_y += 1;

                    if (!msg.collapsed and msg.text.len > 0) {
                        const use_guide = content_w > 2;
                        const body_w: usize = if (use_guide) content_w - 2 else content_w;
                        const body_style = if (msg.role == .thinking)
                            self.thinking_body_style
                        else
                            self.tool_body_style;

                        var iter = WrapIter.init(msg.text, body_w);
                        while (iter.next()) |line| {
                            if (cur_y >= view_end) break;
                            if (cur_y >= eff_offset) {
                                const sy: u16 = @intCast(cur_y - eff_offset);
                                try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = sy } });
                                var col: usize = 0;
                                if (use_guide) {
                                    try emitClippedSegment(&commands, allocator, &col, content_w, self.guide_bar_style, GUIDE_BAR_PREFIX);
                                }
                                try emitClippedSegment(&commands, allocator, &col, content_w, body_style, line);
                            }
                            cur_y += 1;
                        }
                    }
                },
                .user => {
                    const use_bar = content_w > 2;
                    const text_w: usize = if (use_bar) content_w - 2 else content_w;

                    if (msg.title) |t| {
                        const tl = firstLine(t);
                        if (tl.len > 0) {
                            if (cur_y >= eff_offset and cur_y < view_end) {
                                const sy: u16 = @intCast(cur_y - eff_offset);
                                try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = sy } });
                                var col: usize = 0;
                                const prefix = if (use_bar) USER_BAR_PREFIX else USER_BAR_COMPACT;
                                try emitClippedSegment(&commands, allocator, &col, content_w, self.user_bar_style, prefix);
                                try emitClippedSegment(&commands, allocator, &col, content_w, self.user_bar_style, tl);
                            }
                            cur_y += 1;
                        }
                    }

                    if (msg.text.len > 0) {
                        var iter = WrapIter.init(msg.text, text_w);
                        while (iter.next()) |line| {
                            if (cur_y >= view_end) break;
                            if (cur_y >= eff_offset) {
                                const sy: u16 = @intCast(cur_y - eff_offset);
                                try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = sy } });
                                var col: usize = 0;
                                if (use_bar) {
                                    try emitClippedSegment(&commands, allocator, &col, content_w, self.user_bar_style, USER_BAR_PREFIX);
                                    try emitClippedSegment(&commands, allocator, &col, content_w, self.user_text_style, line);
                                } else if (content_w == 2) {
                                    try emitClippedSegment(&commands, allocator, &col, content_w, self.user_bar_style, USER_BAR_COMPACT);
                                    try emitClippedSegment(&commands, allocator, &col, content_w, self.user_text_style, line);
                                } else {
                                    try emitClippedSegment(&commands, allocator, &col, content_w, self.user_bar_style, USER_BAR_COMPACT);
                                }
                            }
                            cur_y += 1;
                        }
                    }
                },
                .system => {
                    if (msg.title) |t| {
                        const tl = firstLine(t);
                        if (tl.len > 0) {
                            if (cur_y >= eff_offset and cur_y < view_end) {
                                const sy: u16 = @intCast(cur_y - eff_offset);
                                try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = sy } });
                                var col: usize = 0;
                                var title_style = self.system_style;
                                title_style.bold = true;
                                try emitClippedSegment(&commands, allocator, &col, content_w, title_style, tl);
                            }
                            cur_y += 1;
                        }
                    }

                    if (msg.text.len > 0) {
                        var iter = WrapIter.init(msg.text, content_w);
                        while (iter.next()) |line| {
                            if (cur_y >= view_end) break;
                            if (cur_y >= eff_offset) {
                                const sy: u16 = @intCast(cur_y - eff_offset);
                                try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = sy } });
                                var col: usize = 0;
                                try emitClippedSegment(&commands, allocator, &col, content_w, self.system_style, line);
                            }
                            cur_y += 1;
                        }
                    }
                },
            }
        }

        // Floating `↓ Latest` pill at bottom-right when detached above the bottom.
        if (self.jumpPillRect(size)) |pill| {
            const pill_text = if (pill.w >= PILL_FULL_COLS) PILL_FULL else PILL_COMPACT;
            try commands.append(allocator, .{ .move_cursor = .{ .x = pill.x, .y = pill.y } });
            try emitStyledSlice(&commands, allocator, self.pill_style, pill_text);
        }

        // Right-edge scrollbar when content overflows.
        if (self.show_scrollbar and total > view_h and size.w >= 2) {
            const sb = Scrollbar.init(.{
                .orientation = .vertical,
                .total = total,
                .visible = view_h,
                .offset = eff_offset,
                .hide_when_fits = true,
                .track_style = self.scrollbar_style,
                .thumb_style = self.scrollbar_thumb_style,
            });
            const sb_cmds = try sb.localWidget().view(.{ .w = 1, .h = size.h }, allocator);
            defer allocator.free(sb_cmds);

            const sb_x = size.w - 1;
            for (sb_cmds) |cmd| {
                switch (cmd) {
                    .move_cursor => |pos| try commands.append(allocator, .{
                        .move_cursor = .{ .x = sb_x, .y = pos.y },
                    }),
                    else => try commands.append(allocator, cmd),
                }
            }
        }

        return commands.toOwnedSlice(allocator);
    }
};

// -----------------------------------------------------------------------------
// Zero-Allocation UTF-8 Safe Word-Wrap Iterator
// -----------------------------------------------------------------------------

const WrapIter = struct {
    rem: []const u8,
    line_rem: []const u8 = "",
    in_line: bool = false,
    done: bool = false,
    max_cols: usize,

    fn init(text: []const u8, max_cols: usize) WrapIter {
        return .{
            .rem = text,
            .max_cols = max_cols,
            .done = (text.len == 0 or max_cols == 0),
        };
    }

    fn next(self: *WrapIter) ?[]const u8 {
        if (self.done and !self.in_line) return null;

        if (!self.in_line) {
            // Pull next explicit paragraph separated by '\n'.
            const nl = std.mem.indexOfScalar(u8, self.rem, '\n');
            var para: []const u8 = undefined;
            if (nl) |idx| {
                para = self.rem[0..idx];
                self.rem = self.rem[idx + 1 ..];
            } else {
                para = self.rem;
                self.rem = "";
                self.done = true;
            }
            if (para.len > 0 and para[para.len - 1] == '\r') {
                para = para[0 .. para.len - 1];
            }
            if (para.len == 0) {
                return "";
            }
            self.line_rem = para;
            self.in_line = true;
        }

        const cur = self.line_rem;
        const fit = layout.sliceToCols(cur, self.max_cols);
        if (fit.slice.len == 0) {
            // Guard against truncated/invalid trailing UTF-8 bytes to avoid infinite loop.
            self.in_line = false;
            return "";
        }
        if (fit.slice.len >= cur.len) {
            self.in_line = false;
            return cur;
        }

        var cut = fit.slice.len;
        if (cur[cut] != ' ') {
            if (std.mem.lastIndexOfScalar(u8, cur[0..cut], ' ')) |sp| {
                if (sp > 0) cut = sp;
            }
        }

        const out = std.mem.trimEnd(u8, cur[0..cut], " ");
        var rest = cur[cut..];
        while (rest.len > 0 and rest[0] == ' ') {
            rest = rest[1..];
        }
        if (rest.len == 0) {
            self.in_line = false;
        } else {
            self.line_rem = rest;
        }
        return out;
    }
};

fn firstLine(s: []const u8) []const u8 {
    var end = s.len;
    if (std.mem.indexOfScalar(u8, s, '\n')) |nl| end = @min(end, nl);
    if (std.mem.indexOfScalar(u8, s[0..end], '\r')) |cr| end = @min(end, cr);
    return s[0..end];
}

fn countWrappedLines(text: []const u8, max_cols: usize) usize {
    var count: usize = 0;
    var iter = WrapIter.init(text, max_cols);
    while (iter.next()) |_| {
        count += 1;
    }
    return count;
}

// -----------------------------------------------------------------------------
// Tests
// -----------------------------------------------------------------------------

fn collectRenderedText(cmds: []const DrawCommand, allocator: Allocator) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(allocator);
    for (cmds) |cmd| {
        if (cmd == .draw_text) {
            try out.appendSlice(allocator, cmd.draw_text.text);
        }
    }
    return out.toOwnedSlice(allocator);
}

test "ChatView renders all 5 roles with Markdown syntax highlighting and collapsible blocks" {
    const msgs = [_]ChatMessage{
        .{ .role = .system, .text = "Session initialized." },
        .{ .role = .user, .text = "Show me a Zig hello function." },
        .{
            .role = .thinking,
            .title = "Planning response",
            .text = "Keep it idiomatic and concise.",
            .tool_status = .ok,
            .elapsed_s = 0.8,
        },
        .{
            .role = .tool,
            .title = "read_file src/main.zig",
            .text = "const std = @import(\"std\");",
            .tool_status = .running,
            .spinner_frame = 2,
            .elapsed_s = 1.4,
        },
        .{
            .role = .assistant,
            .text = "Here is a snippet:\n\n```zig\npub fn main() void {}\n```",
        },
    };

    var cv = ChatView.init(&msgs, .{ .viewport_height = 24 });
    cv.onContentGrown(60);
    try std.testing.expect(cv.total_lines > 5);

    const cmds = try cv.localWidget().view(.{ .w = 60, .h = 24 }, std.testing.allocator);
    defer std.testing.allocator.free(cmds);

    const joined = try collectRenderedText(cmds, std.testing.allocator);
    defer std.testing.allocator.free(joined);

    try std.testing.expect(std.mem.indexOf(u8, joined, "Session initialized.") != null);
    try std.testing.expect(std.mem.indexOf(u8, joined, "▎ ") != null);
    try std.testing.expect(std.mem.indexOf(u8, joined, "Show me a Zig hello function.") != null);
    try std.testing.expect(std.mem.indexOf(u8, joined, "▾") != null);
    try std.testing.expect(std.mem.indexOf(u8, joined, "✓") != null);
    try std.testing.expect(std.mem.indexOf(u8, joined, "0.8s") != null);
    try std.testing.expect(std.mem.indexOf(u8, joined, "⠹") != null); // braille frame 2
    try std.testing.expect(std.mem.indexOf(u8, joined, "1.4s") != null);
    try std.testing.expect(std.mem.indexOf(u8, joined, "read_file src/main.zig") != null);
    try std.testing.expect(std.mem.indexOf(u8, joined, "pub") != null);
    try std.testing.expect(std.mem.indexOf(u8, joined, "main") != null);

    // Verify fenced Zig code block received syntax highlighting (distinct keyword style for `pub`)
    var cur_style: Style = .{};
    var saw_highlighted_pub = false;
    for (cmds) |cmd| {
        switch (cmd) {
            .set_style => |s| cur_style = s,
            .reset_attributes => cur_style = .{},
            .draw_text => |t| {
                if (std.mem.eql(u8, t.text, "pub") and cur_style.fg != null) {
                    saw_highlighted_pub = true;
                }
            },
            else => {},
        }
    }
    try std.testing.expect(saw_highlighted_pub);
}

test "ChatView sticky-bottom auto-scroll, detach, jump pill, and re-engage" {
    var msgs_buf: [20]ChatMessage = undefined;
    for (&msgs_buf, 0..) |*m, i| {
        m.* = .{
            .role = if (i % 2 == 0) .user else .assistant,
            .text = "Line one of a conversation message\nLine two of the message",
        };
    }

    var cv = ChatView.init(msgs_buf[0..10], .{ .viewport_height = 8 });
    cv.onContentGrown(40);
    try std.testing.expect(cv.sticky_bottom);
    try std.testing.expectEqual(cv.maxOffset(), cv.scroll_offset);
    try std.testing.expect(cv.maxOffset() > 0);
    // Pill must NOT show while pinned to bottom
    try std.testing.expectEqual(@as(?Rect, null), cv.jumpPillRect(.{ .w = 40, .h = 8 }));

    // Streaming grows content while sticky_bottom == true => stays pinned to new bottom
    cv.setMessages(msgs_buf[0..20]);
    cv.onContentGrown(40);
    try std.testing.expect(cv.sticky_bottom);
    try std.testing.expectEqual(cv.maxOffset(), cv.scroll_offset);

    // Scrolling up disengages sticky_bottom
    const act_up = cv.scrollBy(-1);
    try std.testing.expect(act_up == .scrolled);
    try std.testing.expect(!cv.sticky_bottom);
    try std.testing.expectEqual(cv.maxOffset() - 1, cv.scroll_offset);

    // Page up also keeps sticky_bottom disengaged
    _ = cv.handleKey(.page_up);
    try std.testing.expect(!cv.sticky_bottom);
    const saved_offset = cv.scroll_offset;

    // Content growing while detached does NOT jump back to bottom
    cv.onContentGrown(40);
    try std.testing.expect(!cv.sticky_bottom);
    try std.testing.expectEqual(saved_offset, cv.scroll_offset);

    // Floating `↓ Latest` pill is visible and hit-testable
    const view_size: LayoutSize = .{ .w = 40, .h = 8 };
    const pill = cv.jumpPillRect(view_size) orelse return error.ExpectedJumpPill;
    try std.testing.expectEqual(@as(u16, 7), pill.y);
    try std.testing.expect(cv.isJumpPillAt(pill.x, pill.y, view_size));
    try std.testing.expect(cv.isJumpPillAt(pill.x + pill.w - 1, pill.y, view_size));
    try std.testing.expect(!cv.isJumpPillAt(0, 0, view_size));
    try std.testing.expect(!cv.isJumpPillAt(pill.x, pill.y - 1, view_size));

    const cmds = try cv.localWidget().view(view_size, std.testing.allocator);
    defer std.testing.allocator.free(cmds);
    const joined = try collectRenderedText(cmds, std.testing.allocator);
    defer std.testing.allocator.free(joined);
    try std.testing.expect(std.mem.indexOf(u8, joined, "↓ Latest") != null);

    // Scrolling back to bottom re-engages sticky_bottom and hides pill
    _ = cv.handleKey(.end);
    try std.testing.expect(cv.sticky_bottom);
    try std.testing.expectEqual(cv.maxOffset(), cv.scroll_offset);
    try std.testing.expectEqual(@as(?Rect, null), cv.jumpPillRect(view_size));

    // scrollToBottom also re-engages from detached state
    _ = cv.handleKey(.up);
    try std.testing.expect(!cv.sticky_bottom);
    cv.scrollToBottom(40);
    try std.testing.expect(cv.sticky_bottom);
    try std.testing.expectEqual(cv.maxOffset(), cv.scroll_offset);
}

test "ChatView toggleAtLocalY and toggleMessage collapse/expand" {
    var msgs = [_]ChatMessage{
        .{ .role = .user, .text = "Run tests" },
        .{
            .role = .thinking,
            .title = "Reasoning",
            .text = "Line A\nLine B",
            .collapsed = false,
            .tool_status = .ok,
        },
        .{
            .role = .tool,
            .title = "zig build test",
            .text = "All 42 tests passed.",
            .collapsed = true,
            .tool_status = .ok,
            .elapsed_s = 2.5,
        },
    };

    var cv = ChatView.init(&msgs, .{ .viewport_height = 20 });
    cv.onContentGrown(50);

    // Layout:
    // y=0: user ("Run tests")
    // y=1: blank gap
    // y=2: thinking header ("▾ ✓ Reasoning")
    // y=3: thinking body ("│ Line A")
    // y=4: thinking body ("│ Line B")
    // y=5: blank gap
    // y=6: tool header ("▸ ✓ zig build test 2.5s")
    try std.testing.expectEqual(@as(?usize, null), cv.toggleAtLocalY(0, 50));
    try std.testing.expectEqual(@as(?usize, null), cv.toggleAtLocalY(1, 50));
    try std.testing.expectEqual(@as(?usize, 1), cv.toggleAtLocalY(2, 50));
    try std.testing.expectEqual(@as(?usize, null), cv.toggleAtLocalY(3, 50));
    try std.testing.expectEqual(@as(?usize, 2), cv.toggleAtLocalY(6, 50));

    // Toggle thinking (idx 1) to collapsed => tool header shifts up by 2 rows to y=4
    try std.testing.expect(ChatView.toggleMessage(&msgs, 1));
    try std.testing.expect(msgs[1].collapsed);
    try std.testing.expect(!ChatView.toggleMessage(&msgs, 0)); // user is not collapsible
    try std.testing.expect(!ChatView.toggleMessage(&msgs, 99)); // out of bounds

    cv.onContentGrown(50);
    try std.testing.expectEqual(@as(?usize, 2), cv.toggleAtLocalY(4, 50));

    // Verify collapsed message renders `▸` and omits body text
    const cmds = try cv.localWidget().view(.{ .w = 50, .h = 20 }, std.testing.allocator);
    defer std.testing.allocator.free(cmds);
    const joined = try collectRenderedText(cmds, std.testing.allocator);
    defer std.testing.allocator.free(joined);
    try std.testing.expect(std.mem.indexOf(u8, joined, "▸") != null);
    try std.testing.expect(std.mem.indexOf(u8, joined, "Line A") == null);
    try std.testing.expect(std.mem.indexOf(u8, joined, "All 42 tests passed.") == null);
}

test "ChatView edge cases: 0x0..3x3, empty messages, NaN/Inf elapsed_s, CJK and emoji" {
    const edge_msgs = [_]ChatMessage{
        .{ .role = .user, .text = "" },
        .{ .role = .assistant, .text = "" },
        .{ .role = .system, .text = "" },
        .{
            .role = .tool,
            .title = "NaN timing",
            .text = "你好世界 🚀🔥✨",
            .tool_status = .err,
            .elapsed_s = std.math.nan(f32),
        },
        .{
            .role = .tool,
            .title = "Inf timing",
            .text = "Some output",
            .tool_status = .pending,
            .elapsed_s = std.math.inf(f32),
        },
        .{
            .role = .thinking,
            .title = null,
            .text = "NegInf & negative",
            .tool_status = .running,
            .elapsed_s = -std.math.inf(f32),
            .spinner_frame = 255,
        },
        .{
            .role = .tool,
            .title = "Huge timing",
            .text = "Done",
            .tool_status = .ok,
            .elapsed_s = 1e20,
        },
        .{
            .role = .user,
            .text = "日本語のテスト 🎉 café",
        },
        .{
            .role = .assistant,
            .text = "# タイトル\n\n`コード` **太字** 🚀",
        },
    };

    try std.testing.expectEqual(@as(?[]const u8, null), formatElapsedStatic(std.math.nan(f32)));
    try std.testing.expectEqual(@as(?[]const u8, null), formatElapsedStatic(std.math.inf(f32)));
    try std.testing.expectEqual(@as(?[]const u8, null), formatElapsedStatic(-std.math.inf(f32)));
    try std.testing.expectEqual(@as(?[]const u8, null), formatElapsedStatic(-0.5));
    try std.testing.expectEqualStrings("0.0s", formatElapsedStatic(0.0).?);
    try std.testing.expectEqualStrings("1.4s", formatElapsedStatic(1.4).?);
    try std.testing.expectEqualStrings("120s", formatElapsedStatic(120.0).?);
    try std.testing.expectEqualStrings("999+s", formatElapsedStatic(1e20).?);

    // Empty message list at all tiny sizes
    var empty_cv = ChatView.init(&.{}, .{ .viewport_height = 0 });
    empty_cv.onContentGrown(0);
    for (0..4) |w| {
        for (0..4) |h| {
            const cmds = try empty_cv.localWidget().view(
                .{ .w = @intCast(w), .h = @intCast(h) },
                std.testing.allocator,
            );
            defer std.testing.allocator.free(cmds);
            try std.testing.expect(!empty_cv.isJumpPillAt(0, 0, .{ .w = @intCast(w), .h = @intCast(h) }));
            try std.testing.expectEqual(@as(?usize, null), empty_cv.toggleAtLocalY(0, @intCast(w)));
        }
    }

    // Populated edge-case list at 0x0..3x3 (both pinned and detached)
    var cv = ChatView.init(&edge_msgs, .{ .viewport_height = 2, .sticky_bottom = false });
    for (0..4) |w| {
        cv.onContentGrown(@intCast(w));
        for (0..4) |h| {
            const sz: LayoutSize = .{ .w = @intCast(w), .h = @intCast(h) };
            const cmds = try cv.localWidget().view(sz, std.testing.allocator);
            defer std.testing.allocator.free(cmds);
            _ = cv.isJumpPillAt(0, 0, sz);
            _ = cv.toggleAtLocalY(0, @intCast(w));
        }
    }
}

test "ChatView node and nodeSized layout integration" {
    const msgs = [_]ChatMessage{
        .{ .role = .user, .text = "Hello" },
        .{ .role = .assistant, .text = "Hi there!" },
    };
    const cv = ChatView.init(&msgs, .{});

    const n = cv.node();
    try std.testing.expect(n.content == .local_widget);

    const custom_sizing: Sizing = .{ .w = .{ .fixed = 50 }, .h = .{ .fixed = 12 } };
    const ns = cv.nodeSized(custom_sizing);
    try std.testing.expectEqual(custom_sizing, ns.sizing);
    try std.testing.expect(ns.content == .local_widget);
}

test "ChatView multi-line word wrapping, scrolled toggleAtLocalY, and all ToolStatus icons" {
    const msgs = [_]ChatMessage{
        .{ .role = .user, .text = "alpha beta gamma delta epsilon zeta" },
        .{ .role = .tool, .title = "pending_task", .text = "waiting", .tool_status = .pending },
        .{ .role = .tool, .title = "running_task", .text = "working", .tool_status = .running, .spinner_frame = 0 },
        .{ .role = .tool, .title = "ok_task", .text = "passed", .tool_status = .ok, .elapsed_s = 0.2 },
        .{ .role = .tool, .title = "err_task", .text = "failed", .tool_status = .err, .elapsed_s = 3.7 },
    };

    // Narrow width forces single-paragraph user message to wrap onto multiple lines.
    var cv = ChatView.init(&msgs, .{ .viewport_height = 20 });
    cv.onContentGrown(16);

    const cmds = try cv.localWidget().view(.{ .w = 16, .h = 20 }, std.testing.allocator);
    defer std.testing.allocator.free(cmds);
    const joined = try collectRenderedText(cmds, std.testing.allocator);
    defer std.testing.allocator.free(joined);

    try std.testing.expect(std.mem.indexOf(u8, joined, "alpha") != null);
    try std.testing.expect(std.mem.indexOf(u8, joined, "epsilon") != null);
    try std.testing.expect(std.mem.indexOf(u8, joined, "zeta") != null);
    try std.testing.expect(std.mem.indexOf(u8, joined, "○") != null);
    try std.testing.expect(std.mem.indexOf(u8, joined, "⠋") != null);
    try std.testing.expect(std.mem.indexOf(u8, joined, "✓") != null);
    try std.testing.expect(std.mem.indexOf(u8, joined, "✗") != null);

    // Verify scrolled toggleAtLocalY accounts for scroll_offset
    cv.setViewportHeight(4);
    cv.onContentGrown(40);
    // Layout at w=40 (content_w=39):
    // 0: user
    // 1: gap
    // 2: tool[1] header, 3: tool[1] body
    // 4: gap
    // 5: tool[2] header, 6: tool[2] body
    // 7: gap
    // 8: tool[3] header, 9: tool[3] body
    // 10: gap
    // 11: tool[4] header, 12: tool[4] body
    _ = cv.scrollTo(5); // viewport shows virtual rows 5..8
    try std.testing.expectEqual(@as(?usize, 2), cv.toggleAtLocalY(0, 40)); // virtual y=5
    try std.testing.expectEqual(@as(?usize, null), cv.toggleAtLocalY(1, 40)); // virtual y=6 (body)
    try std.testing.expectEqual(@as(?usize, null), cv.toggleAtLocalY(2, 40)); // virtual y=7 (gap)
    try std.testing.expectEqual(@as(?usize, 3), cv.toggleAtLocalY(3, 40)); // virtual y=8
}

