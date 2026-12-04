const std = @import("std");
const render_commands = @import("render_commands.zig");
const DrawCommand = render_commands.DrawCommand;
const BoxStyle = render_commands.BoxStyle;
const unicode = @import("unicode");

// Thermite imports for ThermiteBackend (use module import, not path)
const thermite = @import("thermite");
const ThermiteRenderer = thermite.Renderer;
const ThermiteCell = thermite.Cell;
const DEFAULT_COLOR = thermite.DEFAULT_COLOR;

/// Convert CGA Color enum to 24-bit RGB
pub fn colorToRgb(color: render_commands.Color) u32 {
    return switch (color) {
        .black => 0x000000,
        .blue => 0x0000AA,
        .green => 0x00AA00,
        .cyan => 0x00AAAA,
        .red => 0xAA0000,
        .magenta => 0xAA00AA,
        .brown => 0xAA5500,
        .light_gray => 0xAAAAAA,
        .dark_gray => 0x555555,
        .light_blue => 0x5555FF,
        .light_green => 0x55FF55,
        .light_cyan => 0x55FFFF,
        .light_red => 0xFF5555,
        .light_magenta => 0xFF55FF,
        .yellow => 0xFFFF55,
        .white => 0xFFFFFF,
    };
}

/// Event types that backends produce
pub const Event = union(enum) {
    key: Key,
    resize: Size,
    paste_start,
    paste_end,
    tick,
    none,
};

// Re-export Key from thermite (canonical definition)
pub const Key = thermite.terminal.Key;

pub const Size = struct {
    cols: u16,
    rows: u16,
};

/// Backend interface - abstracts terminal I/O for testing
pub const Backend = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        execute: *const fn (ptr: *anyopaque, cmds: []const DrawCommand) void,
        readEvent: *const fn (ptr: *anyopaque) anyerror!?Event,
        getSize: *const fn (ptr: *anyopaque) Size,
        deinit: *const fn (ptr: *anyopaque) void,
    };

    pub fn execute(self: Backend, cmds: []const DrawCommand) void {
        self.vtable.execute(self.ptr, cmds);
    }

    pub fn readEvent(self: Backend) !?Event {
        return self.vtable.readEvent(self.ptr);
    }

    pub fn getSize(self: Backend) Size {
        return self.vtable.getSize(self.ptr);
    }

    pub fn deinit(self: Backend) void {
        self.vtable.deinit(self.ptr);
    }
};

// ─────────────────────────────────────────────────────────────
// Terminal Backend - real terminal I/O
// ─────────────────────────────────────────────────────────────

pub const TerminalBackend = struct {
    const tui = @import("tui.zig");
    const TerminalState = @import("terminal_state.zig").TerminalState;

    terminal_state: ?TerminalState,
    allocator: std.mem.Allocator,

    pub fn init(allocator: std.mem.Allocator) !TerminalBackend {
        var term = try TerminalState.init();
        TerminalState.global = null; // Will be set after storage
        try term.enableRawMode();

        var self = TerminalBackend{
            .terminal_state = term,
            .allocator = allocator,
        };

        // Set global pointer to our stored state
        TerminalState.global = &self.terminal_state.?;

        return self;
    }

    pub fn deinit(self: *TerminalBackend) void {
        if (self.terminal_state) |*state| {
            state.deinit();
            self.terminal_state = null;
        }
    }

    pub fn backend(self: *TerminalBackend) Backend {
        return .{
            .ptr = self,
            .vtable = &.{
                .execute = executeImpl,
                .readEvent = readEventImpl,
                .getSize = getSizeImpl,
                .deinit = deinitImpl,
            },
        };
    }

    fn executeImpl(ptr: *anyopaque, cmds: []const DrawCommand) void {
        _ = ptr;
        const tui_mod = @import("tui.zig");

        for (cmds) |cmd| {
            switch (cmd) {
                .move_cursor => |pos| {
                    tui_mod.moveTo(pos.x, pos.y) catch {};
                },
                .draw_text => |text| {
                    tui_mod.printText(text.text) catch {};
                },
                .draw_box => |box| {
                    tui_mod.drawBox(box.x, box.y, box.width, box.height, mapBoxStyle(box.style)) catch {};
                },
                .clear_screen => {
                    tui_mod.clearScreen() catch {};
                },
                .clear_line => {
                    tui_mod.printText("\x1b[K") catch {};
                },
                .set_color => |color| {
                    if (color.fg) |fg| {
                        if (color.bg) |bg| {
                            tui_mod.setColor(@intFromEnum(fg), @intFromEnum(bg)) catch {};
                        }
                    }
                },
                .reset_attributes => {
                    tui_mod.printText("\x1b[0m") catch {};
                },
                .show_cursor => |vis| {
                    tui_mod.showCursor(vis.visible) catch {};
                },
                .flush => {
                    tui_mod.flush() catch {};
                },
                else => {},
            }
        }
    }

    fn mapBoxStyle(style: BoxStyle) @import("tui.zig").BoxStyle {
        return switch (style) {
            .square => .Single,
            .rounded => .Rounded,
            .single => .Single,
            .double => .Double,
            .dotted => .Single,
            .heavy => .Single,
        };
    }

    fn readEventImpl(ptr: *anyopaque) anyerror!?Event {
        _ = ptr;
        // Use existing key reading logic
        return readKeyAsEvent();
    }

    fn getSizeImpl(ptr: *anyopaque) Size {
        _ = ptr;
        const tui_mod = @import("tui.zig");
        const size = tui_mod.getSize();
        return .{ .cols = size.cols, .rows = size.rows };
    }

    fn deinitImpl(ptr: *anyopaque) void {
        const self: *TerminalBackend = @ptrCast(@alignCast(ptr));
        self.deinit();
    }
};

