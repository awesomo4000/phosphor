const std = @import("std");
const testing = std.testing;
const Plane = @import("plane.zig").Plane;
const cell_mod = @import("cell.zig");
const Cell = cell_mod.Cell;
const DEFAULT_COLOR = cell_mod.DEFAULT_COLOR;
const terminal = @import("terminal.zig");
const capabilities = @import("capabilities.zig");
const Capabilities = capabilities.Capabilities;

/// Double-buffered terminal renderer
pub const Renderer = struct {
    front_plane: *Plane,
    back_plane: *Plane,
    ttyfd: i32,
    io: std.Io,
    term_width: u32,
    term_height: u32,
    allocator: std.mem.Allocator,
    /// Buffer for collecting output before writing
    output_buffer: std.ArrayList(u8),
    /// First frame flag to force full render
    first_frame: bool = true,
    /// Skip differential comparison - render every cell (set during resize)
    force_full_render: bool = false,
    /// Detected terminal capabilities
    caps: Capabilities = .{},
    /// Tracked terminal cursor state (avoids redundant show/hide and cursor flash on redraw)
    cursor_visible: bool = false,
    cursor_x: u16 = 0,
    cursor_y: u16 = 0,

    pub const CursorTarget = struct {
        x: u16,
        y: u16,
    };

    pub fn init(allocator: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map) !*Renderer {
        const timer = @import("startup_timer");
        timer.mark("Renderer.init() entry");

        const renderer = try allocator.create(Renderer);
        errdefer allocator.destroy(renderer);
        timer.mark("Renderer struct allocated");

        // Get terminal info
        const tinfo = try terminal.getTerminalInfo(io);
        timer.mark("getTerminalInfo() done");

        // Create double buffers
        const front = try Plane.init(allocator, tinfo.width, tinfo.height);
        errdefer front.deinit();
        timer.mark("front Plane.init() done");

        const back = try Plane.init(allocator, tinfo.width, tinfo.height);
        errdefer back.deinit();
        timer.mark("back Plane.init() done");

        renderer.* = .{
            .front_plane = front,
            .back_plane = back,
            .ttyfd = tinfo.fd,
            .io = io,
            .term_width = tinfo.width,
            .term_height = tinfo.height,
            .allocator = allocator,
            .output_buffer = .empty,
            .caps = .{},
        };

        // Initialize terminal (includes alt screen, hide cursor, clear - all atomic)
        try terminal.enterRawMode(io, renderer.ttyfd);
        timer.mark("enterRawMode() done");

        // Active DA1-fenced capability probe (DECRQM 2026/2027, Kitty keyboard, XTGETTCAP RGB)
        // Zero hardcoded terminal brand-name whitelisting!
        renderer.caps = capabilities.probe(io, renderer.ttyfd, env);
        timer.mark("capabilities probed");

        // Initialize buffers - use explicit black for legacy terminals that don't handle default bg
        if (!renderer.caps.supports_default_bg) {
            front.clearWithBg(0x000000);
            back.clearWithBg(0x000000);
        } else {
            front.clear();
            back.clear();
        }
        timer.mark("buffers cleared");

        return renderer;
    }

    pub fn deinit(self: *Renderer) void {
        // exitRawMode handles all terminal cleanup (reset, cursor, alt screen exit)
        terminal.exitRawMode(self.io, self.ttyfd) catch {};

        self.front_plane.deinit();
        self.back_plane.deinit();
        self.output_buffer.deinit(self.allocator);
        self.allocator.destroy(self);
    }

    /// Swap the front and back buffers
    pub fn swapBuffers(self: *Renderer) void {
        const temp = self.front_plane;
        self.front_plane = self.back_plane;
        self.back_plane = temp;
    }

    /// Clear the back buffer
    /// For terminals that don't support transparent backgrounds (like Terminal.app),
    /// this clears to explicit black instead of DEFAULT_COLOR
    pub fn clearBackBuffer(self: *Renderer) void {
        // Terminal.app and some others don't handle transparent backgrounds well
        // Use explicit black for these terminals
        if (!self.caps.supports_default_bg) {
            self.back_plane.clearWithBg(0x000000); // Explicit black
        } else {
            self.back_plane.clear();
        }
    }

    /// Alias for clearBackBuffer (backwards compatibility with TerminalPixels API)
    pub const clear = clearBackBuffer;

    /// Write foreground color escape sequence based on terminal capabilities
    fn writeFgColor(self: *Renderer, writer: anytype, color: u32) !void {
        const r: u8 = @intCast((color >> 16) & 0xFF);
        const g: u8 = @intCast((color >> 8) & 0xFF);
        const b: u8 = @intCast(color & 0xFF);

        switch (self.caps.color) {
            .truecolor => try writer.print("\x1b[38;2;{};{};{}m", .{ r, g, b }),
            .@"256" => {
                const idx = capabilities.rgbTo256(r, g, b);
                try writer.print("\x1b[38;5;{}m", .{idx});
            },
            .basic => {
                const idx = capabilities.rgbToBasic(r, g, b);
                try writer.print("\x1b[{}m", .{30 + idx});
            },
            .none => {},
        }
    }

    /// Write background color escape sequence based on terminal capabilities
    fn writeBgColor(self: *Renderer, writer: anytype, color: u32) !void {
        const r: u8 = @intCast((color >> 16) & 0xFF);
        const g: u8 = @intCast((color >> 8) & 0xFF);
        const b: u8 = @intCast(color & 0xFF);

        switch (self.caps.color) {
            .truecolor => try writer.print("\x1b[48;2;{};{};{}m", .{ r, g, b }),
            .@"256" => {
                const idx = capabilities.rgbTo256(r, g, b);
                try writer.print("\x1b[48;5;{}m", .{idx});
            },
            .basic => {
                const idx = capabilities.rgbToBasic(r, g, b);
                try writer.print("\x1b[{}m", .{40 + idx});
            },
            .none => {},
        }
    }

    /// Appends escape sequences and text to output_buffer
    pub const OutputWriter = struct {
        list: *std.ArrayList(u8),
        gpa: std.mem.Allocator,

        pub fn writeAll(w: OutputWriter, bytes: []const u8) !void {
            try w.list.appendSlice(w.gpa, bytes);
        }

        pub fn writeByte(w: OutputWriter, byte: u8) !void {
            try w.list.append(w.gpa, byte);
        }

        pub fn print(w: OutputWriter, comptime fmt: []const u8, args: anytype) !void {
            try w.list.print(w.gpa, fmt, args);
        }
    };

    /// Render the back buffer to the terminal
    pub fn render(self: *Renderer) !void {
        self.output_buffer.clearRetainingCapacity();
        const writer: OutputWriter = .{ .list = &self.output_buffer, .gpa = self.allocator };

        // Move cursor to home
        try writer.writeAll(terminal.CURSOR_HOME);

        // Track current colors to minimize escape sequences
        var current_fg: ?u32 = null;
        var current_bg: ?u32 = null;

        // Render each cell
        for (0..self.term_height) |y| {
            if (y > 0) {
                try writer.writeByte('\n');
            }

            for (0..self.term_width) |x| {
                const old_cell = self.front_plane.getCell(@intCast(x), @intCast(y));
                const new_cell = self.back_plane.getCell(@intCast(x), @intCast(y));

                // Skip if unchanged
                if (old_cell != null and new_cell != null and old_cell.?.eql(new_cell.?.*)) {
                    // Move cursor forward only if we're not writing spaces
                    if (new_cell.?.ch != ' ') {
                        try writer.print("\x1b[C", .{});
                    } else {
                        // Write a space to ensure we clear any existing content
                        try writer.writeByte(' ');
                    }
                    continue;
                }

                if (new_cell) |cell| {
                    // Update foreground color if changed
                    if (current_fg == null or current_fg.? != cell.fg) {
                        try self.writeFgColor(writer, cell.fg);
                        current_fg = cell.fg;
                    }

                    // Update background color if changed
                    if (current_bg == null or current_bg.? != cell.bg) {
                        try self.writeBgColor(writer, cell.bg);
                        current_bg = cell.bg;
                    }

                    // Write the character
                    if (cell.ch <= 0x7F) {
                        try writer.writeByte(@intCast(cell.ch));
                    } else {
                        // UTF-8 encode
                        var buf: [4]u8 = undefined;
                        const len = try std.unicode.utf8Encode(@intCast(cell.ch), &buf);
                        try writer.writeAll(buf[0..len]);
                    }
                    if (cell.combining_len > 0) {
                        const m_count: usize = @min(cell.combining_len, Cell.MAX_COMBINING);
                        for (0..m_count) |m| {
                            var mbuf: [4]u8 = undefined;
                            const mlen = std.unicode.utf8Encode(@intCast(cell.combining[m]), &mbuf) catch continue;
                            try writer.writeAll(mbuf[0..mlen]);
                        }
                    }
                }
            }
        }

        // Reset colors at end
        try writer.writeAll(terminal.RESET_ALL);

        // Write to terminal
        try terminal.writeAll(self.io, self.ttyfd, self.output_buffer.items);

        // Swap buffers
        self.swapBuffers();
    }

    /// Emit combined SGR sequence for all enabled attributes (e.g. "\x1b[1;4m").
    /// Emits nothing if no attributes are enabled.
    fn writeAttrCodes(writer: anytype, attrs: Cell.Attrs) !void {
        if (attrs.isDefault()) return;

        try writer.writeAll("\x1b[");
        var first = true;
        if (attrs.bold) {
            try writer.writeByte('1');
            first = false;
        }
        if (attrs.dim) {
            if (!first) try writer.writeByte(';');
            try writer.writeByte('2');
            first = false;
        }
        if (attrs.italic) {
            if (!first) try writer.writeByte(';');
            try writer.writeByte('3');
            first = false;
        }
        if (attrs.underline) {
            if (!first) try writer.writeByte(';');
            try writer.writeByte('4');
            first = false;
        }
        if (attrs.reverse) {
            if (!first) try writer.writeByte(';');
            try writer.writeByte('7');
        }
        try writer.writeByte('m');
    }

    /// Build differential escape sequences into self.output_buffer without writing to ttyfd.
    /// Does not modify front_plane or force_full_render (caller handles flush + commit).
    pub fn buildDifferentialBuffer(self: *Renderer) !void {
        try self.buildDifferentialBufferWithCursor(null);
    }

    /// Build differential escape sequences with atomic cursor hide/restore so the terminal
    /// cursor never flashes across updated cells during mouse movement or animations.
    pub fn buildDifferentialBufferWithCursor(self: *Renderer, target_cursor: ?CursorTarget) !void {
        self.output_buffer.clearRetainingCapacity();
        const writer: OutputWriter = .{ .list = &self.output_buffer, .gpa = self.allocator };

        // Force full render on first frame
        const force_full = self.first_frame;
        if (self.first_frame) {
            // Full reset sequence to clear any terminal state issues during resize
            try writer.writeAll("\x1b[0m"); // Reset attributes
            try writer.writeAll("\x1b[?7h"); // Enable auto-wrap (ensure it's on)
            try writer.writeAll("\x1b[2J"); // Clear screen
            try writer.writeAll("\x1b[H"); // Home cursor
            self.first_frame = false;
        }

        // Begin synchronized output mode AFTER clear screen (reduces flicker)
        // Only use for incremental updates, not full redraws
        const use_sync = self.caps.synchronized_output and !force_full;
        const header_start = self.output_buffer.items.len;
        if (use_sync) {
            try writer.writeAll("\x1b[?2026h");
        }

        // Hide cursor before writing cells if it was previously visible, preventing
        // cursor flashing/jumping across updated cells (especially inside tmux).
        var hid_cursor_for_frame = false;
        if (self.cursor_visible) {
            try writer.writeAll(terminal.HIDE_CURSOR);
            hid_cursor_for_frame = true;
        }
        const cells_start = self.output_buffer.items.len;

        var current_fg: ?u32 = null;
        var current_bg: ?u32 = null;
        var current_attrs: ?Cell.Attrs = null;
        var cursor_moved = false;

        for (0..self.term_height) |y| {
            for (0..self.term_width) |x| {
                const old_cell = self.front_plane.getCell(@intCast(x), @intCast(y));
                const new_cell = self.back_plane.getCell(@intCast(x), @intCast(y));

                // Skip unchanged cells (unless forcing full render)
                // On first frame (force_full), render everything to clear screen garbage
                if (!self.force_full_render and !force_full) {
                    if (old_cell != null and new_cell != null and old_cell.?.eql(new_cell.?.*)) {
                        cursor_moved = false;
                        continue;
                    }
                }

                // DISABLED: Skip blank cells optimization
                // This was causing cursor drift issues in Ghostty where characters
                // would disappear (especially second-to-last character in a row).
                // Now we render every cell explicitly on force_full for reliability.
                // if (force_full and new_cell != null and new_cell.?.isDefault()) {
                //     if (self.caps.terminal != .apple_terminal and
                //         self.caps.terminal != .linux_console and
                //         self.caps.terminal != .unknown)
                //     {
                //         cursor_moved = false;
                //         continue;
                //     }
                // }

                if (new_cell) |cell| {
                    // Move cursor if needed (position explicitly when cursor location is unknown)
                    // On force_full, position EVERY cell explicitly to avoid Ghostty cursor drift bugs
                    if (!cursor_moved or force_full) {
                        try writer.print("\x1b[{};{}H", .{ y + 1, x + 1 });
                        cursor_moved = true;
                    }

                    // Update SGR text attributes before colors so any reset (\x1b[0m)
                    // cleanly triggers re-emission of fg/bg below.
                    if (current_attrs == null or !current_attrs.?.eql(cell.attrs)) {
                        const need_reset = if (current_attrs) |prev|
                            (prev.bold and !cell.attrs.bold) or
                                (prev.dim and !cell.attrs.dim) or
                                (prev.italic and !cell.attrs.italic) or
                                (prev.underline and !cell.attrs.underline) or
                                (prev.reverse and !cell.attrs.reverse)
                        else
                            !force_full and !cell.attrs.isDefault();

                        if (need_reset) {
                            try writer.writeAll("\x1b[0m");
                            // \x1b[0m resets fg and bg to terminal defaults
                            current_fg = DEFAULT_COLOR;
                            current_bg = DEFAULT_COLOR;
                            try writeAttrCodes(writer, cell.attrs);
                        } else {
                            const prev = current_attrs orelse Cell.Attrs{};
                            const added = Cell.Attrs{
                                .bold = cell.attrs.bold and !prev.bold,
                                .dim = cell.attrs.dim and !prev.dim,
                                .italic = cell.attrs.italic and !prev.italic,
                                .underline = cell.attrs.underline and !prev.underline,
                                .reverse = cell.attrs.reverse and !prev.reverse,
                            };
                            try writeAttrCodes(writer, added);
                        }
                        current_attrs = cell.attrs;
                    }

                    // Update colors - use terminal defaults for DEFAULT_COLOR
                    if (current_fg == null or current_fg.? != cell.fg) {
                        if (cell.fg == DEFAULT_COLOR) {
                            try writer.writeAll("\x1b[39m"); // Default fg
                        } else {
                            try self.writeFgColor(writer, cell.fg);
                        }
                        current_fg = cell.fg;
                    }

                    if (current_bg == null or current_bg.? != cell.bg) {
                        if (cell.bg == DEFAULT_COLOR) {
                            try writer.writeAll("\x1b[49m"); // Default bg (transparent)
                        } else {
                            try self.writeBgColor(writer, cell.bg);
                        }
                        current_bg = cell.bg;
                    }

                    // Write character
                    if (cell.ch <= 0x7F) {
                        try writer.writeByte(@intCast(cell.ch));
                    } else {
                        var buf: [4]u8 = undefined;
                        const len = try std.unicode.utf8Encode(@intCast(cell.ch), &buf);
                        try writer.writeAll(buf[0..len]);
                    }
                    if (cell.combining_len > 0) {
                        const m_count: usize = @min(cell.combining_len, Cell.MAX_COMBINING);
                        for (0..m_count) |m| {
                            var mbuf: [4]u8 = undefined;
                            const mlen = std.unicode.utf8Encode(@intCast(cell.combining[m]), &mbuf) catch continue;
                            try writer.writeAll(mbuf[0..mlen]);
                        }
                    }

                    // After writing to last column, cursor enters "pending wrap" state.
                    // Force repositioning for next cell to prevent incorrect wrapping.
                    if (x == self.term_width - 1) {
                        cursor_moved = false;
                    }
                }
            }
        }

        const cells_changed = self.output_buffer.items.len > cells_start;

        // Reset attributes at end of frame if any were left active
        if (current_attrs) |attrs| {
            if (!attrs.isDefault()) {
                try writer.writeAll("\x1b[0m");
            }
        }

        // Atomically position/show or hide the cursor before closing synchronized output.
        const cursor_changed = if (target_cursor) |tc|
            (!self.cursor_visible or self.cursor_x != tc.x or self.cursor_y != tc.y)
        else
            self.cursor_visible;

        if (!cells_changed and !cursor_changed and !force_full) {
            // Nothing changed on screen or cursor: discard sync/hide preamble and emit 0 bytes.
            self.output_buffer.shrinkRetainingCapacity(header_start);
            return;
        }

        if (target_cursor) |tc| {
            try writer.print("\x1b[{};{}H", .{ tc.y + 1, tc.x + 1 });
            if (!self.cursor_visible or hid_cursor_for_frame) {
                try writer.writeAll(terminal.SHOW_CURSOR);
            }
            self.cursor_visible = true;
            self.cursor_x = tc.x;
            self.cursor_y = tc.y;
        } else {
            self.cursor_visible = false;
        }

        // End synchronized output mode (tells terminal to display the frame)
        // Only if we started it (not used for force_full redraws)
        if (use_sync) {
            try writer.writeAll("\x1b[?2026l");
        }
    }

    /// Render only the differences between front and back buffers
    pub fn renderDifferential(self: *Renderer) !void {
        try self.renderDifferentialWithCursor(null);
    }

    /// Render only the differences between front and back buffers, atomically updating cursor state.
    pub fn renderDifferentialWithCursor(self: *Renderer, target_cursor: ?CursorTarget) !void {
        try self.buildDifferentialBufferWithCursor(target_cursor);

        // Write to terminal
        if (self.output_buffer.items.len > 0) {
            try terminal.writeAll(self.io, self.ttyfd, self.output_buffer.items);
        }

        // Copy back buffer to front buffer
        self.front_plane.copyFrom(self.back_plane);

        // Reset force_full_render after use
        self.force_full_render = false;
    }

    /// Alias for renderDifferential (backwards compatibility with TerminalPixels API)
    pub const present = renderDifferential;

    /// Sync with terminal - blocks until terminal has actually rendered.
    /// Useful for measuring real display latency vs write latency.
    pub fn sync(self: *Renderer) !void {
        try terminal.sync(self.io, self.ttyfd);
    }

    /// Measure display latency in nanoseconds.
    pub fn measureDisplayLatency(self: *Renderer) !i128 {
        return terminal.measureDisplayLatency(self.io, self.ttyfd);
    }

    // =========================================================================
    // Pixel rendering mode - for graphics/visualization applications
    // Each terminal cell represents a 2x2 pixel block using Unicode block chars
    // =========================================================================

    /// Set pixels from a buffer and convert to terminal cells.
    /// pixels: Array of RGBA values (0xRRGGBBAA format)
    /// This converts 2x2 pixel blocks to Unicode block characters.
    pub fn setPixels(self: *Renderer, pixels: []const u32, width: u32, height: u32) !void {
        const blocks = @import("blocks.zig");

        // Convert pixels to block characters
        const block_mappings = try blocks.pixelBufferToBlocks(
            pixels,
            width,
            height,
            self.allocator,
        );
        defer self.allocator.free(block_mappings);

        // Clear back buffer
        self.clearBackBuffer();

        // Calculate dimensions
        const block_width = (width + 1) / 2;
        const block_height = (height + 1) / 2;

        // Render blocks to back buffer
        for (0..block_height) |y| {
            for (0..block_width) |x| {
                if (x >= self.term_width or y >= self.term_height) continue;

                const block = block_mappings[y * block_width + x];
                self.back_plane.setCell(@intCast(x), @intCast(y), .{
                    .ch = block.ch,
                    .fg = block.fg,
                    .bg = block.bg,
                });
            }
        }
    }

    /// Render using optimized batching (faster for pixel graphics).
    /// Batches consecutive cells with same colors to reduce escape sequences.
    pub fn presentOptimized(self: *Renderer) !void {
        const renderOptimized = @import("optimized_renderer.zig").renderOptimized;
        try renderOptimized(self);
    }

    /// Get the maximum pixel resolution based on terminal size.
    /// Each character cell represents 2x2 pixels.
    pub fn maxPixelResolution(self: *const Renderer) struct { width: u32, height: u32 } {
        return .{
            .width = self.term_width * 2,
            .height = self.term_height * 2,
        };
    }

    /// Alias for maxPixelResolution (backwards compatibility)
    pub const maxResolution = maxPixelResolution;

    /// Check for pending resize, returns new pixel resolution if resized.
    /// Call this in your main loop to handle terminal resize events.
    pub fn checkResize(self: *Renderer) ?struct { width: u32, height: u32 } {
        if (terminal.checkResize(self.ttyfd)) |new_size| {
            // Resize the planes
            self.resize(new_size.width, new_size.height) catch return null;
            // Return new pixel resolution (2x terminal chars for block characters)
            return .{
                .width = new_size.width * 2,
                .height = new_size.height * 2,
            };
        }
        return null;
    }

    /// Get the terminal file descriptor for keyboard input.
    pub fn getTerminalFd(self: *const Renderer) i32 {
        return self.ttyfd;
    }

    /// Resize the renderer to a new terminal size.
    /// Reallocates both planes and forces a full render on next frame.
    pub fn resize(self: *Renderer, new_width: u32, new_height: u32) !void {
        // Skip if size unchanged
        if (new_width == self.term_width and new_height == self.term_height) return;

        // Create new planes first (may fail)
        const new_front = try Plane.init(self.allocator, new_width, new_height);
        errdefer new_front.deinit();

        const new_back = try Plane.init(self.allocator, new_width, new_height);
        errdefer new_back.deinit();

        // Free old planes
        self.front_plane.deinit();
        self.back_plane.deinit();

        // Swap in new planes
        self.front_plane = new_front;
        self.back_plane = new_back;
        self.term_width = new_width;
        self.term_height = new_height;

        // Clear both planes - use explicit black for legacy terminals that don't handle default bg
        if (!self.caps.supports_default_bg) {
            new_front.clearWithBg(0x000000);
            new_back.clearWithBg(0x000000);
        } else {
            new_front.clear();
            new_back.clear();
        }

        // Force full render on next frame
        self.first_frame = true;
        self.force_full_render = true;

        // Clear screen to avoid artifacts
        try terminal.clearScreen(self.io, self.ttyfd);
    }

    /// Force a full redraw on next render (used after SIGCONT)
    pub fn forceFullRedraw(self: *Renderer) void {
        self.first_frame = true;
        self.force_full_render = true;
    }
};

