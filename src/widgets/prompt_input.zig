//! AI-harness multi-line prompt composer widget (`PromptInput`), built on `TextArea`.
//!
//! Features:
//! - Auto-growing height (`min_rows..max_rows`) with internal scrolling beyond `max_rows`
//! - Bracketed paste safety (`.paste_start`/`.paste_end` + direct `handlePaste(bytes)`)
//!   with `\r\n` / `\r` normalization — never accidentally submits or cancels mid-paste
//! - `Enter` submits (or continues on trailing `\`); `Shift+Enter` / `Alt+Enter` / `Ctrl+J`
//!   inserts a newline
//! - Readline/Emacs line & word editing (`Ctrl+A`, `Ctrl+E`, `Ctrl+W`, `Ctrl+U`, `Ctrl+K`,
//!   `Ctrl+Left`/`Ctrl+Right`, `Alt+B`/`Alt+F`)
//! - Bounded prompt history ring with unsent draft preservation on `Up`/`Down`
//! - Slash-command (`/cmd`) and file-mention (`@path`) trigger detection + `applyCompletion`

const std = @import("std");
const Allocator = std.mem.Allocator;
const layout = @import("../layout.zig");
const render_commands = @import("../render_commands.zig");
const unicode = @import("unicode");
const Key = @import("thermite").terminal.Key;
const TextArea = @import("text_area.zig").TextArea;

const LayoutNode = layout.LayoutNode;
const LocalWidgetVTable = layout.LocalWidgetVTable;
const LayoutSize = layout.Size;
const Sizing = layout.Sizing;
const DrawCommand = render_commands.DrawCommand;
const Style = render_commands.Style;

pub const DEFAULT_PLACEHOLDER = "Ask anything... (Enter to send · Shift+Enter newline · / commands · @ files)";
pub const DEFAULT_PREFIX = "❯ ";
pub const DEFAULT_HISTORY_CAP: usize = 64;

pub const Action = enum {
    none,
    submit,
    changed,
    cancel,
};

pub const TriggerKind = enum {
    slash,
    mention,
};

pub const Trigger = struct {
    kind: TriggerKind,
    /// Query text immediately after `/` or `@` up to the cursor (slice into current line).
    query: []const u8,
    /// Byte offset of the `/` or `@` trigger character on the current line.
    start_col: usize,
};