/// Read a key and convert to Event
fn readKeyAsEvent() !?Event {
    const tui = @import("tui.zig");

    // Check for pending resize first (from SIGWINCH)
    if (tui.checkResize()) |new_size| {
        return .{ .resize = .{ .cols = new_size.cols, .rows = new_size.rows } };
    }

    const stdin = std.posix.STDIN_FILENO;
    const posix = std.posix;

    // Poll for input with 16ms timeout (~60fps responsiveness)
    var pfd = [_]posix.pollfd{.{
        .fd = stdin,
        .events = posix.POLL.IN,
        .revents = 0,
    }};
    const ready = posix.poll(&pfd, 16) catch |err| {
        if (err == error.Interrupted) {
            // SIGWINCH interrupted poll - check for resize immediately
            if (tui.checkResize()) |new_size| {
                return .{ .resize = .{ .cols = new_size.cols, .rows = new_size.rows } };
            }
            return null;
        }
        return err;
    };
    if (ready == 0) {
        // Check for resize after poll timeout
        if (tui.checkResize()) |new_size| {
            return .{ .resize = .{ .cols = new_size.cols, .rows = new_size.rows } };
        }
        return null; // Timeout
    }

    var buf: [1]u8 = undefined;
    _ = try std.posix.read(stdin, &buf);
    const c = buf[0];

    // Control characters
    if (c < 32) {
        return .{ .key = switch (c) {
            1 => .ctrl_a,
            3 => .ctrl_c,
            4 => .ctrl_d,
            5 => .ctrl_e,
            11 => .ctrl_k,
            12 => .ctrl_l,
            15 => .ctrl_o,
            21 => .ctrl_u,
            23 => .ctrl_w,
            9 => .tab,
            10, 13 => .enter,
            27 => return readEscapeSequence(stdin),
            else => .{ .unknown = c },
        } };
    }

    if (c == 127) {
        return .{ .key = .backspace };
    }

    if (c >= 32 and c < 127) {
        return .{ .key = .{ .char = c } };
    }

    // UTF-8
    if (c >= 0x80) {
        return readUtf8Event(stdin, c);
    }

    return .{ .key = .{ .unknown = c } };
}

fn readEscapeSequence(stdin: std.posix.fd_t) !?Event {
    const posix = std.posix;

    var pfd = [_]posix.pollfd{.{
        .fd = stdin,
        .events = posix.POLL.IN,
        .revents = 0,
    }};

    const ready = try posix.poll(&pfd, 50);
    if (ready == 0) {
        return .{ .key = .escape };
    }

    var buf: [1]u8 = undefined;
    _ = try std.posix.read(stdin, &buf);

    if (buf[0] == '[') {
        _ = try std.posix.read(stdin, &buf);

        // Check for bracketed paste
        if (buf[0] == '2') {
            var seq: [3]u8 = undefined;
            _ = try std.posix.read(stdin, &seq);
            if (seq[0] == '0' and seq[1] == '0' and seq[2] == '~') {
                return .paste_start;
            }
            if (seq[0] == '0' and seq[1] == '1' and seq[2] == '~') {
                return .paste_end;
            }
        }

        return .{ .key = switch (buf[0]) {
            'A' => .up,
            'B' => .down,
            'C' => .right,
            'D' => .left,
            'H' => .home,
            'F' => .end,
            '3' => blk: {
                _ = try std.posix.read(stdin, &buf);
                if (buf[0] == '~') break :blk .delete;
                break :blk .{ .unknown = buf[0] };
            },
            '1' => blk: {
                _ = try std.posix.read(stdin, &buf);
                if (buf[0] == ';') {
                    _ = try std.posix.read(stdin, &buf); // modifier
                    _ = try std.posix.read(stdin, &buf); // direction
                    if (buf[0] == 'C') break :blk .ctrl_right;
                    if (buf[0] == 'D') break :blk .ctrl_left;
                }
                break :blk .{ .unknown = buf[0] };
            },
            else => .{ .unknown = buf[0] },
        } };
    }

    if (buf[0] == 'O') {
        _ = try std.posix.read(stdin, &buf);
        return .{ .key = switch (buf[0]) {
            'H' => .home,
            'F' => .end,
            else => .{ .unknown = buf[0] },
        } };
    }

    // Alt+Enter
    if (buf[0] == 13 or buf[0] == 10) {
        return .{ .key = .ctrl_o }; // Treat as newline insert
    }

    return .{ .key = .{ .unknown = buf[0] } };
}

