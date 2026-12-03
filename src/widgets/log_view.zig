//! Streaming ANSI log viewer widget (`LogView`) and pure-Zig ANSI SGR parser.
//!
//! Features:
//! - Pure-Zig ANSI SGR parser supporting reset, bold, dim, italic, underline,
//!   reverse, 16-color fg/bg (`30..37`, `40..47`, `90..97`, `100..107`, `39`/`49`),
//!   256-color (`38;5;N`, `48;5;N` mapped cleanly to RGB), and 24-bit TrueColor
//!   (`38;2;R;G;B`, `48;2;R;G;B`).
//! - Safe stripping of non-SGR CSI (`\x1b[...<final>`), OSC (`\x1b]...\x07` / `\x1b\\`),
//!   DCS/PM/APC, and truncated/malformed ESC sequences without panics or infinite loops.
//! - Fixed-capacity ring buffer (`max_lines`, default 512) with explicit allocator,
//!   streaming `appendChunk` supporting partial chunks, `\r\n`, `\n`, and `\r`
//!   carriage-return overwrite for progress bars / build output.
//! - Sticky tail-follow (`follow = true`), scrolling (`scrollBy`, `scrollToBottom`,
//!   `handleKey`), and zero-allocation case-insensitive plain-text filtering.

const std = @import("std");
const Allocator = std.mem.Allocator;
const layout = @import("../layout.zig");
const render_commands = @import("../render_commands.zig");
const scrollbar_mod = @import("scrollbar.zig");
const Key = @import("thermite").terminal.Key;

const LayoutNode = layout.LayoutNode;
const LocalWidgetVTable = layout.LocalWidgetVTable;
const LayoutSize = layout.Size;
const Sizing = layout.Sizing;
const DrawCommand = render_commands.DrawCommand;
const Style = render_commands.Style;
const StyleColor = render_commands.StyleColor;
const Color = render_commands.Color;
const Scrollbar = scrollbar_mod.Scrollbar;

// ─────────────────────────────────────────────────────────────────────────────
// Pure-Zig ANSI SGR Parser
// ─────────────────────────────────────────────────────────────────────────────

/// A styled text segment parsed from an ANSI-encoded line.
/// `text` borrows directly from the input line slice (zero-copy).
pub const AnsiSpan = struct {
    text: []const u8,
    style: Style = .{},
};

const EscapeResult = struct {
    next_pos: usize,
    /// Non-null only for valid SGR (`\x1b[...m`) sequences without private prefixes.
    sgr_params: ?[]const u8 = null,
};

/// Parse/skip one escape sequence starting at `line[pos]` (where `line[pos] == 0x1b`).
/// Strictly guarantees `result.next_pos > pos` for all inputs.
fn parseEscape(line: []const u8, pos: usize) EscapeResult {
    std.debug.assert(pos < line.len and line[pos] == 0x1b);
    if (pos + 1 >= line.len) {
        return .{ .next_pos = line.len };
    }

    const next = line[pos + 1];
    switch (next) {
        '[' => {
            // CSI: ESC [ <params 0x30..0x3F>* <intermediates 0x20..0x2F>* <final 0x40..0x7E>
            var i: usize = pos + 2;
            const param_start = i;
            while (i < line.len and line[i] >= 0x30 and line[i] <= 0x3F) : (i += 1) {}
            const param_end = i;

            const inter_start = i;
            while (i < line.len and line[i] >= 0x20 and line[i] <= 0x2F) : (i += 1) {}
            const has_intermediates = i > inter_start;

            if (i < line.len and line[i] >= 0x40 and line[i] <= 0x7E) {
                const final_byte = line[i];
                const next_pos = i + 1;
                if (final_byte == 'm' and !has_intermediates) {
                    const params = line[param_start..param_end];
                    const is_private = params.len > 0 and params[0] >= '<' and params[0] <= '?';
                    if (!is_private) {
                        return .{ .next_pos = next_pos, .sgr_params = params };
                    }
                }
                return .{ .next_pos = next_pos };
            }
            // Truncated or malformed CSI: consume what we scanned (always >= pos + 2).
            return .{ .next_pos = i };
        },
        ']' => {
            // OSC: ESC ] ... (BEL | ESC \)
            var i: usize = pos + 2;
            while (i < line.len) {
                if (line[i] == 0x07) {
                    return .{ .next_pos = i + 1 };
                }
                if (line[i] == 0x1b and i + 1 < line.len and line[i + 1] == '\\') {
                    return .{ .next_pos = i + 2 };
                }
                i += 1;
            }
            return .{ .next_pos = line.len };
        },
        'P', 'X', '^', '_' => {
            // DCS / SOS / PM / APC: terminated by ST (ESC \)
            var i: usize = pos + 2;
            while (i < line.len) {
                if (line[i] == 0x1b and i + 1 < line.len and line[i + 1] == '\\') {
                    return .{ .next_pos = i + 2 };
                }
                i += 1;
            }
            return .{ .next_pos = line.len };
        },
        0x20...0x2F => {
            // nF escape sequence (e.g. charset designation ESC ( B)
            var i: usize = pos + 2;
            while (i < line.len and line[i] >= 0x20 and line[i] <= 0x2F) : (i += 1) {}
            if (i < line.len and line[i] >= 0x30 and line[i] <= 0x7E) {
                i += 1;
            }
            return .{ .next_pos = i };
        },
        else => {
            if (next >= 0x30 and next <= 0x7E) {
                // Standard 2-byte ESC sequence (e.g. ESC 7, ESC 8, ESC c)
                return .{ .next_pos = pos + 2 };
            }
            // Stray ESC followed by control/non-ASCII byte: skip only the ESC byte.
            return .{ .next_pos = pos + 1 };
        },
    }
}

fn ansiBasicColor(idx: u32) Color {
    return switch (idx) {
        0 => .black,
        1 => .red,
        2 => .green,
        3 => .brown,
        4 => .blue,
        5 => .magenta,
        6 => .cyan,
        7 => .light_gray,
        else => .light_gray,
    };
}

