const std = @import("std");
const posix = std.posix;
const Io = std.Io;
const Environ = std.process.Environ;
const terminal = @import("terminal.zig");

/// Terminal capabilities detected at runtime
pub const Capabilities = struct {
    /// Color support tier
    color: ColorTier = .basic,
    /// Unicode rendering width calculation method
    unicode: UnicodeMethod = .wcwidth,
    /// Kitty keyboard protocol support
    kitty_keyboard: bool = false,
    /// Kitty graphics protocol support
    kitty_graphics: bool = false,
    /// Sixel graphics support
    sixel: bool = false,
    /// Synchronized output support (DEC 2026 flicker-free rendering)
    synchronized_output: bool = false,
    /// OSC 8 hyperlink support
    hyperlinks: bool = false,
    /// Whether the terminal handles default/transparent backgrounds cleanly
    /// (false for legacy 256/basic terminals that need explicit black clears)
    supports_default_bg: bool = true,
    /// Whether running inside a terminal multiplexer (tmux/screen/zellij)
    /// Used only for PTY frame pacing, never for feature whitelisting.
    is_multiplexer: bool = false,
    /// Informational terminal label (no behavior branches on brand names)
    terminal: Terminal = .unknown,

    pub const ColorTier = enum {
        /// No color support
        none,
        /// 8 basic colors (ANSI 30-37, 40-47)
        basic,
        /// 256 color palette
        @"256",
        /// 24-bit true color (16 million colors)
        truecolor,

        pub fn supportsRgb(self: ColorTier) bool {
            return self == .truecolor;
        }

        pub fn supports256(self: ColorTier) bool {
            return self == .@"256" or self == .truecolor;
        }
    };

    pub const UnicodeMethod = enum {
        /// Use wcwidth (standard, may be inaccurate for emoji)
        wcwidth,
        /// Use Unicode 2027 mode (accurate)
        unicode,
    };

    pub const Terminal = enum {
        unknown,
        // Modern terminals with full features
        iterm2,
        kitty,
        wezterm,
        alacritty,
        ghostty,
        dirt,
        // Windows terminals
        windows_terminal,
        conpty,
        // Limited terminals
        apple_terminal, // macOS Terminal.app - no true color!
        linux_console,
        // Multiplexers
        tmux,
        screen,
        zellij,
        // VS Code integrated terminal
        vscode,
        // SSH/remote
        xterm,
    };
};

/// Control sequences for terminal capability queries (DA1-fenced single round-trip).
pub const ctlseqs = struct {
    /// Primary Device Attributes - always answered last as a synchronization fence
    pub const primary_device_attrs = "\x1b[c";
    /// XTVERSION - get terminal name and version
    pub const xtversion = "\x1b[>0q";
    /// Query Kitty keyboard protocol
    pub const csi_u_query = "\x1b[?u";
    /// Query Kitty graphics protocol
    pub const kitty_graphics_query = "\x1b_Gi=31,s=1,v=1,a=q,t=d,f=24;AAAA\x1b\\";
    /// DECRQM: Query DEC 2026 Synchronized Output support
    pub const decrqm_sync_output = "\x1b[?2026$p";
    /// DECRQM: Query DEC 2027 Unicode grapheme width support
    pub const decrqm_unicode_width = "\x1b[?2027$p";
    /// XTGETTCAP: Query RGB (hex "524742") and Tc (hex "5463") truecolor capabilities
    pub const xtgettcap_rgb = "\x1bP+q524742\x1b\\";
    pub const xtgettcap_tc = "\x1bP+q5463\x1b\\";
    /// Combined single-roundtrip capability probe (terminated by DA1 fence)
    pub const capability_probe =
        decrqm_sync_output ++
        decrqm_unicode_width ++
        csi_u_query ++
        xtgettcap_rgb ++
        xtgettcap_tc ++
        primary_device_attrs;
    /// Synchronized output enable/disable
    pub const sync_set = "\x1b[?2026h";
    pub const sync_reset = "\x1b[?2026l";
};