fn readUtf8Event(stdin: std.posix.fd_t, first_byte: u8) !?Event {
    const len: usize = if (first_byte & 0xF0 == 0xF0) 4 else if (first_byte & 0xE0 == 0xE0) 3 else if (first_byte & 0xC0 == 0xC0) 2 else return .{ .key = .{ .unknown = first_byte } };

    var utf8_buf: [4]u8 = undefined;
    utf8_buf[0] = first_byte;

    const bytes_read = try std.posix.read(stdin, utf8_buf[1..len]);
    if (bytes_read != len - 1) {
        return .{ .key = .{ .unknown = first_byte } };
    }

    const codepoint = std.unicode.utf8Decode(utf8_buf[0..len]) catch return .{ .key = .{ .unknown = first_byte } };
    return .{ .key = .{ .char = codepoint } };
}

// ─────────────────────────────────────────────────────────────
// Memory Backend - for testing
// ─────────────────────────────────────────────────────────────

pub const MemoryBackend = struct {
    cells: [][]Cell,
    width: u16,
    height: u16,
    cursor_x: u16,
    cursor_y: u16,
    cursor_visible: bool = false,
    current_fg: u32 = DEFAULT_COLOR,
    current_bg: u32 = DEFAULT_COLOR,
    current_bold: bool = false,
    current_dim: bool = false,
    current_italic: bool = false,
    current_underline: bool = false,
    current_reverse: bool = false,
    event_queue: std.ArrayList(Event),
    allocator: std.mem.Allocator,

    pub const Cell = struct {
        char: u21 = ' ',
        fg: u32 = thermite.DEFAULT_COLOR,
        bg: u32 = thermite.DEFAULT_COLOR,
        bold: bool = false,
        dim: bool = false,
        italic: bool = false,
        underline: bool = false,
        reverse: bool = false,
        wide_continuation: bool = false,
    };

    pub fn init(allocator: std.mem.Allocator, width: u16, height: u16) !MemoryBackend {
        const cells = try allocGrid(allocator, width, height);

        return .{
            .cells = cells,
            .width = width,
            .height = height,
            .cursor_x = 0,
            .cursor_y = 0,
            .cursor_visible = false,
            .current_fg = DEFAULT_COLOR,
            .current_bg = DEFAULT_COLOR,
            .current_bold = false,
            .current_dim = false,
            .current_italic = false,
            .current_underline = false,
            .current_reverse = false,
            .event_queue = .empty,
            .allocator = allocator,
        };
    }

    fn allocGrid(allocator: std.mem.Allocator, width: u16, height: u16) ![][]Cell {
        var cells = try allocator.alloc([]Cell, height);
        var allocated_rows: usize = 0;
        errdefer {
            for (cells[0..allocated_rows]) |row| {
                allocator.free(row);
            }
            allocator.free(cells);
        }
        for (0..height) |y| {
            cells[y] = try allocator.alloc(Cell, width);
            allocated_rows += 1;
            for (0..width) |x| {
                cells[y][x] = .{};
            }
        }
        return cells;
    }

    pub fn deinit(self: *MemoryBackend) void {
        for (self.cells) |row| {
            self.allocator.free(row);
        }
        self.allocator.free(self.cells);
        self.event_queue.deinit(self.allocator);
    }

    /// Resize the virtual screen buffer, clearing contents and clamping cursor.
    pub fn resize(self: *MemoryBackend, width: u16, height: u16) !void {
        const new_cells = try allocGrid(self.allocator, width, height);
        for (self.cells) |row| {
            self.allocator.free(row);
        }
        self.allocator.free(self.cells);
        self.cells = new_cells;
        self.width = width;
        self.height = height;
        self.cursor_x = @min(self.cursor_x, width -| 1);
        self.cursor_y = @min(self.cursor_y, height -| 1);
    }

    /// Clear all cells and reset cursor to (0, 0).
    pub fn clear(self: *MemoryBackend) void {
        for (self.cells) |row| {
            for (row) |*cell| {
                cell.* = .{};
            }
        }
        self.cursor_x = 0;
        self.cursor_y = 0;
    }

    /// Execute draw commands directly on this MemoryBackend.
    pub fn execute(self: *MemoryBackend, cmds: []const DrawCommand) void {
        executeImpl(self, cmds);
    }

    pub fn backend(self: *MemoryBackend) Backend {
        return .{
            .ptr = self,
            .vtable = &.{
                .execute = executeImpl,
                .readEvent = readEventImpl,
                .getSize = getSizeImpl,
                .deinit = deinitImpl,
            },
        };
    }

    /// Inject an event for testing
    pub fn injectEvent(self: *MemoryBackend, event: Event) !void {
        try self.event_queue.append(self.allocator, event);
    }

    /// Get cell at position (for assertions)
    pub fn getCell(self: *const MemoryBackend, x: u16, y: u16) Cell {
        if (y >= self.height or x >= self.width) return .{};
        return self.cells[y][x];
    }

    /// Get row y as a UTF-8 string with trailing spaces trimmed (skips wide continuation cells).
    pub fn rowText(self: *const MemoryBackend, y: u16, allocator: std.mem.Allocator) ![]u8 {
        if (y >= self.height) return try allocator.alloc(u8, 0);

        var result: std.ArrayList(u8) = .empty;
        defer result.deinit(allocator);

        for (self.cells[y]) |cell| {
            if (cell.wide_continuation) continue;
            var buf: [4]u8 = undefined;
            const len = std.unicode.utf8Encode(cell.char, &buf) catch continue;
            try result.appendSlice(allocator, buf[0..len]);
        }

        // Trim trailing spaces
        while (result.items.len > 0 and result.items[result.items.len - 1] == ' ') {
            _ = result.pop();
        }

        return result.toOwnedSlice(allocator);
    }

    /// Get line as string (alias for rowText for backwards compatibility)
    pub fn getLine(self: *const MemoryBackend, y: u16, allocator: std.mem.Allocator) ![]u8 {
        return self.rowText(y, allocator);
    }

    /// Snapshot the entire screen as rows joined by '\n' with trailing spaces trimmed per line.
    pub fn screenText(self: *const MemoryBackend, allocator: std.mem.Allocator) ![]u8 {
        var result: std.ArrayList(u8) = .empty;
        defer result.deinit(allocator);

        for (0..self.height) |y| {
            if (y > 0) {
                try result.append(allocator, '\n');
            }
            const line_start = result.items.len;
            for (self.cells[y]) |cell| {
                if (cell.wide_continuation) continue;
                var buf: [4]u8 = undefined;
                const len = std.unicode.utf8Encode(cell.char, &buf) catch continue;
                try result.appendSlice(allocator, buf[0..len]);
            }
            while (result.items.len > line_start and result.items[result.items.len - 1] == ' ') {
                _ = result.pop();
            }
        }

        return result.toOwnedSlice(allocator);
    }

    /// Encode row y into `out_buf`, trimming trailing spaces and skipping wide continuations.
    fn encodeRowTrimmed(self: *const MemoryBackend, y: usize, out_buf: []u8) []const u8 {
        var len: usize = 0;
        for (self.cells[y]) |cell| {
            if (cell.wide_continuation) continue;
            var utf8_buf: [4]u8 = undefined;
            const n = std.unicode.utf8Encode(cell.char, &utf8_buf) catch continue;
            if (len + n > out_buf.len) break;
            @memcpy(out_buf[len..][0..n], utf8_buf[0..n]);
            len += n;
        }
        while (len > 0 and out_buf[len - 1] == ' ') {
            len -= 1;
        }
        return out_buf[0..len];
    }

    /// Return true if the rendered screen text contains `needle` (supports single- and multi-line needles).
    pub fn containsText(self: *const MemoryBackend, needle: []const u8) bool {
        if (needle.len == 0) return true;
        if (self.height == 0) return false;

        var row_buf: [4096]u8 = undefined;

        if (std.mem.indexOfScalar(u8, needle, '\n') == null) {
            // Fast single-line search
            for (0..self.height) |y| {
                const row = self.encodeRowTrimmed(y, &row_buf);
                if (std.mem.indexOf(u8, row, needle) != null) return true;
            }
            return false;
        }

        // Multi-line needle: match against consecutive trimmed rows
        var part_count: usize = 1;
        for (needle) |b| {
            if (b == '\n') part_count += 1;
        }
        if (part_count > self.height) return false;

        const max_start = self.height - part_count;
        for (0..max_start + 1) |start_y| {
            var iter = std.mem.splitScalar(u8, needle, '\n');
            var part_idx: usize = 0;
            var matched = true;
            while (iter.next()) |part| : (part_idx += 1) {
                const row = self.encodeRowTrimmed(start_y + part_idx, &row_buf);
                if (part_idx == 0) {
                    if (!std.mem.endsWith(u8, row, part)) {
                        matched = false;
                        break;
                    }
                } else if (part_idx == part_count - 1) {
                    if (!std.mem.startsWith(u8, row, part)) {
                        matched = false;
                        break;
                    }
                } else {
                    if (!std.mem.eql(u8, row, part)) {
                        matched = false;
                        break;
                    }
                }
            }
            if (matched) return true;
        }
        return false;
    }

    fn setCellStyled(self: *MemoryBackend, x: u16, y: u16, cp: u21, wide_continuation: bool) void {
        if (x >= self.width or y >= self.height) return;
        self.cells[y][x] = .{
            .char = cp,
            .fg = self.current_fg,
            .bg = self.current_bg,
            .bold = self.current_bold,
            .dim = self.current_dim,
            .italic = self.current_italic,
            .underline = self.current_underline,
            .reverse = self.current_reverse,
            .wide_continuation = wide_continuation,
        };
    }

    fn drawText(self: *MemoryBackend, text: []const u8) void {
        var i: usize = 0;
        while (i < text.len) {
            const byte = text[i];
            if (byte == '\n') {
                if (self.cursor_y + 1 < self.height) {
                    self.cursor_y += 1;
                } else {
                    self.cursor_y = self.height;
                }
                self.cursor_x = 0;
                i += 1;
                continue;
            }
            if (byte == '\r') {
                self.cursor_x = 0;
                i += 1;
                continue;
            }

            const cp_len = std.unicode.utf8ByteSequenceLength(byte) catch 1;
            const valid_len = if (i + cp_len <= text.len) cp_len else 1;
            const cp: u21 = if (i + cp_len <= text.len)
                std.unicode.utf8Decode(text[i..][0..cp_len]) catch byte
            else
                byte;

            const raw_w = unicode.codePointWidth(cp);
            if (raw_w > 0) {
                const w: u16 = @intCast(raw_w);
                if (self.cursor_y < self.height and self.cursor_x < self.width) {
                    if (w == 2 and self.cursor_x + 1 >= self.width) {
                        // Wide character does not fit in the last column
                        self.cursor_x = self.width;
                    } else {
                        self.setCellStyled(self.cursor_x, self.cursor_y, cp, false);
                        if (w == 2) {
                            self.setCellStyled(self.cursor_x + 1, self.cursor_y, 0, true);
                        }
                        self.cursor_x +|= w;
                    }
                }
            }

            i += valid_len;
        }
    }

    fn drawBox(self: *MemoryBackend, x: u16, y: u16, width: u16, height: u16, style: BoxStyle) void {
        if (width < 2 or height < 2) return;

        const Chars = struct { tl: u21, tr: u21, bl: u21, br: u21, h: u21, v: u21 };
        const chars: Chars = switch (style) {
            .single, .square => .{ .tl = '┌', .tr = '┐', .bl = '└', .br = '┘', .h = '─', .v = '│' },
            .rounded => .{ .tl = '╭', .tr = '╮', .bl = '╰', .br = '╯', .h = '─', .v = '│' },
            .double => .{ .tl = '╔', .tr = '╗', .bl = '╚', .br = '╝', .h = '═', .v = '║' },
            .heavy => .{ .tl = '┏', .tr = '┓', .bl = '┗', .br = '┛', .h = '━', .v = '┃' },
            .dotted => .{ .tl = '┌', .tr = '┐', .bl = '└', .br = '┘', .h = '┄', .v = '┆' },
        };

        const right = x +| (width - 1);
        const bottom = y +| (height - 1);

        // Corners
        self.setCellStyled(x, y, chars.tl, false);
        self.setCellStyled(right, y, chars.tr, false);
        self.setCellStyled(x, bottom, chars.bl, false);
        self.setCellStyled(right, bottom, chars.br, false);

        // Horizontal edges
        var dx: u16 = 1;
        while (dx < width - 1) : (dx += 1) {
            self.setCellStyled(x +| dx, y, chars.h, false);
            self.setCellStyled(x +| dx, bottom, chars.h, false);
        }

        // Vertical edges
        var dy: u16 = 1;
        while (dy < height - 1) : (dy += 1) {
            self.setCellStyled(x, y +| dy, chars.v, false);
            self.setCellStyled(right, y +| dy, chars.v, false);
        }
    }

    fn drawLine(self: *MemoryBackend, x: u16, y: u16, length: u16, direction: render_commands.Direction, style: render_commands.LineStyle) void {
        const ch: u21 = switch (direction) {
            .horizontal => switch (style) {
                .single => '─',
                .double => '═',
                .dotted => '┄',
                .heavy => '━',
            },
            .vertical => switch (style) {
                .single => '│',
                .double => '║',
                .dotted => '┆',
                .heavy => '┃',
            },
        };

        var i: u16 = 0;
        while (i < length) : (i += 1) {
            switch (direction) {
                .horizontal => self.setCellStyled(x +| i, y, ch, false),
                .vertical => self.setCellStyled(x, y +| i, ch, false),
            }
        }
    }

    fn executeImpl(ptr: *anyopaque, cmds: []const DrawCommand) void {
        const self: *MemoryBackend = @ptrCast(@alignCast(ptr));

        for (cmds) |cmd| {
            switch (cmd) {
                .move_cursor => |pos| {
                    self.cursor_x = @min(pos.x, self.width -| 1);
                    self.cursor_y = @min(pos.y, self.height -| 1);
                },
                .draw_text => |text| {
                    self.drawText(text.text);
                },
                .draw_box => |box| {
                    self.drawBox(box.x, box.y, box.width, box.height, box.style);
                },
                .draw_line => |line| {
                    self.drawLine(line.x, line.y, line.length, line.direction, line.style);
                },
                .set_color => |color| {
                    if (color.fg) |fg| {
                        self.current_fg = colorToRgb(fg);
                    }
                    if (color.bg) |bg| {
                        self.current_bg = colorToRgb(bg);
                    }
                },
                .set_style => |style| {
                    if (style.fg) |fg| {
                        self.current_fg = fg.toU32();
                    }
                    if (style.bg) |bg| {
                        self.current_bg = bg.toU32();
                    }
                    self.current_bold = style.bold;
                    self.current_dim = style.dim;
                    self.current_italic = style.italic;
                    self.current_underline = style.underline;
                    self.current_reverse = style.reverse;
                },
                .reset_attributes => {
                    self.current_fg = DEFAULT_COLOR;
                    self.current_bg = DEFAULT_COLOR;
                    self.current_bold = false;
                    self.current_dim = false;
                    self.current_italic = false;
                    self.current_underline = false;
                    self.current_reverse = false;
                },
                .show_cursor => |vis| {
                    self.cursor_visible = vis.visible;
                },
                .clear_screen => {
                    self.clear();
                },
                .clear_line => {
                    if (self.cursor_y < self.height) {
                        for (self.cursor_x..self.width) |x| {
                            self.cells[self.cursor_y][x] = .{};
                        }
                    }
                },
                .flush, .tint_rect, .set_preserve_bg => {},
            }
        }
    }

    fn readEventImpl(ptr: *anyopaque) anyerror!?Event {
        const self: *MemoryBackend = @ptrCast(@alignCast(ptr));
        if (self.event_queue.items.len > 0) {
            return self.event_queue.orderedRemove(0);
        }
        return null;
    }

    fn getSizeImpl(ptr: *anyopaque) Size {
        const self: *MemoryBackend = @ptrCast(@alignCast(ptr));
        return .{ .cols = self.width, .rows = self.height };
    }

    fn deinitImpl(ptr: *anyopaque) void {
        const self: *MemoryBackend = @ptrCast(@alignCast(ptr));
        self.deinit();
    }
};

