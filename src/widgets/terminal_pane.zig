//! Live Embeddable PTY Shell Widget (`TerminalPane`).
//!
//! Spawns an interactive shell (`$SHELL` / `/bin/zsh` / `/bin/sh`) inside a
//! POSIX pseudoterminal (`forkpty`), polls non-blockingly on each frame tick,
//! parses VT100/ANSI CSI + 16/256/TrueColor SGR sequences into a screen grid,
//! forwards keyboard input, and auto-resizes via `TIOCSWINSZ`.
//!
//! Default-background cells keep `bg = DEFAULT_COLOR`, so a `TerminalPane`
//! hosted inside a translucent `FloatingWindow` gets real-time frosted-glass
//! transparency automatically!

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const layout = @import("../layout.zig");
const render_commands = @import("../render_commands.zig");
const thermite = @import("thermite");
const Key = thermite.terminal.Key;

const LayoutNode = layout.LayoutNode;
const LocalWidgetVTable = layout.LocalWidgetVTable;
const LayoutSize = layout.Size;
const Sizing = layout.Sizing;
const DrawCommand = render_commands.DrawCommand;
const Style = render_commands.Style;
const StyleColor = render_commands.StyleColor;

const Winsize = extern struct {
    ws_row: u16,
    ws_col: u16,
    ws_xpixel: u16 = 0,
    ws_ypixel: u16 = 0,
};

extern "c" fn forkpty(amaster: *c_int, name: ?[*]u8, termp: ?*anyopaque, winp: ?*const Winsize) c_int;
extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;
extern "c" fn execlp(file: [*:0]const u8, arg0: [*:0]const u8, ...) c_int;
extern "c" fn _exit(status: c_int) noreturn;
extern "c" fn kill(pid: c_int, sig: c_int) c_int;
extern "c" fn waitpid(pid: c_int, status: ?*c_int, options: c_int) c_int;
extern "c" fn ioctl(fd: c_int, req: c_ulong, ...) c_int;
extern "c" fn fcntl(fd: c_int, cmd: c_int, ...) c_int;
extern "c" fn read(fd: c_int, buf: [*]u8, count: usize) isize;
extern "c" fn write(fd: c_int, buf: [*]const u8, count: usize) isize;
extern "c" fn close(fd: c_int) c_int;

const TIOCSWINSZ: c_ulong = if (builtin.os.tag == .macos) 0x80087467 else 0x5414;
const F_GETFL: c_int = 3;
const F_SETFL: c_int = 4;
const O_NONBLOCK: c_int = if (builtin.os.tag == .macos) 0x0004 else 0x0800;
const SIGHUP: c_int = 1;
const WNOHANG: c_int = 1;

pub const TermCell = struct {
    ch: u21 = ' ',
    fg: ?StyleColor = null,
    bg: ?StyleColor = null,
    bold: bool = false,
    dim: bool = false,
    italic: bool = false,
    underline: bool = false,
    reverse: bool = false,
};

const ParseState = enum {
    normal,
    esc,
    csi,
    osc,
    osc_esc,
};

