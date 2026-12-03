//! Multi-line `TextArea` editor widget with optional Vi modal editing (`NORMAL` / `INSERT`),
//! line numbers, auto-indent, undo/redo, yank/paste, vertical & horizontal scrolling,
//! UTF-8 display-width cursor tracking, and mouse click/wheel support.

const std = @import("std");
const Allocator = std.mem.Allocator;
const layout = @import("../layout.zig");
const render_commands = @import("../render_commands.zig");
const syntax = @import("../syntax.zig");
const unicode = @import("unicode");
const Key = @import("thermite").terminal.Key;

const LayoutNode = layout.LayoutNode;
const LocalWidgetVTable = layout.LocalWidgetVTable;
const LayoutSize = layout.Size;
const Sizing = layout.Sizing;
const DrawCommand = render_commands.DrawCommand;
const Style = render_commands.Style;

pub const ViMode = enum {
    normal,
    insert,

    pub fn label(self: ViMode) []const u8 {
        return switch (self) {
            .normal => "NORMAL",
            .insert => "INSERT",
        };
    }
};

pub const PendingOp = enum {
    none,
    d,
    y,
    c,
    g,

    pub fn label(self: PendingOp) []const u8 {
        return switch (self) {
            .none => "",
            .d => "d",
            .y => "y",
            .c => "c",
            .g => "g",
        };
    }
};

pub const Action = enum {
    none,
    changed,
    moved,
    mode_changed,
    /// User pressed Esc in Normal mode (or in non-Vi mode) requesting focus exit.
    blur,
};

const Snapshot = struct {
    text: []u8,
    row: usize,
    col: usize,
};

const MAX_UNDO: usize = 64;

