//! phosphor-hot — Stage 2 Handmade-Hero `.dylib` Hot-Reload Host + Stage 3 Time-Travel Debugger.
//!
//! Usage:
//!   phosphor-hot <dylib-path> [--step <build-step>] [--watch <dir>]...
//!
//! Example:
//!   ./zig-out/bin/phosphor-hot zig-out/lib/libwidgets-hot.dylib --step widgets-hot --watch src --watch examples
//!
//! Features:
//!   - Host owns the terminal, thermite.Renderer, raw mode, SIGWINCH, and input thread.
//!   - Terminal NEVER leaves alt screen and NEVER flickers on hot reload.
//!   - Background watcher rebuilds `.dylib` silently on save; main thread swaps it in <1ms
//!     via std.DynLib, preserving state via ZON Snapshot (or replaying EventLog).
//!   - Stage 3 Time-Travel Debugger:
//!       F7 -> Step backward in event history (replays 0..cursor-1 in <1ms)
//!       F8 -> Step forward in event history
//!       F9 -> Resume live mode from current scrubbed position
//!     Hot-reloading while scrubbed replays history through your NEW `.dylib` code!
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const thermite = @import("thermite");
const phosphor = @import("phosphor");

const hot = phosphor.hot_reload;
const HostCell = hot.HostCell;
const HostFrame = hot.HostFrame;
const HostEvent = hot.HostEvent;
const HostVTable = hot.HostVTable;
const Queue = phosphor.runtime.Queue;

const Fingerprint = struct {
    file_count: u64 = 0,
    hash: u64 = 0,
};

fn scanZigFiles(io: Io, gpa: Allocator, dirs: []const []const u8) Fingerprint {
    var hasher = std.hash.Wyhash.init(0);
    var count: u64 = 0;

    for (dirs) |dir_path| {
        var dir = Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch continue;
        defer dir.close(io);

        var walker = dir.walk(gpa) catch continue;
        defer walker.deinit();

        while (walker.next(io) catch null) |entry| {
            if (entry.kind != .file) continue;
            if (!std.mem.endsWith(u8, entry.basename, ".zig")) continue;

            const stat = entry.dir.statFile(io, entry.basename, .{}) catch continue;
            count += 1;
            hasher.update(dir_path);
            hasher.update("/");
            hasher.update(entry.path);
            const mtime_ns: i128 = stat.mtime.nanoseconds;
            hasher.update(std.mem.asBytes(&mtime_ns));
            hasher.update(std.mem.asBytes(&stat.size));
        }
    }

    return .{ .file_count = count, .hash = hasher.final() };
}

fn copyFile(io: Io, gpa: Allocator, src_path: []const u8, dst_path: []const u8) !void {
    const src = try Io.Dir.cwd().openFile(io, src_path, .{ .mode = .read_only });
    defer src.close(io);

    var rbuf: [8192]u8 = undefined;
    var reader = src.readerStreaming(io, &rbuf);
    const bytes = try reader.interface.allocRemaining(gpa, .limited(64 * 1024 * 1024));
    defer gpa.free(bytes);

    const dst = try Io.Dir.createFileAbsolute(io, dst_path, .{ .truncate = true });
    defer dst.close(io);
    try dst.writeStreamingAll(io, bytes);
}

const LoadedGuest = struct {
    lib: std.DynLib,
    api: *const HostVTable,
    state: *anyopaque,
    rev_path: []u8,

    fn load(io: Io, gpa: Allocator, dylib_path: []const u8, pid: std.posix.pid_t, rev: u64) !LoadedGuest {
        const rev_path = try std.fmt.allocPrint(gpa, "/tmp/phosphor-hot-{d}-rev{d}.dylib", .{ pid, rev });
        errdefer gpa.free(rev_path);

        try copyFile(io, gpa, dylib_path, rev_path);
        errdefer Io.Dir.deleteFileAbsolute(io, rev_path) catch {};

        var lib = try std.DynLib.open(rev_path);
        errdefer lib.close();

        const get_api = lib.lookup(hot.ApiFn, "phosphor_hot_api") orelse return error.MissingSymbol;
        const api = get_api();
        if (api.abi_version != hot.ABI_VERSION) return error.AbiMismatch;

        const state = api.init() orelse return error.GuestInitFailed;
        return .{
            .lib = lib,
            .api = api,
            .state = state,
            .rev_path = rev_path,
        };
    }

    fn deinit(self: *LoadedGuest, io: Io, gpa: Allocator) void {
        self.api.deinit(self.state);
        self.lib.close();
        Io.Dir.deleteFileAbsolute(io, self.rev_path) catch {};
        gpa.free(self.rev_path);
    }
};