fn ansiBrightColor(idx: u32) Color {
    return switch (idx) {
        0 => .dark_gray,
        1 => .light_red,
        2 => .light_green,
        3 => .yellow,
        4 => .light_blue,
        5 => .light_magenta,
        6 => .light_cyan,
        7 => .white,
        else => .white,
    };
}

/// Map an xterm 256-color palette index (`0..255`) cleanly to 24-bit `StyleColor.rgb`.
pub fn xterm256ToRgb(n: u8) StyleColor {
    if (n < 8) {
        return .{ .rgb = (StyleColor{ .ansi = ansiBasicColor(n) }).toU32() };
    }
    if (n < 16) {
        return .{ .rgb = (StyleColor{ .ansi = ansiBrightColor(n - 8) }).toU32() };
    }
    if (n < 232) {
        const idx = n - 16;
        const r_i = idx / 36;
        const g_i = (idx / 6) % 6;
        const b_i = idx % 6;
        const r: u8 = if (r_i == 0) 0 else 55 + r_i * 40;
        const g: u8 = if (g_i == 0) 0 else 55 + g_i * 40;
        const b: u8 = if (b_i == 0) 0 else 55 + b_i * 40;
        return StyleColor.fromRgb(r, g, b);
    }
    const gray: u8 = 8 + (n - 232) * 10;
    return StyleColor.fromRgb(gray, gray, gray);
}

fn parseDecimalSaturating(slice: []const u8) u32 {
    var val: u32 = 0;
    for (slice) |ch| {
        if (ch < '0' or ch > '9') return std.math.maxInt(u32);
        val = val *| 10 +| @as(u32, ch - '0');
    }
    return val;
}

fn applyColonExtendedColor(style: *Style, group: []const u8) void {
    // Supports ITU T.416 colon forms:
    //   38:5:N / 48:5:N
    //   38:2:R:G:B / 48:2:R:G:B
    //   38:2:<colorspace>:R:G:B / 48:2:<colorspace>:R:G:B
    var parts: [6][]const u8 = undefined;
    var count: usize = 0;
    var it = std.mem.splitScalar(u8, group, ':');
    while (it.next()) |p| {
        if (count < parts.len) {
            parts[count] = p;
            count += 1;
        }
    }
    if (count < 3) return;
    const target = parseDecimalSaturating(parts[0]);
    if (target != 38 and target != 48) return;
    const mode = parseDecimalSaturating(parts[1]);

    const color: StyleColor = switch (mode) {
        5 => blk: {
            const n = parseDecimalSaturating(parts[2]);
            if (n > 255) return;
            break :blk xterm256ToRgb(@intCast(n));
        },
        2 => blk: {
            const rgb_start: usize = if (count >= 6) 3 else 2;
            if (rgb_start + 3 > count) return;
            const r = parseDecimalSaturating(parts[rgb_start]);
            const g = parseDecimalSaturating(parts[rgb_start + 1]);
            const b = parseDecimalSaturating(parts[rgb_start + 2]);
            if (r > 255 or g > 255 or b > 255) return;
            break :blk StyleColor.fromRgb(@intCast(r), @intCast(g), @intCast(b));
        },
        else => return,
    };

    if (target == 38) {
        style.fg = color;
    } else {
        style.bg = color;
    }
}

fn applySgrParams(style: *Style, params: []const u8) void {
    if (params.len == 0) {
        style.* = .{};
        return;
    }

    var it = std.mem.splitScalar(u8, params, ';');
    while (it.next()) |tok| {
        if (tok.len == 0) {
            style.* = .{};
            continue;
        }
        if (std.mem.indexOfScalar(u8, tok, ':') != null) {
            applyColonExtendedColor(style, tok);
            continue;
        }

        const code = parseDecimalSaturating(tok);
        switch (code) {
            0 => style.* = .{},
            1 => style.bold = true,
            2 => style.dim = true,
            3 => style.italic = true,
            4 => style.underline = true,
            7 => style.reverse = true,
            22 => {
                style.bold = false;
                style.dim = false;
            },
            23 => style.italic = false,
            24 => style.underline = false,
            27 => style.reverse = false,
            30...37 => style.fg = .{ .ansi = ansiBasicColor(code - 30) },
            39 => style.fg = null,
            40...47 => style.bg = .{ .ansi = ansiBasicColor(code - 40) },
            49 => style.bg = null,
            90...97 => style.fg = .{ .ansi = ansiBrightColor(code - 90) },
            100...107 => style.bg = .{ .ansi = ansiBrightColor(code - 100) },
            38, 48 => {
                const is_fg = (code == 38);
                const mode_tok = it.next() orelse break;
                const mode = parseDecimalSaturating(mode_tok);
                if (mode == 5) {
                    const idx_tok = it.next() orelse break;
                    const n = parseDecimalSaturating(idx_tok);
                    if (n <= 255) {
                        const c = xterm256ToRgb(@intCast(n));
                        if (is_fg) style.fg = c else style.bg = c;
                    }
                } else if (mode == 2) {
                    const r_tok = it.next() orelse break;
                    const g_tok = it.next() orelse break;
                    const b_tok = it.next() orelse break;
                    const r = parseDecimalSaturating(r_tok);
                    const g = parseDecimalSaturating(g_tok);
                    const b = parseDecimalSaturating(b_tok);
                    if (r <= 255 and g <= 255 and b <= 255) {
                        const c = StyleColor.fromRgb(@intCast(r), @intCast(g), @intCast(b));
                        if (is_fg) style.fg = c else style.bg = c;
                    }
                }
            },
            else => {},
        }
    }
}