test "Renderer double buffering" {
    // This is a mock test since we can't actually test terminal I/O in unit tests
    const allocator = testing.allocator;
    
    // We'll test the buffer swapping logic
    const front = try Plane.init(allocator, 10, 10);
    defer front.deinit();
    
    const back = try Plane.init(allocator, 10, 10);
    defer back.deinit();

    // Mark the planes differently
    front.setCell(0, 0, Cell{ .ch = 'F', .fg = 0xFF0000, .bg = 0x000000 });
    back.setCell(0, 0, Cell{ .ch = 'B', .fg = 0x00FF00, .bg = 0x000000 });

    // Simulate swap
    const temp = front;
    const new_front = back;
    const new_back = temp;

    // Verify swap worked
    try testing.expect(new_front.getCell(0, 0).?.ch == 'B');
    try testing.expect(new_back.getCell(0, 0).?.ch == 'F');
}

fn makeTestRenderer(allocator: std.mem.Allocator, w: u32, h: u32) !Renderer {
    const front = try Plane.init(allocator, w, h);
    errdefer front.deinit();
    const back = try Plane.init(allocator, w, h);
    errdefer back.deinit();
    return .{
        .front_plane = front,
        .back_plane = back,
        .ttyfd = -1,
        .io = undefined,
        .term_width = w,
        .term_height = h,
        .allocator = allocator,
        .output_buffer = .empty,
        .first_frame = false,
        .force_full_render = false,
        .caps = .{ .color = .truecolor, .synchronized_output = false },
    };
}