/// Detect baseline terminal capabilities purely from standard capability env hints
/// (zero hardcoded terminal brand-name whitelists).
///
/// Environment variable overrides (for debugging):
/// - PHOSPHOR_COLOR: "truecolor", "256", "basic", or "none"
/// - PHOSPHOR_DEBUG_CAPS: "1" to print detected capabilities
pub fn detectFromEnv(io: Io, env: *const Environ.Map) Capabilities {
    var caps = Capabilities{};
    const has_color_override = applyEnvHints(&caps, env);
    _ = has_color_override;
    maybeDebugPrint(io, env, &caps);
    return caps;
}

/// Active single-roundtrip capability probe (must be called after raw mode is active).
/// Sends DECRQM (2026, 2027), Kitty keyboard (`CSI ? u`), and XTGETTCAP (`RGB`/`Tc`)
/// fenced by `DA1` (`\x1b[c`), stopping immediately when the DA1 reply arrives (~1–3ms).
pub fn probe(io: Io, ttyfd: posix.fd_t, env: *const Environ.Map) Capabilities {
    var caps = Capabilities{};
    const has_color_override = applyEnvHints(&caps, env);

    // Send all capability queries in one atomic write, fenced by DA1
    const write_ok = if (terminal.writeAll(io, ttyfd, ctlseqs.capability_probe)) |_| true else |_| false;

    if (write_ok) {
        var resp_buf: [1024]u8 = undefined;
        var resp_len: usize = 0;
        const start_ns = Io.Timestamp.now(io, .awake).nanoseconds;
        const max_wait_ns: i96 = 50_000_000; // 50ms hard ceiling if terminal ignores DA1

        while (resp_len < resp_buf.len) {
            const elapsed_ns = Io.Timestamp.now(io, .awake).nanoseconds - start_ns;
            if (elapsed_ns >= max_wait_ns) break;
            const rem_ms: i32 = @intCast(@max(@divFloor(max_wait_ns - elapsed_ns, 1_000_000), 1));

            var fds = [_]posix.pollfd{.{
                .fd = ttyfd,
                .events = posix.POLL.IN,
                .revents = 0,
            }};
            const pr = posix.poll(&fds, rem_ms) catch break;
            if (pr <= 0) break;

            const n = posix.read(ttyfd, resp_buf[resp_len..]) catch break;
            if (n == 0) break;
            resp_len += n;

            // Stop immediately once DA1 fence (\x1b[?...c) has arrived!
            if (hasDa1Response(resp_buf[0..resp_len])) break;
        }

        if (resp_len > 0) {
            parseProbeResponse(&caps, resp_buf[0..resp_len], has_color_override);
        }
    }

    maybeDebugPrint(io, env, &caps);
    return caps;
}

fn applyEnvHints(caps: *Capabilities, env: *const Environ.Map) bool {
    // 1. Explicit user color override
    const has_color_override = if (env.get("PHOSPHOR_COLOR")) |color_override| blk: {
        if (std.mem.eql(u8, color_override, "truecolor")) {
            caps.color = .truecolor;
        } else if (std.mem.eql(u8, color_override, "256")) {
            caps.color = .@"256";
        } else if (std.mem.eql(u8, color_override, "basic")) {
            caps.color = .basic;
        } else if (std.mem.eql(u8, color_override, "none")) {
            caps.color = .none;
        }
        break :blk true;
    } else false;

    // 2. Multiplexer presence (used ONLY for PTY pacing, never feature whitelisting)
    caps.is_multiplexer = env.get("TMUX") != null or
        env.get("ZELLIJ") != null or
        env.get("STY") != null;

    // 3. Standard COLORTERM capability hint (truecolor / 24bit)
    if (!has_color_override) {
        if (env.get("COLORTERM")) |ct| {
            if (std.mem.eql(u8, ct, "truecolor") or std.mem.eql(u8, ct, "24bit")) {
                caps.color = .truecolor;
            }
        }
    }

    // 4. Generic TERM color-tier fallback (no brand-name matching)
    if (!has_color_override and caps.color != .truecolor) {
        if (env.get("TERM")) |term| {
            if (std.mem.eql(u8, term, "dumb")) {
                caps.color = .none;
            } else if (std.mem.indexOf(u8, term, "256color") != null) {
                caps.color = .@"256";
            } else if (std.mem.indexOf(u8, term, "color") != null or
                std.mem.indexOf(u8, term, "xterm") != null)
            {
                caps.color = .basic;
            }
        }
    }

    // Modern truecolor terminals handle default/transparent backgrounds cleanly;
    // legacy 256/basic terminals fall back to explicit black unless active probe upgrades them.
    caps.supports_default_bg = caps.color == .truecolor;
    return has_color_override;
}