/// Zero-allocation streaming iterator yielding styled `AnsiSpan` segments from a line.
pub const AnsiSpanIter = struct {
    line: []const u8,
    pos: usize = 0,
    style: Style = .{},

    pub fn init(line: []const u8) AnsiSpanIter {
        return .{ .line = line };
    }

    pub fn next(self: *AnsiSpanIter) ?AnsiSpan {
        while (self.pos < self.line.len) {
            if (self.line[self.pos] == 0x1b) {
                const esc = parseEscape(self.line, self.pos);
                if (esc.sgr_params) |params| {
                    applySgrParams(&self.style, params);
                }
                self.pos = esc.next_pos;
                continue;
            }

            const start = self.pos;
            while (self.pos < self.line.len and self.line[self.pos] != 0x1b) : (self.pos += 1) {}
            if (self.pos > start) {
                return .{
                    .text = self.line[start..self.pos],
                    .style = self.style,
                };
            }
        }
        return null;
    }
};

/// Parse `line` into `AnsiSpan` segments stored in caller-provided `out_buf`.
/// Non-SGR CSI, OSC, DCS, and malformed/truncated ESC sequences are safely stripped.
pub fn parseAnsiLine(line: []const u8, out_buf: []AnsiSpan) []AnsiSpan {
    if (out_buf.len == 0) return out_buf[0..0];
    var iter = AnsiSpanIter.init(line);
    var count: usize = 0;
    while (count < out_buf.len) {
        const span = iter.next() orelse break;
        out_buf[count] = span;
        count += 1;
    }
    return out_buf[0..count];
}

/// Allocating variant of `parseAnsiLine`. Caller owns the returned slice.
pub fn parseAnsiLineAlloc(allocator: Allocator, line: []const u8) ![]AnsiSpan {
    var spans: std.ArrayListUnmanaged(AnsiSpan) = .empty;
    errdefer spans.deinit(allocator);
    var iter = AnsiSpanIter.init(line);
    while (iter.next()) |span| {
        try spans.append(allocator, span);
    }
    return spans.toOwnedSlice(allocator);
}

/// Strip all ANSI escape sequences from `line` into an owned plain-text slice.
pub fn stripAnsiAlloc(allocator: Allocator, line: []const u8) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(allocator);
    var iter = AnsiSpanIter.init(line);
    while (iter.next()) |span| {
        try out.appendSlice(allocator, span.text);
    }
    return out.toOwnedSlice(allocator);
}

/// Zero-allocation byte iterator over the plain (ANSI-stripped) bytes of a line.
const PlainByteIter = struct {
    line: []const u8,
    pos: usize = 0,

    fn next(self: *PlainByteIter) ?u8 {
        while (self.pos < self.line.len) {
            if (self.line[self.pos] == 0x1b) {
                const esc = parseEscape(self.line, self.pos);
                self.pos = esc.next_pos;
                continue;
            }
            const b = self.line[self.pos];
            self.pos += 1;
            return b;
        }
        return null;
    }
};