const WatchCtx = struct {
    io: Io,
    gpa: Allocator,
    env: *const std.process.Environ.Map,
    build_step: []const u8,
    optimize_flag: ?[]const u8 = null,
    watch_dirs: []const []const u8,
    running: *std.atomic.Value(bool),
    pending_reload: *std.atomic.Value(bool),
    building: *std.atomic.Value(bool),
    build_failed: *std.atomic.Value(bool),
};

fn watcherThreadFn(ctx: WatchCtx) void {
    var last_fp = scanZigFiles(ctx.io, ctx.gpa, ctx.watch_dirs);

    while (ctx.running.load(.acquire)) {
        ctx.io.sleep(.fromMilliseconds(200), .awake) catch {};
        if (!ctx.running.load(.acquire)) break;

        const fp = scanZigFiles(ctx.io, ctx.gpa, ctx.watch_dirs);
        if (fp.hash == last_fp.hash and fp.file_count == last_fp.file_count) continue;

        // Short debounce for multi-file saves
        ctx.io.sleep(.fromMilliseconds(80), .awake) catch {};
        last_fp = scanZigFiles(ctx.io, ctx.gpa, ctx.watch_dirs);

        ctx.building.store(true, .release);
        var argv_buf: [8][]const u8 = undefined;
        var argc: usize = 0;
        argv_buf[argc] = "mise";
        argc += 1;
        argv_buf[argc] = "exec";
        argc += 1;
        argv_buf[argc] = "--";
        argc += 1;
        argv_buf[argc] = "zig";
        argc += 1;
        argv_buf[argc] = "build";
        argc += 1;
        if (ctx.build_step.len > 0) {
            argv_buf[argc] = ctx.build_step;
            argc += 1;
        }
        if (ctx.optimize_flag) |opt| {
            argv_buf[argc] = opt;
            argc += 1;
        }
        const argv: []const []const u8 = argv_buf[0..argc];

        const ok = blk: {
            const result = std.process.run(ctx.gpa, ctx.io, .{
                .argv = argv,
                .environ_map = ctx.env,
            }) catch break :blk false;
            defer ctx.gpa.free(result.stdout);
            defer ctx.gpa.free(result.stderr);

            const success = switch (result.term) {
                .exited => |code| code == 0,
                else => false,
            };
            if (!success) {
                if (Io.Dir.createFileAbsolute(ctx.io, "/tmp/phosphor-hot-build.log", .{ .truncate = true })) |f| {
                    defer f.close(ctx.io);
                    f.writeStreamingAll(ctx.io, result.stderr) catch {};
                } else |_| {}
            }
            break :blk success;
        };
        ctx.building.store(false, .release);

        if (ok) {
            ctx.build_failed.store(false, .release);
            ctx.pending_reload.store(true, .release);
        } else {
            ctx.build_failed.store(true, .release);
        }
    }
}

