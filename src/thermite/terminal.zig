const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const system = builtin.os.tag;

// ANSI escape sequences
pub const CURSOR_HOME = "\x1b[H";
pub const CLEAR_SCREEN = "\x1b[2J";
pub const HIDE_CURSOR = "\x1b[?25l";
pub const SHOW_CURSOR = "\x1b[?25h";
pub const RESET_ALL = "\x1b[0m";
pub const ENTER_ALT_SCREEN = "\x1b[?1049h";
pub const EXIT_ALT_SCREEN = "\x1b[?1049l";
pub const DEVICE_STATUS_REPORT = "\x1b[5n"; // Terminal responds with \x1b[0n
pub const ENABLE_MOUSE = "\x1b[?1000h\x1b[?1002h\x1b[?1003h\x1b[?1006h";
pub const DISABLE_MOUSE = "\x1b[?1006l\x1b[?1003l\x1b[?1002l\x1b[?1000l";

pub const TerminalInfo = struct {
    fd: i32,
    width: u32,
    height: u32,
};

// Platform-specific termios
const termios = if (system == .windows) struct {
    // Windows doesn't have termios, we'll handle it differently
} else std.posix.termios;

var original_termios: ?termios = null;

// Module-level state for signal handler access
var terminal_fd: ?i32 = null;
var resize_pending: bool = false;
var cont_pending: bool = false;
var reload_pending: bool = false;

/// Write all bytes to a terminal fd
pub fn writeAll(io: Io, fd: std.posix.fd_t, bytes: []const u8) Io.File.Writer.Error!void {
    const file: Io.File = .{ .handle = fd, .flags = .{ .nonblocking = false } };
    try file.writeStreamingAll(io, bytes);
}

/// Open the controlling terminal for reading and writing
pub fn openTty(io: Io) Io.File.OpenError!std.posix.fd_t {
    const file = try Io.Dir.openFileAbsolute(io, "/dev/tty", .{ .mode = .read_write });
    return file.handle;
}

/// Close a terminal fd opened with openTty
pub fn closeTty(io: Io, fd: std.posix.fd_t) void {
    const file: Io.File = .{ .handle = fd, .flags = .{ .nonblocking = false } };
    file.close(io);
}

pub fn getTerminalInfo(io: Io) !TerminalInfo {
    const timer = @import("startup_timer");
    timer.mark("  getTerminalInfo: opening /dev/tty");

    const tty_fd = try openTty(io);
    timer.mark("  getTerminalInfo: /dev/tty opened");

    // Get terminal size
    var winsize: std.posix.winsize = undefined;

    // Platform-specific ioctl
    switch (system) {
        .linux => _ = std.os.linux.ioctl(tty_fd, std.os.linux.T.IOCGWINSZ, @intFromPtr(&winsize)),
        .macos => {
            // On macOS, we need to use the system ioctl
            const TIOCGWINSZ = 0x40087468; // macOS specific value
            _ = std.c.ioctl(tty_fd, TIOCGWINSZ, @intFromPtr(&winsize));
        },
        else => return error.UnsupportedPlatform,
    }
    timer.mark("  getTerminalInfo: ioctl done");

    return TerminalInfo{
        .fd = tty_fd,
        .width = winsize.col,
        .height = winsize.row,
    };
}

pub fn enterRawMode(io: Io, fd: i32) !void {
    const timer = @import("startup_timer");

    if (system == .windows) {
        // TODO: Windows console mode
        return;
    }

    timer.mark("  enterRawMode: tcgetattr start");
    // Save original terminal settings
    var tios = try std.posix.tcgetattr(fd);
    original_termios = tios;
    timer.mark("  enterRawMode: tcgetattr done");

    // Modify for raw mode
    // Turn off:
    // - ECHO: Don't echo input characters
    // - ICANON: Disable canonical mode (line buffering)
    // - ISIG: Disable signals so Ctrl+C/Ctrl+Z are read as input
    // - IEXTEN: Disable implementation-defined input processing (Ctrl+O, Ctrl+V, etc.)
    // - IXON: Disable software flow control (Ctrl+S/Ctrl+Q)
    tios.lflag.ECHO = false;
    tios.lflag.ICANON = false;
    tios.lflag.ISIG = false; // Handle Ctrl+C ourselves
    tios.lflag.IEXTEN = false; // Handle Ctrl+O, Ctrl+V ourselves
    tios.iflag.IXON = false;
    tios.iflag.ICRNL = false; // Don't translate CR to NL
    tios.oflag.OPOST = false; // Disable output processing

    // Set minimum characters and timeout for BLOCKING reads:
    // VMIN=1: read() blocks until at least 1 character is available
    // VTIME=0: no timeout (pure blocking like libvaxis)
    tios.cc[@intFromEnum(std.posix.V.MIN)] = 1;
    tios.cc[@intFromEnum(std.posix.V.TIME)] = 0;

    timer.mark("  enterRawMode: tcsetattr FLUSH start");
    _ = try std.posix.tcsetattr(fd, .FLUSH, tios);
    timer.mark("  enterRawMode: tcsetattr FLUSH done");

    // All terminal setup sequences combined into ONE atomic write
    // This prevents race conditions with concurrent input thread polling
    const setup_sequence = ENTER_ALT_SCREEN // Enter alternate screen buffer
    ++ "\x1b[?7l" // Disable auto-wrap mode (DECAWM)
    ++ HIDE_CURSOR // Hide cursor during rendering
    ++ CLEAR_SCREEN // Clear screen
    ++ CURSOR_HOME; // Home cursor

    try writeAll(io, fd, setup_sequence);
    timer.mark("  enterRawMode: setup sequence written");
}