/// Case-insensitive substring match against the ANSI-stripped plain text of `line`.
/// Matches substrings even across SGR boundaries (e.g. `\x1b[31mER\x1b[0mROR` matches `"error"`),
/// and never matches raw escape sequence bytes.
pub fn matchesFilter(line: []const u8, filter: []const u8) bool {
    if (filter.len == 0) return true;

    var outer = PlainByteIter{ .line = line };
    while (true) {
        const first = outer.next() orelse return false;
        if (std.ascii.toLower(first) != std.ascii.toLower(filter[0])) continue;

        if (filter.len == 1) return true;

        var inner = outer;
        var matched: usize = 1;
        while (matched < filter.len) : (matched += 1) {
            const b = inner.next() orelse return false;
            if (std.ascii.toLower(b) != std.ascii.toLower(filter[matched])) break;
        }
        if (matched == filter.len) return true;
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// LogView Widget
// ─────────────────────────────────────────────────────────────────────────────

/// Bounded streaming ANSI log viewer widget with ring-buffer storage,
/// carriage-return overwrite support, sticky tail-follow, and plain-text filtering.
pub const LogView = struct {
    allocator: Allocator,
    max_lines: usize = 512,

    // Fixed-capacity ring buffer of completed lines (allocated lazily up to max_lines).
    ring: []?[]u8 = &.{},
    head: usize = 0,
    count: usize = 0,

    // In-progress line buffer for partial chunks and `\r` overwrite.
    current_line: std.ArrayListUnmanaged(u8) = .empty,
    has_current: bool = false,
    pending_cr: bool = false,

    // Viewport & scrolling state.
    follow: bool = true,
    scroll_offset: usize = 0,
    viewport_height: usize = 16,
    focused: bool = true,

    // Optional case-insensitive filter (matched against ANSI-stripped plain text).
    filter: []const u8 = "",

    // Styling & scrollbar options.
    base_style: Style = .{},
    show_scrollbar: bool = true,
    scrollbar_style: Style = .{ .dim = true },
    scrollbar_thumb_style: Style = .{},

    pub const Options = struct {
        max_lines: usize = 512,
        follow: bool = true,
        viewport_height: usize = 16,
        focused: bool = true,
        filter: []const u8 = "",
        base_style: Style = .{},
        show_scrollbar: bool = true,
        scrollbar_style: Style = .{ .dim = true },
        scrollbar_thumb_style: Style = .{},
    };

    pub const Action = union(enum) {
        none,
        scrolled: usize,
    };

    pub fn init(allocator: Allocator, opts: Options) LogView {
        return .{
            .allocator = allocator,
            .max_lines = @max(opts.max_lines, 1),
            .follow = opts.follow,
            .viewport_height = @max(opts.viewport_height, 1),
            .focused = opts.focused,
            .filter = opts.filter,
            .base_style = opts.base_style,
            .show_scrollbar = opts.show_scrollbar,
            .scrollbar_style = opts.scrollbar_style,
            .scrollbar_thumb_style = opts.scrollbar_thumb_style,
        };
    }

    /// Free all stored lines, the ring buffer, and the active line buffer.
    pub fn deinit(self: *LogView) void {
        if (self.ring.len > 0) {
            for (self.ring) |slot| {
                if (slot) |buf| self.allocator.free(buf);
            }
            self.allocator.free(self.ring);
            self.ring = &.{};
        }
        self.current_line.deinit(self.allocator);
        self.head = 0;
        self.count = 0;
        self.has_current = false;
        self.pending_cr = false;
    }

    fn ensureRing(self: *LogView) !void {
        if (self.ring.len > 0) return;
        const cap = @max(self.max_lines, 1);
        self.max_lines = cap;
        const slots = try self.allocator.alloc(?[]u8, cap);
        @memset(slots, null);
        self.ring = slots;
    }

    fn evictOldest(self: *LogView) void {
        if (self.count == 0 or self.ring.len == 0) return;
        const evicted_matches = if (self.ring[self.head]) |old| blk: {
            const m = matchesFilter(old, self.filter);
            self.allocator.free(old);
            self.ring[self.head] = null;
            break :blk m;
        } else false;

        self.head = (self.head + 1) % self.ring.len;
        self.count -= 1;

        if (!self.follow and evicted_matches) {
            self.scroll_offset -|= 1;
        }
    }

    fn commitCurrentLine(self: *LogView) !void {
        try self.ensureRing();
        const owned = try self.allocator.dupe(u8, self.current_line.items);
        errdefer self.allocator.free(owned);

        if (self.count == self.ring.len) {
            self.evictOldest();
        }

        const write_idx = (self.head + self.count) % self.ring.len;
        if (self.ring[write_idx]) |stale| {
            self.allocator.free(stale);
        }
        self.ring[write_idx] = owned;
        self.count += 1;

        self.current_line.clearRetainingCapacity();
        self.has_current = false;
    }

    /// Append raw streaming bytes to the log.
    /// Handles partial chunks, `\n`, `\r\n`, and standalone `\r` carriage-return overwrite.
    pub fn appendChunk(self: *LogView, bytes: []const u8) !void {
        if (bytes.len == 0) return;

        for (bytes) |b| {
            if (b == '\n') {
                self.pending_cr = false;
                try self.commitCurrentLine();
            } else if (b == '\r') {
                self.pending_cr = true;
            } else {
                if (self.pending_cr) {
                    // Standalone `\r` followed by non-`\n`: overwrite current line from col 0.
                    self.current_line.clearRetainingCapacity();
                    self.pending_cr = false;
                }
                if (!self.has_current) {
                    try self.ensureRing();
                    if (self.count == self.ring.len) {
                        self.evictOldest();
                    }
                    self.has_current = true;
                }
                try self.current_line.append(self.allocator, b);
            }
        }

        if (self.follow) {
            self.scroll_offset = self.maxScroll();
        } else {
            self.scroll_offset = @min(self.scroll_offset, self.maxScroll());
        }
    }

    /// Clear all stored lines and reset scroll state.
    pub fn clear(self: *LogView) void {
        if (self.ring.len > 0) {
            for (self.ring) |*slot| {
                if (slot.*) |buf| {
                    self.allocator.free(buf);
                    slot.* = null;
                }
            }
        }
        self.head = 0;
        self.count = 0;
        self.current_line.clearRetainingCapacity();
        self.has_current = false;
        self.pending_cr = false;
        self.scroll_offset = 0;
    }

    /// Total number of stored lines (including an active in-progress line if present).
    /// Always `<= max_lines`.
    pub fn lineCount(self: *const LogView) usize {
        return self.count + @as(usize, if (self.has_current) 1 else 0);
    }

    /// Return the `idx`-th stored line (`0` = oldest, `lineCount() - 1` = newest).
    /// Returns `""` if `idx` is out of bounds.
    pub fn lineAt(self: *const LogView, idx: usize) []const u8 {
        if (idx < self.count) {
            if (self.ring.len == 0) return "";
            return self.ring[(self.head + idx) % self.ring.len] orelse "";
        }
        if (self.has_current and idx == self.count) {
            return self.current_line.items;
        }
        return "";
    }

    /// Number of stored lines matching `self.filter`.
    pub fn filteredLineCount(self: *const LogView) usize {
        const total = self.lineCount();
        if (self.filter.len == 0) return total;
        var matched: usize = 0;
        for (0..total) |i| {
            if (matchesFilter(self.lineAt(i), self.filter)) {
                matched += 1;
            }
        }
        return matched;
    }

    /// Maximum valid `scroll_offset` for `self.viewport_height`.
    pub fn maxScroll(self: *const LogView) usize {
        return self.maxScrollForHeight(self.viewport_height);
    }

    fn maxScrollForHeight(self: *const LogView, view_h: usize) usize {
        if (view_h == 0) return 0;
        return self.filteredLineCount() -| view_h;
    }

    /// Update the case-insensitive plain-text filter and keep scroll offset valid.
    pub fn setFilter(self: *LogView, filter: []const u8) void {
        self.filter = filter;
        if (self.follow) {
            self.scroll_offset = self.maxScroll();
        } else {
            self.scroll_offset = @min(self.scroll_offset, self.maxScroll());
        }
    }

    /// Update viewport height (call on resize) and re-clamp scroll offset.
    pub fn setViewportHeight(self: *LogView, rows: usize) void {
        self.viewport_height = @max(rows, 1);
        if (self.follow) {
            self.scroll_offset = self.maxScroll();
        } else {
            self.scroll_offset = @min(self.scroll_offset, self.maxScroll());
        }
    }

    /// Scroll vertically by `delta` lines (negative = up, positive = down).
    /// Scrolling up away from the tail disables `follow`; reaching the bottom re-enables it.
    pub fn scrollBy(self: *LogView, delta: i32) void {
        const max_off = self.maxScroll();
        if (self.follow) {
            self.scroll_offset = max_off;
        } else {
            self.scroll_offset = @min(self.scroll_offset, max_off);
        }

        if (delta == 0) return;

        if (delta < 0) {
            const step: usize = @intCast(-@as(i64, delta));
            self.scroll_offset -|= step;
            if (self.scroll_offset < max_off) {
                self.follow = false;
            }
        } else {
            const step: usize = @intCast(delta);
            self.scroll_offset = @min(self.scroll_offset +| step, max_off);
            if (self.scroll_offset >= max_off) {
                self.follow = true;
            }
        }
    }

    /// Jump to the bottom of the log and re-enable sticky tail-follow.
    pub fn scrollToBottom(self: *LogView) void {
        self.scroll_offset = self.maxScroll();
        self.follow = true;
    }

    /// Jump to the top of the log (disables sticky tail-follow if content exceeds viewport).
    pub fn scrollToTop(self: *LogView) void {
        self.scroll_offset = 0;
        self.follow = (self.maxScroll() == 0);
    }

    /// Pure key handler supporting `Up`, `Down`, `PageUp`, `PageDown`, `Home`, `End`, `g`, `G`.
    pub fn handleKey(self: *LogView, key: Key) Action {
        if (!self.focused) return .none;

        const prev_offset = self.scroll_offset;
        const prev_follow = self.follow;
        const page: i32 = @intCast(@min(@max(self.viewport_height, 1), std.math.maxInt(i32)));

        switch (key) {
            .up => self.scrollBy(-1),
            .down => self.scrollBy(1),
            .page_up => self.scrollBy(-page),
            .page_down => self.scrollBy(page),
            .home => self.scrollToTop(),
            .end => self.scrollToBottom(),
            .char => |c| switch (c) {
                'g' => self.scrollToTop(),
                'G' => self.scrollToBottom(),
                else => return .none,
            },
            else => return .none,
        }

        if (self.scroll_offset != prev_offset or self.follow != prev_follow) {
            return .{ .scrolled = self.scroll_offset };
        }
        return .none;
    }

    // ─────────────────────────────────────────────────────────────────────────
    // LayoutNode / LocalWidgetVTable Interface
    // ─────────────────────────────────────────────────────────────────────────

    pub fn localWidget(self: *const LogView) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = null,
            .getPreferredHeightFn = null,
            .viewFn = render,
        };
    }

    pub fn node(self: *const LogView) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn nodeSized(self: *const LogView, sizing: Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    fn mergeStyle(base: Style, span: Style) Style {
        return .{
            .fg = span.fg orelse base.fg,
            .bg = span.bg orelse base.bg,
            .bold = span.bold or base.bold,
            .dim = span.dim or base.dim,
            .italic = span.italic or base.italic,
            .underline = span.underline or base.underline,
            .reverse = span.reverse or base.reverse,
        };
    }

    fn syncStyle(
        commands: *std.ArrayListUnmanaged(DrawCommand),
        allocator: Allocator,
        desired: Style,
        active: *Style,
    ) !void {
        if (std.meta.eql(desired, active.*)) return;
        if (desired.isEmpty()) {
            try commands.append(allocator, .reset_attributes);
        } else {
            try commands.append(allocator, .{ .set_style = desired });
        }
        active.* = desired;
    }

    fn renderLine(
        self: *const LogView,
        commands: *std.ArrayListUnmanaged(DrawCommand),
        allocator: Allocator,
        row_y: u16,
        content_w: u16,
        line: []const u8,
        active_style: *Style,
    ) !void {
        try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = row_y } });

        var col: usize = 0;
        const max_cols: usize = content_w;
        var iter = AnsiSpanIter.init(line);
        while (iter.next()) |span| {
            if (col >= max_cols) break;
            const rem = max_cols - col;
            const sliced = layout.sliceToCols(span.text, rem);
            if (sliced.slice.len == 0) break;

            const eff_style = mergeStyle(self.base_style, span.style);
            try syncStyle(commands, allocator, eff_style, active_style);
            try commands.append(allocator, .{ .draw_text = .{ .text = sliced.slice } });
            col += sliced.cols;
        }
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const self: *const LogView = @ptrCast(@alignCast(ptr));
        var commands: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer commands.deinit(allocator);

        if (size.w == 0 or size.h == 0) {
            return commands.toOwnedSlice(allocator);
        }

        const view_h: usize = size.h;
        const total_raw = self.lineCount();
        const total_matching = self.filteredLineCount();
        const max_off = total_matching -| view_h;
        const start_match_idx: usize = if (self.follow) max_off else @min(self.scroll_offset, max_off);

        const needs_scrollbar = self.show_scrollbar and total_matching > view_h and size.w >= 2;
        const content_w: u16 = if (needs_scrollbar) size.w - 1 else size.w;

        var active_style: Style = .{};

        if (self.filter.len == 0) {
            const rows_to_draw = @min(view_h, total_raw -| start_match_idx);
            for (0..rows_to_draw) |r| {
                const line = self.lineAt(start_match_idx + r);
                try self.renderLine(&commands, allocator, @intCast(r), content_w, line, &active_style);
            }
        } else {
            var seen_matches: usize = 0;
            var drawn_rows: usize = 0;
            for (0..total_raw) |i| {
                const line = self.lineAt(i);
                if (!matchesFilter(line, self.filter)) continue;
                if (seen_matches >= start_match_idx) {
                    try self.renderLine(&commands, allocator, @intCast(drawn_rows), content_w, line, &active_style);
                    drawn_rows += 1;
                    if (drawn_rows >= view_h) break;
                }
                seen_matches += 1;
            }
        }

        if (needs_scrollbar) {
            const sb = Scrollbar.init(.{
                .orientation = .vertical,
                .total = total_matching,
                .visible = view_h,
                .offset = start_match_idx,
                .track_style = self.scrollbar_style,
                .thumb_style = self.scrollbar_thumb_style,
            });
            const thumb = sb.computeThumb(view_h);
            const sb_x: u16 = size.w - 1;
            const track_ch = sb.effectiveTrackChar();
            const thumb_ch = sb.effectiveThumbChar();

            for (0..view_h) |r| {
                const is_thumb = r >= thumb.start and r < thumb.start + thumb.len;
                const st = if (is_thumb) sb.thumb_style else sb.track_style;
                try syncStyle(&commands, allocator, st, &active_style);
                try commands.append(allocator, .{ .move_cursor = .{ .x = sb_x, .y = @intCast(r) } });
                try commands.append(allocator, .{ .draw_text = .{ .text = if (is_thumb) thumb_ch else track_ch } });
            }
        }

        if (!active_style.isEmpty()) {
            try commands.append(allocator, .reset_attributes);
        }

        return commands.toOwnedSlice(allocator);
    }
};