pub const TerminalPane = struct {
    allocator: Allocator,
    cols: u16 = 0,
    rows: u16 = 0,
    cells: []TermCell = &.{},
    cur_x: u16 = 0,
    cur_y: u16 = 0,

    // Active SGR attributes
    cur_fg: ?StyleColor = null,
    cur_bg: ?StyleColor = null,
    cur_bold: bool = false,
    cur_dim: bool = false,
    cur_italic: bool = false,
    cur_underline: bool = false,
    cur_reverse: bool = false,

    // VT parser state
    parse_state: ParseState = .normal,
    csi_buf: [64]u8 = undefined,
    csi_len: usize = 0,
    utf8_buf: [4]u8 = undefined,
    utf8_len: usize = 0,
    utf8_need: usize = 0,

    // PTY process state
    master_fd: c_int = -1,
    child_pid: c_int = -1,
    exited: bool = false,
    focused: bool = false,

    pub fn init(allocator: Allocator) TerminalPane {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *TerminalPane) void {
        self.stop();
        if (self.cells.len > 0) {
            self.allocator.free(self.cells);
            self.cells = &.{};
        }
    }

    pub fn isRunning(self: *const TerminalPane) bool {
        return self.master_fd >= 0 and !self.exited;
    }

    /// Spawn an interactive shell in a PTY sized to `cols x rows`.
    pub fn spawnShell(self: *TerminalPane, cols: u16, rows: u16) !void {
        self.stop();
        const c = @max(cols, 16);
        const r = @max(rows, 4);
        try self.resizeGrid(c, r);

        var master: c_int = -1;
        const ws = Winsize{ .ws_row = r, .ws_col = c };
        const pid = forkpty(&master, null, null, &ws);
        if (pid < 0) return error.ForkPtyFailed;

        if (pid == 0) {
            // Child process inside new PTY
            _ = setenv("TERM", "xterm-256color", 1);
            _ = setenv("COLORTERM", "truecolor", 1);
            const shell: [*:0]const u8 = if (std.c.getenv("SHELL")) |s| s else "/bin/zsh";
            _ = execlp(shell, shell, @as(?[*:0]const u8, null));
            _ = execlp("/bin/sh", "/bin/sh", @as(?[*:0]const u8, null));
            _exit(127);
        }

        // Parent: set non-blocking mode on master PTY fd
        const flags = fcntl(master, F_GETFL);
        if (flags >= 0) {
            _ = fcntl(master, F_SETFL, flags | O_NONBLOCK);
        }
        self.master_fd = master;
        self.child_pid = pid;
        self.exited = false;
    }

    pub fn stop(self: *TerminalPane) void {
        if (self.child_pid > 0) {
            _ = kill(self.child_pid, SIGHUP);
            var status: c_int = 0;
            _ = waitpid(self.child_pid, &status, WNOHANG);
            self.child_pid = -1;
        }
        if (self.master_fd >= 0) {
            _ = close(self.master_fd);
            self.master_fd = -1;
        }
        self.exited = true;
    }

    /// Non-blocking drain of pending PTY output into the VT screen grid.
    /// Returns `true` if any new bytes were consumed.
    pub fn poll(self: *TerminalPane) bool {
        if (self.master_fd < 0 or self.exited) return false;
        var buf: [4096]u8 = undefined;
        var got_any = false;
        var rounds: usize = 0;
        while (rounds < 8) : (rounds += 1) {
            const n = read(self.master_fd, &buf, buf.len);
            if (n > 0) {
                got_any = true;
                self.feedBytes(buf[0..@intCast(n)]);
            } else if (n == 0) {
                self.exited = true;
                self.feedBytes("\r\n[shell exited]\r\n");
                break;
            } else {
                // EAGAIN / EWOULDBLOCK -> no more data right now
                break;
            }
        }
        // Check non-blocking child exit
        if (self.child_pid > 0 and !self.exited) {
            var status: c_int = 0;
            const res = waitpid(self.child_pid, &status, WNOHANG);
            if (res == self.child_pid) {
                self.exited = true;
                self.child_pid = -1;
            }
        }
        return got_any;
    }

    /// Forward a Phosphor `Key` to the live PTY shell.
    pub fn sendKey(self: *TerminalPane, key: Key) void {
        if (self.master_fd < 0 or self.exited) return;
        switch (key) {
            .char => |ch| {
                var ubuf: [4]u8 = undefined;
                const len = std.unicode.utf8Encode(ch, &ubuf) catch return;
                _ = write(self.master_fd, &ubuf, len);
            },
            .enter => _ = write(self.master_fd, "\r", 1),
            .backspace => _ = write(self.master_fd, "\x7f", 1),
            .tab => _ = write(self.master_fd, "\t", 1),
            .escape => _ = write(self.master_fd, "\x1b", 1),
            .up => _ = write(self.master_fd, "\x1b[A", 3),
            .down => _ = write(self.master_fd, "\x1b[B", 3),
            .right => _ = write(self.master_fd, "\x1b[C", 3),
            .left => _ = write(self.master_fd, "\x1b[D", 3),
            .home => _ = write(self.master_fd, "\x1b[H", 3),
            .end => _ = write(self.master_fd, "\x1b[F", 3),
            .delete => _ = write(self.master_fd, "\x1b[3~", 4),
            .ctrl_c => _ = write(self.master_fd, "\x03", 1),
            .ctrl_d => _ = write(self.master_fd, "\x04", 1),
            .ctrl_l => _ = write(self.master_fd, "\x0c", 1),
            .ctrl_u => _ = write(self.master_fd, "\x15", 1),
            .ctrl_w => _ = write(self.master_fd, "\x17", 1),
            .ctrl_a => _ = write(self.master_fd, "\x01", 1),
            .ctrl_e => _ = write(self.master_fd, "\x05", 1),
            .ctrl_k => _ = write(self.master_fd, "\x0b", 1),
            .ctrl_r => _ = write(self.master_fd, "\x12", 1),
            .ctrl_z => _ = write(self.master_fd, "\x1a", 1),
            else => {},
        }
    }

    pub fn resizeGrid(self: *TerminalPane, new_cols: u16, new_rows: u16) !void {
        if (new_cols == 0 or new_rows == 0) return;
        if (new_cols == self.cols and new_rows == self.rows) return;

        const total: usize = @as(usize, new_cols) * @as(usize, new_rows);
        const next = try self.allocator.alloc(TermCell, total);
        @memset(next, TermCell{});

        const copy_r = @min(self.rows, new_rows);
        const copy_c = @min(self.cols, new_cols);
        for (0..copy_r) |r| {
            for (0..copy_c) |c| {
                next[r * new_cols + c] = self.cells[r * self.cols + c];
            }
        }

        if (self.cells.len > 0) self.allocator.free(self.cells);
        self.cells = next;
        self.cols = new_cols;
        self.rows = new_rows;
        self.cur_x = @min(self.cur_x, new_cols -| 1);
        self.cur_y = @min(self.cur_y, new_rows -| 1);

        if (self.master_fd >= 0 and !self.exited) {
            const ws = Winsize{ .ws_row = new_rows, .ws_col = new_cols };
            _ = ioctl(self.master_fd, TIOCSWINSZ, &ws);
        }
    }

    /// Feed raw VT100/ANSI bytes into the screen grid (also directly unit-testable without a PTY!).
    pub fn feedBytes(self: *TerminalPane, data: []const u8) void {
        if (self.cols == 0 or self.rows == 0) return;
        for (data) |b| {
            switch (self.parse_state) {
                .normal => {
                    if (self.utf8_need > 0) {
                        if ((b & 0xC0) == 0x80) {
                            self.utf8_buf[self.utf8_len] = b;
                            self.utf8_len += 1;
                            if (self.utf8_len == self.utf8_need) {
                                const cp = std.unicode.utf8Decode(self.utf8_buf[0..self.utf8_len]) catch '?';
                                self.putChar(cp);
                                self.utf8_len = 0;
                                self.utf8_need = 0;
                            }
                            continue;
                        } else {
                            self.utf8_len = 0;
                            self.utf8_need = 0;
                        }
                    }
                    switch (b) {
                        0x1B => self.parse_state = .esc,
                        '\r' => self.cur_x = 0,
                        '\n' => self.lineFeed(),
                        0x08 => self.cur_x -|= 1,
                        '\t' => {
                            const next_tab = @min(((self.cur_x / 8) + 1) * 8, self.cols -| 1);
                            self.cur_x = next_tab;
                        },
                        0x07 => {}, // bell
                        else => {
                            if (b >= 0x20 and b < 0x7F) {
                                self.putChar(b);
                            } else if (b >= 0xC2 and b <= 0xF4) {
                                self.utf8_buf[0] = b;
                                self.utf8_len = 1;
                                self.utf8_need = std.unicode.utf8ByteSequenceLength(b) catch 1;
                            }
                        },
                    }
                },
                .esc => {
                    switch (b) {
                        '[' => {
                            self.parse_state = .csi;
                            self.csi_len = 0;
                        },
                        ']' => self.parse_state = .osc,
                        else => self.parse_state = .normal,
                    }
                },
                .osc => {
                    if (b == 0x07) {
                        self.parse_state = .normal;
                    } else if (b == 0x1B) {
                        self.parse_state = .osc_esc;
                    }
                },
                .osc_esc => {
                    self.parse_state = .normal;
                },
                .csi => {
                    if (b >= 0x40 and b <= 0x7E) {
                        self.execCsi(b);
                        self.parse_state = .normal;
                    } else if (self.csi_len < self.csi_buf.len) {
                        self.csi_buf[self.csi_len] = b;
                        self.csi_len += 1;
                    }
                },
            }
        }
    }

    fn putChar(self: *TerminalPane, cp: u21) void {
        if (self.cur_x >= self.cols) {
            self.cur_x = 0;
            self.lineFeed();
        }
        const idx = @as(usize, self.cur_y) * self.cols + self.cur_x;
        if (idx < self.cells.len) {
            self.cells[idx] = .{
                .ch = cp,
                .fg = self.cur_fg,
                .bg = self.cur_bg,
                .bold = self.cur_bold,
                .dim = self.cur_dim,
                .italic = self.cur_italic,
                .underline = self.cur_underline,
                .reverse = self.cur_reverse,
            };
        }
        self.cur_x += 1;
    }

    fn lineFeed(self: *TerminalPane) void {
        if (self.cur_y + 1 < self.rows) {
            self.cur_y += 1;
        } else {
            // Scroll up 1 row
            const row_len: usize = self.cols;
            if (self.rows > 1) {
                std.mem.copyForwards(TermCell, self.cells[0 .. (self.rows - 1) * row_len], self.cells[row_len .. self.rows * row_len]);
            }
            @memset(self.cells[(self.rows - 1) * row_len .. self.rows * row_len], TermCell{});
        }
    }

    fn execCsi(self: *TerminalPane, final: u8) void {
        var params: [16]u16 = @splat(0);
        var pcount: usize = 0;
        const slice = self.csi_buf[0..self.csi_len];
        // Skip leading private mode prefix ('?' or '>')
        const start: usize = if (slice.len > 0 and (slice[0] == '?' or slice[0] == '>')) 1 else 0;
        if (start < slice.len) {
            var it = std.mem.splitScalar(u8, slice[start..], ';');
            while (it.next()) |tok| {
                if (pcount >= params.len) break;
                params[pcount] = std.fmt.parseInt(u16, tok, 10) catch 0;
                pcount += 1;
            }
        }
        const p0 = if (pcount > 0) params[0] else 0;
        const p1 = if (pcount > 1) params[1] else 0;

        switch (final) {
            'A' => self.cur_y -|= @max(p0, 1),
            'B' => self.cur_y = @min(self.cur_y +| @max(p0, 1), self.rows -| 1),
            'C' => self.cur_x = @min(self.cur_x +| @max(p0, 1), self.cols -| 1),
            'D' => self.cur_x -|= @max(p0, 1),
            'G' => self.cur_x = @min((if (p0 > 0) p0 - 1 else 0), self.cols -| 1),
            'H', 'f' => {
                self.cur_y = @min((if (p0 > 0) p0 - 1 else 0), self.rows -| 1);
                self.cur_x = @min((if (p1 > 0) p1 - 1 else 0), self.cols -| 1);
            },
            'J' => {
                if (p0 == 2 or p0 == 3) {
                    @memset(self.cells, TermCell{});
                } else if (p0 == 0) {
                    const from = @as(usize, self.cur_y) * self.cols + self.cur_x;
                    if (from < self.cells.len) @memset(self.cells[from..], TermCell{});
                }
            },
            'K' => {
                const row_off = @as(usize, self.cur_y) * self.cols;
                if (p0 == 0) {
                    const from = row_off + @min(self.cur_x, self.cols);
                    @memset(self.cells[from .. row_off + self.cols], TermCell{});
                } else if (p0 == 2) {
                    @memset(self.cells[row_off .. row_off + self.cols], TermCell{});
                } else if (p0 == 1) {
                    const to = row_off + @min(self.cur_x + 1, self.cols);
                    @memset(self.cells[row_off..to], TermCell{});
                }
            },
            'm' => self.applySgr(params[0..@max(pcount, 1)]),
            else => {},
        }
    }

    fn applySgr(self: *TerminalPane, params: []const u16) void {
        var i: usize = 0;
        while (i < params.len) : (i += 1) {
            const p = params[i];
            switch (p) {
                0 => {
                    self.cur_fg = null;
                    self.cur_bg = null;
                    self.cur_bold = false;
                    self.cur_dim = false;
                    self.cur_italic = false;
                    self.cur_underline = false;
                    self.cur_reverse = false;
                },
                1 => self.cur_bold = true,
                2 => self.cur_dim = true,
                3 => self.cur_italic = true,
                4 => self.cur_underline = true,
                7 => self.cur_reverse = true,
                22 => {
                    self.cur_bold = false;
                    self.cur_dim = false;
                },
                23 => self.cur_italic = false,
                24 => self.cur_underline = false,
                27 => self.cur_reverse = false,
                30...37 => self.cur_fg = .{ .rgb = ansi16Rgb(@intCast(p - 30)) },
                39 => self.cur_fg = null,
                40...47 => self.cur_bg = .{ .rgb = ansi16Rgb(@intCast(p - 40)) },
                49 => self.cur_bg = null,
                90...97 => self.cur_fg = .{ .rgb = ansi16Rgb(@intCast(p - 90 + 8)) },
                100...107 => self.cur_bg = .{ .rgb = ansi16Rgb(@intCast(p - 100 + 8)) },
                38, 48 => {
                    const is_fg = (p == 38);
                    if (i + 2 < params.len and params[i + 1] == 5) {
                        const col = StyleColor{ .rgb = ansi256Rgb(@intCast(params[i + 2] & 0xFF)) };
                        if (is_fg) self.cur_fg = col else self.cur_bg = col;
                        i += 2;
                    } else if (i + 4 < params.len and params[i + 1] == 2) {
                        const col = StyleColor.fromRgb(
                            @intCast(params[i + 2] & 0xFF),
                            @intCast(params[i + 3] & 0xFF),
                            @intCast(params[i + 4] & 0xFF),
                        );
                        if (is_fg) self.cur_fg = col else self.cur_bg = col;
                        i += 4;
                    }
                },
                else => {},
            }
        }
    }

    fn ansi16Rgb(idx: u8) u32 {
        const table = [16]u32{
            0x1E222A, 0xE06C75, 0x98C379, 0xE5C07B,
            0x61AFEF, 0xC678DD, 0x56B6C2, 0xABB2BF,
            0x5C6370, 0xFF7B86, 0xB5E890, 0xFFD68A,
            0x79C0FF, 0xD898F0, 0x76D8E4, 0xFFFFFF,
        };
        return table[idx & 0x0F];
    }

    fn ansi256Rgb(idx: u8) u32 {
        if (idx < 16) return ansi16Rgb(idx);
        if (idx >= 232) {
            const g: u32 = 8 + @as(u32, idx - 232) * 10;
            return (g << 16) | (g << 8) | g;
        }
        const n = idx - 16;
        const r: u32 = (n / 36) * 51;
        const g: u32 = ((n / 6) % 6) * 51;
        const b: u32 = (n % 6) * 51;
        return (r << 16) | (g << 8) | b;
    }

    pub fn localWidget(self: *TerminalPane) LocalWidgetVTable {
        return .{
            .ptr = @ptrCast(self),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
        };
    }

    pub fn node(self: *TerminalPane) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    fn getPreferredWidth(_: *anyopaque) u16 {
        return 40;
    }

    fn getPreferredHeight(_: *anyopaque, _: u16) u16 {
        return 12;
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const self: *TerminalPane = @ptrCast(@alignCast(ptr));
        var cmds: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer cmds.deinit(allocator);

        if (size.w == 0 or size.h == 0) {
            return cmds.toOwnedSlice(allocator);
        }

        // Auto-resize PTY grid to match the floating window's live inner rect!
        self.resizeGrid(size.w, size.h) catch {};
        if (self.cells.len == 0) {
            return cmds.toOwnedSlice(allocator);
        }

        const draw_rows = @min(size.h, self.rows);
        const draw_cols = @min(size.w, self.cols);

        for (0..draw_rows) |ry| {
            try cmds.append(allocator, .{ .move_cursor = .{ .x = 0, .y = @intCast(ry) } });
            const row_off = ry * self.cols;
            var rx: usize = 0;
            while (rx < draw_cols) : (rx += 1) {
                const cell = self.cells[row_off + rx];
                const is_cur = self.focused and ry == self.cur_y and rx == self.cur_x;
                const st = Style{
                    .fg = cell.fg,
                    .bg = cell.bg,
                    .bold = cell.bold,
                    .dim = cell.dim,
                    .italic = cell.italic,
                    .underline = cell.underline,
                    .reverse = cell.reverse or is_cur,
                };
                try cmds.append(allocator, .{ .set_style = st });
                var ubuf: [4]u8 = undefined;
                const ulen = std.unicode.utf8Encode(cell.ch, &ubuf) catch 1;
                const s = try allocator.dupe(u8, ubuf[0..ulen]);
                try cmds.append(allocator, .{ .draw_text = .{ .text = s } });
            }
        }
        try cmds.append(allocator, .reset_attributes);
        return cmds.toOwnedSlice(allocator);
    }
};