/// Returns true if `buf` contains a Primary Device Attributes reply (`\x1b[?...c`).
pub fn hasDa1Response(buf: []const u8) bool {
    var i: usize = 0;
    while (i + 3 < buf.len) : (i += 1) {
        if (buf[i] == 0x1b and buf[i + 1] == '[' and buf[i + 2] == '?') {
            var j = i + 3;
            while (j < buf.len and ((buf[j] >= '0' and buf[j] <= '9') or buf[j] == ';')) : (j += 1) {}
            if (j < buf.len and buf[j] == 'c') return true;
        }
    }
    return false;
}

/// Parse a DECRQM reply `\x1b[?<mode>;<status>$y` for `mode`.
/// Status 1 (set) or 2 (reset) means the terminal implements the mode; 0/3/4 means unsupported/permanent.
fn decrqmSupported(buf: []const u8, comptime mode_str: []const u8) bool {
    const prefix = "\x1b[?" ++ mode_str ++ ";";
    var pos: usize = 0;
    while (std.mem.indexOfPos(u8, buf, pos, prefix)) |idx| {
        const after = idx + prefix.len;
        if (after + 2 < buf.len and buf[after + 1] == '$' and buf[after + 2] == 'y') {
            const status = buf[after];
            if (status == '1' or status == '2') return true;
        }
        pos = after;
    }
    return false;
}

/// Parse a Kitty keyboard protocol query reply `\x1b[?<digits>u`.
fn hasKittyKeyboardReply(buf: []const u8) bool {
    var i: usize = 0;
    while (i + 3 < buf.len) : (i += 1) {
        if (buf[i] == 0x1b and buf[i + 1] == '[' and buf[i + 2] == '?') {
            var j = i + 3;
            const digits_start = j;
            while (j < buf.len and buf[j] >= '0' and buf[j] <= '9') : (j += 1) {}
            if (j > digits_start and j < buf.len and buf[j] == 'u') return true;
        }
    }
    return false;
}

/// Parse active capability probe responses into `caps` (pure function, zero I/O).
pub fn parseProbeResponse(caps: *Capabilities, resp: []const u8, has_color_override: bool) void {
    // DEC 2026 Synchronized Output
    if (decrqmSupported(resp, "2026")) {
        caps.synchronized_output = true;
    }

    // DEC 2027 Unicode Grapheme Width
    if (decrqmSupported(resp, "2027")) {
        caps.unicode = .unicode;
    }

    // Kitty Keyboard Protocol
    if (hasKittyKeyboardReply(resp)) {
        caps.kitty_keyboard = true;
    }

    // XTGETTCAP positive replies for RGB (524742) or Tc (5463)
    if (!has_color_override) {
        if (std.mem.indexOf(u8, resp, "\x1bP1+r524742") != null or
            std.mem.indexOf(u8, resp, "\x1bP1+r5463") != null)
        {
            caps.color = .truecolor;
        }
    }

    // Any terminal supporting truecolor, DEC 2026, or Kitty keyboard handles default/transparent bg cleanly
    if (caps.color == .truecolor or caps.synchronized_output or caps.kitty_keyboard) {
        caps.supports_default_bg = true;
        caps.hyperlinks = true;
    }
}