pub fn exitRawMode(io: Io, fd: i32) !void {
    if (system == .windows) {
        return;
    }

    // Thorough cleanup sequence to ensure terminal is in good state:
    // 0. Disable SGR 1006 mouse tracking so terminal never emits mouse garbage on exit
    writeAll(io, fd, DISABLE_MOUSE) catch {};

    // 1. Reset all attributes (colors, bold, etc.)
    writeAll(io, fd, RESET_ALL) catch {};

    // 2. Disable synchronized output mode (in case we're mid-frame)
    writeAll(io, fd, "\x1b[?2026l") catch {};

    // 3. Re-enable auto-wrap mode (we disabled it on entry)
    writeAll(io, fd, "\x1b[?7h") catch {};

    // 4. Show cursor (in case it was hidden)
    writeAll(io, fd, SHOW_CURSOR) catch {};

    // 5. Exit alternate screen buffer - restores main screen
    writeAll(io, fd, EXIT_ALT_SCREEN) catch {};

    // 6. Reset attributes again after exiting alt screen (main screen state)
    writeAll(io, fd, RESET_ALL) catch {};

    if (original_termios) |tios| {
        _ = try std.posix.tcsetattr(fd, .FLUSH, tios);
    }
}

/// Enable SGR 1006 mouse tracking (press/release, button-event drag, any-event motion, SGR encoding)
pub fn enableMouse(io: Io, fd: i32) !void {
    if (system == .windows) return;
    try writeAll(io, fd, ENABLE_MOUSE);
}

/// Disable SGR 1006 mouse tracking
pub fn disableMouse(io: Io, fd: i32) !void {
    if (system == .windows) return;
    try writeAll(io, fd, DISABLE_MOUSE);
}

pub fn clearScreen(io: Io, fd: i32) !void {
    try writeAll(io, fd, CLEAR_SCREEN ++ CURSOR_HOME);
}

/// Clear screen with an explicit background color (for terminals that don't handle transparent well)
pub fn clearScreenWithBg(io: Io, fd: i32, r: u8, g: u8, b: u8) !void {
    var buf: [64]u8 = undefined;
    // Set background color, clear screen, reset to default
    const seq = try std.fmt.bufPrint(&buf, "\x1b[48;2;{};{};{}m" ++ CLEAR_SCREEN ++ CURSOR_HOME ++ RESET_ALL, .{ r, g, b });
    try writeAll(io, fd, seq);
}

/// Sync with the terminal - blocks until terminal has processed all prior output.
/// Uses a cursor position query (DSR) as a round-trip barrier.
/// Useful for measuring actual display latency vs write latency.
pub fn sync(io: Io, fd: i32) !void {
    // Send Device Status Report - cursor position query
    try writeAll(io, fd, "\x1b[6n");

    // Read until we get the response: \x1b[{row};{col}R
    // The response arriving means terminal has processed everything before the query
    var buf: [32]u8 = undefined;
    var total_read: usize = 0;

    while (total_read < buf.len) {
        const n = try std.posix.read(fd, buf[total_read..]);
        if (n == 0) break;
        total_read += n;

        // Look for 'R' which terminates the cursor position response
        if (std.mem.indexOfScalar(u8, buf[0..total_read], 'R') != null) {
            break;
        }
    }
}

/// Measure time for terminal to actually render (not just write completion).
/// Returns elapsed nanoseconds from write to terminal acknowledgment.
pub fn measureDisplayLatency(io: Io, fd: i32) !i128 {
    const start = Io.Timestamp.now(io, .awake);
    try sync(io, fd);
    return start.untilNow(io, .awake).toNanoseconds();
}

pub fn hideCursor(io: Io, fd: i32) !void {
    try writeAll(io, fd, HIDE_CURSOR);
}

pub fn showCursor(io: Io, fd: i32) !void {
    try writeAll(io, fd, SHOW_CURSOR);
}

pub fn moveCursor(io: Io, fd: i32, x: u32, y: u32) !void {
    var buf: [32]u8 = undefined;
    const seq = try std.fmt.bufPrint(&buf, "\x1b[{};{}H", .{ y + 1, x + 1 });
    try writeAll(io, fd, seq);
}

pub fn setForegroundColor(io: Io, fd: i32, r: u8, g: u8, b: u8) !void {
    var buf: [32]u8 = undefined;
    const seq = try std.fmt.bufPrint(&buf, "\x1b[38;2;{};{};{}m", .{ r, g, b });
    try writeAll(io, fd, seq);
}

pub fn setBackgroundColor(io: Io, fd: i32, r: u8, g: u8, b: u8) !void {
    var buf: [32]u8 = undefined;
    const seq = try std.fmt.bufPrint(&buf, "\x1b[48;2;{};{};{}m", .{ r, g, b });
    try writeAll(io, fd, seq);
}

pub fn resetColors(io: Io, fd: i32) !void {
    try writeAll(io, fd, RESET_ALL);
}

/// Set O_NONBLOCK on fd, returning the previous file status flags.
/// poll() can't stand in for this: macOS reports POLLNVAL for /dev/tty.
fn setNonblocking(fd: i32) ?usize {
    const posix = std.posix;
    const rc = posix.system.fcntl(fd, posix.F.GETFL, @as(usize, 0));
    if (posix.errno(rc) != .SUCCESS) return null;
    const old_flags: usize = @intCast(rc);
    const nonblock: usize = 1 << @bitOffsetOf(posix.O, "NONBLOCK");
    if (posix.errno(posix.system.fcntl(fd, posix.F.SETFL, old_flags | nonblock)) != .SUCCESS) return null;
    return old_flags;
}

fn restoreFlags(fd: i32, flags: usize) void {
    _ = std.posix.system.fcntl(fd, std.posix.F.SETFL, flags);
}