// ─────────────────────────────────────────────────────────────────────────────
// Unit Tests
// ─────────────────────────────────────────────────────────────────────────────

test "ANSI SGR parser: reset, attributes, 16-color fg/bg, default 39/49" {
    var buf: [16]AnsiSpan = undefined;
    const line = "plain \x1b[1;3;4;31;44mstyled\x1b[22;23;24;39;49m normal \x1b[2;92;103mbright\x1b[m end";
    const spans = parseAnsiLine(line, &buf);

    try std.testing.expectEqual(@as(usize, 5), spans.len);

    try std.testing.expectEqualStrings("plain ", spans[0].text);
    try std.testing.expect(spans[0].style.isEmpty());

    try std.testing.expectEqualStrings("styled", spans[1].text);
    try std.testing.expect(spans[1].style.bold);
    try std.testing.expect(spans[1].style.italic);
    try std.testing.expect(spans[1].style.underline);
    try std.testing.expectEqual(StyleColor{ .ansi = .red }, spans[1].style.fg.?);
    try std.testing.expectEqual(StyleColor{ .ansi = .blue }, spans[1].style.bg.?);

    try std.testing.expectEqualStrings(" normal ", spans[2].text);
    try std.testing.expect(spans[2].style.isEmpty());

    try std.testing.expectEqualStrings("bright", spans[3].text);
    try std.testing.expect(spans[3].style.dim);
    try std.testing.expectEqual(StyleColor{ .ansi = .light_green }, spans[3].style.fg.?);
    try std.testing.expectEqual(StyleColor{ .ansi = .yellow }, spans[3].style.bg.?);

    try std.testing.expectEqualStrings(" end", spans[4].text);
    try std.testing.expect(spans[4].style.isEmpty());

    // Small buffer truncates cleanly without panicking
    var small_buf: [2]AnsiSpan = undefined;
    const truncated = parseAnsiLine(line, &small_buf);
    try std.testing.expectEqual(@as(usize, 2), truncated.len);

    // Allocating variant returns full span slice
    const alloc_spans = try parseAnsiLineAlloc(std.testing.allocator, line);
    defer std.testing.allocator.free(alloc_spans);
    try std.testing.expectEqual(@as(usize, 5), alloc_spans.len);
    try std.testing.expectEqualStrings(" end", alloc_spans[4].text);
    try std.testing.expect(alloc_spans[4].style.isEmpty());
}