// ─────────────────────────────────────────────────────────────
// Unit Tests
// ─────────────────────────────────────────────────────────────

test "TerminalPane: VT100 CSI/SGR parsing, scrolling, and resize with zero leaks" {
    var tp = TerminalPane.init(std.testing.allocator);
    defer tp.deinit();

    try tp.resizeGrid(20, 4);
    tp.feedBytes("\x1b[32mhello\x1b[0m world\r\nline 2\r\nline 3\r\nline 4\r\nline 5");
    // Should have scrolled 1 row up so row 0 is "line 2" and row 3 is "line 5"
    try std.testing.expectEqual(@as(u21, 'l'), tp.cells[0].ch);
    try std.testing.expectEqual(@as(u21, '2'), tp.cells[5].ch);
    try std.testing.expectEqual(@as(u21, '5'), tp.cells[3 * 20 + 5].ch);

    // TrueColor SGR + render produces valid DrawCommands with zero leaks
    tp.feedBytes("\x1b[1;1H\x1b[38;2;51;255;136mOK");
    try std.testing.expectEqual(@as(u21, 'O'), tp.cells[0].ch);
    try std.testing.expectEqual(@as(?StyleColor, StyleColor.fromRgb(51, 255, 136)), tp.cells[0].fg);

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const cmds = try tp.localWidget().viewFn(tp.localWidget().ptr, .{ .w = 20, .h = 4 }, arena.allocator());
    try std.testing.expect(cmds.len > 0);
}