pub const PromptInput = struct {
    allocator: Allocator,
    editor: TextArea,

    min_rows: u16 = 1,
    max_rows: u16 = 8,
    placeholder: []const u8 = DEFAULT_PLACEHOLDER,
    prompt_prefix: []const u8 = DEFAULT_PREFIX,
    focused: bool = true,
    in_paste: bool = false,

    // Bounded prompt history ring (oldest at index 0, newest at len - 1)
    history: std.ArrayListUnmanaged([]u8) = .empty,
    history_cap: usize = DEFAULT_HISTORY_CAP,
    history_idx: ?usize = null,
    draft: ?[]u8 = null,

    // Cached layout geometry from last render
    last_width: u16 = 0,
    last_height: u16 = 0,

    // Styling
    style: Style = .{},
    focused_style: Style = .{},
    prefix_style: Style = .{ .bold = true },
    placeholder_style: Style = .{ .dim = true, .italic = true },
    cursor_style: Style = .{ .reverse = true },

    pub const Options = struct {
        min_rows: u16 = 1,
        max_rows: u16 = 8,
        placeholder: []const u8 = DEFAULT_PLACEHOLDER,
        prompt_prefix: []const u8 = DEFAULT_PREFIX,
        focused: bool = true,
        history_cap: usize = DEFAULT_HISTORY_CAP,
        style: Style = .{},
        focused_style: Style = .{},
        prefix_style: Style = .{ .bold = true },
        placeholder_style: Style = .{ .dim = true, .italic = true },
        cursor_style: Style = .{ .reverse = true },
    };

    pub fn init(allocator: Allocator, opts: Options) !PromptInput {
        const min_r = @max(opts.min_rows, 1);
        const max_r = @max(opts.max_rows, min_r);
        const editor = try TextArea.init(allocator, .{
            .focused = opts.focused,
            .vi_enabled = false,
            .show_line_numbers = false,
            .placeholder = opts.placeholder,
            .style = opts.style,
            .focused_style = opts.focused_style,
        });
        return .{
            .allocator = allocator,
            .editor = editor,
            .min_rows = min_r,
            .max_rows = max_r,
            .placeholder = opts.placeholder,
            .prompt_prefix = opts.prompt_prefix,
            .focused = opts.focused,
            .history_cap = @max(opts.history_cap, 1),
            .style = opts.style,
            .focused_style = opts.focused_style,
            .prefix_style = opts.prefix_style,
            .placeholder_style = opts.placeholder_style,
            .cursor_style = opts.cursor_style,
        };
    }

    pub fn deinit(self: *PromptInput) void {
        self.editor.deinit();
        for (self.history.items) |entry| {
            self.allocator.free(entry);
        }
        self.history.deinit(self.allocator);
        if (self.draft) |d| {
            self.allocator.free(d);
            self.draft = null;
        }
    }

    // ── Text & State Accessors ────────────────────────────────────────────

    pub fn lineCount(self: *const PromptInput) usize {
        return self.editor.lineCount();
    }

    pub fn isEmpty(self: *const PromptInput) bool {
        return self.editor.lines.items.len == 1 and self.editor.lines.items[0].items.len == 0;
    }

    pub fn historyLen(self: *const PromptInput) usize {
        return self.history.items.len;
    }

    pub fn getTextAlloc(self: *const PromptInput, allocator: Allocator) ![]u8 {
        return self.editor.getTextAlloc(allocator);
    }

    pub fn setText(self: *PromptInput, value: []const u8) !void {
        self.exitHistoryBrowse();
        try self.editor.setText(value);
        self.moveCursorToEnd();
    }

    pub fn clear(self: *PromptInput) !void {
        self.exitHistoryBrowse();
        try self.editor.setText("");
        self.syncViewport();
    }

    pub fn setFocused(self: *PromptInput, focused: bool) void {
        self.focused = focused;
        self.editor.focused = focused;
    }

    pub fn beginPaste(self: *PromptInput) void {
        self.in_paste = true;
    }

    pub fn endPaste(self: *PromptInput) void {
        self.in_paste = false;
    }

    // ── Prompt History ────────────────────────────────────────────────────

    /// Append a submitted prompt to the bounded history ring (deduplicating
    /// consecutive identical entries and ignoring empty strings).
    pub fn pushHistory(self: *PromptInput, text: []const u8) !void {
        if (text.len == 0) return;
        self.exitHistoryBrowse();
        if (self.history.items.len > 0 and
            std.mem.eql(u8, self.history.items[self.history.items.len - 1], text))
        {
            return;
        }
        const copy = try self.allocator.dupe(u8, text);
        errdefer self.allocator.free(copy);
        if (self.history.items.len >= self.history_cap) {
            const oldest = self.history.orderedRemove(0);
            self.allocator.free(oldest);
        }
        try self.history.append(self.allocator, copy);
    }

    fn exitHistoryBrowse(self: *PromptInput) void {
        self.history_idx = null;
        if (self.draft) |d| {
            self.allocator.free(d);
            self.draft = null;
        }
    }

    fn historyOlder(self: *PromptInput) !Action {
        if (self.history.items.len == 0) return .none;
        if (self.history_idx) |idx| {
            if (idx == 0) return .none;
            const next_idx = idx - 1;
            self.history_idx = next_idx;
            try self.editor.setText(self.history.items[next_idx]);
            self.moveCursorToEnd();
            return .changed;
        } else {
            const saved = try self.editor.getTextAlloc(self.allocator);
            if (self.draft) |old| self.allocator.free(old);
            self.draft = saved;

            const idx = self.history.items.len - 1;
            self.history_idx = idx;
            try self.editor.setText(self.history.items[idx]);
            self.moveCursorToEnd();
            return .changed;
        }
    }

    fn historyNewer(self: *PromptInput) !Action {
        const idx = self.history_idx orelse return .none;
        if (idx + 1 < self.history.items.len) {
            const next_idx = idx + 1;
            self.history_idx = next_idx;
            try self.editor.setText(self.history.items[next_idx]);
            self.moveCursorToEnd();
            return .changed;
        } else {
            self.history_idx = null;
            if (self.draft) |d| {
                defer {
                    self.allocator.free(d);
                    self.draft = null;
                }
                try self.editor.setText(d);
            } else {
                try self.editor.setText("");
            }
            self.moveCursorToEnd();
            return .changed;
        }
    }

    // ── Paste Handling ────────────────────────────────────────────────────

    /// Insert arbitrary single- or multi-line text at the cursor, normalizing
    /// `\r\n` and `\r` to `\n`. Safe for both bracketed paste and raw multi-line paste.
    pub fn handlePaste(self: *PromptInput, bytes: []const u8) !void {
        if (bytes.len == 0) return;
        self.exitHistoryBrowse();

        if (self.editor.lines.items.len == 0) {
            try self.editor.lines.append(self.allocator, .empty);
        }
        const row = @min(self.editor.cursor_row, self.editor.lines.items.len - 1);
        self.editor.cursor_row = row;
        const col = @min(self.editor.cursor_col, self.editor.lines.items[row].items.len);
        self.editor.cursor_col = col;

        // Fast path: single-line paste
        if (std.mem.indexOfAny(u8, bytes, "\r\n") == null) {
            try self.editor.lines.items[row].insertSlice(self.allocator, col, bytes);
            self.editor.cursor_col = col + bytes.len;
            self.editor.desired_col = self.cursorDisplayCol();
            self.syncViewport();
            return;
        }

        // Multi-line paste: split into lines in O(N) and insert in one slice shift
        var extra_lines: std.ArrayListUnmanaged(std.ArrayListUnmanaged(u8)) = .empty;
        errdefer {
            for (extra_lines.items) |*l| l.deinit(self.allocator);
            extra_lines.deinit(self.allocator);
        }

        const tail = try self.allocator.dupe(u8, self.editor.lines.items[row].items[col..]);
        defer self.allocator.free(tail);

        var i: usize = 0;
        while (i < bytes.len and bytes[i] != '\r' and bytes[i] != '\n') : (i += 1) {}
        const first_seg = bytes[0..i];

        if (i < bytes.len) {
            if (bytes[i] == '\r' and i + 1 < bytes.len and bytes[i + 1] == '\n') {
                i += 2;
            } else {
                i += 1;
            }
        }

        while (true) {
            const seg_start = i;
            while (i < bytes.len and bytes[i] != '\r' and bytes[i] != '\n') : (i += 1) {}
            var new_line: std.ArrayListUnmanaged(u8) = .empty;
            errdefer new_line.deinit(self.allocator);
            try new_line.appendSlice(self.allocator, bytes[seg_start..i]);
            try extra_lines.append(self.allocator, new_line);

            if (i >= bytes.len) break;
            if (bytes[i] == '\r' and i + 1 < bytes.len and bytes[i + 1] == '\n') {
                i += 2;
            } else {
                i += 1;
            }
        }

        const added_count = extra_lines.items.len;
        const last_seg_len = extra_lines.items[added_count - 1].items.len;
        try extra_lines.items[added_count - 1].appendSlice(self.allocator, tail);

        const cur = &self.editor.lines.items[row];
        cur.shrinkRetainingCapacity(col);
        try cur.appendSlice(self.allocator, first_seg);
        try self.editor.lines.insertSlice(self.allocator, row + 1, extra_lines.items);
        // Inner ArrayList ownership transferred to self.editor.lines; free outer array only.
        extra_lines.deinit(self.allocator);

        self.editor.cursor_row = row + added_count;
        self.editor.cursor_col = last_seg_len;
        self.editor.desired_col = self.cursorDisplayCol();
        self.syncViewport();
    }

    // ── Key Handling ──────────────────────────────────────────────────────

    /// Process a terminal `Key` event.
    ///
    /// While `in_paste == true` (between `.paste_start` and `.paste_end`), all
    /// printable characters and Enter/CR/LF insert literally and NEVER return
    /// `.submit` or `.cancel`.
    pub fn handleKey(self: *PromptInput, key: Key) !Action {
        if (key == .paste_start) {
            self.in_paste = true;
            return .none;
        }
        if (key == .paste_end) {
            self.in_paste = false;
            return .none;
        }

        // Bracketed paste mode: insert everything literally, never submit or cancel.
        if (self.in_paste) {
            switch (key) {
                .enter, .ctrl_m, .ctrl_j, .shift_enter, .alt_enter => {
                    self.exitHistoryBrowse();
                    try self.insertRawNewline();
                    return .changed;
                },
                .tab => {
                    self.exitHistoryBrowse();
                    try self.insertRawBytes("\t");
                    return .changed;
                },
                .char => |cp| {
                    var utf8_buf: [4]u8 = undefined;
                    const n = std.unicode.utf8Encode(cp, &utf8_buf) catch return .none;
                    self.exitHistoryBrowse();
                    try self.insertRawBytes(utf8_buf[0..n]);
                    return .changed;
                },
                else => return .none,
            }
        }

        // Normal interactive editing mode
        switch (key) {
            .enter, .ctrl_m => {
                if (self.editor.lines.items.len > 0) {
                    const row = @min(self.editor.cursor_row, self.editor.lines.items.len - 1);
                    const cur = &self.editor.lines.items[row];
                    const col = @min(self.editor.cursor_col, cur.items.len);
                    if (col > 0 and cur.items[col - 1] == '\\') {
                        self.exitHistoryBrowse();
                        cur.replaceRangeAssumeCapacity(col - 1, 1, &.{});
                        self.editor.cursor_col = col - 1;
                        try self.insertRawNewline();
                        return .changed;
                    }
                }
                return .submit;
            },
            .shift_enter, .alt_enter, .ctrl_j => {
                self.exitHistoryBrowse();
                try self.insertRawNewline();
                return .changed;
            },
            .escape => return .cancel,
            .home, .ctrl_a => {
                self.editor.cursor_col = 0;
                self.editor.desired_col = 0;
                self.syncViewport();
                return .none;
            },
            .end, .ctrl_e => {
                self.editor.cursor_col = self.editor.currentLine().len;
                self.editor.desired_col = self.cursorDisplayCol();
                self.syncViewport();
                return .none;
            },
            .ctrl_u => {
                const row = @min(self.editor.cursor_row, self.editor.lines.items.len - 1);
                const col = @min(self.editor.cursor_col, self.editor.lines.items[row].items.len);
                if (col > 0) {
                    self.exitHistoryBrowse();
                    self.editor.lines.items[row].replaceRangeAssumeCapacity(0, col, &.{});
                    self.editor.cursor_col = 0;
                    self.editor.desired_col = 0;
                    self.syncViewport();
                    return .changed;
                }
                return .none;
            },
            .ctrl_k => {
                const row = @min(self.editor.cursor_row, self.editor.lines.items.len - 1);
                const line = &self.editor.lines.items[row];
                const col = @min(self.editor.cursor_col, line.items.len);
                if (col < line.items.len) {
                    self.exitHistoryBrowse();
                    line.shrinkRetainingCapacity(col);
                    self.editor.desired_col = self.cursorDisplayCol();
                    self.syncViewport();
                    return .changed;
                }
                return .none;
            },
            .ctrl_w => {
                const row = @min(self.editor.cursor_row, self.editor.lines.items.len - 1);
                const line = &self.editor.lines.items[row];
                const col = @min(self.editor.cursor_col, line.items.len);
                if (col > 0) {
                    self.exitHistoryBrowse();
                    var pos = col;
                    while (pos > 0 and isWhitespace(line.items[pos - 1])) {
                        pos = prevCharStart(line.items, pos);
                    }
                    while (pos > 0 and !isWhitespace(line.items[pos - 1])) {
                        pos = prevCharStart(line.items, pos);
                    }
                    line.replaceRangeAssumeCapacity(pos, col - pos, &.{});
                    self.editor.cursor_col = pos;
                    self.editor.desired_col = self.cursorDisplayCol();
                    self.syncViewport();
                    return .changed;
                }
                return .none;
            },
            .ctrl_left => {
                self.moveWordLeft();
                return .none;
            },
            .ctrl_right => {
                self.moveWordRight();
                return .none;
            },
            .alt => |cp| {
                if (cp == 'b' or cp == 'B') {
                    self.moveWordLeft();
                } else if (cp == 'f' or cp == 'F') {
                    self.moveWordRight();
                }
                return .none;
            },
            .up => {
                if (self.editor.cursor_row == 0) {
                    return self.historyOlder();
                }
                self.editor.cursor_row -= 1;
                self.editor.cursor_col = byteOffsetForDisplayCol(
                    self.editor.lines.items[self.editor.cursor_row].items,
                    self.editor.desired_col,
                );
                self.syncViewport();
                return .none;
            },
            .down => {
                if (self.editor.cursor_row + 1 >= self.editor.lineCount()) {
                    return self.historyNewer();
                }
                self.editor.cursor_row += 1;
                self.editor.cursor_col = byteOffsetForDisplayCol(
                    self.editor.lines.items[self.editor.cursor_row].items,
                    self.editor.desired_col,
                );
                self.syncViewport();
                return .none;
            },
            .left, .right, .backspace, .delete, .tab, .char, .page_up, .page_down, .ctrl_z, .ctrl_r => {
                const act = try self.editor.handleKey(key);
                if (act == .changed) {
                    self.exitHistoryBrowse();
                    self.syncViewport();
                    return .changed;
                }
                self.syncViewport();
                return .none;
            },
            else => return .none,
        }
    }

    // ── Trigger Detection & Completion ────────────────────────────────────

    /// Detect an active `/command` or `@mention` trigger token immediately before
    /// the cursor so an app can drive a completion `PopupMenu` in a few lines.
    pub fn activeTrigger(self: *const PromptInput) ?Trigger {
        const line = self.editor.currentLine();
        const col = @min(self.editor.cursor_col, line.len);
        if (col == 0) return null;

        var tok_start = col;
        while (tok_start > 0 and !isWhitespace(line[tok_start - 1])) {
            tok_start -= 1;
        }
        if (tok_start >= col) return null;

        const lead = line[tok_start];
        if (lead == '/') {
            return .{
                .kind = .slash,
                .query = line[tok_start + 1 .. col],
                .start_col = tok_start,
            };
        }
        if (lead == '@') {
            return .{
                .kind = .mention,
                .query = line[tok_start + 1 .. col],
                .start_col = tok_start,
            };
        }
        return null;
    }

    /// Replace the active trigger token (from `trigger.start_col` through the
    /// cursor, including `/` or `@`) with `replacement` and place the cursor at
    /// the end of the inserted text.
    pub fn applyCompletion(self: *PromptInput, replacement: []const u8) !void {
        const trig = self.activeTrigger() orelse return;
        const row = @min(self.editor.cursor_row, self.editor.lines.items.len - 1);
        const line = &self.editor.lines.items[row];
        const col = @min(self.editor.cursor_col, line.items.len);
        const remove_len = col - trig.start_col;
        try line.replaceRange(self.allocator, trig.start_col, remove_len, replacement);
        self.editor.cursor_col = trig.start_col + replacement.len;
        self.editor.desired_col = self.cursorDisplayCol();
        self.exitHistoryBrowse();
        self.syncViewport();
    }

    // ── Internal Editing & Cursor Helpers ─────────────────────────────────

    fn insertRawBytes(self: *PromptInput, slice: []const u8) !void {
        if (self.editor.lines.items.len == 0) {
            try self.editor.lines.append(self.allocator, .empty);
        }
        const row = @min(self.editor.cursor_row, self.editor.lines.items.len - 1);
        const line = &self.editor.lines.items[row];
        const col = @min(self.editor.cursor_col, line.items.len);
        try line.insertSlice(self.allocator, col, slice);
        self.editor.cursor_col = col + slice.len;
        self.editor.desired_col = self.cursorDisplayCol();
        self.syncViewport();
    }

    fn insertRawNewline(self: *PromptInput) !void {
        if (self.editor.lines.items.len == 0) {
            try self.editor.lines.append(self.allocator, .empty);
        }
        const row = @min(self.editor.cursor_row, self.editor.lines.items.len - 1);
        const cur = &self.editor.lines.items[row];
        const col = @min(self.editor.cursor_col, cur.items.len);

        var new_line: std.ArrayListUnmanaged(u8) = .empty;
        errdefer new_line.deinit(self.allocator);
        try new_line.appendSlice(self.allocator, cur.items[col..]);
        cur.shrinkRetainingCapacity(col);

        try self.editor.lines.insert(self.allocator, row + 1, new_line);
        self.editor.cursor_row = row + 1;
        self.editor.cursor_col = 0;
        self.editor.desired_col = 0;
        self.syncViewport();
    }

    fn moveCursorToEnd(self: *PromptInput) void {
        if (self.editor.lines.items.len == 0) {
            self.editor.cursor_row = 0;
            self.editor.cursor_col = 0;
            self.editor.desired_col = 0;
            return;
        }
        const last_row = self.editor.lines.items.len - 1;
        self.editor.cursor_row = last_row;
        self.editor.cursor_col = self.editor.lines.items[last_row].items.len;
        self.editor.desired_col = self.cursorDisplayCol();
        self.syncViewport();
    }

    fn moveWordLeft(self: *PromptInput) void {
        if (self.editor.lines.items.len == 0) return;
        const row = @min(self.editor.cursor_row, self.editor.lines.items.len - 1);
        const line = self.editor.lines.items[row].items;
        var pos = @min(self.editor.cursor_col, line.len);
        if (pos == 0) {
            if (row > 0) {
                self.editor.cursor_row = row - 1;
                self.editor.cursor_col = self.editor.lines.items[row - 1].items.len;
            }
        } else {
            while (pos > 0 and isWordSep(line[pos - 1])) {
                pos = prevCharStart(line, pos);
            }
            while (pos > 0 and !isWordSep(line[pos - 1])) {
                pos = prevCharStart(line, pos);
            }
            self.editor.cursor_col = pos;
        }
        self.editor.desired_col = self.cursorDisplayCol();
        self.syncViewport();
    }

    fn moveWordRight(self: *PromptInput) void {
        if (self.editor.lines.items.len == 0) return;
        const row = @min(self.editor.cursor_row, self.editor.lines.items.len - 1);
        const line = self.editor.lines.items[row].items;
        var pos = @min(self.editor.cursor_col, line.len);
        if (pos >= line.len) {
            if (row + 1 < self.editor.lines.items.len) {
                self.editor.cursor_row = row + 1;
                self.editor.cursor_col = 0;
            }
        } else {
            while (pos < line.len and !isWordSep(line[pos])) {
                pos = nextCharEnd(line, pos);
            }
            while (pos < line.len and isWordSep(line[pos])) {
                pos = nextCharEnd(line, pos);
            }
            self.editor.cursor_col = pos;
        }
        self.editor.desired_col = self.cursorDisplayCol();
        self.syncViewport();
    }

    fn cursorDisplayCol(self: *const PromptInput) usize {
        const line = self.editor.currentLine();
        const col = @min(self.editor.cursor_col, line.len);
        return safeDisplayWidth(line[0..col]);
    }

    fn prefixColsForWidth(self: *const PromptInput, total_w: u16) u16 {
        const pw = safeDisplayWidth(self.prompt_prefix);
        if (pw == 0 or pw >= total_w) return 0;
        return @intCast(pw);
    }

    fn syncViewport(self: *PromptInput) void {
        const pw = self.prefixColsForWidth(self.last_width);
        const text_w: u16 = self.last_width -| pw;
        self.syncViewportFor(text_w, self.last_height);
    }

    fn syncViewportFor(self: *PromptInput, text_w: u16, view_h: u16) void {
        const vh: usize = view_h;
        if (vh > 0) {
            if (self.editor.cursor_row < self.editor.scroll_y) {
                self.editor.scroll_y = self.editor.cursor_row;
            } else if (self.editor.cursor_row >= self.editor.scroll_y + vh) {
                self.editor.scroll_y = self.editor.cursor_row - vh + 1;
            }
            const max_sy = self.editor.lines.items.len -| vh;
            if (self.editor.scroll_y > max_sy) self.editor.scroll_y = max_sy;
        }
        const vw: usize = text_w;
        if (vw > 0) {
            const ccol = self.cursorDisplayCol();
            if (ccol < self.editor.scroll_x) {
                self.editor.scroll_x = ccol;
            } else if (ccol >= self.editor.scroll_x + vw) {
                self.editor.scroll_x = ccol - vw + 1;
            }
        }
    }

    // ── LocalWidgetVTable & LayoutNode ────────────────────────────────────

    pub fn localWidget(self: *const PromptInput) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
        };
    }

    /// Standard layout node: grows horizontally, fits preferred height (`min_rows..max_rows`).
    pub fn node(self: *const PromptInput) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .fit = .{} } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn nodeSized(self: *const PromptInput, sizing: Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    fn getPreferredWidth(_: *anyopaque) u16 {
        return 40;
    }

    fn getPreferredHeight(ptr: *anyopaque, _: u16) u16 {
        const self: *const PromptInput = @ptrCast(@alignCast(ptr));
        const min_r: usize = @max(self.min_rows, 1);
        const max_r: usize = @max(self.max_rows, @as(u16, @intCast(min_r)));
        const lines = @max(self.editor.lineCount(), 1);
        return @intCast(std.math.clamp(lines, min_r, max_r));
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const self: *PromptInput = @ptrCast(@alignCast(ptr));
        var cmds: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer cmds.deinit(allocator);

        if (size.w == 0 or size.h == 0) return cmds.toOwnedSlice(allocator);

        self.last_width = size.w;
        self.last_height = size.h;

        const prefix_w = self.prefixColsForWidth(size.w);
        const text_w: u16 = size.w - prefix_w;
        self.syncViewportFor(text_w, size.h);

        const base_style = if (self.focused) self.focused_style else self.style;
        const is_empty = self.isEmpty();

        for (0..size.h) |vy| {
            const y: u16 = @intCast(vy);
            const row_idx = self.editor.scroll_y + vy;

            // 1. Prompt prefix on row 0, or matching indent spaces on continuation lines
            if (prefix_w > 0) {
                try cmds.append(allocator, .{ .move_cursor = .{ .x = 0, .y = y } });
                if (row_idx == 0) {
                    try cmds.append(allocator, .{ .set_style = self.prefix_style });
                    const pslice = layout.sliceToCols(self.prompt_prefix, prefix_w).slice;
                    const dup = try allocator.dupe(u8, pslice);
                    try cmds.append(allocator, .{ .draw_text = .{ .text = dup } });
                } else if (row_idx < self.editor.lines.items.len) {
                    try cmds.append(allocator, .{ .set_style = self.prefix_style });
                    const pad = try allocator.alloc(u8, prefix_w);
                    @memset(pad, ' ');
                    try cmds.append(allocator, .{ .draw_text = .{ .text = pad } });
                }
            }

            if (text_w == 0) continue;
            try cmds.append(allocator, .{ .move_cursor = .{ .x = prefix_w, .y = y } });

            // 2. Empty state with placeholder
            if (is_empty and vy == 0) {
                if (self.focused) {
                    try cmds.append(allocator, .{ .set_style = self.cursor_style });
                    if (self.placeholder.len > 0) {
                        const first_end = nextCharEnd(self.placeholder, 0);
                        const first_ch = self.placeholder[0..first_end];
                        const first_w = @max(safeDisplayWidth(first_ch), 1);
                        if (first_w <= text_w) {
                            const ch_dup = try allocator.dupe(u8, first_ch);
                            try cmds.append(allocator, .{ .draw_text = .{ .text = ch_dup } });
                            const rem_w = text_w -| @as(u16, @intCast(first_w));
                            if (rem_w > 0 and first_end < self.placeholder.len) {
                                try cmds.append(allocator, .{ .set_style = self.placeholder_style });
                                const rest = sliceByDisplayCols(self.placeholder[first_end..], 0, rem_w);
                                if (rest.len > 0) {
                                    const rest_dup = try allocator.dupe(u8, rest);
                                    try cmds.append(allocator, .{ .draw_text = .{ .text = rest_dup } });
                                }
                            }
                        } else {
                            try cmds.append(allocator, .{ .draw_text = .{ .text = " " } });
                        }
                    } else {
                        try cmds.append(allocator, .{ .draw_text = .{ .text = " " } });
                    }
                } else if (self.placeholder.len > 0) {
                    try cmds.append(allocator, .{ .set_style = self.placeholder_style });
                    const vis = sliceByDisplayCols(self.placeholder, 0, text_w);
                    if (vis.len > 0) {
                        const dup = try allocator.dupe(u8, vis);
                        try cmds.append(allocator, .{ .draw_text = .{ .text = dup } });
                    }
                }
                continue;
            }

            if (row_idx >= self.editor.lines.items.len) continue;
            const line = self.editor.lines.items[row_idx].items;

            if (!self.focused or row_idx != self.editor.cursor_row) {
                const vis = sliceByDisplayCols(line, self.editor.scroll_x, text_w);
                if (vis.len > 0) {
                    try cmds.append(allocator, .{ .set_style = base_style });
                    const dup = try allocator.dupe(u8, vis);
                    try cmds.append(allocator, .{ .draw_text = .{ .text = dup } });
                }
            } else {
                const ccol = self.cursorDisplayCol();
                const col = @min(self.editor.cursor_col, line.len);
                const before_cols = ccol -| self.editor.scroll_x;
                if (before_cols > 0) {
                    const before_slice = sliceByDisplayCols(line, self.editor.scroll_x, @min(before_cols, text_w));
                    if (before_slice.len > 0) {
                        try cmds.append(allocator, .{ .set_style = base_style });
                        const dup = try allocator.dupe(u8, before_slice);
                        try cmds.append(allocator, .{ .draw_text = .{ .text = dup } });
                    }
                }

                if (ccol >= self.editor.scroll_x and ccol < self.editor.scroll_x + text_w) {
                    const cursor_x: u16 = prefix_w + @as(u16, @intCast(ccol - self.editor.scroll_x));
                    try cmds.append(allocator, .{ .move_cursor = .{ .x = cursor_x, .y = y } });
                    try cmds.append(allocator, .{ .set_style = self.cursor_style });
                    if (col < line.len) {
                        const ch_end = nextCharEnd(line, col);
                        const ch_slice = line[col..ch_end];
                        const dup = try allocator.dupe(u8, ch_slice);
                        try cmds.append(allocator, .{ .draw_text = .{ .text = dup } });
                        const ch_w = @max(safeDisplayWidth(ch_slice), 1);
                        const after_start_col = ccol + ch_w;
                        const rem_w = (self.editor.scroll_x + text_w) -| after_start_col;
                        if (rem_w > 0 and ch_end < line.len) {
                            const after_slice = sliceByDisplayCols(line, after_start_col, rem_w);
                            if (after_slice.len > 0) {
                                try cmds.append(allocator, .{ .set_style = base_style });
                                const adup = try allocator.dupe(u8, after_slice);
                                try cmds.append(allocator, .{ .draw_text = .{ .text = adup } });
                            }
                        }
                    } else {
                        try cmds.append(allocator, .{ .draw_text = .{ .text = " " } });
                    }
                }
            }
        }

        try cmds.append(allocator, .reset_attributes);
        return cmds.toOwnedSlice(allocator);
    }
};