/// Non-blocking read from terminal (single byte - use readKeyEvent for escape sequences)
pub fn readKey(fd: i32) ?u8 {
    // Set non-blocking mode temporarily
    const old_flags = setNonblocking(fd) orelse return null;
    defer restoreFlags(fd, old_flags);

    var buf: [1]u8 = undefined;
    const result = std.posix.read(fd, &buf) catch return null;
    if (result > 0) {
        return buf[0];
    }
    return null;
}

/// Key event type for terminal input
pub const Key = union(enum) {
    // Regular characters (letters, numbers, symbols)
    char: u21,

    // Special keys
    enter,
    backspace,
    delete,
    tab,
    escape,
    insert,

    // Navigation
    up,
    down,
    left,
    right,
    home,
    end,
    page_up,
    page_down,

    // Function keys (F1-F12)
    f: u4,

    // Control key combinations
    ctrl_a,
    ctrl_b,
    ctrl_c,
    ctrl_d,
    ctrl_e,
    ctrl_f,
    ctrl_g,
    ctrl_h,
    ctrl_i,
    ctrl_j,
    ctrl_k,
    ctrl_l,
    ctrl_m,
    ctrl_n,
    ctrl_o,
    ctrl_p,
    ctrl_q,
    ctrl_r,
    ctrl_s,
    ctrl_t,
    ctrl_u,
    ctrl_v,
    ctrl_w,
    ctrl_x,
    ctrl_y,
    ctrl_z,
    ctrl_left,
    ctrl_right,
    ctrl_up,
    ctrl_down,
    ctrl_home,
    ctrl_end,

    // Alt key combinations
    alt: u21, // Alt + any character
    alt_enter,

    // Shift combinations
    shift_enter,
    shift_tab,

    unknown: u8, // Stores the first byte of unrecognized input
};

/// Mouse button identifier for SGR 1006 mouse events (append-only for HotApp C-ABI stability)
pub const MouseButton = enum(u8) { left = 0, middle = 1, right = 2, wheel_up = 3, wheel_down = 4, none = 5, wheel_left = 6, wheel_right = 7 };

/// Mouse event kind
pub const MouseKind = enum { press, release, drag, move, scroll };

/// Keyboard modifier flags attached to a mouse event
pub const Modifiers = packed struct(u8) {
    shift: bool = false,
    alt: bool = false,
    ctrl: bool = false,
    _pad: u5 = 0,
};

/// Parsed SGR 1006 mouse event with 0-based terminal coordinates
pub const MouseEvent = struct {
    x: u16,
    y: u16,
    button: MouseButton,
    kind: MouseKind,
    mods: Modifiers = .{},
};

/// Unified terminal input event (keyboard or mouse)
pub const InputEvent = union(enum) {
    key: Key,
    mouse: MouseEvent,
};

/// Result of parsing an SGR 1006 mouse event from a byte buffer
pub const MouseParseResult = struct {
    mouse: MouseEvent,
    bytes_consumed: usize,
};

/// Result of parsing a unified input event from a byte buffer
pub const InputParseResult = struct {
    event: InputEvent,
    bytes_consumed: usize,
};

/// Read a key event, parsing escape sequences for arrow keys, etc.
/// Returns null if no input available.
pub fn readKeyEvent(io: Io, fd: i32) ?Key {
    // Set non-blocking mode temporarily
    const old_flags = setNonblocking(fd) orelse return null;
    defer restoreFlags(fd, old_flags);

    var buf: [16]u8 = undefined;
    var total: usize = 0;

    // Read first byte
    const n = std.posix.read(fd, buf[0..1]) catch return null;
    if (n == 0) return null;
    total = 1;

    // If it's an escape, try to read more bytes for the sequence
    if (buf[0] == 0x1b) {
        // Small delay to allow escape sequence bytes to arrive
        io.sleep(.fromMilliseconds(1), .awake) catch {};

        // Try to read more bytes
        const more = std.posix.read(fd, buf[1..]) catch 0;
        total += more;
    }

    return parseKeySequence(buf[0..total]);
}

/// Result of parsing a key from a byte buffer
pub const ParseResult = struct {
    key: Key,
    bytes_consumed: usize,
};

/// Parse a key from a byte buffer, returning the key and bytes consumed.
/// Used for blocking read where we read multiple bytes at once.
pub fn parseKeyFromBytes(buf: []const u8) ?ParseResult {
    if (buf.len == 0) return null;

    const first = buf[0];

    // Escape sequence - need to determine length
    if (first == 0x1b) {
        if (buf.len == 1) return .{ .key = .escape, .bytes_consumed = 1 };

        // CSI sequences: ESC [
        if (buf.len >= 2 and buf[1] == '[') {
            const csi_len = findCSILength(buf[2..]);
            const total_len = 2 + csi_len;
            if (parseKeySequence(buf[0..total_len])) |key| {
                return .{ .key = key, .bytes_consumed = total_len };
            }
            return .{ .key = .escape, .bytes_consumed = 1 };
        }

        // SS3 sequences: ESC O
        if (buf.len >= 3 and buf[1] == 'O') {
            if (parseKeySequence(buf[0..3])) |key| {
                return .{ .key = key, .bytes_consumed = 3 };
            }
        }

        // Alt+key: ESC followed by another char
        if (buf.len >= 2) {
            if (parseKeySequence(buf[0..2])) |key| {
                return .{ .key = key, .bytes_consumed = 2 };
            }
        }

        return .{ .key = .escape, .bytes_consumed = 1 };
    }

    // Single byte - control char or printable
    if (parseKeySequence(buf[0..1])) |key| {
        return .{ .key = key, .bytes_consumed = 1 };
    }
    return null;
}