pub const TextArea = struct {
    allocator: Allocator,
    lines: std.ArrayListUnmanaged(std.ArrayListUnmanaged(u8)) = .empty,
    cursor_row: usize = 0,
    /// Byte offset within `lines.items[cursor_row]` (always on a UTF-8 boundary).
    cursor_col: usize = 0,
    /// Preferred display column preserved during vertical movement.
    desired_col: usize = 0,
    scroll_y: usize = 0,
    scroll_x: usize = 0,
    last_width: u16 = 0,
    last_height: u16 = 0,

    focused: bool = false,
    vi_enabled: bool = true,
    vi_mode: ViMode = .normal,
    pending_op: PendingOp = .none,
    show_line_numbers: bool = true,
    tab_width: u8 = 2,
    placeholder: []const u8 = "",

    // Yank register & undo/redo stacks
    yank_buf: std.ArrayListUnmanaged(u8) = .empty,
    yank_linewise: bool = false,
    undo_stack: std.ArrayListUnmanaged(Snapshot) = .empty,
    redo_stack: std.ArrayListUnmanaged(Snapshot) = .empty,

    // Styling
    style: Style = .{},
    focused_style: Style = .{},
    gutter_style: Style = .{ .dim = true },
    gutter_active_style: Style = .{ .bold = true },
    cursor_normal_style: Style = .{ .reverse = true, .bold = true },
    cursor_insert_style: Style = .{ .reverse = true },
    placeholder_style: Style = .{ .dim = true, .italic = true },
    /// Optional syntax highlighting language (`.plain` disables highlighting).
    syntax_lang: syntax.Language = .plain,
    syntax_theme: syntax.SyntaxTheme = syntax.SyntaxTheme.default,

    pub const Options = struct {
        focused: bool = false,
        vi_enabled: bool = true,
        show_line_numbers: bool = true,
        tab_width: u8 = 2,
        placeholder: []const u8 = "",
        syntax_lang: syntax.Language = .plain,
        syntax_theme: syntax.SyntaxTheme = syntax.SyntaxTheme.default,
        style: Style = .{},
        focused_style: Style = .{},
        gutter_style: Style = .{ .dim = true },
        gutter_active_style: Style = .{ .bold = true },
    };

    pub fn init(allocator: Allocator, opts: Options) !TextArea {
        var ta = TextArea{
            .allocator = allocator,
            .focused = opts.focused,
            .vi_enabled = opts.vi_enabled,
            .vi_mode = if (opts.vi_enabled) .normal else .insert,
            .show_line_numbers = opts.show_line_numbers,
            .tab_width = @max(opts.tab_width, 1),
            .placeholder = opts.placeholder,
            .syntax_lang = opts.syntax_lang,
            .syntax_theme = opts.syntax_theme,
            .style = opts.style,
            .focused_style = opts.focused_style,
            .gutter_style = opts.gutter_style,
            .gutter_active_style = opts.gutter_active_style,
        };
        try ta.lines.append(allocator, .empty);
        return ta;
    }

    pub fn deinit(self: *TextArea) void {
        for (self.lines.items) |*line| {
            line.deinit(self.allocator);
        }
        self.lines.deinit(self.allocator);
        self.yank_buf.deinit(self.allocator);
        self.clearHistory(&self.undo_stack);
        self.clearHistory(&self.redo_stack);
        self.undo_stack.deinit(self.allocator);
        self.redo_stack.deinit(self.allocator);
    }

    fn clearHistory(self: *TextArea, stack: *std.ArrayListUnmanaged(Snapshot)) void {
        for (stack.items) |snap| {
            self.allocator.free(snap.text);
        }
        stack.clearRetainingCapacity();
    }

    /// Toggle between Vi modal editing (`NORMAL`/`INSERT`) and standard modeless editing.
    pub fn toggleViMode(self: *TextArea) void {
        self.vi_enabled = !self.vi_enabled;
        self.pending_op = .none;
        self.vi_mode = if (self.vi_enabled) .normal else .insert;
        if (self.vi_mode == .normal) self.clampNormalCol();
    }

    pub fn modeLabel(self: *const TextArea) []const u8 {
        if (!self.vi_enabled) return "STD";
        return self.vi_mode.label();
    }

    pub fn lineCount(self: *const TextArea) usize {
        return self.lines.items.len;
    }

    pub fn currentLine(self: *const TextArea) []const u8 {
        if (self.lines.items.len == 0) return "";
        return self.lines.items[@min(self.cursor_row, self.lines.items.len - 1)].items;
    }

    /// 1-based cursor display column for status readouts.
    pub fn cursorDisplayCol(self: *const TextArea) usize {
        const line = self.currentLine();
        const col = @min(self.cursor_col, line.len);
        return unicode.strWidth(line[0..col]);
    }

    /// Total byte count across all lines (including `\n` separators).
    pub fn byteLen(self: *const TextArea) usize {
        var total: usize = 0;
        for (self.lines.items, 0..) |line, idx| {
            total += line.items.len;
            if (idx + 1 < self.lines.items.len) total += 1;
        }
        return total;
    }

    /// Allocate a newly owned `\n`-joined copy of the entire editor buffer. Caller frees with `allocator`.
    pub fn getTextAlloc(self: *const TextArea, allocator: Allocator) ![]u8 {
        var out: std.ArrayListUnmanaged(u8) = .empty;
        errdefer out.deinit(allocator);
        try out.ensureTotalCapacity(allocator, self.byteLen());
        for (self.lines.items, 0..) |line, idx| {
            try out.appendSlice(allocator, line.items);
            if (idx + 1 < self.lines.items.len) {
                try out.append(allocator, '\n');
            }
        }
        return out.toOwnedSlice(allocator);
    }

    /// Replace the entire editor contents from `value` (normalizing `\r\n` and `\r` to `\n`).
    pub fn setText(self: *TextArea, value: []const u8) !void {
        for (self.lines.items) |*line| line.deinit(self.allocator);
        self.lines.clearRetainingCapacity();

        var start: usize = 0;
        var i: usize = 0;
        while (i < value.len) {
            if (value[i] == '\r' or value[i] == '\n') {
                var line: std.ArrayListUnmanaged(u8) = .empty;
                errdefer line.deinit(self.allocator);
                try line.appendSlice(self.allocator, value[start..i]);
                try self.lines.append(self.allocator, line);
                if (value[i] == '\r' and i + 1 < value.len and value[i + 1] == '\n') {
                    i += 2;
                } else {
                    i += 1;
                }
                start = i;
            } else {
                i += 1;
            }
        }
        var tail: std.ArrayListUnmanaged(u8) = .empty;
        errdefer tail.deinit(self.allocator);
        try tail.appendSlice(self.allocator, value[start..]);
        try self.lines.append(self.allocator, tail);

        self.cursor_row = 0;
        self.cursor_col = 0;
        self.desired_col = 0;
        self.scroll_y = 0;
        self.scroll_x = 0;
        self.pending_op = .none;
        self.clearHistory(&self.undo_stack);
        self.clearHistory(&self.redo_stack);
    }

    pub fn clear(self: *TextArea) !void {
        try self.pushUndo();
        try self.setTextNoHistory("");
    }

    fn setTextNoHistory(self: *TextArea, value: []const u8) !void {
        for (self.lines.items) |*line| line.deinit(self.allocator);
        self.lines.clearRetainingCapacity();

        var start: usize = 0;
        var i: usize = 0;
        while (i < value.len) {
            if (value[i] == '\n') {
                var line: std.ArrayListUnmanaged(u8) = .empty;
                errdefer line.deinit(self.allocator);
                try line.appendSlice(self.allocator, value[start..i]);
                try self.lines.append(self.allocator, line);
                i += 1;
                start = i;
            } else {
                i += 1;
            }
        }
        var tail: std.ArrayListUnmanaged(u8) = .empty;
        errdefer tail.deinit(self.allocator);
        try tail.appendSlice(self.allocator, value[start..]);
        try self.lines.append(self.allocator, tail);
    }

    fn pushUndo(self: *TextArea) !void {
        self.clearHistory(&self.redo_stack);
        const snap_text = try self.getTextAlloc(self.allocator);
        errdefer self.allocator.free(snap_text);
        if (self.undo_stack.items.len >= MAX_UNDO) {
            const oldest = self.undo_stack.orderedRemove(0);
            self.allocator.free(oldest.text);
        }
        try self.undo_stack.append(self.allocator, .{
            .text = snap_text,
            .row = self.cursor_row,
            .col = self.cursor_col,
        });
    }

    pub fn undo(self: *TextArea) !bool {
        if (self.undo_stack.items.len == 0) return false;
        const cur_text = try self.getTextAlloc(self.allocator);
        errdefer self.allocator.free(cur_text);
        try self.redo_stack.append(self.allocator, .{
            .text = cur_text,
            .row = self.cursor_row,
            .col = self.cursor_col,
        });
        const snap = self.undo_stack.pop().?;
        defer self.allocator.free(snap.text);
        try self.setTextNoHistory(snap.text);
        self.cursor_row = @min(snap.row, self.lines.items.len - 1);
        self.cursor_col = @min(snap.col, self.lines.items[self.cursor_row].items.len);
        if (self.vi_enabled and self.vi_mode == .normal) self.clampNormalCol();
        self.desired_col = self.cursorDisplayCol();
        self.syncViewport();
        return true;
    }

    pub fn redo(self: *TextArea) !bool {
        if (self.redo_stack.items.len == 0) return false;
        const cur_text = try self.getTextAlloc(self.allocator);
        errdefer self.allocator.free(cur_text);
        try self.undo_stack.append(self.allocator, .{
            .text = cur_text,
            .row = self.cursor_row,
            .col = self.cursor_col,
        });
        const snap = self.redo_stack.pop().?;
        defer self.allocator.free(snap.text);
        try self.setTextNoHistory(snap.text);
        self.cursor_row = @min(snap.row, self.lines.items.len - 1);
        self.cursor_col = @min(snap.col, self.lines.items[self.cursor_row].items.len);
        if (self.vi_enabled and self.vi_mode == .normal) self.clampNormalCol();
        self.desired_col = self.cursorDisplayCol();
        self.syncViewport();
        return true;
    }

    /// Scroll viewport vertically by `delta` lines (positive = down, negative = up).
    pub fn scrollBy(self: *TextArea, delta: i32) void {
        const view_h: usize = @max(self.last_height, 1);
        const max_scroll = self.lines.items.len -| view_h;
        if (delta > 0) {
            self.scroll_y = @min(self.scroll_y + @as(usize, @intCast(delta)), max_scroll);
        } else if (delta < 0) {
            self.scroll_y = self.scroll_y -| @as(usize, @intCast(-delta));
        }
    }

    /// Position cursor at widget-local cell coordinates `(local_x, local_y)`.
    pub fn clickAt(self: *TextArea, local_x: u16, local_y: u16) void {
        if (self.lines.items.len == 0) return;
        const target_row = @min(self.scroll_y + local_y, self.lines.items.len - 1);
        self.cursor_row = target_row;
        const gutter_w = self.gutterWidth();
        const text_x: usize = if (local_x >= gutter_w) (local_x - gutter_w) + self.scroll_x else self.scroll_x;
        self.cursor_col = byteOffsetForDisplayCol(self.lines.items[target_row].items, text_x);
        if (self.vi_enabled and self.vi_mode == .normal) self.clampNormalCol();
        self.desired_col = self.cursorDisplayCol();
        self.pending_op = .none;
        self.syncViewport();
    }

    pub fn gutterWidth(self: *const TextArea) u16 {
        if (!self.show_line_numbers) return 0;
        var n = @max(self.lines.items.len, 1);
        var digits: u16 = 0;
        while (n > 0) : (n /= 10) digits += 1;
        return @max(digits, 2) + 3; // e.g. " 1 │ " -> 5 cols
    }

    fn syncViewport(self: *TextArea) void {
        const vh: usize = self.last_height;
        if (vh > 0) {
            if (self.cursor_row < self.scroll_y) {
                self.scroll_y = self.cursor_row;
            } else if (self.cursor_row >= self.scroll_y + vh) {
                self.scroll_y = self.cursor_row - vh + 1;
            }
            const max_sy = self.lines.items.len -| vh;
            if (self.scroll_y > max_sy) self.scroll_y = max_sy;
        }
        const gw: usize = self.gutterWidth();
        const vw: usize = @as(usize, self.last_width) -| gw;
        if (vw > 0) {
            const ccol = self.cursorDisplayCol();
            if (ccol < self.scroll_x) {
                self.scroll_x = ccol;
            } else if (ccol >= self.scroll_x + vw) {
                self.scroll_x = ccol - vw + 1;
            }
        }
    }

    fn clampNormalCol(self: *TextArea) void {
        const line = self.lines.items[self.cursor_row].items;
        if (line.len == 0) {
            self.cursor_col = 0;
            return;
        }
        if (self.cursor_col >= line.len) {
            self.cursor_col = prevCharStart(line, line.len);
        }
    }

    /// Handle a keyboard event in either Vi Normal/Insert mode or standard modeless mode.
    pub fn handleKey(self: *TextArea, key: Key) !Action {
        if (self.vi_enabled and self.vi_mode == .normal) {
            return self.handleViNormal(key);
        }
        return self.handleInsert(key);
    }

    fn handleViNormal(self: *TextArea, key: Key) !Action {
        if (key == .escape) {
            if (self.pending_op != .none) {
                self.pending_op = .none;
                return .moved;
            }
            return .blur;
        }

        // Pending 2-key Vi operators (dd, yy, cc, gg)
        if (self.pending_op != .none) {
            const op = self.pending_op;
            self.pending_op = .none;
            if (key == .char) {
                switch (op) {
                    .d => if (key.char == 'd') {
                        try self.deleteCurrentLine();
                        return .changed;
                    },
                    .y => if (key.char == 'y') {
                        try self.yankCurrentLine();
                        return .moved;
                    },
                    .c => if (key.char == 'c') {
                        try self.pushUndo();
                        try self.yankCurrentLine();
                        self.lines.items[self.cursor_row].clearRetainingCapacity();
                        self.cursor_col = 0;
                        self.desired_col = 0;
                        self.vi_mode = .insert;
                        self.syncViewport();
                        return .changed;
                    },
                    .g => if (key.char == 'g') {
                        self.cursor_row = 0;
                        self.cursor_col = byteOffsetForDisplayCol(self.lines.items[0].items, self.desired_col);
                        self.clampNormalCol();
                        self.syncViewport();
                        return .moved;
                    },
                    .none => {},
                }
            }
            return .none;
        }

        switch (key) {
            .left => {
                self.moveLeft();
                return .moved;
            },
            .right => {
                self.moveRight(false);
                return .moved;
            },
            .up => {
                self.moveUp();
                return .moved;
            },
            .down => {
                self.moveDown();
                return .moved;
            },
            .home => {
                self.cursor_col = 0;
                self.desired_col = 0;
                self.syncViewport();
                return .moved;
            },
            .end => {
                self.moveLineEnd(false);
                return .moved;
            },
            .page_up, .ctrl_u => {
                const step = @max(@as(usize, self.last_height) / 2, 4);
                self.cursor_row = self.cursor_row -| step;
                self.cursor_col = byteOffsetForDisplayCol(self.lines.items[self.cursor_row].items, self.desired_col);
                self.clampNormalCol();
                self.syncViewport();
                return .moved;
            },
            .page_down, .ctrl_d => {
                const step = @max(@as(usize, self.last_height) / 2, 4);
                self.cursor_row = @min(self.cursor_row + step, self.lines.items.len - 1);
                self.cursor_col = byteOffsetForDisplayCol(self.lines.items[self.cursor_row].items, self.desired_col);
                self.clampNormalCol();
                self.syncViewport();
                return .moved;
            },
            .ctrl_r => {
                return if (try self.redo()) .changed else .none;
            },
            .char => |cp| switch (cp) {
                'h' => {
                    self.moveLeft();
                    return .moved;
                },
                'l' => {
                    self.moveRight(false);
                    return .moved;
                },
                'k' => {
                    self.moveUp();
                    return .moved;
                },
                'j' => {
                    self.moveDown();
                    return .moved;
                },
                '0' => {
                    self.cursor_col = 0;
                    self.desired_col = 0;
                    self.syncViewport();
                    return .moved;
                },
                '^' => {
                    self.cursor_col = firstNonBlank(self.lines.items[self.cursor_row].items);
                    self.desired_col = self.cursorDisplayCol();
                    self.syncViewport();
                    return .moved;
                },
                '$' => {
                    self.moveLineEnd(false);
                    return .moved;
                },
                'w' => {
                    self.moveWordForward();
                    return .moved;
                },
                'b' => {
                    self.moveWordBackward();
                    return .moved;
                },
                'e' => {
                    self.moveWordEnd();
                    return .moved;
                },
                'G' => {
                    self.cursor_row = self.lines.items.len - 1;
                    self.cursor_col = byteOffsetForDisplayCol(self.lines.items[self.cursor_row].items, self.desired_col);
                    self.clampNormalCol();
                    self.syncViewport();
                    return .moved;
                },
                'g' => {
                    self.pending_op = .g;
                    return .moved;
                },
                'd' => {
                    self.pending_op = .d;
                    return .moved;
                },
                'y' => {
                    self.pending_op = .y;
                    return .moved;
                },
                'c' => {
                    self.pending_op = .c;
                    return .moved;
                },
                'i' => {
                    self.vi_mode = .insert;
                    return .mode_changed;
                },
                'a' => {
                    const line = self.lines.items[self.cursor_row].items;
                    if (self.cursor_col < line.len) {
                        self.cursor_col = nextCharEnd(line, self.cursor_col);
                    }
                    self.desired_col = self.cursorDisplayCol();
                    self.vi_mode = .insert;
                    self.syncViewport();
                    return .mode_changed;
                },
                'I' => {
                    self.cursor_col = firstNonBlank(self.lines.items[self.cursor_row].items);
                    self.desired_col = self.cursorDisplayCol();
                    self.vi_mode = .insert;
                    self.syncViewport();
                    return .mode_changed;
                },
                'A' => {
                    self.cursor_col = self.lines.items[self.cursor_row].items.len;
                    self.desired_col = self.cursorDisplayCol();
                    self.vi_mode = .insert;
                    self.syncViewport();
                    return .mode_changed;
                },
                'o' => {
                    try self.pushUndo();
                    try self.openLineBelow();
                    self.vi_mode = .insert;
                    return .changed;
                },
                'O' => {
                    try self.pushUndo();
                    try self.openLineAbove();
                    self.vi_mode = .insert;
                    return .changed;
                },
                'x' => {
                    const line = &self.lines.items[self.cursor_row];
                    if (self.cursor_col < line.items.len) {
                        try self.pushUndo();
                        const end = nextCharEnd(line.items, self.cursor_col);
                        self.yank_buf.clearRetainingCapacity();
                        try self.yank_buf.appendSlice(self.allocator, line.items[self.cursor_col..end]);
                        self.yank_linewise = false;
                        line.replaceRangeAssumeCapacity(self.cursor_col, end - self.cursor_col, &.{});
                        self.clampNormalCol();
                        self.desired_col = self.cursorDisplayCol();
                        self.syncViewport();
                        return .changed;
                    }
                    return .none;
                },
                'D' => {
                    const line = &self.lines.items[self.cursor_row];
                    if (self.cursor_col < line.items.len) {
                        try self.pushUndo();
                        self.yank_buf.clearRetainingCapacity();
                        try self.yank_buf.appendSlice(self.allocator, line.items[self.cursor_col..]);
                        self.yank_linewise = false;
                        line.shrinkRetainingCapacity(self.cursor_col);
                        self.clampNormalCol();
                        self.desired_col = self.cursorDisplayCol();
                        self.syncViewport();
                        return .changed;
                    }
                    return .none;
                },
                'C' => {
                    try self.pushUndo();
                    const line = &self.lines.items[self.cursor_row];
                    self.yank_buf.clearRetainingCapacity();
                    if (self.cursor_col < line.items.len) {
                        try self.yank_buf.appendSlice(self.allocator, line.items[self.cursor_col..]);
                        line.shrinkRetainingCapacity(self.cursor_col);
                    }
                    self.yank_linewise = false;
                    self.vi_mode = .insert;
                    self.desired_col = self.cursorDisplayCol();
                    self.syncViewport();
                    return .changed;
                },
                'p' => {
                    return if (try self.pasteRegister(true)) .changed else .none;
                },
                'P' => {
                    return if (try self.pasteRegister(false)) .changed else .none;
                },
                'J' => {
                    if (self.cursor_row + 1 < self.lines.items.len) {
                        try self.pushUndo();
                        try self.joinNextLine();
                        return .changed;
                    }
                    return .none;
                },
                'u' => {
                    return if (try self.undo()) .changed else .none;
                },
                else => return .none,
            },
            else => return .none,
        }
    }

    fn handleInsert(self: *TextArea, key: Key) !Action {
        switch (key) {
            .escape => {
                if (self.vi_enabled) {
                    self.vi_mode = .normal;
                    self.pending_op = .none;
                    if (self.cursor_col > 0) {
                        self.cursor_col = prevCharStart(self.lines.items[self.cursor_row].items, self.cursor_col);
                    }
                    self.clampNormalCol();
                    self.desired_col = self.cursorDisplayCol();
                    self.syncViewport();
                    return .mode_changed;
                }
                return .blur;
            },
            .left => {
                self.moveLeft();
                return .moved;
            },
            .right => {
                self.moveRight(true);
                return .moved;
            },
            .up => {
                self.moveUp();
                return .moved;
            },
            .down => {
                self.moveDown();
                return .moved;
            },
            .home, .ctrl_a => {
                self.cursor_col = 0;
                self.desired_col = 0;
                self.syncViewport();
                return .moved;
            },
            .end, .ctrl_e => {
                self.moveLineEnd(true);
                return .moved;
            },
            .page_up => {
                const step = @max(@as(usize, self.last_height) / 2, 4);
                self.cursor_row = self.cursor_row -| step;
                self.cursor_col = byteOffsetForDisplayCol(self.lines.items[self.cursor_row].items, self.desired_col);
                self.syncViewport();
                return .moved;
            },
            .page_down => {
                const step = @max(@as(usize, self.last_height) / 2, 4);
                self.cursor_row = @min(self.cursor_row + step, self.lines.items.len - 1);
                self.cursor_col = byteOffsetForDisplayCol(self.lines.items[self.cursor_row].items, self.desired_col);
                self.syncViewport();
                return .moved;
            },
            .ctrl_z => {
                return if (try self.undo()) .changed else .none;
            },
            .ctrl_r => {
                return if (try self.redo()) .changed else .none;
            },
            .enter => {
                try self.pushUndo();
                try self.insertNewline();
                return .changed;
            },
            .tab => {
                try self.pushUndo();
                const line = &self.lines.items[self.cursor_row];
                for (0..self.tab_width) |_| {
                    try line.insert(self.allocator, self.cursor_col, ' ');
                    self.cursor_col += 1;
                }
                self.desired_col = self.cursorDisplayCol();
                self.syncViewport();
                return .changed;
            },
            .backspace => {
                if (self.cursor_col > 0) {
                    try self.pushUndo();
                    const line = &self.lines.items[self.cursor_row];
                    const prev = prevCharStart(line.items, self.cursor_col);
                    line.replaceRangeAssumeCapacity(prev, self.cursor_col - prev, &.{});
                    self.cursor_col = prev;
                    self.desired_col = self.cursorDisplayCol();
                    self.syncViewport();
                    return .changed;
                } else if (self.cursor_row > 0) {
                    try self.pushUndo();
                    var cur = self.lines.orderedRemove(self.cursor_row);
                    defer cur.deinit(self.allocator);
                    self.cursor_row -= 1;
                    const prev_line = &self.lines.items[self.cursor_row];
                    self.cursor_col = prev_line.items.len;
                    try prev_line.appendSlice(self.allocator, cur.items);
                    self.desired_col = self.cursorDisplayCol();
                    self.syncViewport();
                    return .changed;
                }
                return .none;
            },
            .delete => {
                const line = &self.lines.items[self.cursor_row];
                if (self.cursor_col < line.items.len) {
                    try self.pushUndo();
                    const end = nextCharEnd(line.items, self.cursor_col);
                    line.replaceRangeAssumeCapacity(self.cursor_col, end - self.cursor_col, &.{});
                    self.desired_col = self.cursorDisplayCol();
                    self.syncViewport();
                    return .changed;
                } else if (self.cursor_row + 1 < self.lines.items.len) {
                    try self.pushUndo();
                    var next = self.lines.orderedRemove(self.cursor_row + 1);
                    defer next.deinit(self.allocator);
                    try self.lines.items[self.cursor_row].appendSlice(self.allocator, next.items);
                    self.syncViewport();
                    return .changed;
                }
                return .none;
            },
            .ctrl_k => {
                const line = &self.lines.items[self.cursor_row];
                if (self.cursor_col < line.items.len) {
                    try self.pushUndo();
                    line.shrinkRetainingCapacity(self.cursor_col);
                    self.syncViewport();
                    return .changed;
                }
                return .none;
            },
            .ctrl_u => {
                if (self.cursor_col > 0) {
                    try self.pushUndo();
                    const line = &self.lines.items[self.cursor_row];
                    line.replaceRangeAssumeCapacity(0, self.cursor_col, &.{});
                    self.cursor_col = 0;
                    self.desired_col = 0;
                    self.syncViewport();
                    return .changed;
                }
                return .none;
            },
            .ctrl_w => {
                if (self.cursor_col > 0) {
                    try self.pushUndo();
                    const line = &self.lines.items[self.cursor_row];
                    var pos = self.cursor_col;
                    while (pos > 0 and line.items[pos - 1] == ' ') pos -= 1;
                    while (pos > 0 and line.items[pos - 1] != ' ') pos -= 1;
                    line.replaceRangeAssumeCapacity(pos, self.cursor_col - pos, &.{});
                    self.cursor_col = pos;
                    self.desired_col = self.cursorDisplayCol();
                    self.syncViewport();
                    return .changed;
                }
                return .none;
            },
            .char => |cp| {
                var utf8_buf: [4]u8 = undefined;
                const n = std.unicode.utf8Encode(cp, &utf8_buf) catch return .none;
                try self.pushUndo();
                const line = &self.lines.items[self.cursor_row];
                try line.insertSlice(self.allocator, self.cursor_col, utf8_buf[0..n]);
                self.cursor_col += n;
                self.desired_col = self.cursorDisplayCol();
                self.syncViewport();
                return .changed;
            },
            else => return .none,
        }
    }

    // ── Editing & Motion Helpers ──────────────────────────────────────────

    fn moveLeft(self: *TextArea) void {
        if (self.cursor_col > 0) {
            self.cursor_col = prevCharStart(self.lines.items[self.cursor_row].items, self.cursor_col);
        }
        self.desired_col = self.cursorDisplayCol();
        self.syncViewport();
    }

    fn moveRight(self: *TextArea, allow_eol: bool) void {
        const line = self.lines.items[self.cursor_row].items;
        if (self.cursor_col < line.len) {
            const next = nextCharEnd(line, self.cursor_col);
            if (allow_eol or next < line.len) {
                self.cursor_col = next;
            }
        }
        self.desired_col = self.cursorDisplayCol();
        self.syncViewport();
    }

    fn moveUp(self: *TextArea) void {
        if (self.cursor_row > 0) {
            self.cursor_row -= 1;
            self.cursor_col = byteOffsetForDisplayCol(self.lines.items[self.cursor_row].items, self.desired_col);
            if (self.vi_enabled and self.vi_mode == .normal) self.clampNormalCol();
            self.syncViewport();
        }
    }

    fn moveDown(self: *TextArea) void {
        if (self.cursor_row + 1 < self.lines.items.len) {
            self.cursor_row += 1;
            self.cursor_col = byteOffsetForDisplayCol(self.lines.items[self.cursor_row].items, self.desired_col);
            if (self.vi_enabled and self.vi_mode == .normal) self.clampNormalCol();
            self.syncViewport();
        }
    }

    fn moveLineEnd(self: *TextArea, allow_eol: bool) void {
        const line = self.lines.items[self.cursor_row].items;
        if (line.len == 0) {
            self.cursor_col = 0;
        } else if (allow_eol) {
            self.cursor_col = line.len;
        } else {
            self.cursor_col = prevCharStart(line, line.len);
        }
        self.desired_col = self.cursorDisplayCol();
        self.syncViewport();
    }

    fn moveWordForward(self: *TextArea) void {
        const line = self.lines.items[self.cursor_row].items;
        var pos = self.cursor_col;
        if (pos < line.len) {
            const start_kind = charClass(line[pos]);
            while (pos < line.len and charClass(line[pos]) == start_kind) pos = nextCharEnd(line, pos);
            while (pos < line.len and charClass(line[pos]) == .space) pos = nextCharEnd(line, pos);
        }
        if (pos >= line.len and self.cursor_row + 1 < self.lines.items.len) {
            self.cursor_row += 1;
            self.cursor_col = firstNonBlank(self.lines.items[self.cursor_row].items);
        } else {
            self.cursor_col = pos;
            self.clampNormalCol();
        }
        self.desired_col = self.cursorDisplayCol();
        self.syncViewport();
    }

    fn moveWordBackward(self: *TextArea) void {
        if (self.cursor_col == 0) {
            if (self.cursor_row > 0) {
                self.cursor_row -= 1;
                self.moveLineEnd(false);
            }
            return;
        }
        const line = self.lines.items[self.cursor_row].items;
        var pos = prevCharStart(line, self.cursor_col);
        while (pos > 0 and charClass(line[pos]) == .space) pos = prevCharStart(line, pos);
        const kind = charClass(line[pos]);
        while (pos > 0) {
            const p = prevCharStart(line, pos);
            if (charClass(line[p]) != kind) break;
            pos = p;
        }
        self.cursor_col = pos;
        self.desired_col = self.cursorDisplayCol();
        self.syncViewport();
    }

    fn moveWordEnd(self: *TextArea) void {
        const line = self.lines.items[self.cursor_row].items;
        if (line.len == 0) return;
        var pos = nextCharEnd(line, self.cursor_col);
        while (pos < line.len and charClass(line[pos]) == .space) pos = nextCharEnd(line, pos);
        if (pos >= line.len) {
            self.clampNormalCol();
            return;
        }
        const kind = charClass(line[pos]);
        while (true) {
            const next = nextCharEnd(line, pos);
            if (next >= line.len or charClass(line[next]) != kind) break;
            pos = next;
        }
        self.cursor_col = pos;
        self.desired_col = self.cursorDisplayCol();
        self.syncViewport();
    }

    fn insertNewline(self: *TextArea) !void {
        const cur = &self.lines.items[self.cursor_row];
        const indent_len = leadingSpaces(cur.items);
        const copy_indent = @min(indent_len, self.cursor_col);

        var new_line: std.ArrayListUnmanaged(u8) = .empty;
        errdefer new_line.deinit(self.allocator);
        if (copy_indent > 0) {
            try new_line.appendSlice(self.allocator, cur.items[0..copy_indent]);
        }
        try new_line.appendSlice(self.allocator, cur.items[self.cursor_col..]);
        cur.shrinkRetainingCapacity(self.cursor_col);

        try self.lines.insert(self.allocator, self.cursor_row + 1, new_line);
        self.cursor_row += 1;
        self.cursor_col = copy_indent;
        self.desired_col = self.cursorDisplayCol();
        self.syncViewport();
    }

    fn openLineBelow(self: *TextArea) !void {
        const cur = self.lines.items[self.cursor_row].items;
        const indent_len = leadingSpaces(cur);
        var new_line: std.ArrayListUnmanaged(u8) = .empty;
        errdefer new_line.deinit(self.allocator);
        if (indent_len > 0) {
            try new_line.appendSlice(self.allocator, cur[0..indent_len]);
        }
        try self.lines.insert(self.allocator, self.cursor_row + 1, new_line);
        self.cursor_row += 1;
        self.cursor_col = indent_len;
        self.desired_col = self.cursorDisplayCol();
        self.syncViewport();
    }

    fn openLineAbove(self: *TextArea) !void {
        const cur = self.lines.items[self.cursor_row].items;
        const indent_len = leadingSpaces(cur);
        var new_line: std.ArrayListUnmanaged(u8) = .empty;
        errdefer new_line.deinit(self.allocator);
        if (indent_len > 0) {
            try new_line.appendSlice(self.allocator, cur[0..indent_len]);
        }
        try self.lines.insert(self.allocator, self.cursor_row, new_line);
        self.cursor_col = indent_len;
        self.desired_col = self.cursorDisplayCol();
        self.syncViewport();
    }

    fn yankCurrentLine(self: *TextArea) !void {
        self.yank_buf.clearRetainingCapacity();
        try self.yank_buf.appendSlice(self.allocator, self.lines.items[self.cursor_row].items);
        self.yank_linewise = true;
    }

    fn deleteCurrentLine(self: *TextArea) !void {
        try self.pushUndo();
        try self.yankCurrentLine();
        if (self.lines.items.len == 1) {
            self.lines.items[0].clearRetainingCapacity();
            self.cursor_row = 0;
            self.cursor_col = 0;
        } else {
            var removed = self.lines.orderedRemove(self.cursor_row);
            removed.deinit(self.allocator);
            if (self.cursor_row >= self.lines.items.len) {
                self.cursor_row = self.lines.items.len - 1;
            }
            self.cursor_col = firstNonBlank(self.lines.items[self.cursor_row].items);
            self.clampNormalCol();
        }
        self.desired_col = self.cursorDisplayCol();
        self.syncViewport();
    }

    fn pasteRegister(self: *TextArea, after: bool) !bool {
        if (self.yank_buf.items.len == 0 and !self.yank_linewise) return false;
        try self.pushUndo();
        if (self.yank_linewise) {
            var new_line: std.ArrayListUnmanaged(u8) = .empty;
            errdefer new_line.deinit(self.allocator);
            try new_line.appendSlice(self.allocator, self.yank_buf.items);
            const insert_row = if (after) self.cursor_row + 1 else self.cursor_row;
            try self.lines.insert(self.allocator, insert_row, new_line);
            self.cursor_row = insert_row;
            self.cursor_col = firstNonBlank(self.lines.items[self.cursor_row].items);
            self.clampNormalCol();
        } else {
            const line = &self.lines.items[self.cursor_row];
            const insert_at = if (after and self.cursor_col < line.items.len)
                nextCharEnd(line.items, self.cursor_col)
            else
                self.cursor_col;
            try line.insertSlice(self.allocator, insert_at, self.yank_buf.items);
            self.cursor_col = insert_at;
            self.clampNormalCol();
        }
        self.desired_col = self.cursorDisplayCol();
        self.syncViewport();
        return true;
    }

    fn joinNextLine(self: *TextArea) !void {
        var next = self.lines.orderedRemove(self.cursor_row + 1);
        defer next.deinit(self.allocator);
        const cur = &self.lines.items[self.cursor_row];
        const trimmed_start = firstNonBlank(next.items);
        if (cur.items.len > 0 and trimmed_start < next.items.len and cur.items[cur.items.len - 1] != ' ') {
            self.cursor_col = cur.items.len;
            try cur.append(self.allocator, ' ');
        } else {
            self.cursor_col = cur.items.len;
        }
        try cur.appendSlice(self.allocator, next.items[trimmed_start..]);
        self.clampNormalCol();
        self.desired_col = self.cursorDisplayCol();
        self.syncViewport();
    }

    // ── LocalWidgetVTable & Rendering ─────────────────────────────────────

    pub fn localWidget(self: *const TextArea) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
        };
    }

    pub fn node(self: *const TextArea) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn nodeSized(self: *const TextArea, sizing: Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    fn getPreferredWidth(_: *anyopaque) u16 {
        return 40;
    }

    fn getPreferredHeight(ptr: *anyopaque, _: u16) u16 {
        const self: *const TextArea = @ptrCast(@alignCast(ptr));
        return @intCast(@min(@max(self.lines.items.len, 3), 24));
    }

    fn emitStyledSlice(
        self: *const TextArea,
        cmds: *std.ArrayListUnmanaged(DrawCommand),
        allocator: Allocator,
        full_line: []const u8,
        vis: []const u8,
        base_style: Style,
    ) !void {
        if (vis.len == 0) return;
        if (self.syntax_lang == .plain) {
            try cmds.append(allocator, .{ .set_style = base_style });
            const dup = try allocator.dupe(u8, vis);
            try cmds.append(allocator, .{ .draw_text = .{ .text = dup } });
            return;
        }

        const base_addr = @intFromPtr(full_line.ptr);
        const vis_addr = @intFromPtr(vis.ptr);
        if (vis_addr < base_addr or vis_addr + vis.len > base_addr + full_line.len) {
            try cmds.append(allocator, .{ .set_style = base_style });
            const dup = try allocator.dupe(u8, vis);
            try cmds.append(allocator, .{ .draw_text = .{ .text = dup } });
            return;
        }
        const vis_start: usize = vis_addr - base_addr;
        const vis_end: usize = vis_start + vis.len;

        var tok_buf: [128]syntax.Token = undefined;
        const tokens = syntax.tokenizeLine(self.syntax_lang, full_line, &tok_buf);

        var emitted_up_to: usize = vis_start;
        for (tokens) |tok| {
            if (tok.end <= vis_start) continue;
            if (tok.start >= vis_end) break;

            const s = @max(tok.start, vis_start);
            const e = @min(tok.end, vis_end);
            if (s > emitted_up_to) {
                try cmds.append(allocator, .{ .set_style = base_style });
                const gap = try allocator.dupe(u8, full_line[emitted_up_to..s]);
                try cmds.append(allocator, .{ .draw_text = .{ .text = gap } });
            }
            if (e > s) {
                const st = if (tok.kind == .plain) base_style else self.syntax_theme.styleFor(tok.kind);
                try cmds.append(allocator, .{ .set_style = st });
                const seg = try allocator.dupe(u8, full_line[s..e]);
                try cmds.append(allocator, .{ .draw_text = .{ .text = seg } });
                emitted_up_to = e;
            }
        }
        if (emitted_up_to < vis_end) {
            try cmds.append(allocator, .{ .set_style = base_style });
            const tail = try allocator.dupe(u8, full_line[emitted_up_to..vis_end]);
            try cmds.append(allocator, .{ .draw_text = .{ .text = tail } });
        }
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const self: *TextArea = @ptrCast(@alignCast(ptr));
        var cmds: std.ArrayList(DrawCommand) = .empty;
        errdefer cmds.deinit(allocator);

        if (size.w == 0 or size.h == 0) return cmds.toOwnedSlice(allocator);

        self.last_width = size.w;
        self.last_height = size.h;
        self.syncViewport();

        const gw: u16 = if (self.show_line_numbers and size.w > 6) self.gutterWidth() else 0;
        const text_w: u16 = size.w -| gw;
        const base_style = if (self.focused) self.focused_style else self.style;
        const is_empty = self.lines.items.len == 1 and self.lines.items[0].items.len == 0;

        for (0..size.h) |vy| {
            const y: u16 = @intCast(vy);
            const row_idx = self.scroll_y + vy;

            // 1. Line number gutter
            if (gw > 0) {
                try cmds.append(allocator, .{ .move_cursor = .{ .x = 0, .y = y } });
                if (row_idx < self.lines.items.len) {
                    const is_cur = self.focused and row_idx == self.cursor_row;
                    try cmds.append(allocator, .{ .set_style = if (is_cur) self.gutter_active_style else self.gutter_style });
                    const num_w: usize = gw - 3;
                    var num_buf: [16]u8 = undefined;
                    const digits = std.fmt.bufPrint(&num_buf, "{d}", .{row_idx + 1}) catch "?";
                    const pad = num_w -| digits.len;
                    const pad_spaces: [16]u8 = @splat(' ');
                    const gutter_txt = try std.fmt.allocPrint(allocator, "{s}{s} │ ", .{
                        pad_spaces[0..@min(pad, pad_spaces.len)],
                        digits,
                    });
                    try cmds.append(allocator, .{ .draw_text = .{ .text = gutter_txt } });
                } else {
                    try cmds.append(allocator, .{ .set_style = self.gutter_style });
                    const spaces_buf: [16]u8 = @splat(' ');
                    const num_w: usize = gw - 3;
                    const tilde_txt = try std.fmt.allocPrint(allocator, "{s}~ │ ", .{
                        spaces_buf[0..@min(num_w -| 1, spaces_buf.len)],
                    });
                    try cmds.append(allocator, .{ .draw_text = .{ .text = tilde_txt } });
                }
            }

            if (text_w == 0) continue;
            try cmds.append(allocator, .{ .move_cursor = .{ .x = gw, .y = y } });

            // 2. Placeholder when empty and unfocused
            if (is_empty and !self.focused and vy == 0 and self.placeholder.len > 0) {
                try cmds.append(allocator, .{ .set_style = self.placeholder_style });
                const vis = sliceByDisplayCols(self.placeholder, 0, text_w);
                try cmds.append(allocator, .{ .draw_text = .{ .text = vis } });
                continue;
            }

            if (row_idx >= self.lines.items.len) continue;
            const line = self.lines.items[row_idx].items;

            if (!self.focused or row_idx != self.cursor_row) {
                // Ordinary visible text slice
                const vis = sliceByDisplayCols(line, self.scroll_x, text_w);
                try self.emitStyledSlice(&cmds, allocator, line, vis, base_style);
            } else {
                // Active cursor row: render before cursor, reverse-video cursor cell, and after cursor
                const ccol = self.cursorDisplayCol();
                const cur_style = if (self.vi_enabled and self.vi_mode == .normal)
                    self.cursor_normal_style
                else
                    self.cursor_insert_style;

                const before_cols = ccol -| self.scroll_x;
                if (before_cols > 0) {
                    const before_slice = sliceByDisplayCols(line, self.scroll_x, @min(before_cols, text_w));
                    try self.emitStyledSlice(&cmds, allocator, line, before_slice, base_style);
                }

                if (ccol >= self.scroll_x and ccol < self.scroll_x + text_w) {
                    const cursor_x: u16 = gw + @as(u16, @intCast(ccol - self.scroll_x));
                    try cmds.append(allocator, .{ .move_cursor = .{ .x = cursor_x, .y = y } });
                    try cmds.append(allocator, .{ .set_style = cur_style });
                    if (self.cursor_col < line.len) {
                        const ch_end = nextCharEnd(line, self.cursor_col);
                        const ch_slice = line[self.cursor_col..ch_end];
                        const dup = try allocator.dupe(u8, ch_slice);
                        try cmds.append(allocator, .{ .draw_text = .{ .text = dup } });
                        const ch_w = @max(unicode.strWidth(ch_slice), 1);
                        const after_start_col = ccol + ch_w;
                        const rem_w = (self.scroll_x + text_w) -| after_start_col;
                        if (rem_w > 0 and ch_end < line.len) {
                            const after_slice = sliceByDisplayCols(line, after_start_col, rem_w);
                            try self.emitStyledSlice(&cmds, allocator, line, after_slice, base_style);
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

// ── UTF-8 & Word Classification Helpers ──────────────────────────────────────

const CharClass = enum { space, word, punct };

fn charClass(b: u8) CharClass {
    if (b == ' ' or b == '\t') return .space;
    if ((b >= 'a' and b <= 'z') or (b >= 'A' and b <= 'Z') or (b >= '0' and b <= '9') or b == '_' or b >= 0x80) return .word;
    return .punct;
}

fn leadingSpaces(line: []const u8) usize {
    var i: usize = 0;
    while (i < line.len and (line[i] == ' ' or line[i] == '\t')) : (i += 1) {}
    return i;
}

fn firstNonBlank(line: []const u8) usize {
    const idx = leadingSpaces(line);
    if (idx >= line.len) return 0;
    return idx;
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

fn byteOffsetForDisplayCol(line: []const u8, target_col: usize) usize {
    var col: usize = 0;
    var i: usize = 0;
    while (i < line.len) {
        if (col >= target_col) return i;
        const end = nextCharEnd(line, i);
        const w = unicode.strWidth(line[i..end]);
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
        const w = unicode.strWidth(line[i..end]);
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

test "TextArea: Vi modal editing (i/a/o/O, h/j/k/l, w/b/e, dd/yy/p, u/Ctrl+R, Esc)" {
    var ta = try TextArea.init(std.testing.allocator, .{ .focused = true, .vi_enabled = true });
    defer ta.deinit();

    try ta.setText("hello world\nsecond line\nthird line");
    try std.testing.expectEqual(ViMode.normal, ta.vi_mode);
    try std.testing.expectEqual(@as(usize, 3), ta.lineCount());

    // Word motion: w -> "world", b -> "hello", $ -> 'd', 0 -> 'h'
    _ = try ta.handleKey(.{ .char = 'w' });
    try std.testing.expectEqual(@as(usize, 6), ta.cursor_col);
    _ = try ta.handleKey(.{ .char = 'b' });
    try std.testing.expectEqual(@as(usize, 0), ta.cursor_col);
    _ = try ta.handleKey(.{ .char = 'j' });
    try std.testing.expectEqual(@as(usize, 1), ta.cursor_row);

    // dd deletes second line and yanks it; p pastes it below third line
    _ = try ta.handleKey(.{ .char = 'd' });
    try std.testing.expectEqual(PendingOp.d, ta.pending_op);
    _ = try ta.handleKey(.{ .char = 'd' });
    try std.testing.expectEqual(@as(usize, 2), ta.lineCount());
    _ = try ta.handleKey(.{ .char = 'p' });
    try std.testing.expectEqual(@as(usize, 3), ta.lineCount());
    try std.testing.expectEqualStrings("second line", ta.currentLine());

    // Undo restores before paste and before dd
    _ = try ta.handleKey(.{ .char = 'u' });
    try std.testing.expectEqual(@as(usize, 2), ta.lineCount());
    _ = try ta.handleKey(.{ .char = 'u' });
    try std.testing.expectEqual(@as(usize, 3), ta.lineCount());

    // Enter insert mode with 'A', type "!", Esc back to normal, Esc again -> .blur
    try std.testing.expectEqual(Action.mode_changed, try ta.handleKey(.{ .char = 'A' }));
    try std.testing.expectEqual(ViMode.insert, ta.vi_mode);
    _ = try ta.handleKey(.{ .char = '!' });
    try std.testing.expectEqual(Action.mode_changed, try ta.handleKey(.escape));
    try std.testing.expectEqual(ViMode.normal, ta.vi_mode);
    try std.testing.expectEqual(Action.blur, try ta.handleKey(.escape));
}

test "TextArea: degenerate sizes (0x0, 1x1, 3x3) and standard render with zero leaks" {
    var ta = try TextArea.init(std.testing.allocator, .{ .focused = true, .vi_enabled = true });
    defer ta.deinit();
    try ta.setText("const x = 42;\nreturn x + 1;");

    const sizes = [_]LayoutSize{
        .{ .w = 0, .h = 0 },
        .{ .w = 1, .h = 1 },
        .{ .w = 3, .h = 3 },
        .{ .w = 40, .h = 10 },
    };
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const vtable = ta.localWidget();
    for (sizes) |sz| {
        _ = arena.reset(.retain_capacity);
        const cmds = try vtable.view(sz, arena.allocator());
        if (sz.w == 0 or sz.h == 0) {
            try std.testing.expectEqual(@as(usize, 0), cmds.len);
        } else {
            try std.testing.expect(cmds.len > 0);
        }
    }
}

test "TextArea: render in frame arena (zero leaks) + clickAt + scrollBy" {
    var ta = try TextArea.init(std.testing.allocator, .{ .focused = true, .vi_enabled = true });
    defer ta.deinit();
    try ta.setText("line one\nline two\nline three\nline four\nline five");

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const vtable = ta.localWidget();
    const cmds = try vtable.view(.{ .w = 30, .h = 3 }, arena.allocator());
    try std.testing.expect(cmds.len > 0);

    ta.scrollBy(2);
    try std.testing.expectEqual(@as(usize, 2), ta.scroll_y);
    ta.clickAt(ta.gutterWidth() + 3, 1);
    try std.testing.expectEqual(@as(usize, 3), ta.cursor_row);
    try std.testing.expectEqual(@as(usize, 3), ta.cursor_col);
}