// ── UTF-8 & Classification Helpers ───────────────────────────────────────────

fn isWhitespace(b: u8) bool {
    return b == ' ' or b == '\t';
}

fn isWordSep(b: u8) bool {
    if (b >= 0x80) return false;
    return !((b >= 'a' and b <= 'z') or (b >= 'A' and b <= 'Z') or (b >= '0' and b <= '9') or b == '_');
}

fn nextCharEnd(s: []const u8, pos: usize) usize {
    if (pos >= s.len) return s.len;
    const len = std.unicode.utf8ByteSequenceLength(s[pos]) catch 1;
    return @min(pos + len, s.len);
}

fn prevCharStart(s: []const u8, pos: usize) usize {
    if (pos == 0) return 0;
    var i = @min(pos, s.len) - 1;
    while (i > 0 and (s[i] & 0xC0) == 0x80) : (i -= 1) {}
    return i;
}

/// Safe display width that never panics on malformed UTF-8 bytes or control chars.
fn safeDisplayWidth(str: []const u8) usize {
    if (str.len == 0) return 0;
    if (std.unicode.utf8ValidateSlice(str)) {
        return unicode.strWidth(str);
    }
    var width: usize = 0;
    var i: usize = 0;
    while (i < str.len) {
        const len = std.unicode.utf8ByteSequenceLength(str[i]) catch {
            width += 1;
            i += 1;
            continue;
        };
        if (i + len > str.len) {
            width += 1;
            i += 1;
            continue;
        }
        const slice = str[i .. i + len];
        if (std.unicode.utf8ValidateSlice(slice)) {
            width += unicode.strWidth(slice);
        } else {
            width += 1;
        }
        i += len;
    }
    return width;
}