fn inputThreadFn(
    queue: *Queue(thermite.InputEvent),
    running: *std.atomic.Value(bool),
    term_fd: i32,
) void {
    var buf: [4096]u8 = undefined;
    var pending: usize = 0;
    while (running.load(.acquire)) {
        const n = std.posix.read(term_fd, buf[pending..]) catch |err| {
            if (err == error.Interrupted) continue;
            break;
        };
        if (n == 0) continue;
        if (!running.load(.acquire)) break;

        const total = pending + n;
        var i: usize = 0;
        while (i < total) {
            // If a full-buffer read ends on a lone ESC byte, carry it over so a split
            // SGR mouse/CSI sequence is never misparsed as Escape + literal digits.
            if (total == buf.len and i + 1 == total and buf[i] == 0x1b) {
                break;
            }
            if (thermite.terminal.parseInputFromBytes(buf[i..total])) |result| {
                queue.push(result.event);
                i += result.bytes_consumed;
            } else {
                // Incomplete SGR mouse or CSI sequence at end of chunk: carry over to next read()
                break;
            }
        }
        const rem = total - i;
        if (rem > 0 and rem < buf.len) {
            std.mem.copyForwards(u8, buf[0..rem], buf[i..total]);
            pending = rem;
        } else {
            pending = 0;
        }
    }
}

fn drawBadge(renderer: *thermite.Renderer, text: []const u8, fg: u32, bg: u32) void {
    if (renderer.term_height == 0 or renderer.term_width < text.len + 2) return;
    const y: u32 = renderer.term_height - 1;
    const start_x: u32 = renderer.term_width - @as(u32, @intCast(text.len)) - 1;
    var x = start_x;
    var i: usize = 0;
    while (i < text.len and x < renderer.term_width) {
        const cp_len = std.unicode.utf8ByteSequenceLength(text[i]) catch 1;
        const cp: u32 = if (i + cp_len <= text.len)
            std.unicode.utf8Decode(text[i..][0..cp_len]) catch text[i]
        else
            text[i];
        renderer.back_plane.setCell(x, y, .{
            .ch = cp,
            .fg = fg,
            .bg = bg,
            .attrs = .{ .bold = true },
        });
        x += 1;
        i += @min(cp_len, text.len - i);
    }
}

