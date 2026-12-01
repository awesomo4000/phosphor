//! phosphor-dev — Stage 1 Live Reload watcher & runner for Phosphor TEA apps.
//!
//! Usage:
//!   phosphor-dev <binary> [--step <build-step>] [--watch <dir>]...
//!
//! Example:
//!   ./zig-out/bin/phosphor-dev zig-out/bin/widgets-demo --step examples --watch src --watch examples
//!
//! How it works:
//!   1. Launches <binary> with PHOSPHOR_STATE_FILE set to a temp ZON file and inherits the TTY.
//!   2. Watches `.zig` files under the watched directories for changes.
//!   3. On file save, rebuilds quietly via `zig build <step>` (captured output so the TUI stays clean).
//!   4. If the build succeeds, sends SIGUSR1 to the running app so it saves its ZON Snapshot and exits
//!      cleanly, then immediately respawns the new binary which hydrates the saved state!
//!   5. If the build fails, keeps the running TUI alive and writes the error to /tmp/phosphor-dev-build.log.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const live_reload = @import("phosphor").live_reload;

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

fn spawnApp(
    io: Io,
    binary: []const u8,
    env_map: *const std.process.Environ.Map,
) !std.process.Child {
    return std.process.spawn(io, .{
        .argv = &.{binary},
        .environ_map = env_map,
        .stdin = .inherit,
        .stdout = .inherit,
        .stderr = .inherit,
    });
}

fn runBuild(
    gpa: Allocator,
    io: Io,
    build_step: []const u8,
    env_map: *const std.process.Environ.Map,
) bool {
    const argv: []const []const u8 = if (build_step.len > 0)
        &.{ "mise", "exec", "--", "zig", "build", build_step }
    else
        &.{ "mise", "exec", "--", "zig", "build" };

    const result = std.process.run(gpa, io, .{
        .argv = argv,
        .environ_map = env_map,
    }) catch return false;
    defer gpa.free(result.stdout);
    defer gpa.free(result.stderr);

    const ok = switch (result.term) {
        .exited => |code| code == 0,
        else => false,
    };

    if (!ok) {
        // Save compiler diagnostics to log file so user can inspect without corrupting the TUI
        if (Io.Dir.createFileAbsolute(io, "/tmp/phosphor-dev-build.log", .{ .truncate = true })) |f| {
            defer f.close(io);
            f.writeStreamingAll(io, result.stderr) catch {};
        } else |_| {}
    }
    return ok;
}

fn isChildAlive(pid: std.posix.pid_t) bool {
    var status: c_int = 0;
    const rc = std.c.waitpid(pid, &status, std.c.W.NOHANG);
    return rc == 0;
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;

    const args = try init.minimal.args.toSlice(init.arena.allocator());

    var binary: ?[]const u8 = null;
    var build_step: []const u8 = "examples";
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
        } else if (binary == null) {
            binary = arg;
        }
    }

    const bin_path = binary orelse {
        const msg = "Usage: phosphor-dev <binary> [--step <build-step>] [--watch <dir>]...\n";
        Io.File.stderr().writeStreamingAll(io, msg) catch {};
        return;
    };

    if (watch_dirs.items.len == 0) {
        try watch_dirs.append(gpa, "src");
        try watch_dirs.append(gpa, "examples");
    }

    // Build child environment with PHOSPHOR_STATE_FILE
    const pid = std.posix.system.getpid();
    const state_path = try std.fmt.allocPrint(gpa, "/tmp/phosphor-live-{d}.zon", .{pid});
    defer {
        Io.Dir.deleteFileAbsolute(io, state_path) catch {};
        gpa.free(state_path);
    }

    var child_env = try init.environ_map.clone(gpa);
    defer child_env.deinit();
    try child_env.put(live_reload.STATE_ENV_VAR, state_path);

    var last_fp = scanZigFiles(io, gpa, watch_dirs.items);
    var child = try spawnApp(io, bin_path, &child_env);

    while (true) {
        io.sleep(.fromMilliseconds(200), .awake) catch {};

        const child_pid = child.id orelse break;
        if (!isChildAlive(child_pid)) {
            // User exited the app normally (e.g. 'q' or Ctrl+C) -> exit dev runner cleanly
            break;
        }

        const fp = scanZigFiles(io, gpa, watch_dirs.items);
        if (fp.hash != last_fp.hash or fp.file_count != last_fp.file_count) {
            last_fp = fp;

            // Small debounce for multi-file or editor atomic-rename saves
            io.sleep(.fromMilliseconds(80), .awake) catch {};
            last_fp = scanZigFiles(io, gpa, watch_dirs.items);

            if (runBuild(gpa, io, build_step, init.environ_map)) {
                // Ask running child to save its ZON snapshot and exit cleanly
                _ = std.c.kill(child_pid, .USR1);
                _ = child.wait(io) catch {};
                // Immediately spawn the freshly built binary (hydrates saved ZON snapshot)
                child = try spawnApp(io, bin_path, &child_env);
            }
        }
    }
}