test "ANSI SGR parser: 256-color and 24-bit TrueColor" {
    var buf: [8]AnsiSpan = undefined;
    // 196 = 16 + 5*36 + 0*6 + 0 => RGB(255, 0, 0)
    // 244 = 232 + 12 => gray 8 + 120 = 128 => RGB(128, 128, 128)
    // TrueColor fg (12, 34, 56), bg (200, 150, 100)
    const line = "\x1b[38;5;196;48;5;244mC256\x1b[0m\x1b[38;2;12;34;56;48;2;200;150;100mTRUE\x1b[38:2:1:2:3mCOLON";
    const spans = parseAnsiLine(line, &buf);

    try std.testing.expectEqual(@as(usize, 3), spans.len);

    try std.testing.expectEqualStrings("C256", spans[0].text);
    try std.testing.expectEqual(StyleColor.fromRgb(255, 0, 0), spans[0].style.fg.?);
    try std.testing.expectEqual(StyleColor.fromRgb(128, 128, 128), spans[0].style.bg.?);

    try std.testing.expectEqualStrings("TRUE", spans[1].text);
    try std.testing.expectEqual(StyleColor.fromRgb(12, 34, 56), spans[1].style.fg.?);
    try std.testing.expectEqual(StyleColor.fromRgb(200, 150, 100), spans[1].style.bg.?);

    try std.testing.expectEqualStrings("COLON", spans[2].text);
    try std.testing.expectEqual(StyleColor.fromRgb(1, 2, 3), spans[2].style.fg.?);
}

test "ANSI SGR parser: strips non-SGR CSI, OSC, DCS, and malformed/truncated ESC safely" {
    const allocator = std.testing.allocator;

    const cases = [_]struct { input: []const u8, expected: []const u8 }{
        // Non-SGR CSI (cursor move, erase line, private mode)
        .{ .input = "\x1b[2K\x1b[1G\x1b[?25lhello\x1b[?25h", .expected = "hello" },
        // OSC terminated by BEL and ST
        .{ .input = "\x1b]0;Window Title\x07ok\x1b]8;;https://example.com\x1b\\link\x1b]8;;\x1b\\", .expected = "oklink" },
        // Truncated ESC / CSI / OSC / DCS
        .{ .input = "abc\x1b", .expected = "abc" },
        .{ .input = "abc\x1b[31", .expected = "abc" },
        .{ .input = "abc\x1b[38;2;255", .expected = "abc" },
        .{ .input = "abc\x1b]0;unterminated title", .expected = "abc" },
        .{ .input = "abc\x1bPunterminated dcs", .expected = "abc" },
        // Malformed / huge SGR params / stray ESCs
        .{ .input = "\x1b[99999999999999999999mhi\x1b\x1b[31m!", .expected = "hi!" },
        .{ .input = "\x1b(Bascii\x1b7\x1b8", .expected = "ascii" },
        .{ .input = "\x1b[38;5;m\x1b[38;2;1;2mstill-ok", .expected = "still-ok" },
    };

    for (cases) |c| {
        const plain = try stripAnsiAlloc(allocator, c.input);
        defer allocator.free(plain);
        try std.testing.expectEqualStrings(c.expected, plain);
    }

    // Zero-length out_buf must not panic
    var empty_buf: [0]AnsiSpan = .{};
    const empty_res = parseAnsiLine("\x1b[31mhello", &empty_buf);
    try std.testing.expectEqual(@as(usize, 0), empty_res.len);
}