fn byteOffsetForDisplayCol(line: []const u8, target_col: usize) usize {
    var col: usize = 0;
    var i: usize = 0;
    while (i < line.len) {
        if (col >= target_col) return i;
        const end = nextCharEnd(line, i);
        const w = safeDisplayWidth(line[i..end]);
        if (col + w > target_col) return i;
        col += w;
        i = end;
    }
    return line.len;
}

fn sliceByDisplayCols(line: []const u8, start_col: usize, max_cols: usize) []const u8 {
    if (max_cols == 0 or line.len == 0) return "";
    var col: usize = 0;
    var i: usize = 0;
    var start_byte: ?usize = null;
    while (i < line.len) {
        const end = nextCharEnd(line, i);
        const w = safeDisplayWidth(line[i..end]);
        if (start_byte == null) {
            if (col >= start_col) {
                start_byte = i;
            } else {
                col += w;
                i = end;
                continue;
            }
        }
        if (col + w > start_col + max_cols) {
            return line[start_byte.?..i];
        }
        col += w;
        i = end;
    }
    return if (start_byte) |sb| line[sb..] else "";
}

// ─────────────────────────────────────────────────────────────────────────────
// Tests
// ─────────────────────────────────────────────────────────────────────────────

test "PromptInput: submit, Shift/Alt/Ctrl+J newline, trailing backslash continuation, auto-grow height" {
    const testing = std.testing;
    var pi = try PromptInput.init(testing.allocator, .{ .min_rows = 1, .max_rows = 4 });
    defer pi.deinit();

    const vtable = pi.localWidget();
    try testing.expectEqual(@as(u16, 1), vtable.getPreferredHeight(80));

    // Type "hello" + Enter -> .submit
    for ("hello") |c| {
        try testing.expectEqual(Action.changed, try pi.handleKey(.{ .char = c }));
    }
    try testing.expectEqual(Action.submit, try pi.handleKey(.enter));

    // Shift+Enter, Alt+Enter, Ctrl+J all insert newlines
    try testing.expectEqual(Action.changed, try pi.handleKey(.shift_enter));
    try testing.expectEqual(@as(usize, 2), pi.lineCount());
    try testing.expectEqual(@as(u16, 2), vtable.getPreferredHeight(80));

    try testing.expectEqual(Action.changed, try pi.handleKey(.alt_enter));
    try testing.expectEqual(Action.changed, try pi.handleKey(.ctrl_j));
    try testing.expectEqual(@as(usize, 4), pi.lineCount());
    try testing.expectEqual(@as(u16, 4), vtable.getPreferredHeight(80));

    // Trailing backslash + Enter strips '\' and inserts newline (capped at max_rows=4)
    try testing.expectEqual(Action.changed, try pi.handleKey(.{ .char = 'x' }));
    try testing.expectEqual(Action.changed, try pi.handleKey(.{ .char = '\\' }));
    try testing.expectEqual(Action.changed, try pi.handleKey(.enter));
    try testing.expectEqual(@as(usize, 5), pi.lineCount());
    try testing.expectEqual(@as(u16, 4), vtable.getPreferredHeight(80));

    const txt = try pi.getTextAlloc(testing.allocator);
    defer testing.allocator.free(txt);
    try testing.expectEqualStrings("hello\n\n\nx\n", txt);

    // Escape returns .cancel when not pasting
    try testing.expectEqual(Action.cancel, try pi.handleKey(.escape));
}