/// Parse a base-10 unsigned u16 parameter starting at `bytes[idx.*]`, advancing `idx.*`.
/// Returns null if there are no digits or if the value overflows u16.
fn parseDecimalU16(bytes: []const u8, idx: *usize) ?u16 {
    const start = idx.*;
    var val: u32 = 0;
    while (idx.* < bytes.len) {
        const c = bytes[idx.*];
        if (c < '0' or c > '9') break;
        val = val * 10 + (c - '0');
        if (val > std.math.maxInt(u16)) return null;
        idx.* += 1;
    }
    if (idx.* == start) return null;
    return @intCast(val);
}

/// Parse an SGR 1006 mouse sequence (`\x1b[<Cb;Cx;CyM` or `\x1b[<Cb;Cx;Cym`).
/// Converts 1-based Cx/Cy to 0-based x/y and decodes button, kind, and modifiers.
/// Returns null if `bytes` does not begin with a complete, valid SGR mouse sequence.
pub fn parseMouseSgr(bytes: []const u8) ?MouseParseResult {
    // Shortest valid sequence is "\x1b[<0;1;1M" (9 bytes)
    if (bytes.len < 9) return null;
    if (bytes[0] != 0x1b or bytes[1] != '[' or bytes[2] != '<') return null;

    var idx: usize = 3;
    const cb = parseDecimalU16(bytes, &idx) orelse return null;
    if (idx >= bytes.len or bytes[idx] != ';') return null;
    idx += 1;

    const cx = parseDecimalU16(bytes, &idx) orelse return null;
    if (idx >= bytes.len or bytes[idx] != ';') return null;
    idx += 1;

    const cy = parseDecimalU16(bytes, &idx) orelse return null;
    if (idx >= bytes.len) return null;

    const final_char = bytes[idx];
    if (final_char != 'M' and final_char != 'm') return null;
    idx += 1;

    const mods = Modifiers{
        .shift = (cb & 4) != 0,
        .alt = (cb & 8) != 0,
        .ctrl = (cb & 16) != 0,
    };

    const is_motion = (cb & 32) != 0;
    const is_wheel = (cb & 64) != 0;
    const low_bits = cb & 3;

    var button: MouseButton = undefined;
    var kind: MouseKind = undefined;

    if (is_wheel) {
        button = switch (low_bits) {
            0 => .wheel_up,
            1 => .wheel_down,
            2 => .wheel_left,
            3 => .wheel_right,
            else => .none,
        };
        kind = .scroll;
    } else if (final_char == 'm') {
        button = switch (low_bits) {
            0 => .left,
            1 => .middle,
            2 => .right,
            else => .none,
        };
        kind = .release;
    } else {
        button = switch (low_bits) {
            0 => .left,
            1 => .middle,
            2 => .right,
            else => .none,
        };
        if (is_motion) {
            kind = if (button == .none) .move else .drag;
        } else {
            kind = if (button == .none) .release else .press;
        }
    }

    return .{
        .mouse = .{
            .x = cx -| 1,
            .y = cy -| 1,
            .button = button,
            .kind = kind,
            .mods = mods,
        },
        .bytes_consumed = idx,
    };
}

/// Check if `bytes` is a valid-so-far incomplete prefix of an SGR 1006 mouse sequence (`\x1b[<...`).
fn isIncompleteMouseSgr(bytes: []const u8) bool {
    if (bytes.len < 3) return false;
    if (bytes[0] != 0x1b or bytes[1] != '[' or bytes[2] != '<') return false;
    var semis: u8 = 0;
    for (bytes[3..]) |c| {
        if (c >= '0' and c <= '9') continue;
        if (c == ';') {
            semis += 1;
            if (semis > 2) return false;
            continue;
        }
        return false;
    }
    return true;
}

/// Parse either an SGR 1006 mouse event or a keyboard event from a byte buffer.
/// Delegates non-mouse sequences to `parseKeyFromBytes`.
/// Returns null if `bytes` is empty or contains an incomplete SGR mouse sequence.
pub fn parseInputFromBytes(bytes: []const u8) ?InputParseResult {
    if (bytes.len == 0) return null;

    if (bytes.len >= 3 and bytes[0] == 0x1b and bytes[1] == '[' and bytes[2] == '<') {
        if (parseMouseSgr(bytes)) |res| {
            return .{
                .event = .{ .mouse = res.mouse },
                .bytes_consumed = res.bytes_consumed,
            };
        }
        if (isIncompleteMouseSgr(bytes)) return null;
    }

    if (parseKeyFromBytes(bytes)) |res| {
        return .{
            .event = .{ .key = res.key },
            .bytes_consumed = res.bytes_consumed,
        };
    }

    return null;
}

/// Find the length of a CSI sequence (after ESC [)
fn findCSILength(buf: []const u8) usize {
    // CSI sequences end with a letter (0x40-0x7E)
    for (buf, 0..) |c, i| {
        if (c >= 0x40 and c <= 0x7E) {
            return i + 1;
        }
    }
    return buf.len; // Incomplete sequence, consume what we have
}