fn maybeDebugPrint(io: Io, env: *const Environ.Map, caps: *const Capabilities) void {
    if (env.get("PHOSPHOR_DEBUG_CAPS")) |_| {
        var buf: [512]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf,
            \\
            \\=== Phosphor Capabilities Debug ===
            \\  Color: {s}
            \\  Sync output (2026): {}
            \\  Unicode width (2027): {s}
            \\  Kitty keyboard: {}
            \\  Default bg: {}
            \\  Multiplexer: {}
            \\===================================
            \\
        , .{
            @tagName(caps.color),
            caps.synchronized_output,
            @tagName(caps.unicode),
            caps.kitty_keyboard,
            caps.supports_default_bg,
            caps.is_multiplexer,
        }) catch "";
        Io.File.stderr().writeStreamingAll(io, msg) catch {};
    }
}

/// Format color using the appropriate method for the terminal's capabilities
pub fn formatFgColor(caps: *const Capabilities, r: u8, g: u8, b: u8, buf: []u8) []const u8 {
    return switch (caps.color) {
        .truecolor => std.fmt.bufPrint(buf, "\x1b[38;2;{d};{d};{d}m", .{ r, g, b }) catch "",
        .@"256" => blk: {
            const idx = rgbTo256(r, g, b);
            break :blk std.fmt.bufPrint(buf, "\x1b[38;5;{d}m", .{idx}) catch "";
        },
        .basic => blk: {
            const idx = rgbToBasic(r, g, b);
            break :blk std.fmt.bufPrint(buf, "\x1b[{d}m", .{30 + idx}) catch "";
        },
        .none => "",
    };
}

/// Format background color using the appropriate method for the terminal's capabilities
pub fn formatBgColor(caps: *const Capabilities, r: u8, g: u8, b: u8, buf: []u8) []const u8 {
    return switch (caps.color) {
        .truecolor => std.fmt.bufPrint(buf, "\x1b[48;2;{d};{d};{d}m", .{ r, g, b }) catch "",
        .@"256" => blk: {
            const idx = rgbTo256(r, g, b);
            break :blk std.fmt.bufPrint(buf, "\x1b[48;5;{d}m", .{idx}) catch "";
        },
        .basic => blk: {
            const idx = rgbToBasic(r, g, b);
            break :blk std.fmt.bufPrint(buf, "\x1b[{d}m", .{40 + idx}) catch "";
        },
        .none => "",
    };
}

/// Convert RGB to 256-color palette index
pub fn rgbTo256(r: u8, g: u8, b: u8) u8 {
    // Check if it's a grayscale
    if (r == g and g == b) {
        if (r < 8) return 16; // black
        if (r > 248) return 231; // white
        // Grayscale ramp is 232-255 (24 shades)
        return @intCast(232 + ((@as(u16, r) - 8) * 24 / 240));
    }

    // 6x6x6 color cube (indices 16-231)
    // Map 0-255 to 0-5 for each channel
    const ri: u16 = if (r < 48) 0 else if (r < 115) 1 else @min((@as(u16, r) - 35) / 40, 5);
    const gi: u16 = if (g < 48) 0 else if (g < 115) 1 else @min((@as(u16, g) - 35) / 40, 5);
    const bi: u16 = if (b < 48) 0 else if (b < 115) 1 else @min((@as(u16, b) - 35) / 40, 5);

    return @intCast(16 + 36 * ri + 6 * gi + bi);
}