test "PromptInput: bracketed paste never submits or cancels + handlePaste CRLF/CR/huge" {
    const testing = std.testing;
    var pi = try PromptInput.init(testing.allocator, .{});
    defer pi.deinit();

    // Bracketed paste via Key stream
    try testing.expectEqual(Action.none, try pi.handleKey(.paste_start));
    try testing.expect(pi.in_paste);
    try testing.expectEqual(Action.changed, try pi.handleKey(.{ .char = 'a' }));
    try testing.expectEqual(Action.changed, try pi.handleKey(.enter)); // must NOT submit!
    try testing.expectEqual(Action.none, try pi.handleKey(.escape)); // must NOT cancel!
    try testing.expectEqual(Action.changed, try pi.handleKey(.{ .char = 'b' }));
    try testing.expectEqual(Action.none, try pi.handleKey(.paste_end));
    try testing.expect(!pi.in_paste);

    const t1 = try pi.getTextAlloc(testing.allocator);
    defer testing.allocator.free(t1);
    try testing.expectEqualStrings("a\nb", t1);

    // Direct handlePaste with \r\n and \r normalization
    try pi.clear();
    try pi.handlePaste("first\r\nsecond\rthird\nfourth");
    try testing.expectEqual(@as(usize, 4), pi.lineCount());
    const t2 = try pi.getTextAlloc(testing.allocator);
    defer testing.allocator.free(t2);
    try testing.expectEqualStrings("first\nsecond\nthird\nfourth", t2);

    // Huge multi-KB paste (32 KiB, 512 lines)
    try pi.clear();
    const huge = try testing.allocator.alloc(u8, 32 * 1024);
    defer testing.allocator.free(huge);
    for (huge, 0..) |*b, idx| {
        b.* = if (idx % 64 == 63) '\n' else 'z';
    }
    try pi.handlePaste(huge);
    try testing.expectEqual(@as(usize, 513), pi.lineCount());
}