// ─────────────────────────────────────────────────────────────
// Thermite Backend - double-buffered differential rendering
// ─────────────────────────────────────────────────────────────

pub const ThermiteBackend = struct {
    renderer: *ThermiteRenderer,
    allocator: std.mem.Allocator,
    cursor_x: u32,
    cursor_y: u32,
    current_fg: u32,
    current_bg: u32,
    current_attrs: ThermiteCell.Attrs = .{},

    pub fn init(allocator: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map) !ThermiteBackend {
        const tui = @import("tui.zig");

        const renderer = try ThermiteRenderer.init(allocator, io, env);

        // Install resize handler for SIGWINCH
        tui.installResizeHandler();

        return .{
            .renderer = renderer,
            .allocator = allocator,
            .cursor_x = 0,
            .cursor_y = 0,
            .current_fg = DEFAULT_COLOR, // Terminal default
            .current_bg = DEFAULT_COLOR, // Terminal default (transparent)
        };
    }

    pub fn deinit(self: *ThermiteBackend) void {
        self.renderer.deinit();
    }

    /// Handle terminal resize - reallocate planes for new size
    pub fn resize(self: *ThermiteBackend, new_size: Size) !void {
        const Plane = thermite.Plane;

        // Create new planes with new size
        const new_front = try Plane.init(self.allocator, new_size.cols, new_size.rows);
        errdefer new_front.deinit();

        const new_back = try Plane.init(self.allocator, new_size.cols, new_size.rows);
        errdefer new_back.deinit();

        // Free old planes
        self.renderer.front_plane.deinit();
        self.renderer.back_plane.deinit();

        // Update renderer with new planes
        self.renderer.front_plane = new_front;
        self.renderer.back_plane = new_back;
        self.renderer.term_width = new_size.cols;
        self.renderer.term_height = new_size.rows;
        self.renderer.first_frame = true; // Clear screen
        self.renderer.force_full_render = true; // Skip diff, render every cell

        // Reset cursor
        self.cursor_x = 0;
        self.cursor_y = 0;
    }

    pub fn backend(self: *ThermiteBackend) Backend {
        return .{
            .ptr = self,
            .vtable = &.{
                .execute = executeImpl,
                .readEvent = readEventImpl,
                .getSize = getSizeImpl,
                .deinit = deinitImpl,
            },
        };
    }

    /// Present the back buffer - call this after execute to show changes
    pub fn present(self: *ThermiteBackend) !void {
        try self.renderer.renderDifferential();
    }

    /// Measure actual display latency using terminal round-trip sync.
    /// Returns nanoseconds from write to terminal acknowledgment.
    pub fn measureDisplayLatency(self: *ThermiteBackend) !i128 {
        return self.renderer.measureDisplayLatency();
    }

    fn executeImpl(ptr: *anyopaque, cmds: []const DrawCommand) void {
        const self: *ThermiteBackend = @ptrCast(@alignCast(ptr));

        for (cmds) |cmd| {
            switch (cmd) {
                .move_cursor => |pos| {
                    self.cursor_x = pos.x;
                    self.cursor_y = pos.y;
                },
                .draw_text => |text| {
                    self.writeText(text.text);
                },
                .clear_screen => {
                    self.renderer.clearBackBuffer();
                    self.cursor_x = 0;
                    self.cursor_y = 0;
                },
                .clear_line => {
                    self.clearLine();
                },
                .set_color => |color| {
                    if (color.fg) |fg| {
                        self.current_fg = colorToRgb(fg);
                    }
                    if (color.bg) |bg| {
                        self.current_bg = colorToRgb(bg);
                    }
                },
                .set_style => |style| {
                    if (style.fg) |fg| {
                        self.current_fg = fg.toU32();
                    }
                    if (style.bg) |bg| {
                        self.current_bg = bg.toU32();
                    }
                    self.current_attrs = .{
                        .bold = style.bold,
                        .dim = style.dim,
                        .italic = style.italic,
                        .underline = style.underline,
                        .reverse = style.reverse,
                    };
                },
                .reset_attributes => {
                    self.current_fg = DEFAULT_COLOR;
                    self.current_bg = DEFAULT_COLOR;
                    self.current_attrs = .{};
                },
                .flush => {
                    // Present the frame
                    self.present() catch {};
                    // Move terminal cursor to the stored position
                    var buf: [32]u8 = undefined;
                    const seq = std.fmt.bufPrint(&buf, "\x1b[{};{}H", .{ self.cursor_y + 1, self.cursor_x + 1 }) catch return;
                    thermite.terminal.writeAll(self.renderer.io, self.renderer.ttyfd, seq) catch {};
                },
                .show_cursor => |vis| {
                    // Position terminal cursor at stored position before showing/hiding
                    // This ensures cursor appears at the right place, not wherever terminal left it
                    var pos_buf: [32]u8 = undefined;
                    const pos_seq = std.fmt.bufPrint(&pos_buf, "\x1b[{};{}H", .{ self.cursor_y + 1, self.cursor_x + 1 }) catch return;
                    thermite.terminal.writeAll(self.renderer.io, self.renderer.ttyfd, pos_seq) catch {};

                    const cursor_seq = if (vis.visible) "\x1b[?25h" else "\x1b[?25l";
                    thermite.terminal.writeAll(self.renderer.io, self.renderer.ttyfd, cursor_seq) catch {};
                },
                else => {},
            }
        }
    }

    fn writeText(self: *ThermiteBackend, text: []const u8) void {
        var i: usize = 0;
        while (i < text.len) {
            const byte = text[i];

            if (byte == '\n') {
                self.cursor_y += 1;
                self.cursor_x = 0;
                i += 1;
                continue;
            }

            // Decode UTF-8 to get codepoint and byte length
            const codepoint_len = std.unicode.utf8ByteSequenceLength(byte) catch 1;
            const codepoint = if (i + codepoint_len <= text.len)
                std.unicode.utf8Decode(text[i..][0..codepoint_len]) catch byte
            else
                byte;

            if (ThermiteCell.isCombiningMark(codepoint)) {
                if (self.cursor_x > 0 and self.cursor_x - 1 < self.renderer.term_width and self.cursor_y < self.renderer.term_height) {
                    if (self.renderer.back_plane.getCell(self.cursor_x - 1, self.cursor_y)) |prev| {
                        var updated = prev.*;
                        updated.pushCombining(codepoint);
                        self.renderer.back_plane.setCell(self.cursor_x - 1, self.cursor_y, updated);
                    }
                }
            } else if (self.cursor_x < self.renderer.term_width and
                self.cursor_y < self.renderer.term_height)
            {
                self.renderer.back_plane.setCell(self.cursor_x, self.cursor_y, .{
                    .ch = codepoint,
                    .fg = self.current_fg,
                    .bg = self.current_bg,
                    .attrs = self.current_attrs,
                });
                self.cursor_x += 1;
            }

            i += codepoint_len;
        }
    }

    fn clearLine(self: *ThermiteBackend) void {
        if (self.cursor_y >= self.renderer.term_height) return;

        var x = self.cursor_x;
        while (x < self.renderer.term_width) : (x += 1) {
            self.renderer.back_plane.setCell(x, self.cursor_y, ThermiteCell.init());
        }
    }

    fn readEventImpl(ptr: *anyopaque) anyerror!?Event {
        _ = ptr;
        // Use the shared key reading logic
        return readKeyAsEvent();
    }

    fn getSizeImpl(ptr: *anyopaque) Size {
        const self: *ThermiteBackend = @ptrCast(@alignCast(ptr));
        return .{
            .cols = @intCast(self.renderer.term_width),
            .rows = @intCast(self.renderer.term_height),
        };
    }

    fn deinitImpl(ptr: *anyopaque) void {
        const self: *ThermiteBackend = @ptrCast(@alignCast(ptr));
        self.deinit();
    }
};

