const std = @import("std");
const Allocator = std.mem.Allocator;
const layout = @import("../layout.zig");
const render_commands = @import("../render_commands.zig");
const syntax = @import("../syntax.zig");

const LayoutNode = layout.LayoutNode;
const LocalWidgetVTable = layout.LocalWidgetVTable;
const LayoutSize = layout.Size;
const Sizing = layout.Sizing;
const DrawCommand = render_commands.DrawCommand;
const Style = render_commands.Style;
const SyntaxTheme = syntax.SyntaxTheme;

const SPACES: [256]u8 = @splat(' ');
const RULE_UNIT = "─";
const RULE_CHARS: [256 * RULE_UNIT.len]u8 = blk: {
    var buf: [256 * RULE_UNIT.len]u8 = undefined;
    for (0..256) |i| {
        @memcpy(buf[i * RULE_UNIT.len .. (i + 1) * RULE_UNIT.len], RULE_UNIT);
    }
    break :blk buf;
};
const BULLET_PREFIX = "• ";
const BAR_PREFIX = "│ ";

/// Pure-Zig Markdown viewer widget over a borrowed `source: []const u8`.
///
/// Supports headings (`#`, `##`, `###`), unordered lists (`-`, `*`, `+`) with
/// hanging indents, ordered lists (`1.`, `2.`, ...), blockquotes (`>`),
/// horizontal rules (`---`, `***`, `___`), inline `**bold**`, `*italic*`,
/// `` `inline code` ``, and fenced code blocks with live `syntax.tokenizeLine`
/// highlighting.
///
/// Computes exact wrapped line counts in `getPreferredHeightFn` so `Markdown`
/// reflows on Clay Pass 2 and composes seamlessly inside `ScrollView`.
pub const Markdown = struct {
    source: []const u8,
    text_style: Style = .{},
    h1_style: Style = default_h1_style,
    h2_style: Style = default_h2_style,
    h3_style: Style = default_h3_style,
    list_marker_style: Style = default_list_marker_style,
    quote_bar_style: Style = default_quote_bar_style,
    quote_style: Style = default_quote_style,
    rule_style: Style = default_rule_style,
    inline_code_style: Style = default_inline_code_style,
    code_gutter_style: Style = default_code_gutter_style,
    syntax_theme: SyntaxTheme = SyntaxTheme.default,

    pub const default_h1_style: Style = .{
        .fg = .{ .rgb = 0x38E8FF },
        .bold = true,
        .underline = true,
    };
    pub const default_h2_style: Style = .{
        .fg = .{ .rgb = 0xFF5FA2 },
        .bold = true,
    };
    pub const default_h3_style: Style = .{
        .fg = .{ .rgb = 0xFFE066 },
        .bold = true,
    };
    pub const default_list_marker_style: Style = .{
        .fg = .{ .rgb = 0x38E8FF },
        .bold = true,
    };
    pub const default_quote_bar_style: Style = .{
        .fg = .{ .rgb = 0x6E7F91 },
    };
    pub const default_quote_style: Style = .{
        .fg = .{ .rgb = 0x9BAAC0 },
        .dim = true,
        .italic = true,
    };
    pub const default_rule_style: Style = .{
        .fg = .{ .rgb = 0x6E7F91 },
        .dim = true,
    };
    pub const default_inline_code_style: Style = .{
        .fg = .{ .rgb = 0x7CFC6E },
        .bg = .{ .rgb = 0x1E2631 },
    };
    pub const default_code_gutter_style: Style = .{
        .fg = .{ .rgb = 0x6E7F91 },
        .dim = true,
    };

    pub const Options = struct {
        text_style: Style = .{},
        h1_style: Style = default_h1_style,
        h2_style: Style = default_h2_style,
        h3_style: Style = default_h3_style,
        list_marker_style: Style = default_list_marker_style,
        quote_bar_style: Style = default_quote_bar_style,
        quote_style: Style = default_quote_style,
        rule_style: Style = default_rule_style,
        inline_code_style: Style = default_inline_code_style,
        code_gutter_style: Style = default_code_gutter_style,
        syntax_theme: SyntaxTheme = SyntaxTheme.default,
    };

    /// Create a Markdown viewer over a borrowed `source` slice.
    pub fn init(source: []const u8, opts: Options) Markdown {
        return .{
            .source = source,
            .text_style = opts.text_style,
            .h1_style = opts.h1_style,
            .h2_style = opts.h2_style,
            .h3_style = opts.h3_style,
            .list_marker_style = opts.list_marker_style,
            .quote_bar_style = opts.quote_bar_style,
            .quote_style = opts.quote_style,
            .rule_style = opts.rule_style,
            .inline_code_style = opts.inline_code_style,
            .code_gutter_style = opts.code_gutter_style,
            .syntax_theme = opts.syntax_theme,
        };
    }

    pub fn localWidget(self: *const Markdown) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
        };
    }

    /// LayoutNode with grow width and fit height (reflows automatically on Clay Pass 2).
    pub fn node(self: *const Markdown) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .fit = .{} } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    /// LayoutNode with explicit sizing.
    pub fn nodeSized(self: *const Markdown, sizing: Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    /// Preferred unwrapped width (longest rendered line in UTF-8 columns).
    pub fn measureWidth(self: *const Markdown) u16 {
        if (self.source.len == 0) return 0;

        var max_cols: usize = 0;
        var in_fence = false;
        var fence_len: usize = 0;
        var span_buf: [256]InlineSpan = undefined;

        var iter = LineIter.init(self.source);
        while (iter.next()) |line| {
            if (in_fence) {
                if (isClosingFence(line, fence_len)) {
                    in_fence = false;
                    continue;
                }
                const w = 2 + utf8Cols(line);
                max_cols = @max(max_cols, w);
                continue;
            }

            if (parseOpeningFence(line)) |fence| {
                in_fence = true;
                fence_len = fence.backticks;
                continue;
            }

            if (isBlankLine(line)) continue;

            if (isHorizontalRule(line)) {
                max_cols = @max(max_cols, 3);
                continue;
            }

            if (parseHeading(line)) |h| {
                const spans = parseInlineSpans(h.text, &span_buf);
                max_cols = @max(max_cols, spansColCount(spans));
                continue;
            }

            if (parseBlockquote(line)) |q| {
                const spans = parseInlineSpans(q, &span_buf);
                max_cols = @max(max_cols, 2 + spansColCount(spans));
                continue;
            }

            if (parseUnorderedList(line)) |ul| {
                const spans = parseInlineSpans(ul.text, &span_buf);
                max_cols = @max(max_cols, ul.indent + 2 + spansColCount(spans));
                continue;
            }

            if (parseOrderedList(line)) |ol| {
                const spans = parseInlineSpans(ol.text, &span_buf);
                max_cols = @max(max_cols, ol.indent + ol.marker.len + spansColCount(spans));
                continue;
            }

            const spans = parseInlineSpans(line, &span_buf);
            max_cols = @max(max_cols, spansColCount(spans));
        }

        return @intCast(@min(max_cols, 65535));
    }

    /// Exact wrapped line count at `available_width` (for Clay Pass 2 reflow & ScrollView).
    pub fn measureHeight(self: *const Markdown, available_width: u16) u16 {
        if (available_width == 0 or self.source.len == 0) return 0;

        var sink: Sink = .{
            .commands = null,
            .allocator = null,
            .width = available_width,
            .max_rows = std.math.maxInt(u16),
        };
        // Measuring never allocates, so errors are unreachable.
        self.processDocument(&sink) catch unreachable;
        return @intCast(@min(sink.row_count, 65535));
    }

    fn getPreferredWidth(ptr: *anyopaque) u16 {
        const self: *const Markdown = @ptrCast(@alignCast(ptr));
        return self.measureWidth();
    }

    fn getPreferredHeight(ptr: *anyopaque, width: u16) u16 {
        const self: *const Markdown = @ptrCast(@alignCast(ptr));
        return self.measureHeight(width);
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const self: *const Markdown = @ptrCast(@alignCast(ptr));
        var commands: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer commands.deinit(allocator);

        if (size.w == 0 or size.h == 0 or self.source.len == 0) {
            return commands.toOwnedSlice(allocator);
        }

        var sink: Sink = .{
            .commands = &commands,
            .allocator = allocator,
            .width = size.w,
            .max_rows = size.h,
        };
        try self.processDocument(&sink);
        return commands.toOwnedSlice(allocator);
    }

    // -------------------------------------------------------------------------
    // Core Shared Document Layout & Rendering Pipeline
    // -------------------------------------------------------------------------

    const Sink = struct {
        commands: ?*std.ArrayListUnmanaged(DrawCommand),
        allocator: ?Allocator,
        width: u16,
        max_rows: u16,
        row_count: usize = 0,

        fn isRendering(self: *const Sink) bool {
            return self.commands != null;
        }

        fn isFull(self: *const Sink) bool {
            return self.commands != null and self.row_count >= self.max_rows;
        }

        fn appendCmd(self: *Sink, cmd: DrawCommand) !void {
            if (self.commands) |cmds| {
                try cmds.append(self.allocator.?, cmd);
            }
        }
    };

    const PrefixSpec = struct {
        indent: usize = 0,
        marker: []const u8 = "",
        marker_cols: usize = 0,
        marker_style: Style = .{},
        repeat_marker_on_wrap: bool = false,

        fn totalCols(self: PrefixSpec) usize {
            return self.indent + self.marker_cols;
        }
    };

    fn processDocument(self: *const Markdown, sink: *Sink) !void {
        var in_fence = false;
        var fence_len: usize = 0;
        var code_lang: syntax.Language = .plain;

        var span_buf: [256]InlineSpan = undefined;
        var tok_buf: [256]syntax.Token = undefined;

        var iter = LineIter.init(self.source);
        while (iter.next()) |line| {
            if (sink.isFull()) break;

            if (in_fence) {
                if (isClosingFence(line, fence_len)) {
                    in_fence = false;
                    continue;
                }
                try self.emitCodeLine(sink, line, code_lang, &tok_buf);
                continue;
            }

            if (parseOpeningFence(line)) |fence| {
                in_fence = true;
                fence_len = fence.backticks;
                code_lang = fence.lang;
                continue;
            }

            if (isBlankLine(line)) {
                sink.row_count += 1;
                continue;
            }

            if (isHorizontalRule(line)) {
                try self.emitHorizontalRule(sink);
                continue;
            }

            if (parseHeading(line)) |h| {
                const style = switch (h.level) {
                    1 => self.h1_style,
                    2 => self.h2_style,
                    else => self.h3_style,
                };
                const spans = parseInlineSpans(h.text, &span_buf);
                try self.emitWrappedSpans(sink, spans, style, .{});
                continue;
            }

            if (parseBlockquote(line)) |q| {
                const spans = parseInlineSpans(q, &span_buf);
                try self.emitWrappedSpans(sink, spans, self.quote_style, .{
                    .indent = 0,
                    .marker = BAR_PREFIX,
                    .marker_cols = 2,
                    .marker_style = self.quote_bar_style,
                    .repeat_marker_on_wrap = true,
                });
                continue;
            }

            if (parseUnorderedList(line)) |ul| {
                const spans = parseInlineSpans(ul.text, &span_buf);
                try self.emitWrappedSpans(sink, spans, self.text_style, .{
                    .indent = ul.indent,
                    .marker = BULLET_PREFIX,
                    .marker_cols = 2,
                    .marker_style = self.list_marker_style,
                    .repeat_marker_on_wrap = false,
                });
                continue;
            }

            if (parseOrderedList(line)) |ol| {
                const spans = parseInlineSpans(ol.text, &span_buf);
                try self.emitWrappedSpans(sink, spans, self.text_style, .{
                    .indent = ol.indent,
                    .marker = ol.marker,
                    .marker_cols = ol.marker.len,
                    .marker_style = self.list_marker_style,
                    .repeat_marker_on_wrap = false,
                });
                continue;
            }

            const spans = parseInlineSpans(line, &span_buf);
            try self.emitWrappedSpans(sink, spans, self.text_style, .{});
        }
    }

    fn emitHorizontalRule(self: *const Markdown, sink: *Sink) !void {
        if (sink.isFull()) return;
        const row = sink.row_count;
        sink.row_count += 1;

        if (!sink.isRendering()) return;

        try sink.appendCmd(.{ .move_cursor = .{ .x = 0, .y = @intCast(row) } });
        const styled = !self.rule_style.isEmpty();
        if (styled) {
            try sink.appendCmd(.{ .set_style = self.rule_style });
        }

        var rem: usize = sink.width;
        while (rem > 0) {
            const chunk = @min(rem, 256);
            try sink.appendCmd(.{ .draw_text = .{ .text = RULE_CHARS[0 .. chunk * RULE_UNIT.len] } });
            rem -= chunk;
        }

        if (styled) {
            try sink.appendCmd(.reset_attributes);
        }
    }

    fn emitCodeLine(
        self: *const Markdown,
        sink: *Sink,
        line: []const u8,
        lang: syntax.Language,
        tok_buf: []syntax.Token,
    ) !void {
        if (sink.isFull()) return;
        const row = sink.row_count;
        sink.row_count += 1;

        if (!sink.isRendering()) return;

        const use_gutter = sink.width > 2;
        const content_width: usize = if (use_gutter) sink.width - 2 else sink.width;

        try sink.appendCmd(.{ .move_cursor = .{ .x = 0, .y = @intCast(row) } });

        var current_style: Style = .{};
        if (use_gutter) {
            try transitionStyle(sink, &current_style, self.code_gutter_style);
            try sink.appendCmd(.{ .draw_text = .{ .text = BAR_PREFIX } });
        }

        if (line.len > 0 and content_width > 0) {
            const tokens = syntax.tokenizeLine(lang, line, tok_buf);
            var cols_used: usize = 0;
            var last_end: usize = 0;

            for (tokens) |tok| {
                if (cols_used >= content_width) break;
                if (tok.start >= tok.end or tok.end > line.len) continue;
                last_end = tok.end;

                const seg = line[tok.start..tok.end];
                const fit = utf8PrefixForCols(seg, content_width - cols_used);
                if (fit.bytes == 0) break;

                const st = self.syntax_theme.styleFor(tok.kind);
                try transitionStyle(sink, &current_style, st);
                try sink.appendCmd(.{ .draw_text = .{ .text = seg[0..fit.bytes] } });
                cols_used += fit.cols;
            }

            // If token buffer filled up before end of line, emit remaining tail in plain style.
            if (cols_used < content_width and last_end < line.len) {
                const tail = line[last_end..];
                const fit = utf8PrefixForCols(tail, content_width - cols_used);
                if (fit.bytes > 0) {
                    const st = self.syntax_theme.styleFor(.plain);
                    try transitionStyle(sink, &current_style, st);
                    try sink.appendCmd(.{ .draw_text = .{ .text = tail[0..fit.bytes] } });
                }
            }
        }

        if (!current_style.isEmpty()) {
            try sink.appendCmd(.reset_attributes);
        }
    }

    fn emitWrappedSpans(
        self: *const Markdown,
        sink: *Sink,
        spans: []const InlineSpan,
        base_style: Style,
        prefix: PrefixSpec,
    ) !void {
        const width: usize = sink.width;
        const raw_prefix_cols = prefix.totalCols();
        const use_prefix = raw_prefix_cols > 0 and raw_prefix_cols < width;
        const content_width: usize = if (use_prefix) width - raw_prefix_cols else width;

        // Empty content line (e.g., empty quote `>` or empty list item `- `).
        var start_pos = normalizePos(spans, .{ .span = 0, .off = 0 });
        if (isAtEnd(spans, start_pos)) {
            if (sink.isFull()) return;
            const row = sink.row_count;
            sink.row_count += 1;
            if (sink.isRendering() and use_prefix) {
                try sink.appendCmd(.{ .move_cursor = .{ .x = 0, .y = @intCast(row) } });
                var cur_style: Style = .{};
                try emitPrefix(sink, &cur_style, prefix, true);
                if (!cur_style.isEmpty()) {
                    try sink.appendCmd(.reset_attributes);
                }
            }
            return;
        }

        var is_first_line = true;
        while (!isAtEnd(spans, start_pos)) {
            if (sink.isFull()) break;

            // Scan forward up to `content_width` columns to find a clean wrap boundary.
            var cur = start_pos;
            var cols: usize = 0;
            var last_space: ?SpanPos = null;

            while (cols < content_width and !isAtEnd(spans, cur)) {
                if (cols > 0 and peekByte(spans, cur) == ' ') {
                    last_space = cur;
                }
                cur = advanceOneCp(spans, cur);
                cols += 1;
            }

            var line_end: SpanPos = undefined;
            var next_pos: SpanPos = undefined;

            if (isAtEnd(spans, cur)) {
                line_end = cur;
                next_pos = cur;
            } else if (peekByte(spans, cur) == ' ') {
                line_end = cur;
                next_pos = skipSpaces(spans, cur);
            } else if (last_space) |sp| {
                line_end = sp;
                next_pos = skipSpaces(spans, sp);
            } else {
                // Single word wider than content_width: hard-break at column boundary.
                line_end = cur;
                next_pos = cur;
            }

            const row = sink.row_count;
            sink.row_count += 1;

            if (sink.isRendering()) {
                try sink.appendCmd(.{ .move_cursor = .{ .x = 0, .y = @intCast(row) } });
                var cur_style: Style = .{};

                if (use_prefix) {
                    try emitPrefix(sink, &cur_style, prefix, is_first_line);
                }

                try self.emitSpanRange(sink, &cur_style, spans, start_pos, line_end, base_style);

                if (!cur_style.isEmpty()) {
                    try sink.appendCmd(.reset_attributes);
                }
            }

            start_pos = next_pos;
            is_first_line = false;
        }
    }

    fn emitPrefix(sink: *Sink, cur_style: *Style, prefix: PrefixSpec, is_first_line: bool) !void {
        if (is_first_line or prefix.repeat_marker_on_wrap) {
            if (prefix.indent > 0) {
                try transitionStyle(sink, cur_style, .{});
                try emitSpaces(sink, prefix.indent);
            }
            if (prefix.marker.len > 0) {
                try transitionStyle(sink, cur_style, prefix.marker_style);
                try sink.appendCmd(.{ .draw_text = .{ .text = prefix.marker } });
            }
        } else {
            // Hanging indent matching `indent + marker_cols`.
            const hang = prefix.totalCols();
            if (hang > 0) {
                try transitionStyle(sink, cur_style, .{});
                try emitSpaces(sink, hang);
            }
        }
    }

    fn emitSpaces(sink: *Sink, count: usize) !void {
        var rem = count;
        while (rem > 0) {
            const chunk = @min(rem, SPACES.len);
            try sink.appendCmd(.{ .draw_text = .{ .text = SPACES[0..chunk] } });
            rem -= chunk;
        }
    }

    fn emitSpanRange(
        self: *const Markdown,
        sink: *Sink,
        cur_style: *Style,
        spans: []const InlineSpan,
        start: SpanPos,
        end: SpanPos,
        base_style: Style,
    ) !void {
        var s = start.span;
        while (s < spans.len) : (s += 1) {
            if (s > end.span) break;
            const seg_start: usize = if (s == start.span) start.off else 0;
            const seg_end: usize = if (s == end.span) end.off else spans[s].text.len;
            if (seg_start < seg_end) {
                const st = self.resolveInlineStyle(base_style, spans[s].kind);
                try transitionStyle(sink, cur_style, st);
                try sink.appendCmd(.{ .draw_text = .{ .text = spans[s].text[seg_start..seg_end] } });
            }
            if (s == end.span) break;
        }
    }

    fn resolveInlineStyle(self: *const Markdown, base: Style, kind: InlineKind) Style {
        return switch (kind) {
            .plain => base,
            .bold => .{
                .fg = base.fg,
                .bg = base.bg,
                .bold = true,
                .dim = base.dim,
                .italic = base.italic,
                .underline = base.underline,
                .reverse = base.reverse,
            },
            .italic => .{
                .fg = base.fg,
                .bg = base.bg,
                .bold = base.bold,
                .dim = base.dim,
                .italic = true,
                .underline = base.underline,
                .reverse = base.reverse,
            },
            .bold_italic => .{
                .fg = base.fg,
                .bg = base.bg,
                .bold = true,
                .dim = base.dim,
                .italic = true,
                .underline = base.underline,
                .reverse = base.reverse,
            },
            .code => .{
                .fg = self.inline_code_style.fg orelse base.fg,
                .bg = self.inline_code_style.bg orelse base.bg,
                .bold = self.inline_code_style.bold,
                .dim = self.inline_code_style.dim,
                .italic = self.inline_code_style.italic,
                .underline = self.inline_code_style.underline,
                .reverse = self.inline_code_style.reverse,
            },
        };
    }

    fn transitionStyle(sink: *Sink, current: *Style, target: Style) !void {
        if (std.meta.eql(current.*, target)) return;
        if (!current.isEmpty()) {
            try sink.appendCmd(.reset_attributes);
        }
        if (!target.isEmpty()) {
            try sink.appendCmd(.{ .set_style = target });
        }
        current.* = target;
    }
};