fn deinitTestRenderer(r: *Renderer) void {
    r.front_plane.deinit();
    r.back_plane.deinit();
    r.output_buffer.deinit(r.allocator);
}

test "Renderer SGR attributes emit and reset without disrupting fg/bg" {
    const allocator = testing.allocator;
    var r = try makeTestRenderer(allocator, 6, 1);
    defer deinitTestRenderer(&r);

    // Cell 0: bold + red fg
    r.back_plane.setCell(0, 0, .{ .ch = 'A', .fg = 0xFF0000, .bg = DEFAULT_COLOR, .attrs = .{ .bold = true } });
    // Cell 1: bold + underline + same red fg (only adds underline, keeps red fg)
    r.back_plane.setCell(1, 0, .{ .ch = 'B', .fg = 0xFF0000, .bg = DEFAULT_COLOR, .attrs = .{ .bold = true, .underline = true } });
    // Cell 2: underline only + same red fg (turns off bold -> resets and re-emits underline + red fg)
    r.back_plane.setCell(2, 0, .{ .ch = 'C', .fg = 0xFF0000, .bg = DEFAULT_COLOR, .attrs = .{ .underline = true } });
    // Cell 3: italic + reverse + dim + blue bg
    r.back_plane.setCell(3, 0, .{ .ch = 'D', .fg = DEFAULT_COLOR, .bg = 0x0000FF, .attrs = .{ .dim = true, .italic = true, .reverse = true } });
    // Cell 4: plain default cell (turns off all attrs)
    r.back_plane.setCell(4, 0, .{ .ch = 'E', .fg = DEFAULT_COLOR, .bg = DEFAULT_COLOR, .attrs = .{} });

    try r.buildDifferentialBuffer();
    const out = r.output_buffer.items;

    // Cell 0: bold + red fg
    try testing.expect(std.mem.indexOf(u8, out, "\x1b[1m\x1b[38;2;255;0;0mA") != null);
    // Cell 1: adds underline only (no reset, no duplicate red fg)
    try testing.expect(std.mem.indexOf(u8, out, "A\x1b[4mB") != null);
    // Cell 2: resets, re-emits underline and red fg
    try testing.expect(std.mem.indexOf(u8, out, "B\x1b[0m\x1b[4m\x1b[38;2;255;0;0mC") != null);
    // Cell 3: resets, emits dim+italic+reverse (2;3;7) and blue bg
    try testing.expect(std.mem.indexOf(u8, out, "C\x1b[0m\x1b[2;3;7m\x1b[48;2;0;0;255mD") != null);
    // Cell 4: resets to default
    try testing.expect(std.mem.indexOf(u8, out, "D\x1b[0mE") != null);
}