/// Parse a key sequence into a Key event
fn parseKeySequence(seq: []const u8) ?Key {
    if (seq.len == 0) return null;

    const first = seq[0];

    // Escape sequence
    if (first == 0x1b) {
        if (seq.len == 1) return .escape;

        // CSI sequences: ESC [
        if (seq.len >= 2 and seq[1] == '[') {
            return parseCSISequence(seq[2..]);
        }

        // SS3 sequences: ESC O (used by some terminals for arrow keys/F keys)
        if (seq.len >= 2 and seq[1] == 'O') {
            if (seq.len >= 3) {
                return switch (seq[2]) {
                    'A' => .up,
                    'B' => .down,
                    'C' => .right,
                    'D' => .left,
                    'H' => .home,
                    'F' => .end,
                    'P' => .{ .f = 1 },
                    'Q' => .{ .f = 2 },
                    'R' => .{ .f = 3 },
                    'S' => .{ .f = 4 },
                    else => .escape,
                };
            }
            return .escape;
        }

        // Alt+Enter: ESC followed by Enter
        if (seq.len >= 2 and (seq[1] == 13 or seq[1] == 10)) {
            return .alt_enter;
        }

        return .escape;
    }

    // Control characters (Ctrl+A=1 .. Ctrl+Z=26; Tab=9, Enter=10/13, Backspace=127)
    return switch (first) {
        1 => .ctrl_a,
        2 => .ctrl_b,
        3 => .ctrl_c,
        4 => .ctrl_d,
        5 => .ctrl_e,
        6 => .ctrl_f,
        7 => .ctrl_g,
        8 => .ctrl_h,
        9 => .tab,
        10, 13 => .enter,
        11 => .ctrl_k,
        12 => .ctrl_l,
        14 => .ctrl_n,
        15 => .ctrl_o,
        16 => .ctrl_p,
        17 => .ctrl_q,
        18 => .ctrl_r,
        19 => .ctrl_s,
        20 => .ctrl_t,
        21 => .ctrl_u,
        22 => .ctrl_v,
        23 => .ctrl_w,
        24 => .ctrl_x,
        25 => .ctrl_y,
        26 => .ctrl_z,
        127 => .backspace,
        else => if (first >= 32 and first < 127) .{ .char = first } else .{ .unknown = first },
    };
}

/// Parse CSI sequence (after ESC [)
fn parseCSISequence(seq: []const u8) Key {
    if (seq.len == 0) return .escape;

    // Simple arrow keys: ESC [ A/B/C/D
    if (seq.len == 1) {
        return switch (seq[0]) {
            'A' => .up,
            'B' => .down,
            'C' => .right,
            'D' => .left,
            'H' => .home,
            'F' => .end,
            'Z' => .shift_tab,
            else => .{ .unknown = seq[0] },
        };
    }

    // Modified keys: ESC [ 1 ; <mod> <key>
    // mod: 2=shift, 3=alt, 4=shift+alt, 5=ctrl, 6=ctrl+shift, 7=ctrl+alt, 8=ctrl+shift+alt
    if (seq.len >= 3 and seq[0] == '1' and seq[1] == ';') {
        const modifier = seq[2];
        if (seq.len >= 4) {
            const key_char = seq[3];
            // Ctrl modifier (5)
            if (modifier == '5') {
                return switch (key_char) {
                    'A' => .ctrl_up,
                    'B' => .ctrl_down,
                    'C' => .ctrl_right,
                    'D' => .ctrl_left,
                    'H' => .ctrl_home,
                    'F' => .ctrl_end,
                    else => .{ .unknown = key_char },
                };
            }
            // Shift modifier (2) - just return base key for now
            if (modifier == '2') {
                return switch (key_char) {
                    'A' => .up,
                    'B' => .down,
                    'C' => .right,
                    'D' => .left,
                    else => .{ .unknown = key_char },
                };
            }
            // Alt modifier (3) - treat as base key for now
            if (modifier == '3') {
                return switch (key_char) {
                    'A' => .up,
                    'B' => .down,
                    'C' => .right,
                    'D' => .left,
                    else => .{ .unknown = key_char },
                };
            }
        }
        return .{ .unknown = seq[0] };
    }

    // Keypad/extended keys: ESC [ <num> ~
    // 1~=Home, 2~=Insert, 3~=Delete, 4~=End, 5~=PgUp, 6~=PgDn
    // 11~-15~ = F1-F5, 17~-21~ = F6-F10, 23~-24~ = F11-F12
    if (seq.len >= 2 and seq[seq.len - 1] == '~') {
        // Parse the number before ~ (saturating to avoid overflow on malformed sequences like ESC[999~)
        var num: u16 = 0;
        for (seq[0 .. seq.len - 1]) |c| {
            if (c >= '0' and c <= '9') {
                num = num *| 10 +| (c - '0');
            } else if (c == ';') {
                // Modifier follows, ignore for now
                break;
            }
        }
        return switch (num) {
            1 => .home,
            2 => .insert,
            3 => .delete,
            4 => .end,
            5 => .page_up,
            6 => .page_down,
            11 => .{ .f = 1 },
            12 => .{ .f = 2 },
            13 => .{ .f = 3 },
            14 => .{ .f = 4 },
            15 => .{ .f = 5 },
            17 => .{ .f = 6 },
            18 => .{ .f = 7 },
            19 => .{ .f = 8 },
            20 => .{ .f = 9 },
            21 => .{ .f = 10 },
            23 => .{ .f = 11 },
            24 => .{ .f = 12 },
            else => .{ .unknown = seq[0] },
        };
    }

    return .{ .unknown = seq[0] };
}

// ============================================================================
// Signal Handling
// ============================================================================

/// SIGWINCH handler - just sets flag (signal-safe)
fn handleSigwinch(_: std.posix.SIG) callconv(.c) void {
    resize_pending = true;
}

/// SIGCONT handler - process resumed after stop (signal-safe)
fn handleSigcont(_: std.posix.SIG) callconv(.c) void {
    cont_pending = true;
}

/// SIGUSR1 handler - live reload requested by dev runner (signal-safe)
fn handleSigusr1(_: std.posix.SIG) callconv(.c) void {
    reload_pending = true;
}