// ─────────────────────────────────────────────────────────────
// Tests
// ─────────────────────────────────────────────────────────────

test "MemoryBackend basic operations" {
    var mem = try MemoryBackend.init(std.testing.allocator, 40, 10);
    defer mem.deinit();

    const b = mem.backend();

    b.execute(&.{
        .{ .move_cursor = .{ .x = 5, .y = 2 } },
        .{ .draw_text = .{ .text = "Hello" } },
    });

    try std.testing.expectEqual(@as(u21, 'H'), mem.getCell(5, 2).char);
    try std.testing.expectEqual(@as(u21, 'o'), mem.getCell(9, 2).char);
}

test "MemoryBackend event injection" {
    var mem = try MemoryBackend.init(std.testing.allocator, 40, 10);
    defer mem.deinit();

    try mem.injectEvent(.{ .key = .{ .char = 'a' } });
    try mem.injectEvent(.{ .key = .enter });

    const b = mem.backend();

    const e1 = try b.readEvent();
    try std.testing.expect(e1 != null);
    try std.testing.expectEqual(Key{ .char = 'a' }, e1.?.key);

    const e2 = try b.readEvent();
    try std.testing.expect(e2 != null);
    try std.testing.expectEqual(Key.enter, e2.?.key);

    const e3 = try b.readEvent();
    try std.testing.expect(e3 == null);
}