test "Renderer force_full preserves Ghostty invariants" {
    const allocator = testing.allocator;
    var r = try makeTestRenderer(allocator, 2, 2);
    defer deinitTestRenderer(&r);
    r.first_frame = true;
    r.caps.synchronized_output = true;

    r.back_plane.setCell(0, 0, .{ .ch = 'X', .fg = DEFAULT_COLOR, .bg = DEFAULT_COLOR });

    try r.buildDifferentialBuffer();
    const out = r.output_buffer.items;

    // Must NOT use synchronized output on force_full
    try testing.expect(std.mem.indexOf(u8, out, "\x1b[?2026h") == null);
    try testing.expect(std.mem.indexOf(u8, out, "\x1b[?2026l") == null);

    // Must position EVERY cell explicitly (including blank cells)
    try testing.expect(std.mem.indexOf(u8, out, "\x1b[1;1H") != null);
    try testing.expect(std.mem.indexOf(u8, out, "\x1b[1;2H") != null);
    try testing.expect(std.mem.indexOf(u8, out, "\x1b[2;1H") != null);
    try testing.expect(std.mem.indexOf(u8, out, "\x1b[2;2H") != null);
}

test "Renderer buildDifferentialBufferWithCursor hides atomically and emits 0 bytes when idle" {
    const allocator = testing.allocator;
    var r = try makeTestRenderer(allocator, 4, 2);
    defer deinitTestRenderer(&r);
    r.first_frame = false;
    r.caps.synchronized_output = true;

    // Frame 1: draw 'A' and show cursor at (2, 1)
    r.back_plane.setCell(0, 0, .{ .ch = 'A', .fg = DEFAULT_COLOR, .bg = DEFAULT_COLOR });
    try r.buildDifferentialBufferWithCursor(.{ .x = 2, .y = 1 });
    try testing.expect(std.mem.indexOf(u8, r.output_buffer.items, "\x1b[2;3H\x1b[?25h") != null);
    try testing.expect(r.cursor_visible);
    r.front_plane.copyFrom(r.back_plane);

    // Frame 2: idle (no cell changes, same cursor) -> 0 bytes emitted!
    try r.buildDifferentialBufferWithCursor(.{ .x = 2, .y = 1 });
    try testing.expectEqual(@as(usize, 0), r.output_buffer.items.len);

    // Frame 3: cell changes while cursor is visible -> hides cursor BEFORE writing cell, then restores
    r.back_plane.setCell(1, 0, .{ .ch = 'B', .fg = DEFAULT_COLOR, .bg = DEFAULT_COLOR });
    try r.buildDifferentialBufferWithCursor(.{ .x = 2, .y = 1 });
    const hide_pos = std.mem.indexOf(u8, r.output_buffer.items, "\x1b[?25l").?;
    const cell_pos = std.mem.indexOfScalar(u8, r.output_buffer.items, 'B').?;
    const show_pos = std.mem.indexOf(u8, r.output_buffer.items, "\x1b[?25h").?;
    try testing.expect(hide_pos < cell_pos);
    try testing.expect(cell_pos < show_pos);
    r.front_plane.copyFrom(r.back_plane);

    // Frame 4: cursor hidden (null) -> emits hide and marks cursor_visible = false
    try r.buildDifferentialBufferWithCursor(null);
    try testing.expect(std.mem.indexOf(u8, r.output_buffer.items, "\x1b[?25l") != null);
    try testing.expect(!r.cursor_visible);
}