// -----------------------------------------------------------------------------
// Line Iterator (CRLF-safe, strips single trailing newline)
// -----------------------------------------------------------------------------

const LineIter = struct {
    src: []const u8,
    pos: usize = 0,

    fn init(src: []const u8) LineIter {
        return .{ .src = src, .pos = 0 };
    }

    fn next(self: *LineIter) ?[]const u8 {
        if (self.pos >= self.src.len) return null;
        const start = self.pos;
        if (std.mem.indexOfScalarPos(u8, self.src, start, '\n')) |nl| {
            self.pos = nl + 1;
            var end = nl;
            if (end > start and self.src[end - 1] == '\r') {
                end -= 1;
            }
            return self.src[start..end];
        }
        self.pos = self.src.len;
        var end = self.src.len;
        if (end > start and self.src[end - 1] == '\r') {
            end -= 1;
        }
        return self.src[start..end];
    }
};

// -----------------------------------------------------------------------------
// Block-Level Parsers
// -----------------------------------------------------------------------------

const FenceInfo = struct {
    backticks: usize,
    lang: syntax.Language,
};

fn parseOpeningFence(line: []const u8) ?FenceInfo {
    var i: usize = 0;
    while (i < line.len and i < 3 and line[i] == ' ') : (i += 1) {}
    const tick_start = i;
    while (i < line.len and line[i] == '`') : (i += 1) {}
    const ticks = i - tick_start;
    if (ticks < 3) return null;

    const info = trimSpaces(line[i..]);
    // CommonMark: backtick fence info string cannot contain backticks.
    if (std.mem.indexOfScalar(u8, info, '`') != null) return null;

    return .{
        .backticks = ticks,
        .lang = parseFenceLanguage(info),
    };
}