test "LogView: streaming partial chunks, CRLF, LF, and CR carriage-return overwrite" {
    var lv = LogView.init(std.testing.allocator, .{ .max_lines = 16 });
    defer lv.deinit();

    try lv.appendChunk("hel");
    try std.testing.expectEqual(@as(usize, 1), lv.lineCount());
    try std.testing.expectEqualStrings("hel", lv.lineAt(0));

    try lv.appendChunk("lo\r\nworld");
    try std.testing.expectEqual(@as(usize, 2), lv.lineCount());
    try std.testing.expectEqualStrings("hello", lv.lineAt(0));
    try std.testing.expectEqualStrings("world", lv.lineAt(1));

    // Carriage-return overwrite (progress bar / cargo / zig build)
    try lv.appendChunk("\nBuilding 10%\rBuilding 50%");
    try std.testing.expectEqual(@as(usize, 3), lv.lineCount());
    try std.testing.expectEqualStrings("Building 50%", lv.lineAt(2));

    // Split across chunks right after `\r`
    try lv.appendChunk("\r");
    try std.testing.expectEqualStrings("Building 50%", lv.lineAt(2));
    try lv.appendChunk("Building 100%\n");
    try std.testing.expectEqual(@as(usize, 3), lv.lineCount());
    try std.testing.expectEqualStrings("Building 100%", lv.lineAt(2));

    // Split CRLF across chunks
    try lv.appendChunk("done\r");
    try lv.appendChunk("\nnext\n");
    try std.testing.expectEqual(@as(usize, 5), lv.lineCount());
    try std.testing.expectEqualStrings("done", lv.lineAt(3));
    try std.testing.expectEqualStrings("next", lv.lineAt(4));

    lv.clear();
    try std.testing.expectEqual(@as(usize, 0), lv.lineCount());
    try std.testing.expectEqualStrings("", lv.lineAt(0));
}

test "LogView: bounded ring buffer never exceeds max_lines and leaks zero memory" {
    var lv = LogView.init(std.testing.allocator, .{ .max_lines = 4 });
    defer lv.deinit();

    for (0..100) |i| {
        var tmp: [32]u8 = undefined;
        const msg = std.fmt.bufPrint(&tmp, "line-{d}\n", .{i}) catch unreachable;
        try lv.appendChunk(msg);
        try std.testing.expect(lv.lineCount() <= 4);
    }

    try std.testing.expectEqual(@as(usize, 4), lv.lineCount());
    try std.testing.expectEqualStrings("line-96", lv.lineAt(0));
    try std.testing.expectEqualStrings("line-97", lv.lineAt(1));
    try std.testing.expectEqualStrings("line-98", lv.lineAt(2));
    try std.testing.expectEqualStrings("line-99", lv.lineAt(3));

    // Partial line when ring is full still respects max_lines invariant
    try lv.appendChunk("partial-100");
    try std.testing.expectEqual(@as(usize, 4), lv.lineCount());
    try std.testing.expectEqualStrings("line-97", lv.lineAt(0));
    try std.testing.expectEqualStrings("partial-100", lv.lineAt(3));
}

test "LogView: sticky tail-follow, scrollBy, scrollToBottom, and handleKey" {
    var lv = LogView.init(std.testing.allocator, .{
        .max_lines = 64,
        .viewport_height = 5,
    });
    defer lv.deinit();

    for (0..20) |i| {
        var tmp: [32]u8 = undefined;
        const msg = std.fmt.bufPrint(&tmp, "row-{d}\n", .{i}) catch unreachable;
        try lv.appendChunk(msg);
    }

    // Sticky follow keeps scroll_offset at bottom (20 - 5 = 15)
    try std.testing.expect(lv.follow);
    try std.testing.expectEqual(@as(usize, 15), lv.scroll_offset);

    // Scrolling up pauses follow
    const a_up = lv.handleKey(.up);
    try std.testing.expectEqual(LogView.Action{ .scrolled = 14 }, a_up);
    try std.testing.expect(!lv.follow);

    // Appending while scrolled up does NOT jump back to bottom
    try lv.appendChunk("row-20\n");
    try std.testing.expect(!lv.follow);
    try std.testing.expectEqual(@as(usize, 14), lv.scroll_offset);

    // PageUp / Home / g / End / G
    _ = lv.handleKey(.page_up);
    try std.testing.expectEqual(@as(usize, 9), lv.scroll_offset);

    _ = lv.handleKey(.{ .char = 'g' });
    try std.testing.expectEqual(@as(usize, 0), lv.scroll_offset);
    try std.testing.expect(!lv.follow);

    _ = lv.handleKey(.page_down);
    try std.testing.expectEqual(@as(usize, 5), lv.scroll_offset);

    _ = lv.handleKey(.{ .char = 'G' });
    try std.testing.expectEqual(@as(usize, 16), lv.scroll_offset);
    try std.testing.expect(lv.follow);

    _ = lv.handleKey(.home);
    try std.testing.expectEqual(@as(usize, 0), lv.scroll_offset);
    try std.testing.expect(!lv.follow);

    _ = lv.handleKey(.end);
    try std.testing.expectEqual(@as(usize, 16), lv.scroll_offset);
    try std.testing.expect(lv.follow);

    // Scrolling down to bottom via scrollBy re-enables follow
    lv.scrollBy(-2);
    try std.testing.expect(!lv.follow);
    try std.testing.expectEqual(@as(usize, 14), lv.scroll_offset);
    lv.scrollBy(10);
    try std.testing.expect(lv.follow);
    try std.testing.expectEqual(@as(usize, 16), lv.scroll_offset);
}