test "PromptInput: readline word/line shortcuts (Ctrl+A/E/W/U/K, Ctrl+Left/Right, Alt+B/F)" {
    const testing = std.testing;
    var pi = try PromptInput.init(testing.allocator, .{});
    defer pi.deinit();

    try pi.setText("one two three four");
    // Cursor is at end (18)
    _ = try pi.handleKey(.ctrl_w); // deletes "four"
    {
        const s = try pi.getTextAlloc(testing.allocator);
        defer testing.allocator.free(s);
        try testing.expectEqualStrings("one two three ", s);
    }

    _ = try pi.handleKey(.ctrl_a); // start
    try testing.expectEqual(@as(usize, 0), pi.editor.cursor_col);
    _ = try pi.handleKey(.ctrl_right); // past "one "
    try testing.expectEqual(@as(usize, 4), pi.editor.cursor_col);
    _ = try pi.handleKey(.{ .alt = 'f' }); // past "two "
    try testing.expectEqual(@as(usize, 8), pi.editor.cursor_col);
    _ = try pi.handleKey(.ctrl_left); // back to "two"
    try testing.expectEqual(@as(usize, 4), pi.editor.cursor_col);

    // Ctrl+U kills "one "
    try testing.expectEqual(Action.changed, try pi.handleKey(.ctrl_u));
    {
        const s = try pi.getTextAlloc(testing.allocator);
        defer testing.allocator.free(s);
        try testing.expectEqualStrings("two three ", s);
    }

    // Move right past "two " and Ctrl+K kills "three "
    _ = try pi.handleKey(.{ .alt = 'f' });
    try testing.expectEqual(Action.changed, try pi.handleKey(.ctrl_k));
    {
        const s = try pi.getTextAlloc(testing.allocator);
        defer testing.allocator.free(s);
        try testing.expectEqualStrings("two ", s);
    }
    _ = try pi.handleKey(.ctrl_e);
    try testing.expectEqual(@as(usize, 4), pi.editor.cursor_col);
}