fn isClosingFence(line: []const u8, min_ticks: usize) bool {
    var i: usize = 0;
    while (i < line.len and i < 3 and line[i] == ' ') : (i += 1) {}
    const tick_start = i;
    while (i < line.len and line[i] == '`') : (i += 1) {}
    if (i - tick_start < min_ticks) return false;
    while (i < line.len) : (i += 1) {
        if (line[i] != ' ' and line[i] != '\t') return false;
    }
    return true;
}

fn parseFenceLanguage(info: []const u8) syntax.Language {
    if (info.len == 0) return .plain;
    // Extract first identifier token (stop at whitespace, comma, or brace).
    var end: usize = 0;
    while (end < info.len) : (end += 1) {
        const c = info[end];
        if (c == ' ' or c == '\t' or c == ',' or c == '{') break;
    }
    const tag = info[0..end];
    if (tag.len == 0) return .plain;

    if (eqlAsciiIgnoreCase(tag, "zig") or eqlAsciiIgnoreCase(tag, "zon")) return .zig;
    if (eqlAsciiIgnoreCase(tag, "rust") or eqlAsciiIgnoreCase(tag, "rs")) return .rust;
    if (eqlAsciiIgnoreCase(tag, "python") or eqlAsciiIgnoreCase(tag, "py") or eqlAsciiIgnoreCase(tag, "py3")) return .python;
    if (eqlAsciiIgnoreCase(tag, "json") or eqlAsciiIgnoreCase(tag, "jsonc")) return .json;
    if (eqlAsciiIgnoreCase(tag, "markdown") or eqlAsciiIgnoreCase(tag, "md") or eqlAsciiIgnoreCase(tag, "mdx")) return .markdown;
    if (eqlAsciiIgnoreCase(tag, "sh") or
        eqlAsciiIgnoreCase(tag, "shell") or
        eqlAsciiIgnoreCase(tag, "bash") or
        eqlAsciiIgnoreCase(tag, "zsh") or
        eqlAsciiIgnoreCase(tag, "fish") or
        eqlAsciiIgnoreCase(tag, "ksh"))
    {
        return .shell;
    }
    return .plain;
}