/// Cleanup signal handler - restores terminal state AND re-raises signal
fn handleCleanupSignal(sig: std.posix.SIG) callconv(.c) void {
    if (terminal_fd) |fd| {
        // Restore terminal state (signal-safe writes only)
        const restore = DISABLE_MOUSE ++ "\x1b[?2026l" ++ EXIT_ALT_SCREEN ++ SHOW_CURSOR ++ RESET_ALL;
        _ = std.posix.system.write(fd, restore, restore.len);
        if (original_termios) |tios| {
            _ = std.posix.tcsetattr(fd, .FLUSH, tios) catch {};
        }
    }

    // Re-raise signal with default handler so process actually dies
    var act = std.posix.Sigaction{
        .handler = .{ .handler = std.posix.SIG.DFL },
        .mask = std.posix.sigemptyset(),
        .flags = 0,
    };
    _ = std.posix.sigaction(sig, &act, null);
    _ = std.posix.raise(sig) catch {};
}

/// Install signal handlers for cleanup (Ctrl+C, etc.) and resize (SIGWINCH)
pub fn installSignalHandlers(fd: i32) void {
    terminal_fd = fd;

    if (system == .windows) return;

    // SIGWINCH for resize - don't restart syscalls (let poll return EINTR)
    var winch_act = std.posix.Sigaction{
        .handler = .{ .handler = handleSigwinch },
        .mask = std.posix.sigemptyset(),
        .flags = 0,
    };
    _ = std.posix.sigaction(std.posix.SIG.WINCH, &winch_act, null);

    // Cleanup signals - SIGINT (Ctrl+C), SIGTERM, SIGHUP
    var cleanup_act = std.posix.Sigaction{
        .handler = .{ .handler = handleCleanupSignal },
        .mask = std.posix.sigemptyset(),
        .flags = 0,
    };
    _ = std.posix.sigaction(std.posix.SIG.INT, &cleanup_act, null);
    _ = std.posix.sigaction(std.posix.SIG.TERM, &cleanup_act, null);
    _ = std.posix.sigaction(std.posix.SIG.HUP, &cleanup_act, null);
    _ = std.posix.sigaction(std.posix.SIG.ABRT, &cleanup_act, null);

    // SIGCONT - process resumed after being stopped
    var cont_act = std.posix.Sigaction{
        .handler = .{ .handler = handleSigcont },
        .mask = std.posix.sigemptyset(),
        .flags = 0,
    };
    _ = std.posix.sigaction(std.posix.SIG.CONT, &cont_act, null);

    // SIGUSR1 - live reload requested by phosphor-dev
    var usr1_act = std.posix.Sigaction{
        .handler = .{ .handler = handleSigusr1 },
        .mask = std.posix.sigemptyset(),
        .flags = 0,
    };
    _ = std.posix.sigaction(std.posix.SIG.USR1, &usr1_act, null);
}

/// Check if resize is pending without clearing the flag
/// Use this to skip rendering when another resize is imminent
pub fn isResizePending() bool {
    return resize_pending;
}

/// Check if process was resumed after being stopped (SIGCONT received).
/// Clears the flag after checking. Caller should re-enter raw mode and redraw.
pub fn checkContinue() bool {
    if (cont_pending) {
        cont_pending = false;
        return true;
    }
    return false;
}

/// Check if a live reload was requested via SIGUSR1. Clears the flag after checking.
pub fn checkReload() bool {
    if (reload_pending) {
        reload_pending = false;
        return true;
    }
    return false;
}

/// Query current terminal size directly (for validation before output)
pub fn getCurrentSize(fd: i32) ?struct { width: u32, height: u32 } {
    // Zero-initialize to detect ioctl failures (would leave garbage otherwise)
    var winsize: std.posix.winsize = std.mem.zeroes(std.posix.winsize);

    const ok = switch (system) {
        .linux => std.os.linux.errno(std.os.linux.ioctl(fd, std.os.linux.T.IOCGWINSZ, @intFromPtr(&winsize))) == .SUCCESS,
        .macos => blk: {
            const TIOCGWINSZ = 0x40087468;
            break :blk std.c.ioctl(fd, TIOCGWINSZ, @intFromPtr(&winsize)) != -1;
        },
        else => return null,
    };

    if (!ok) return null;

    if (winsize.col > 0 and winsize.row > 0) {
        return .{ .width = winsize.col, .height = winsize.row };
    }
    return null;
}

/// Check if resize is pending, returns new size if so
pub fn checkResize(fd: i32) ?struct { width: u32, height: u32 } {
    if (!resize_pending) return null;
    resize_pending = false;

    // Query fresh terminal size
    var winsize: std.posix.winsize = undefined;
    switch (system) {
        .linux => _ = std.os.linux.ioctl(fd, std.os.linux.T.IOCGWINSZ, @intFromPtr(&winsize)),
        .macos => {
            const TIOCGWINSZ = 0x40087468;
            _ = std.c.ioctl(fd, TIOCGWINSZ, @intFromPtr(&winsize));
        },
        else => return null,
    }

    if (winsize.col > 0 and winsize.row > 0) {
        return .{ .width = winsize.col, .height = winsize.row };
    }
    return null;
}

pub const PollResult = enum { ready, timeout, resize };

/// Poll for input with timeout, handles EINTR from signals.
/// Use timeout_ms = -1 for infinite blocking (preferred for input threads).
pub fn pollInput(fd: i32, timeout_ms: i32) !PollResult {
    var pfd = [_]std.posix.pollfd{.{
        .fd = fd,
        .events = std.posix.POLL.IN,
        .revents = 0,
    }};

    const ready = std.posix.poll(&pfd, timeout_ms) catch |err| {
        if (err == error.Interrupted) {
            // Signal interrupted poll - check for resize
            if (resize_pending) return .resize;
            return .timeout;
        }
        return err;
    };

    if (ready > 0) return .ready;
    if (resize_pending) return .resize;
    return .timeout;
}

/// Wake up a thread that's blocked on pollInput() by sending a Device Status Report.
/// The terminal will respond with \x1b[0n, which unblocks the read.
/// Call this before joining an input thread that uses blocking poll.
pub fn wakeReader(io: Io, fd: i32) void {
    writeAll(io, fd, DEVICE_STATUS_REPORT) catch {};
}