test "PromptInput: bounded history ring with draft preservation" {
    const testing = std.testing;
    var pi = try PromptInput.init(testing.allocator, .{ .history_cap = 3 });
    defer pi.deinit();

    try pi.pushHistory("first");
    try pi.pushHistory("second");
    try pi.pushHistory("third");
    try pi.pushHistory("fourth"); // evicts "first"
    try testing.expectEqual(@as(usize, 3), pi.historyLen());

    try pi.setText("wip draft");
    // Up walks older history and saves draft
    try testing.expectEqual(Action.changed, try pi.handleKey(.up));
    {
        const s = try pi.getTextAlloc(testing.allocator);
        defer testing.allocator.free(s);
        try testing.expectEqualStrings("fourth", s);
    }
    try testing.expectEqual(Action.changed, try pi.handleKey(.up));
    try testing.expectEqual(Action.changed, try pi.handleKey(.up));
    try testing.expectEqual(Action.none, try pi.handleKey(.up)); // at oldest ("second")
    {
        const s = try pi.getTextAlloc(testing.allocator);
        defer testing.allocator.free(s);
        try testing.expectEqualStrings("second", s);
    }

    // Down walks forward and restores draft
    _ = try pi.handleKey(.down);
    _ = try pi.handleKey(.down);
    try testing.expectEqual(Action.changed, try pi.handleKey(.down));
    {
        const s = try pi.getTextAlloc(testing.allocator);
        defer testing.allocator.free(s);
        try testing.expectEqualStrings("wip draft", s);
    }
}