fn isBlankLine(line: []const u8) bool {
    for (line) |c| {
        if (c != ' ' and c != '\t') return false;
    }
    return true;
}

fn isHorizontalRule(line: []const u8) bool {
    const trimmed = trimSpaces(line);
    if (trimmed.len < 3) return false;
    const ch = trimmed[0];
    if (ch != '-' and ch != '*' and ch != '_') return false;
    var count: usize = 0;
    for (trimmed) |c| {
        if (c == ch) {
            count += 1;
        } else if (c != ' ' and c != '\t') {
            return false;
        }
    }
    return count >= 3;
}

const Heading = struct {
    level: u8,
    text: []const u8,
};

fn parseHeading(line: []const u8) ?Heading {
    var i: usize = 0;
    while (i < line.len and i < 3 and line[i] == ' ') : (i += 1) {}
    const hash_start = i;
    while (i < line.len and line[i] == '#') : (i += 1) {}
    const level = i - hash_start;
    if (level == 0 or level > 6) return null;
    if (i < line.len and line[i] != ' ' and line[i] != '\t') return null;
    while (i < line.len and (line[i] == ' ' or line[i] == '\t')) : (i += 1) {}
    return .{
        .level = @intCast(level),
        .text = line[i..],
    };
}

fn parseBlockquote(line: []const u8) ?[]const u8 {
    var i: usize = 0;
    while (i < line.len and i < 3 and line[i] == ' ') : (i += 1) {}
    if (i >= line.len or line[i] != '>') return null;
    i += 1;
    if (i < line.len and line[i] == ' ') i += 1;
    return line[i..];
}