// ============================================================================
// Unit Tests
// ============================================================================

test "parseMouseSgr: press and release for left, middle, right buttons" {
    const testing = std.testing;

    const left_press = parseMouseSgr("\x1b[<0;1;1M").?;
    try testing.expectEqual(@as(usize, 9), left_press.bytes_consumed);
    try testing.expectEqual(MouseEvent{
        .x = 0,
        .y = 0,
        .button = .left,
        .kind = .press,
    }, left_press.mouse);

    const left_release = parseMouseSgr("\x1b[<0;1;1m").?;
    try testing.expectEqual(@as(usize, 9), left_release.bytes_consumed);
    try testing.expectEqual(MouseEvent{
        .x = 0,
        .y = 0,
        .button = .left,
        .kind = .release,
    }, left_release.mouse);

    const middle_press = parseMouseSgr("\x1b[<1;10;5M").?;
    try testing.expectEqual(@as(usize, 10), middle_press.bytes_consumed);
    try testing.expectEqual(MouseEvent{
        .x = 9,
        .y = 4,
        .button = .middle,
        .kind = .press,
    }, middle_press.mouse);

    const middle_release = parseMouseSgr("\x1b[<1;10;5m").?;
    try testing.expectEqual(MouseEvent{
        .x = 9,
        .y = 4,
        .button = .middle,
        .kind = .release,
    }, middle_release.mouse);

    const right_press = parseMouseSgr("\x1b[<2;80;24M").?;
    try testing.expectEqual(@as(usize, 11), right_press.bytes_consumed);
    try testing.expectEqual(MouseEvent{
        .x = 79,
        .y = 23,
        .button = .right,
        .kind = .press,
    }, right_press.mouse);

    const right_release = parseMouseSgr("\x1b[<2;80;24m").?;
    try testing.expectEqual(MouseEvent{
        .x = 79,
        .y = 23,
        .button = .right,
        .kind = .release,
    }, right_release.mouse);
}

test "parseMouseSgr: drag and move" {
    const testing = std.testing;

    const left_drag = parseMouseSgr("\x1b[<32;15;20M").?;
    try testing.expectEqual(MouseEvent{
        .x = 14,
        .y = 19,
        .button = .left,
        .kind = .drag,
    }, left_drag.mouse);

    const middle_drag = parseMouseSgr("\x1b[<33;15;20M").?;
    try testing.expectEqual(MouseEvent{
        .x = 14,
        .y = 19,
        .button = .middle,
        .kind = .drag,
    }, middle_drag.mouse);

    const right_drag = parseMouseSgr("\x1b[<34;15;20M").?;
    try testing.expectEqual(MouseEvent{
        .x = 14,
        .y = 19,
        .button = .right,
        .kind = .drag,
    }, right_drag.mouse);

    const move_ev = parseMouseSgr("\x1b[<35;42;13M").?;
    try testing.expectEqual(MouseEvent{
        .x = 41,
        .y = 12,
        .button = .none,
        .kind = .move,
    }, move_ev.mouse);
}

test "parseMouseSgr: scroll wheel up and down" {
    const testing = std.testing;

    const up = parseMouseSgr("\x1b[<64;12;34M").?;
    try testing.expectEqual(MouseEvent{
        .x = 11,
        .y = 33,
        .button = .wheel_up,
        .kind = .scroll,
    }, up.mouse);

    const down = parseMouseSgr("\x1b[<65;12;34M").?;
    try testing.expectEqual(MouseEvent{
        .x = 11,
        .y = 33,
        .button = .wheel_down,
        .kind = .scroll,
    }, down.mouse);
}

test "parseMouseSgr: shift, alt, ctrl modifiers and combinations" {
    const testing = std.testing;

    // Shift (4) + left press (0) = 4
    const shift_click = parseMouseSgr("\x1b[<4;5;6M").?;
    try testing.expectEqual(Modifiers{ .shift = true }, shift_click.mouse.mods);
    try testing.expectEqual(MouseButton.left, shift_click.mouse.button);
    try testing.expectEqual(MouseKind.press, shift_click.mouse.kind);

    // Alt (8) + right press (2) = 10
    const alt_click = parseMouseSgr("\x1b[<10;5;6M").?;
    try testing.expectEqual(Modifiers{ .alt = true }, alt_click.mouse.mods);
    try testing.expectEqual(MouseButton.right, alt_click.mouse.button);

    // Ctrl (16) + wheel_up (64) = 80
    const ctrl_scroll = parseMouseSgr("\x1b[<80;5;6M").?;
    try testing.expectEqual(Modifiers{ .ctrl = true }, ctrl_scroll.mouse.mods);
    try testing.expectEqual(MouseButton.wheel_up, ctrl_scroll.mouse.button);
    try testing.expectEqual(MouseKind.scroll, ctrl_scroll.mouse.kind);

    // Shift (4) + Alt (8) + Ctrl (16) + motion (32) + middle (1) = 61
    const all_mods_drag = parseMouseSgr("\x1b[<61;5;6M").?;
    try testing.expectEqual(Modifiers{ .shift = true, .alt = true, .ctrl = true }, all_mods_drag.mouse.mods);
    try testing.expectEqual(MouseButton.middle, all_mods_drag.mouse.button);
    try testing.expectEqual(MouseKind.drag, all_mods_drag.mouse.kind);

    // Shift (4) + Ctrl (16) + left release (0) = 20 with 'm'
    const shift_ctrl_release = parseMouseSgr("\x1b[<20;5;6m").?;
    try testing.expectEqual(Modifiers{ .shift = true, .ctrl = true }, shift_ctrl_release.mouse.mods);
    try testing.expectEqual(MouseButton.left, shift_ctrl_release.mouse.button);
    try testing.expectEqual(MouseKind.release, shift_ctrl_release.mouse.kind);
}