fn replayEvents(guest: *LoadedGuest, events: []const HostEvent, frame_cells: []HostCell, w: u32, h: u32) void {
    guest.api.deinit(guest.state);
    guest.state = guest.api.init() orelse return;
    const init_resize = HostEvent.fromResize(w, h);
    _ = guest.api.on_event(guest.state, &init_resize);
    var frame = HostFrame{
        .width = @intCast(w),
        .height = @intCast(h),
        .cells = frame_cells.ptr,
    };
    for (events) |*ev| {
        // Refresh widget HitMap before replaying mouse events so layout-driven hit testing is deterministic
        if (ev.kind == .mouse) {
            guest.api.render(guest.state, &frame);
        }
        _ = guest.api.on_event(guest.state, ev);
    }
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;

    const args = try init.minimal.args.toSlice(init.arena.allocator());

    var dylib_path: ?[]const u8 = null;
    var build_step: []const u8 = "widgets-hot";
    var optimize_flag: ?[]const u8 = null;
    var target_fps: u32 = 0; // 0 = uncapped (no artificial sleep)
    var watch_dirs: std.ArrayList([]const u8) = .empty;
    defer watch_dirs.deinit(gpa);

    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "--step") and i + 1 < args.len) {
            i += 1;
            build_step = args[i];
        } else if (std.mem.eql(u8, arg, "--watch") and i + 1 < args.len) {
            i += 1;
            try watch_dirs.append(gpa, args[i]);
        } else if (std.mem.eql(u8, arg, "--fps") and i + 1 < args.len) {
            i += 1;
            target_fps = std.fmt.parseInt(u32, args[i], 10) catch 0;
        } else if (std.mem.eql(u8, arg, "--release")) {
            optimize_flag = "-Doptimize=ReleaseFast";
        } else if (std.mem.eql(u8, arg, "--optimize") and i + 1 < args.len) {
            i += 1;
            optimize_flag = try std.fmt.allocPrint(init.arena.allocator(), "-Doptimize={s}", .{args[i]});
        } else if (dylib_path == null) {
            dylib_path = arg;
        }
    }

    const lib_path = dylib_path orelse {
        const msg = "Usage: phosphor-hot <dylib-path> [--step <build-step>] [--release | --optimize <mode>] [--fps <N>] [--watch <dir>]...\n";
        Io.File.stderr().writeStreamingAll(io, msg) catch {};
        return;
    };

    if (watch_dirs.items.len == 0) {
        try watch_dirs.append(gpa, "src");
        try watch_dirs.append(gpa, "examples");
    }

    const pid = std.posix.system.getpid();
    var rev: u64 = 1;

    // Load initial guest .dylib
    var guest = try LoadedGuest.load(io, gpa, lib_path, pid, rev);
    defer guest.deinit(io, gpa);

    // Initialize thermite renderer (host owns terminal for entire session!)
    const renderer = try thermite.Renderer.init(allocatorOrGpa(gpa), io, init.environ_map);
    defer renderer.deinit();

    thermite.terminal.installSignalHandlers(renderer.getTerminalFd());

    var queue = Queue(thermite.InputEvent).init(gpa, io);
    defer queue.deinit();

    var running = std.atomic.Value(bool).init(true);
    var pending_reload = std.atomic.Value(bool).init(false);
    var building = std.atomic.Value(bool).init(false);
    var build_failed = std.atomic.Value(bool).init(false);

    const term_fd = renderer.getTerminalFd();
    const input_thread = try std.Thread.spawn(.{}, inputThreadFn, .{ &queue, &running, term_fd });
    defer {
        running.store(false, .release);
        thermite.terminal.wakeReader(io, term_fd);
        input_thread.join();
    }

    const watcher_thread = try std.Thread.spawn(.{}, watcherThreadFn, .{WatchCtx{
        .io = io,
        .gpa = gpa,
        .env = init.environ_map,
        .build_step = build_step,
        .optimize_flag = optimize_flag,
        .watch_dirs = watch_dirs.items,
        .running = &running,
        .pending_reload = &pending_reload,
        .building = &building,
        .build_failed = &build_failed,
    }});
    defer {
        running.store(false, .release);
        watcher_thread.join();
    }

    var mouse_enabled = false;
    defer if (mouse_enabled) {
        thermite.terminal.disableMouse(io, renderer.ttyfd) catch {};
    };

    // Host frame buffer (resized on terminal resize)
    var frame_cells = try gpa.alloc(HostCell, renderer.term_width * renderer.term_height);
    defer gpa.free(frame_cells);

    // Stage 3 Event Log for Time-Travel Debugging
    var event_log: std.ArrayList(HostEvent) = .empty;
    defer event_log.deinit(gpa);
    var time_travel_cursor: ?usize = null;

    // Send initial resize to guest
    const init_resize = HostEvent.fromResize(renderer.term_width, renderer.term_height);
    _ = guest.api.on_event(guest.state, &init_resize);

    var zon_buf: [65536]u8 = undefined;
    var input_buf: [64]thermite.InputEvent = undefined;
    var last_frame_ns = Io.Timestamp.now(io, .awake).nanoseconds;
    var last_scroll_ms: i64 = 0;
    const SCROLL_MIN_INTERVAL_MS: i64 = 75;
    var reload_flash_frames: u16 = 0;
    var needs_render: bool = true;
    var last_building: bool = false;
    var last_build_failed: bool = false;

    while (running.load(.acquire)) {
        // 1. Hot-swap .dylib if background build finished (<1ms, zero alt-screen exit!)
        if (pending_reload.swap(false, .acq_rel)) {
            needs_render = true;
            const zon_len = guest.api.save_zon(guest.state, &zon_buf, zon_buf.len);
            const next_rev = rev + 1;
            if (LoadedGuest.load(io, gpa, lib_path, pid, next_rev)) |new_guest_val| {
                guest.deinit(io, gpa);
                guest = new_guest_val;
                rev = next_rev;

                const cur_resize = HostEvent.fromResize(renderer.term_width, renderer.term_height);
                _ = guest.api.on_event(guest.state, &cur_resize);

                if (time_travel_cursor) |cursor| {
                    // Replay historical events up to scrubbed cursor through the NEW .dylib!
                    replayEvents(&guest, event_log.items[0..@min(cursor, event_log.items.len)], frame_cells, renderer.term_width, renderer.term_height);
                } else if (zon_len > 0) {
                    if (!guest.api.load_zon(guest.state, &zon_buf, zon_len)) {
                        // Fallback: replay event log if ZON hydration declined
                        replayEvents(&guest, event_log.items, frame_cells, renderer.term_width, renderer.term_height);
                    }
                } else {
                    replayEvents(&guest, event_log.items, frame_cells, renderer.term_width, renderer.term_height);
                }
                reload_flash_frames = 45; // ~1.5s subtle "HOT #N" badge
            } else |_| {
                build_failed.store(true, .release);
            }
        }

        // 2. Dynamic mouse mode toggling
        const flags = guest.api.subs_flags(guest.state);
        const want_mouse = (flags & hot.SUB_MOUSE) != 0;
        if (want_mouse and !mouse_enabled) {
            thermite.terminal.enableMouse(io, renderer.ttyfd) catch {};
            mouse_enabled = true;
        } else if (!want_mouse and mouse_enabled) {
            thermite.terminal.disableMouse(io, renderer.ttyfd) catch {};
            mouse_enabled = false;
        }

        // 3. SIGCONT recovery
        if (thermite.terminal.checkContinue()) {
            thermite.terminal.enterRawMode(io, renderer.ttyfd) catch {};
            if (mouse_enabled) {
                thermite.terminal.enableMouse(io, renderer.ttyfd) catch {};
            }
            renderer.forceFullRedraw();
            needs_render = true;
        }

        // 4. SIGWINCH / ioctl size check (preserves all coalesced-resize invariants)
        const actual_size = thermite.terminal.getCurrentSize(renderer.ttyfd);
        const size_changed = if (actual_size) |actual|
            actual.width != renderer.term_width or actual.height != renderer.term_height
        else
            renderer.checkResize() != null;

        if (size_changed) {
            needs_render = true;
            if (actual_size) |actual| {
                renderer.resize(actual.width, actual.height) catch {};
                const needed = renderer.term_width * renderer.term_height;
                if (needed != frame_cells.len) {
                    gpa.free(frame_cells);
                    frame_cells = try gpa.alloc(HostCell, needed);
                }
            }
            const rev_ev = HostEvent.fromResize(renderer.term_width, renderer.term_height);
            if (time_travel_cursor == null) {
                event_log.append(gpa, rev_ev) catch {};
            }
            if (guest.api.on_event(guest.state, &rev_ev) != 0) break;
        }

        // 5. Drain input events (intercept F7/F8/F9 for Stage 3 Time-Travel Debugging,
        //    coalesce consecutive mouse moves/drags & trackpad scroll bursts just like App)
        const events = queue.drain(&input_buf);
        if (events.len > 0) needs_render = true;
        var scroll_net: i32 = 0;
        var last_scroll_ev: ?thermite.MouseEvent = null;

        for (events, 0..) |ev, ev_idx| {
            if (ev == .mouse) {
                if (ev.mouse.kind == .move or ev.mouse.kind == .drag) {
                    if (ev_idx + 1 < events.len) {
                        const next_ev = events[ev_idx + 1];
                        if (next_ev == .mouse and next_ev.mouse.kind == ev.mouse.kind) {
                            continue;
                        }
                    }
                } else if (ev.mouse.kind == .scroll) {
                    if (ev.mouse.button == .wheel_up) {
                        scroll_net += 1;
                        last_scroll_ev = ev.mouse;
                    } else if (ev.mouse.button == .wheel_down) {
                        scroll_net -= 1;
                        last_scroll_ev = ev.mouse;
                    }
                    continue;
                }
            }
            switch (ev) {
                .key => |k| {
                    if (k == .f and k.f == 7) {
                        // Step backward in time
                        if (event_log.items.len > 0) {
                            const cur = time_travel_cursor orelse event_log.items.len;
                            const next = cur -| 1;
                            time_travel_cursor = next;
                            replayEvents(&guest, event_log.items[0..next], frame_cells, renderer.term_width, renderer.term_height);
                        }
                        continue;
                    } else if (k == .f and k.f == 8) {
                        // Step forward in time
                        if (time_travel_cursor) |cur| {
                            if (cur < event_log.items.len) {
                                const next = cur + 1;
                                time_travel_cursor = next;
                                replayEvents(&guest, event_log.items[0..next], frame_cells, renderer.term_width, renderer.term_height);
                            }
                        }
                        continue;
                    } else if (k == .f and k.f == 9) {
                        // Resume live mode from current scrubbed point (truncate future)
                        if (time_travel_cursor) |cur| {
                            event_log.shrinkRetainingCapacity(@min(cur, event_log.items.len));
                            time_travel_cursor = null;
                        }
                        continue;
                    }

                    // Normal key: if scrubbed, fork timeline here
                    if (time_travel_cursor) |cur| {
                        event_log.shrinkRetainingCapacity(@min(cur, event_log.items.len));
                        time_travel_cursor = null;
                    }
                    const hev = HostEvent.fromKey(k);
                    event_log.append(gpa, hev) catch {};
                    if (guest.api.on_event(guest.state, &hev) != 0) return;
                },
                .mouse => |m| {
                    if (time_travel_cursor != null and m.kind == .move) continue;
                    const hev = HostEvent.fromMouse(m);
                    // Record state-changing mouse events (skip noisy hover moves and standalone releases)
                    if (m.kind == .press or m.kind == .drag) {
                        if (time_travel_cursor) |cur| {
                            event_log.shrinkRetainingCapacity(@min(cur, event_log.items.len));
                            time_travel_cursor = null;
                        }
                        event_log.append(gpa, hev) catch {};
                    }
                    if (guest.api.on_event(guest.state, &hev) != 0) return;
                },
            }
        }

        // Emit at most one net-direction scroll step per cadence window (75ms)
        if (scroll_net != 0) {
            if (last_scroll_ev) |base_ev| {
                const scroll_now = Io.Timestamp.now(io, .awake).toMilliseconds();
                if (scroll_now - last_scroll_ms >= SCROLL_MIN_INTERVAL_MS) {
                    last_scroll_ms = scroll_now;
                    var coalesced = base_ev;
                    coalesced.button = if (scroll_net > 0) .wheel_up else .wheel_down;
                    const hev = HostEvent.fromMouse(coalesced);
                    if (time_travel_cursor) |cur| {
                        event_log.shrinkRetainingCapacity(@min(cur, event_log.items.len));
                        time_travel_cursor = null;
                    }
                    event_log.append(gpa, hev) catch {};
                    if (guest.api.on_event(guest.state, &hev) != 0) return;
                }
            }
        }

        // 6. Animation tick (paused while scrubbing in time-travel mode)
        const now_ns = Io.Timestamp.now(io, .awake).nanoseconds;
        const dt: f32 = @floatCast(@as(f64, @floatFromInt(now_ns - last_frame_ns)) / 1_000_000_000.0);
        last_frame_ns = now_ns;

        const is_animating = time_travel_cursor == null and (flags & hot.SUB_ANIMATION) != 0;
        if (is_animating) {
            const tev = HostEvent.fromTick(dt);
            if (guest.api.on_event(guest.state, &tev) != 0) return;
            needs_render = true;
        }

        // Also re-render if dev HUD badge state changed (building / error / flash countdown)
        const cur_building = building.load(.acquire);
        const cur_failed = build_failed.load(.acquire);
        if (cur_building != last_building or cur_failed != last_build_failed or reload_flash_frames > 0) {
            last_building = cur_building;
            last_build_failed = cur_failed;
            needs_render = true;
        }

        if (!needs_render) {
            _ = queue.waitForData(25);
            last_frame_ns = Io.Timestamp.now(io, .awake).nanoseconds;
            continue;
        }
        needs_render = false;

        // 7. Render guest into HostFrame and copy to thermite back_plane
        var frame = HostFrame{
            .width = @intCast(renderer.term_width),
            .height = @intCast(renderer.term_height),
            .cells = frame_cells.ptr,
        };
        guest.api.render(guest.state, &frame);

        renderer.clearBackBuffer();
        const w = renderer.term_width;
        const h = renderer.term_height;
        for (0..h) |y| {
            for (0..w) |x| {
                const hc = frame_cells[y * w + x];
                renderer.back_plane.setCell(@intCast(x), @intCast(y), .{
                    .ch = hc.ch,
                    .fg = hc.fg,
                    .bg = hc.bg,
                    .attrs = @bitCast(hc.attrs),
                    .combining = hc.combining,
                    .combining_len = hc.combining_len,
                });
            }
        }

        // Subtle dev HUD badge in bottom-right corner
        var badge_buf: [64]u8 = undefined;
        if (time_travel_cursor) |cur| {
            const txt = std.fmt.bufPrint(&badge_buf, " ⏪ {d}/{d} [F7◀ F8▶ F9●] ", .{ cur, event_log.items.len }) catch "";
            drawBadge(renderer, txt, 0xFFCC44, 0x282010);
        } else if (build_failed.load(.acquire)) {
            drawBadge(renderer, " ✕ BUILD ERR (/tmp/phosphor-hot-build.log) ", 0xFF6666, 0x2A1212);
        } else if (building.load(.acquire)) {
            drawBadge(renderer, " ⟳ REBUILDING... ", 0x88CCFF, 0x102030);
        } else if (reload_flash_frames > 0) {
            reload_flash_frames -= 1;
            const txt = std.fmt.bufPrint(&badge_buf, " ⚡ HOT #{d} ", .{rev}) catch "";
            drawBadge(renderer, txt, 0x33FF88, 0x102A1A);
        }

        // Pre-output size validation (skip stale frame during resize)
        if (thermite.terminal.getCurrentSize(renderer.ttyfd)) |current| {
            if (current.width != renderer.term_width or current.height != renderer.term_height) {
                continue;
            }
        }

        const cursor_target: ?thermite.Renderer.CursorTarget = if (frame.cursor_visible)
            .{ .x = frame.cursor_x, .y = frame.cursor_y }
        else
            null;
        try renderer.renderDifferentialWithCursor(cursor_target);

        // Frame pacing (auto-pace 60fps inside tmux/mux, 120fps native, or explicit --fps N; event-driven wait when idle)
        const post_flags = guest.api.subs_flags(guest.state);
        const still_animating = time_travel_cursor == null and (post_flags & hot.SUB_ANIMATION) != 0;
        if (still_animating or reload_flash_frames > 0) {
            const eff_fps: u32 = if (target_fps > 0)
                target_fps
            else if (renderer.caps.is_multiplexer)
                60
            else
                120;
            paceFrame(io, now_ns, eff_fps);
        } else {
            _ = queue.waitForData(25);
            last_frame_ns = Io.Timestamp.now(io, .awake).nanoseconds;
        }
    }
}

fn paceFrame(io: Io, frame_start_ns: i96, target_fps: u32) void {
    if (target_fps == 0) return;
    const period_ns: i96 = @divFloor(1_000_000_000, @as(i96, target_fps));
    const deadline_ns: i96 = frame_start_ns + period_ns;
    const sleep_margin_ns: i96 = 2_000_000;
    while (true) {
        const now_ns = Io.Timestamp.now(io, .awake).nanoseconds;
        const rem = deadline_ns - now_ns;
        if (rem <= 0) break;
        if (rem > sleep_margin_ns) {
            io.sleep(.fromNanoseconds(@intCast(rem - sleep_margin_ns)), .awake) catch {};
        } else {
            std.atomic.spinLoopHint();
        }
    }
}

fn allocatorOrGpa(gpa: Allocator) Allocator {
    return gpa;
}