const UnorderedItem = struct {
    indent: usize,
    text: []const u8,
};

fn parseUnorderedList(line: []const u8) ?UnorderedItem {
    var i: usize = 0;
    while (i < line.len and i < 6 and line[i] == ' ') : (i += 1) {}
    if (i + 1 >= line.len) return null;
    const c = line[i];
    if (c != '-' and c != '*' and c != '+') return null;
    if (line[i + 1] != ' ') return null;
    return .{
        .indent = i,
        .text = line[i + 2 ..],
    };
}

const OrderedItem = struct {
    indent: usize,
    marker: []const u8, // e.g. "1. "
    text: []const u8,
};

fn parseOrderedList(line: []const u8) ?OrderedItem {
    var i: usize = 0;
    while (i < line.len and i < 6 and line[i] == ' ') : (i += 1) {}
    const num_start = i;
    while (i < line.len and line[i] >= '0' and line[i] <= '9') : (i += 1) {}
    const digits = i - num_start;
    if (digits == 0 or digits > 9) return null;
    if (i + 1 >= line.len) return null;
    if (line[i] != '.' or line[i + 1] != ' ') return null;
    return .{
        .indent = num_start,
        .marker = line[num_start .. i + 2],
        .text = line[i + 2 ..],
    };
}

// -----------------------------------------------------------------------------
// Inline Formatting Parser (Zero-Allocation, Subslices of Source)
// -----------------------------------------------------------------------------

const InlineKind = enum {
    plain,
    bold,
    italic,
    bold_italic,
    code,
};

const InlineSpan = struct {
    text: []const u8,
    kind: InlineKind,
};

fn parseInlineSpans(line: []const u8, out_buf: []InlineSpan) []InlineSpan {
    if (line.len == 0 or out_buf.len == 0) return out_buf[0..0];

    var len: usize = 0;
    var plain_start: usize = 0;
    var i: usize = 0;

    while (i < line.len) {
        // Reserve last slot for fallback plain remainder if span buffer fills up.
        if (len + 2 >= out_buf.len) {
            break;
        }

        const c = line[i];

        // Inline code: `...`
        if (c == '`') {
            if (std.mem.indexOfScalarPos(u8, line, i + 1, '`')) |close| {
                if (close > i + 1) {
                    if (i > plain_start) {
                        out_buf[len] = .{ .text = line[plain_start..i], .kind = .plain };
                        len += 1;
                    }
                    out_buf[len] = .{ .text = line[i + 1 .. close], .kind = .code };
                    len += 1;
                    i = close + 1;
                    plain_start = i;
                    continue;
                }
            }
            i += 1;
            continue;
        }

        // Bold+italic: ***...***
        if (c == '*' and i + 2 < line.len and line[i + 1] == '*' and line[i + 2] == '*') {
            if (findTripleStarClose(line, i + 3)) |close| {
                if (i > plain_start) {
                    out_buf[len] = .{ .text = line[plain_start..i], .kind = .plain };
                    len += 1;
                }
                out_buf[len] = .{ .text = line[i + 3 .. close], .kind = .bold_italic };
                len += 1;
                i = close + 3;
                plain_start = i;
                continue;
            }
            i += 3;
            continue;
        }

        // Bold: **...**
        if (c == '*' and i + 1 < line.len and line[i + 1] == '*') {
            if (findDoubleStarClose(line, i + 2)) |close| {
                if (i > plain_start) {
                    out_buf[len] = .{ .text = line[plain_start..i], .kind = .plain };
                    len += 1;
                }
                out_buf[len] = .{ .text = line[i + 2 .. close], .kind = .bold };
                len += 1;
                i = close + 2;
                plain_start = i;
                continue;
            }
            i += 2;
            continue;
        }

        // Italic: *...*
        if (c == '*') {
            if (findSingleStarClose(line, i + 1)) |close| {
                if (i > plain_start) {
                    out_buf[len] = .{ .text = line[plain_start..i], .kind = .plain };
                    len += 1;
                }
                out_buf[len] = .{ .text = line[i + 1 .. close], .kind = .italic };
                len += 1;
                i = close + 1;
                plain_start = i;
                continue;
            }
            i += 1;
            continue;
        }

        i += utf8Step(line, i);
    }

    if (plain_start < line.len and len < out_buf.len) {
        out_buf[len] = .{ .text = line[plain_start..], .kind = .plain };
        len += 1;
    }

    return out_buf[0..len];
}

fn findTripleStarClose(line: []const u8, start: usize) ?usize {
    if (start >= line.len or line[start] == ' ') return null;
    var j = start;
    while (j + 2 < line.len) {
        if (line[j] == '*' and line[j + 1] == '*' and line[j + 2] == '*') {
            if (j > start and line[j - 1] != ' ') return j;
        }
        j += utf8Step(line, j);
    }
    return null;
}

fn findDoubleStarClose(line: []const u8, start: usize) ?usize {
    if (start >= line.len or line[start] == ' ') return null;
    var j = start;
    while (j + 1 < line.len) {
        if (line[j] == '*' and line[j + 1] == '*') {
            if (j > start and line[j - 1] != ' ') return j;
        }
        j += utf8Step(line, j);
    }
    return null;
}