/// Convert RGB to basic 8-color index
pub fn rgbToBasic(r: u8, g: u8, b: u8) u8 {
    // Simple threshold-based conversion
    const ri: u8 = if (r >= 128) 1 else 0;
    const gi: u8 = if (g >= 128) 1 else 0;
    const bi: u8 = if (b >= 128) 1 else 0;

    // ANSI color order: black, red, green, yellow, blue, magenta, cyan, white
    // Bit pattern: BGR
    return bi * 4 + gi * 2 + ri;
}

// Tests
test "detectFromEnv returns default for unknown terminal" {
    // This test runs in an environment where TERM_PROGRAM etc may not be set
    var empty_env = Environ.Map.init(std.testing.allocator);
    defer empty_env.deinit();
    const caps = detectFromEnv(std.testing.io, &empty_env);
    _ = caps; // Just verify it doesn't crash
}

test "rgbTo256 grayscale" {
    try std.testing.expectEqual(@as(u8, 16), rgbTo256(0, 0, 0));
    try std.testing.expectEqual(@as(u8, 231), rgbTo256(255, 255, 255));
    // Mid-gray
    const mid = rgbTo256(128, 128, 128);
    try std.testing.expect(mid >= 232 and mid <= 255);
}

test "parseProbeResponse detects DEC 2026, DEC 2027, Kitty keyboard, and XTGETTCAP RGB without terminal names" {
    var caps = Capabilities{ .color = .@"256", .supports_default_bg = false };
    const modern_reply =
        "\x1b[?2026;2$y" ++ // DEC 2026 supported (currently reset)
        "\x1b[?2027;1$y" ++ // DEC 2027 supported (currently set)
        "\x1b[?0u" ++ // Kitty keyboard supported
        "\x1bP1+r524742=382F382F38\x1b\\" ++ // XTGETTCAP RGB
        "\x1b[?62;22c"; // DA1 fence
    try std.testing.expect(hasDa1Response(modern_reply));
    parseProbeResponse(&caps, modern_reply, false);
    try std.testing.expect(caps.synchronized_output);
    try std.testing.expectEqual(Capabilities.UnicodeMethod.unicode, caps.unicode);
    try std.testing.expect(caps.kitty_keyboard);
    try std.testing.expectEqual(Capabilities.ColorTier.truecolor, caps.color);
    try std.testing.expect(caps.supports_default_bg);
    try std.testing.expect(caps.hyperlinks);

    // Legacy terminal (only answers DA1, ignores DECRQM / XTGETTCAP): stays 256-color, no sync, opaque bg
    var legacy = Capabilities{ .color = .@"256", .supports_default_bg = false };
    const legacy_reply = "\x1b[?1;2c";
    try std.testing.expect(hasDa1Response(legacy_reply));
    parseProbeResponse(&legacy, legacy_reply, false);
    try std.testing.expect(!legacy.synchronized_output);
    try std.testing.expect(!legacy.kitty_keyboard);
    try std.testing.expectEqual(Capabilities.ColorTier.@"256", legacy.color);
    try std.testing.expect(!legacy.supports_default_bg);
}

test "rgbTo256 colors" {
    // Pure red should be in the color cube
    const red = rgbTo256(255, 0, 0);
    try std.testing.expect(red >= 16 and red <= 231);

    // Pure green
    const green = rgbTo256(0, 255, 0);
    try std.testing.expect(green >= 16 and green <= 231);

    // Pure blue
    const blue = rgbTo256(0, 0, 255);
    try std.testing.expect(blue >= 16 and blue <= 231);
}

test "rgbToBasic" {
    try std.testing.expectEqual(@as(u8, 0), rgbToBasic(0, 0, 0)); // black
    try std.testing.expectEqual(@as(u8, 7), rgbToBasic(255, 255, 255)); // white
    try std.testing.expectEqual(@as(u8, 1), rgbToBasic(255, 0, 0)); // red
    try std.testing.expectEqual(@as(u8, 2), rgbToBasic(0, 255, 0)); // green
    try std.testing.expectEqual(@as(u8, 4), rgbToBasic(0, 0, 255)); // blue
}