test "MemoryBackend getLine" {
    var mem = try MemoryBackend.init(std.testing.allocator, 40, 10);
    defer mem.deinit();

    mem.backend().execute(&.{
        .{ .move_cursor = .{ .x = 0, .y = 0 } },
        .{ .draw_text = .{ .text = "Test Line" } },
    });

    const line = try mem.getLine(0, std.testing.allocator);
    defer std.testing.allocator.free(line);

    try std.testing.expectEqualStrings("Test Line", line);
}

test "MemoryBackend UTF-8 and wide characters" {
    var mem = try MemoryBackend.init(std.testing.allocator, 20, 4);
    defer mem.deinit();

    mem.execute(&.{
        .{ .move_cursor = .{ .x = 0, .y = 0 } },
        .{ .draw_text = .{ .text = "Hi 你好!" } },
    });

    try std.testing.expectEqual(@as(u21, 'H'), mem.getCell(0, 0).char);
    try std.testing.expect(!mem.getCell(0, 0).wide_continuation);
    try std.testing.expectEqual(@as(u21, '你'), mem.getCell(3, 0).char);
    try std.testing.expect(!mem.getCell(3, 0).wide_continuation);
    try std.testing.expect(mem.getCell(4, 0).wide_continuation);
    try std.testing.expectEqual(@as(u21, '好'), mem.getCell(5, 0).char);
    try std.testing.expect(mem.getCell(6, 0).wide_continuation);
    try std.testing.expectEqual(@as(u21, '!'), mem.getCell(7, 0).char);
    try std.testing.expectEqual(@as(u16, 8), mem.cursor_x);

    const row = try mem.rowText(0, std.testing.allocator);
    defer std.testing.allocator.free(row);
    try std.testing.expectEqualStrings("Hi 你好!", row);
    try std.testing.expect(mem.containsText("你好"));
}