fn findSingleStarClose(line: []const u8, start: usize) ?usize {
    if (start >= line.len or line[start] == ' ' or line[start] == '*') return null;
    var j = start;
    while (j < line.len) {
        if (line[j] == '*') {
            // Skip `**` when scanning for a single `*`.
            if (j + 1 < line.len and line[j + 1] == '*') {
                j += 2;
                continue;
            }
            if (j > start and line[j - 1] != ' ') return j;
        }
        j += utf8Step(line, j);
    }
    return null;
}

// -----------------------------------------------------------------------------
// Span Cursor & UTF-8 Safe Column Helpers
// -----------------------------------------------------------------------------

const SpanPos = struct {
    span: usize,
    off: usize,
};

fn normalizePos(spans: []const InlineSpan, pos: SpanPos) SpanPos {
    var p = pos;
    while (p.span < spans.len and p.off >= spans[p.span].text.len) {
        p.span += 1;
        p.off = 0;
    }
    return p;
}

fn isAtEnd(spans: []const InlineSpan, pos: SpanPos) bool {
    return normalizePos(spans, pos).span >= spans.len;
}

fn peekByte(spans: []const InlineSpan, pos: SpanPos) u8 {
    const p = normalizePos(spans, pos);
    return spans[p.span].text[p.off];
}

fn advanceOneCp(spans: []const InlineSpan, pos: SpanPos) SpanPos {
    const p = normalizePos(spans, pos);
    if (p.span >= spans.len) return p;
    const step = utf8Step(spans[p.span].text, p.off);
    return normalizePos(spans, .{ .span = p.span, .off = p.off + step });
}

fn skipSpaces(spans: []const InlineSpan, pos: SpanPos) SpanPos {
    var p = normalizePos(spans, pos);
    while (p.span < spans.len and spans[p.span].text[p.off] == ' ') {
        p = normalizePos(spans, .{ .span = p.span, .off = p.off + 1 });
    }
    return p;
}

fn spansColCount(spans: []const InlineSpan) usize {
    var total: usize = 0;
    for (spans) |sp| {
        total += utf8Cols(sp.text);
    }
    return total;
}

/// Safe UTF-8 step length at `slice[pos]`: returns 2..4 for valid multi-byte
/// sequences, or 1 for ASCII or malformed/truncated bytes. Never panics.
fn utf8Step(slice: []const u8, pos: usize) usize {
    if (pos >= slice.len) return 0;
    const b = slice[pos];
    if (b < 0x80) return 1;
    const expected: usize = if ((b & 0xE0) == 0xC0)
        2
    else if ((b & 0xF0) == 0xE0)
        3
    else if ((b & 0xF8) == 0xF0)
        4
    else
        1;
    if (pos + expected > slice.len) return 1;
    var k: usize = 1;
    while (k < expected) : (k += 1) {
        if ((slice[pos + k] & 0xC0) != 0x80) return 1;
    }
    return expected;
}

fn utf8Cols(slice: []const u8) usize {
    var cols: usize = 0;
    var i: usize = 0;
    while (i < slice.len) {
        i += utf8Step(slice, i);
        cols += 1;
    }
    return cols;
}

const PrefixFit = struct {
    bytes: usize,
    cols: usize,
};

fn utf8PrefixForCols(slice: []const u8, max_cols: usize) PrefixFit {
    var bytes: usize = 0;
    var cols: usize = 0;
    while (bytes < slice.len and cols < max_cols) {
        const step = utf8Step(slice, bytes);
        if (step == 0) break;
        bytes += step;
        cols += 1;
    }
    return .{ .bytes = bytes, .cols = cols };
}

fn trimSpaces(s: []const u8) []const u8 {
    var start: usize = 0;
    while (start < s.len and (s[start] == ' ' or s[start] == '\t')) : (start += 1) {}
    var end: usize = s.len;
    while (end > start and (s[end - 1] == ' ' or s[end - 1] == '\t')) : (end -= 1) {}
    return s[start..end];
}

fn eqlAsciiIgnoreCase(a: []const u8, b: []const u8) bool {
    if (a.len != b.len) return false;
    for (a, b) |ca, cb| {
        const la = if (ca >= 'A' and ca <= 'Z') ca + 32 else ca;
        const lb = if (cb >= 'A' and cb <= 'Z') cb + 32 else cb;
        if (la != lb) return false;
    }
    return true;
}

// -----------------------------------------------------------------------------
// Unit Tests
// -----------------------------------------------------------------------------

fn countRenderedRows(cmds: []const DrawCommand) u16 {
    var max_y: ?u16 = null;
    for (cmds) |cmd| {
        if (cmd == .move_cursor) {
            if (max_y) |m| {
                max_y = @max(m, cmd.move_cursor.y);
            } else {
                max_y = cmd.move_cursor.y;
            }
        }
    }
    return if (max_y) |m| m + 1 else 0;
}

test "Markdown headings H1, H2, H3 render bold with distinct accent styles" {
    const src =
        \\# Heading One
        \\## Heading Two
        \\### Heading Three
    ;
    const md = Markdown.init(src, .{});
    try std.testing.expectEqual(@as(u16, 3), md.measureHeight(40));
    try std.testing.expectEqual(@as(u16, 3), md.localWidget().getPreferredHeight(40));

    const cmds = try md.localWidget().view(.{ .w = 40, .h = 10 }, std.testing.allocator);
    defer std.testing.allocator.free(cmds);

    var cur_style: Style = .{};
    var saw_h1 = false;
    var saw_h2 = false;
    var saw_h3 = false;
    var h1_style: Style = .{};
    var h2_style: Style = .{};
    var h3_style: Style = .{};

    for (cmds) |cmd| {
        switch (cmd) {
            .set_style => |s| cur_style = s,
            .reset_attributes => cur_style = .{},
            .draw_text => |t| {
                if (std.mem.eql(u8, t.text, "Heading One")) {
                    saw_h1 = true;
                    h1_style = cur_style;
                } else if (std.mem.eql(u8, t.text, "Heading Two")) {
                    saw_h2 = true;
                    h2_style = cur_style;
                } else if (std.mem.eql(u8, t.text, "Heading Three")) {
                    saw_h3 = true;
                    h3_style = cur_style;
                }
            },
            else => {},
        }
    }

    try std.testing.expect(saw_h1 and saw_h2 and saw_h3);
    try std.testing.expect(h1_style.bold and h2_style.bold and h3_style.bold);
    try std.testing.expect(!std.meta.eql(h1_style.fg, h2_style.fg));
    try std.testing.expect(!std.meta.eql(h2_style.fg, h3_style.fg));
}