test "PromptInput: /slash and @mention trigger detection + applyCompletion" {
    const testing = std.testing;
    var pi = try PromptInput.init(testing.allocator, .{});
    defer pi.deinit();

    try pi.setText("/he");
    const t_slash = pi.activeTrigger().?;
    try testing.expectEqual(TriggerKind.slash, t_slash.kind);
    try testing.expectEqualStrings("he", t_slash.query);
    try testing.expectEqual(@as(usize, 0), t_slash.start_col);

    try pi.applyCompletion("/help ");
    try testing.expectEqual(@as(?Trigger, null), pi.activeTrigger());

    try pi.handlePaste("@src/pro");
    const t_mention = pi.activeTrigger().?;
    try testing.expectEqual(TriggerKind.mention, t_mention.kind);
    try testing.expectEqualStrings("src/pro", t_mention.query);
    try testing.expectEqual(@as(usize, 6), t_mention.start_col);

    try pi.applyCompletion("@src/widgets/prompt_input.zig ");
    const final = try pi.getTextAlloc(testing.allocator);
    defer testing.allocator.free(final);
    try testing.expectEqualStrings("/help @src/widgets/prompt_input.zig ", final);
}

test "PromptInput: degenerate sizes (0x0..3x3), empty, malformed UTF-8, zero leaks" {
    const testing = std.testing;
    var pi = try PromptInput.init(testing.allocator, .{ .focused = true });
    defer pi.deinit();

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const vtable = pi.localWidget();

    const sizes = [_]LayoutSize{
        .{ .w = 0, .h = 0 },
        .{ .w = 1, .h = 1 },
        .{ .w = 2, .h = 2 },
        .{ .w = 3, .h = 3 },
        .{ .w = 40, .h = 5 },
    };

    // Empty render across all sizes
    for (sizes) |sz| {
        _ = arena.reset(.retain_capacity);
        const cmds = try vtable.view(sz, arena.allocator());
        if (sz.w == 0 or sz.h == 0) {
            try testing.expectEqual(@as(usize, 0), cmds.len);
        } else {
            try testing.expect(cmds.len > 0);
        }
    }

    // Malformed UTF-8 bytes + multi-line scroll render
    try pi.handlePaste("valid 日本語 \xFF\xFE\x80 bad\nline2\nline3\nline4\nline5");
    for (sizes) |sz| {
        _ = arena.reset(.retain_capacity);
        const cmds = try vtable.view(sz, arena.allocator());
        if (sz.w == 0 or sz.h == 0) {
            try testing.expectEqual(@as(usize, 0), cmds.len);
        } else {
            try testing.expect(cmds.len > 0);
        }
    }

    // node() and nodeSized()
    const n1 = pi.node();
    try testing.expect(n1.sizing.h == .fit);
    const n2 = pi.nodeSized(.{ .w = .{ .fixed = 30 }, .h = .{ .fixed = 4 } });
    try testing.expectEqual(@as(u16, 4), n2.sizing.h.fixed);
}