test "parseMouseSgr: multi-digit coordinates and trailing bytes" {
    const testing = std.testing;

    const seq = "\x1b[<0;250;1234Mextra";
    const res = parseMouseSgr(seq).?;
    try testing.expectEqual(@as(usize, 14), res.bytes_consumed);
    try testing.expectEqual(@as(u16, 249), res.mouse.x);
    try testing.expectEqual(@as(u16, 1233), res.mouse.y);

    // Saturating subtraction if terminal ever sends 0
    const zero = parseMouseSgr("\x1b[<0;0;0M").?;
    try testing.expectEqual(@as(u16, 0), zero.mouse.x);
    try testing.expectEqual(@as(u16, 0), zero.mouse.y);
}

test "parseMouseSgr: partial and malformed sequences return null" {
    const testing = std.testing;

    const invalid = [_][]const u8{
        "",
        "a",
        "\x1b",
        "\x1b[",
        "\x1b[<",
        "\x1b[<0",
        "\x1b[<0;",
        "\x1b[<0;1",
        "\x1b[<0;1;",
        "\x1b[<0;1;1",
        "\x1b[<;1;1M",
        "\x1b[<0;;1M",
        "\x1b[<0;1;M",
        "\x1b[<0;1;1X",
        "\x1b[<abc;1;1M",
        "\x1b[<0;1;1;2M",
        "\x1b[<70000;1;1M",
        "\x1b[<0;70000;1M",
        "\x1b[<0;1;70000M",
        "\x1b[A",
    };

    for (invalid) |seq| {
        try testing.expectEqual(@as(?MouseParseResult, null), parseMouseSgr(seq));
    }
}

test "parseInputFromBytes: mixed key and mouse byte stream" {
    const testing = std.testing;

    const stream = "a\x1b[<0;10;5M\x1b[A\x1b[<35;11;5M\x03\x1b[<0;10;5m\x1b[<65;10;5Mz";
    var events: [8]InputEvent = undefined;
    var count: usize = 0;
    var offset: usize = 0;

    while (offset < stream.len) {
        const res = parseInputFromBytes(stream[offset..]).?;
        events[count] = res.event;
        count += 1;
        offset += res.bytes_consumed;
    }

    try testing.expectEqual(@as(usize, 8), count);
    try testing.expectEqual(InputEvent{ .key = .{ .char = 'a' } }, events[0]);
    try testing.expectEqual(InputEvent{ .mouse = .{ .x = 9, .y = 4, .button = .left, .kind = .press } }, events[1]);
    try testing.expectEqual(InputEvent{ .key = .up }, events[2]);
    try testing.expectEqual(InputEvent{ .mouse = .{ .x = 10, .y = 4, .button = .none, .kind = .move } }, events[3]);
    try testing.expectEqual(InputEvent{ .key = .ctrl_c }, events[4]);
    try testing.expectEqual(InputEvent{ .mouse = .{ .x = 9, .y = 4, .button = .left, .kind = .release } }, events[5]);
    try testing.expectEqual(InputEvent{ .mouse = .{ .x = 9, .y = 4, .button = .wheel_down, .kind = .scroll } }, events[6]);
    try testing.expectEqual(InputEvent{ .key = .{ .char = 'z' } }, events[7]);
}

test "mouse enable/disable escape sequences" {
    const testing = std.testing;
    try testing.expectEqualStrings("\x1b[?1000h\x1b[?1002h\x1b[?1003h\x1b[?1006h", ENABLE_MOUSE);
    try testing.expectEqualStrings("\x1b[?1006l\x1b[?1003l\x1b[?1002l\x1b[?1000l", DISABLE_MOUSE);
}

test "parseInputFromBytes: empty and partial SGR return null" {
    const testing = std.testing;

    try testing.expectEqual(@as(?InputParseResult, null), parseInputFromBytes(""));
    try testing.expectEqual(@as(?InputParseResult, null), parseInputFromBytes("\x1b[<"));
    try testing.expectEqual(@as(?InputParseResult, null), parseInputFromBytes("\x1b[<0;12;"));
    try testing.expectEqual(@as(?InputParseResult, null), parseInputFromBytes("\x1b[<0;12;34"));

    // Malformed SGR with wrong terminator falls through cleanly instead of stalling
    const bad = parseInputFromBytes("\x1b[<0;1;1X").?;
    try testing.expectEqual(@as(usize, 9), bad.bytes_consumed);
    try testing.expect(bad.event == .key);
}

test "parseKeyFromBytes: Ctrl+P and Shift+Tab" {
    const testing = std.testing;

    const cp = parseKeyFromBytes(&[_]u8{16}).?;
    try testing.expectEqual(Key.ctrl_p, cp.key);
    try testing.expectEqual(@as(usize, 1), cp.bytes_consumed);

    const st = parseKeyFromBytes("\x1b[Z").?;
    try testing.expectEqual(Key.shift_tab, st.key);
    try testing.expectEqual(@as(usize, 3), st.bytes_consumed);

    // SGR 1006 horizontal scroll (Cb=66 left, Cb=67 right) must not masquerade as vertical scroll
    const wl = parseMouseSgr("\x1b[<66;10;5M").?;
    try testing.expectEqual(MouseButton.wheel_left, wl.mouse.button);
    try testing.expectEqual(MouseKind.scroll, wl.mouse.kind);
    const wr = parseMouseSgr("\x1b[<67;10;5M").?;
    try testing.expectEqual(MouseButton.wheel_right, wr.mouse.button);
    try testing.expectEqual(MouseKind.scroll, wr.mouse.kind);
}