test "Markdown unordered and ordered lists with hanging indent" {
    const src =
        \\- Alpha beta gamma delta
        \\* Second bullet
        \\1. First numbered item wraps cleanly
        \\2. Second numbered
    ;
    const md = Markdown.init(src, .{});
    const w: u16 = 16;
    const h = md.measureHeight(w);
    try std.testing.expect(h >= 6);

    const cmds = try md.localWidget().view(.{ .w = w, .h = h }, std.testing.allocator);
    defer std.testing.allocator.free(cmds);

    var saw_bullet = false;
    var saw_num1 = false;
    var saw_num2 = false;
    var saw_hanging_spaces = false;
    var cur_y: u16 = 0;

    for (cmds) |cmd| {
        switch (cmd) {
            .move_cursor => |p| cur_y = p.y,
            .draw_text => |t| {
                if (std.mem.eql(u8, t.text, BULLET_PREFIX)) saw_bullet = true;
                if (std.mem.eql(u8, t.text, "1. ")) saw_num1 = true;
                if (std.mem.eql(u8, t.text, "2. ")) saw_num2 = true;
                // Wrapped continuation of "- Alpha beta gamma delta" at y=1 has 2-space hanging indent
                if (cur_y == 1 and std.mem.eql(u8, t.text, "  ")) saw_hanging_spaces = true;
            },
            else => {},
        }
    }

    try std.testing.expect(saw_bullet);
    try std.testing.expect(saw_num1);
    try std.testing.expect(saw_num2);
    try std.testing.expect(saw_hanging_spaces);
    try std.testing.expectEqual(h, countRenderedRows(cmds));
}

test "Markdown blockquotes and horizontal rules" {
    const src =
        \\> Quoted thought that wraps
        \\---
        \\***
        \\___
    ;
    const md = Markdown.init(src, .{});
    const w: u16 = 16;
    const h = md.measureHeight(w);
    // Quote wraps to 2 lines ("Quoted thought", "that wraps") + 3 horizontal rules = 5
    try std.testing.expectEqual(@as(u16, 5), h);

    const cmds = try md.localWidget().view(.{ .w = w, .h = h }, std.testing.allocator);
    defer std.testing.allocator.free(cmds);

    var bar_count: usize = 0;
    var rule_rows: usize = 0;
    var saw_quote_dim_italic = false;
    var cur_style: Style = .{};

    for (cmds) |cmd| {
        switch (cmd) {
            .set_style => |s| cur_style = s,
            .reset_attributes => cur_style = .{},
            .draw_text => |t| {
                if (std.mem.eql(u8, t.text, BAR_PREFIX)) bar_count += 1;
                if (std.mem.eql(u8, t.text, "Quoted thought") and cur_style.dim and cur_style.italic) {
                    saw_quote_dim_italic = true;
                }
                if (std.mem.startsWith(u8, t.text, RULE_UNIT)) {
                    try std.testing.expectEqual(@as(usize, w) * RULE_UNIT.len, t.text.len);
                    rule_rows += 1;
                }
            },
            else => {},
        }
    }

    try std.testing.expectEqual(@as(usize, 2), bar_count);
    try std.testing.expect(saw_quote_dim_italic);
    try std.testing.expectEqual(@as(usize, 3), rule_rows);
}

test "Markdown inline bold, italic, and inline code formatting" {
    const src = "Use **bold**, *italic*, and `fn main()` here.";
    const md = Markdown.init(src, .{});

    const cmds = try md.localWidget().view(.{ .w = 80, .h = 5 }, std.testing.allocator);
    defer std.testing.allocator.free(cmds);

    var cur_style: Style = .{};
    var saw_bold = false;
    var saw_italic = false;
    var saw_code = false;

    for (cmds) |cmd| {
        switch (cmd) {
            .set_style => |s| cur_style = s,
            .reset_attributes => cur_style = .{},
            .draw_text => |t| {
                if (std.mem.eql(u8, t.text, "bold") and cur_style.bold) saw_bold = true;
                if (std.mem.eql(u8, t.text, "italic") and cur_style.italic) saw_italic = true;
                if (std.mem.eql(u8, t.text, "fn main()") and cur_style.fg != null and cur_style.bg != null) {
                    saw_code = true;
                }
            },
            else => {},
        }
    }

    try std.testing.expect(saw_bold);
    try std.testing.expect(saw_italic);
    try std.testing.expect(saw_code);
}

test "Markdown fenced Zig code block emits syntax-highlighted set_style and draw_text" {
    const src =
        \\```zig
        \\const x: u32 = 42; // answer
        \\pub fn add(a: u32, b: u32) u32 { return a + b; }
        \\```
    ;
    const md = Markdown.init(src, .{});
    try std.testing.expectEqual(@as(u16, 2), md.measureHeight(60));

    const cmds = try md.localWidget().view(.{ .w = 60, .h = 10 }, std.testing.allocator);
    defer std.testing.allocator.free(cmds);

    const kw_style = SyntaxTheme.default.styleFor(.keyword);
    const ty_style = SyntaxTheme.default.styleFor(.type_name);
    const num_style = SyntaxTheme.default.styleFor(.number);
    const cmt_style = SyntaxTheme.default.styleFor(.comment);

    var cur_style: Style = .{};
    var gutter_count: usize = 0;
    var saw_const_kw = false;
    var saw_u32_type = false;
    var saw_42_num = false;
    var saw_comment = false;

    for (cmds) |cmd| {
        switch (cmd) {
            .set_style => |s| cur_style = s,
            .reset_attributes => cur_style = .{},
            .draw_text => |t| {
                if (std.mem.eql(u8, t.text, BAR_PREFIX)) gutter_count += 1;
                if (std.mem.eql(u8, t.text, "const") and std.meta.eql(cur_style, kw_style)) saw_const_kw = true;
                if (std.mem.eql(u8, t.text, "u32") and std.meta.eql(cur_style, ty_style)) saw_u32_type = true;
                if (std.mem.eql(u8, t.text, "42") and std.meta.eql(cur_style, num_style)) saw_42_num = true;
                if (std.mem.eql(u8, t.text, "// answer") and std.meta.eql(cur_style, cmt_style)) saw_comment = true;
            },
            else => {},
        }
    }

    try std.testing.expectEqual(@as(usize, 2), gutter_count);
    try std.testing.expect(saw_const_kw);
    try std.testing.expect(saw_u32_type);
    try std.testing.expect(saw_42_num);
    try std.testing.expect(saw_comment);
}