test "LogView: case-insensitive plain-text filter ignores raw ANSI codes" {
    var lv = LogView.init(std.testing.allocator, .{ .max_lines = 32 });
    defer lv.deinit();

    try lv.appendChunk("\x1b[31mERROR\x1b[0m: disk full\n");
    try lv.appendChunk("\x1b[32mINFO\x1b[0m: all good\n");
    try lv.appendChunk("\x1b[33mWa\x1b[1mrning\x1b[0m: low memory\n");

    // Must NOT match raw escape sequence bytes like "31m"
    lv.setFilter("31m");
    try std.testing.expectEqual(@as(usize, 0), lv.filteredLineCount());

    // Case-insensitive match
    lv.setFilter("error");
    try std.testing.expectEqual(@as(usize, 1), lv.filteredLineCount());

    // Match spanning across an ANSI SGR boundary ("Wa\x1b[1mrning")
    lv.setFilter("WARNING");
    try std.testing.expectEqual(@as(usize, 1), lv.filteredLineCount());

    // Clear filter
    lv.setFilter("");
    try std.testing.expectEqual(@as(usize, 3), lv.filteredLineCount());
}

test "LogView: zero panics on 0x0..3x3, empty logs, malformed ESC and invalid UTF-8" {
    const allocator = std.testing.allocator;

    // Empty log across 0x0..3x3
    var empty_lv = LogView.init(allocator, .{});
    defer empty_lv.deinit();
    for (0..4) |h| {
        for (0..4) |w| {
            const node = empty_lv.node();
            const cmds = try layout.renderTree(&node, .{ .x = 0, .y = 0, .w = @intCast(w), .h = @intCast(h) }, allocator);
            allocator.free(cmds);
        }
    }

    // Populated log with malformed ESC, invalid UTF-8, and multi-byte UTF-8 across 0x0..3x3 and normal size
    var lv = LogView.init(allocator, .{ .max_lines = 16, .viewport_height = 4 });
    defer lv.deinit();
    try lv.appendChunk("\x1b[31;1mRed\x1b[0m \xFF\xFE bad-utf8 \x1b[38;2;1;2\n");
    try lv.appendChunk("\x1b]0;osc-title\x07日本語テスト 🔥\n");
    try lv.appendChunk("plain line 3\nplain line 4\nplain line 5\n");

    for (0..4) |h| {
        for (0..4) |w| {
            const node = lv.nodeSized(.{ .w = .{ .fixed = @intCast(w) }, .h = .{ .fixed = @intCast(h) } });
            const cmds = try layout.renderTree(&node, .{ .x = 0, .y = 0, .w = @intCast(w), .h = @intCast(h) }, allocator);
            allocator.free(cmds);
        }
    }

    // Normal render produces styled draw commands
    const node = lv.node();
    const cmds = try layout.renderTree(&node, .{ .x = 0, .y = 0, .w = 40, .h = 4 }, allocator);
    defer allocator.free(cmds);
    try std.testing.expect(cmds.len > 0);
}

test "LogView: rendered draw commands preserve ANSI styles and respect filter" {
    const allocator = std.testing.allocator;
    var lv = LogView.init(allocator, .{ .max_lines = 16, .show_scrollbar = false });
    defer lv.deinit();

    try lv.appendChunk("\x1b[1;38;2;255;128;0mWARN\x1b[0m: hot\n");
    try lv.appendChunk("\x1b[32mINFO\x1b[0m: cool\n");

    lv.setFilter("warn");
    const node = lv.node();
    const cmds = try layout.renderTree(&node, .{ .x = 0, .y = 0, .w = 40, .h = 4 }, allocator);
    defer allocator.free(cmds);

    var saw_orange_bold = false;
    var saw_warn_text = false;
    var saw_info_text = false;
    for (cmds) |cmd| {
        switch (cmd) {
            .set_style => |st| {
                if (st.bold and st.fg != null and std.meta.eql(st.fg.?, StyleColor.fromRgb(255, 128, 0))) {
                    saw_orange_bold = true;
                }
            },
            .draw_text => |dt| {
                if (std.mem.eql(u8, dt.text, "WARN")) saw_warn_text = true;
                if (std.mem.eql(u8, dt.text, "INFO")) saw_info_text = true;
            },
            else => {},
        }
    }
    try std.testing.expect(saw_orange_bold);
    try std.testing.expect(saw_warn_text);
    try std.testing.expect(!saw_info_text);
}

test "LogView: xterm256ToRgb corners, max_lines=0 safety, and unfocused handleKey" {
    try std.testing.expectEqual(StyleColor.fromRgb(0, 0, 0), xterm256ToRgb(0));
    try std.testing.expectEqual(StyleColor.fromRgb(255, 255, 255), xterm256ToRgb(15));
    try std.testing.expectEqual(StyleColor.fromRgb(0, 0, 0), xterm256ToRgb(16));
    try std.testing.expectEqual(StyleColor.fromRgb(255, 255, 255), xterm256ToRgb(231));
    try std.testing.expectEqual(StyleColor.fromRgb(8, 8, 8), xterm256ToRgb(232));
    try std.testing.expectEqual(StyleColor.fromRgb(238, 238, 238), xterm256ToRgb(255));

    var lv = LogView.init(std.testing.allocator, .{ .max_lines = 0, .focused = false });
    defer lv.deinit();
    try lv.appendChunk("a\nb\n");
    try std.testing.expectEqual(@as(usize, 1), lv.lineCount());
    try std.testing.expectEqualStrings("b", lv.lineAt(0));
    try std.testing.expectEqual(LogView.Action.none, lv.handleKey(.up));
}