test "MemoryBackend colors, attributes, reset, and cursor visibility" {
    var mem = try MemoryBackend.init(std.testing.allocator, 20, 4);
    defer mem.deinit();

    try std.testing.expect(!mem.cursor_visible);
    try std.testing.expectEqual(DEFAULT_COLOR, mem.getCell(0, 0).fg);
    try std.testing.expectEqual(DEFAULT_COLOR, mem.getCell(0, 0).bg);

    mem.execute(&.{
        .{ .set_color = .{ .fg = .light_green, .bg = .blue } },
        .{ .move_cursor = .{ .x = 1, .y = 1 } },
        .{ .draw_text = .{ .text = "A" } },
        .reset_attributes,
        .{ .draw_text = .{ .text = "B" } },
        .{ .show_cursor = .{ .visible = true } },
    });

    const a = mem.getCell(1, 1);
    try std.testing.expectEqual(@as(u21, 'A'), a.char);
    try std.testing.expectEqual(@as(u32, 0x55FF55), a.fg);
    try std.testing.expectEqual(@as(u32, 0x0000AA), a.bg);

    const b = mem.getCell(2, 1);
    try std.testing.expectEqual(@as(u21, 'B'), b.char);
    try std.testing.expectEqual(DEFAULT_COLOR, b.fg);
    try std.testing.expectEqual(DEFAULT_COLOR, b.bg);

    try std.testing.expect(mem.cursor_visible);
    try std.testing.expectEqual(@as(u16, 3), mem.cursor_x);
    try std.testing.expectEqual(@as(u16, 1), mem.cursor_y);

    mem.execute(&.{.{ .show_cursor = .{ .visible = false } }});
    try std.testing.expect(!mem.cursor_visible);
}

test "MemoryBackend draw_box, draw_line, screenText, containsText, and resize" {
    var mem = try MemoryBackend.init(std.testing.allocator, 10, 4);
    defer mem.deinit();

    mem.execute(&.{
        .{ .draw_box = .{ .x = 0, .y = 0, .width = 5, .height = 3, .style = .rounded } },
        .{ .draw_line = .{ .x = 0, .y = 3, .length = 5, .direction = .horizontal, .style = .double } },
    });

    const snap = try mem.screenText(std.testing.allocator);
    defer std.testing.allocator.free(snap);

    try std.testing.expectEqualStrings(
        "╭───╮\n" ++
            "│   │\n" ++
            "╰───╯\n" ++
            "═════",
        snap,
    );
    try std.testing.expect(mem.containsText("╭───╮"));
    try std.testing.expect(mem.containsText("╭───╮\n│   │"));
    try std.testing.expect(!mem.containsText("not present"));

    try mem.resize(6, 2);
    try std.testing.expectEqual(@as(u16, 6), mem.width);
    try std.testing.expectEqual(@as(u16, 2), mem.height);
    try std.testing.expect(!mem.containsText("╭"));
}