test "Markdown getPreferredHeight matches rendered line count across narrow and wide widths" {
    const src =
        \\# Phosphor Markdown Viewer
        \\
        \\This is a **rich** paragraph with *inline* styles and `code_span()` that wraps cleanly across different viewport widths.
        \\
        \\- First bullet item with enough words to wrap on narrow panes
        \\- Second bullet item
        \\1. First ordered step with **bold** detail
        \\2. Second ordered step
        \\
        \\> A wise blockquote that also wraps onto multiple lines.
        \\
        \\---
        \\
        \\```rust
        \\fn main() {
        \\    println!("hello");
        \\}
        \\```
        \\Tail line
    ;
    const md = Markdown.init(src, .{});

    const widths = [_]u16{ 1, 2, 3, 5, 10, 16, 24, 40, 80, 120 };
    for (widths) |w| {
        const expected_h = md.localWidget().getPreferredHeight(w);
        try std.testing.expect(expected_h > 0);
        const cmds = try md.localWidget().view(.{ .w = w, .h = expected_h + 10 }, std.testing.allocator);
        defer std.testing.allocator.free(cmds);
        // Last line ("Tail line") is non-blank, so max rendered y + 1 must equal expected_h exactly.
        try std.testing.expectEqual(expected_h, countRenderedRows(cmds));
    }
}

test "Markdown Clay Pass 2 reflow height inside vbox layout" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const md = Markdown.init("# Hi\n\none two three four five", .{});
    const footer = LayoutNode.text("FOOTER");
    const children = [_]LayoutNode{ md.node(), footer };
    const root = LayoutNode.vbox(&children);

    const expected_h = md.measureHeight(10);
    const res = try layout.renderTreeWithPositions(&root, .{ .x = 0, .y = 0, .w = 10, .h = 20 }, arena.allocator());
    try std.testing.expectEqual(@as(usize, 1), res.widget_positions.len);
    try std.testing.expectEqual(expected_h, res.widget_positions[0].bounds.h);

    var footer_y: ?u16 = null;
    var last_y: u16 = 0;
    for (res.commands) |cmd| {
        switch (cmd) {
            .move_cursor => |p| last_y = p.y,
            .draw_text => |t| {
                if (std.mem.eql(u8, t.text, "FOOTER")) footer_y = last_y;
            },
            else => {},
        }
    }
    try std.testing.expectEqual(@as(?u16, expected_h), footer_y);
}

test "Markdown unclosed fences, unclosed inline markers, malformed UTF-8, empty source, and 0x0..3x3 sizes" {
    const edge_cases = [_][]const u8{
        "",
        "   \n\t\n",
        "Unclosed **bold and *italic and `code",
        "Empty markers **** ** `` * * 2 * 3 * 4",
        "```zig\nconst unclosed = 1;\nvar still_code = true;",
        "Malformed UTF-8: \xFF\xFE\xC0\x80 **\xE2\x94** `\xF0\x9F`",
        "# \n> \n- \n1. \n---",
    };

    const sizes = [_]LayoutSize{
        .{ .w = 0, .h = 0 },
        .{ .w = 1, .h = 0 },
        .{ .w = 0, .h = 1 },
        .{ .w = 1, .h = 1 },
        .{ .w = 2, .h = 2 },
        .{ .w = 3, .h = 3 },
        .{ .w = 20, .h = 10 },
    };

    for (edge_cases) |src| {
        const md = Markdown.init(src, .{});
        _ = md.measureWidth();
        for (sizes) |sz| {
            _ = md.measureHeight(sz.w);
            const cmds = try md.localWidget().view(sz, std.testing.allocator);
            defer std.testing.allocator.free(cmds);
            if (sz.w == 0 or sz.h == 0 or src.len == 0) {
                try std.testing.expectEqual(@as(usize, 0), cmds.len);
            }
        }
    }
}

test "Markdown inline styles preserved across wrapped lines and inside lists and quotes" {
    const src =
        \\- Item with **very long bold text** here
        \\> Quote with `inline_code` and **strong**
    ;
    const md = Markdown.init(src, .{});
    const w: u16 = 18;
    const h = md.measureHeight(w);
    const cmds = try md.localWidget().view(.{ .w = w, .h = h + 2 }, std.testing.allocator);
    defer std.testing.allocator.free(cmds);

    try std.testing.expectEqual(h, countRenderedRows(cmds));

    var cur_style: Style = .{};
    var bold_segments: usize = 0;
    var saw_quote_code = false;
    var saw_quote_bold = false;

    for (cmds) |cmd| {
        switch (cmd) {
            .set_style => |s| cur_style = s,
            .reset_attributes => cur_style = .{},
            .draw_text => |t| {
                if (cur_style.bold and !std.mem.eql(u8, t.text, BULLET_PREFIX)) {
                    bold_segments += 1;
                }
                if (std.mem.eql(u8, t.text, "inline_code") and cur_style.fg != null and cur_style.bg != null) {
                    saw_quote_code = true;
                }
                if (std.mem.eql(u8, t.text, "strong") and cur_style.bold and cur_style.italic) {
                    saw_quote_bold = true;
                }
            },
            else => {},
        }
    }

    // "very long bold text" wraps across at least 2 lines, both styled bold
    try std.testing.expect(bold_segments >= 2);
    try std.testing.expect(saw_quote_code);
    try std.testing.expect(saw_quote_bold);
}

test "Markdown fenced code blocks across languages, CRLF, and width truncation" {
    const src = "```python\r\ndef hello(x):\r\n    return \"world\"\r\n```\r\n```json\r\n{\"ok\": true}\r\n```\r\n```sh\r\necho 123\r\n```\r\n";
    const md = Markdown.init(src, .{});
    try std.testing.expectEqual(@as(u16, 4), md.measureHeight(40));

    // Narrow width should truncate code lines cleanly to <= width columns without panicking
    const cmds = try md.localWidget().view(.{ .w = 12, .h = 10 }, std.testing.allocator);
    defer std.testing.allocator.free(cmds);

    var row_cols: [4]usize = @splat(0);
    var cur_y: usize = 0;
    for (cmds) |cmd| {
        switch (cmd) {
            .move_cursor => |p| cur_y = p.y,
            .draw_text => |t| {
                if (cur_y < row_cols.len) {
                    row_cols[cur_y] += utf8Cols(t.text);
                }
            },
            else => {},
        }
    }
    for (row_cols) |cols| {
        try std.testing.expect(cols <= 12);
        try std.testing.expect(cols >= 2);
    }
}
