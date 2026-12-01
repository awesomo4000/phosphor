//! Stage 1 Live Reload — ZON state snapshot save/load for TEA apps.
//!
//! Any TEA `Module` can opt in to state preservation across live reloads by declaring:
//!   - `pub const Snapshot = struct { ... };` (fields with defaults recommended)
//!   - `pub fn saveSnapshot(model: *const Model) Snapshot`
//!   - `pub fn loadSnapshot(model: *Model, snap: Snapshot) void`
//!
//! When `PHOSPHOR_STATE_FILE` is set in the environment:
//!   - On startup, `App.run()` automatically loads and hydrates `Snapshot` if the file exists.
//!   - On `SIGUSR1` (sent by `phosphor-dev` after a successful rebuild), `App.run()` saves the
//!     snapshot to `PHOSPHOR_STATE_FILE`, cleanly restores the terminal, and exits so `phosphor-dev`
//!     can immediately launch the freshly compiled binary with state intact.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub const STATE_ENV_VAR = "PHOSPHOR_STATE_FILE";

/// Serialize `value` as ZON and write it to `path`.
pub fn saveZon(io: Io, allocator: Allocator, path: []const u8, value: anytype) !void {
    var out: std.Io.Writer.Allocating = .init(allocator);
    defer out.deinit();

    try std.zon.stringify.serialize(value, .{ .whitespace = true }, &out.writer);
    try out.writer.writeByte('\n');

    const file = try Io.Dir.createFileAbsolute(io, path, .{ .truncate = true });
    defer file.close(io);
    try file.writeStreamingAll(io, out.written());
}

/// Read ZON from `path` and parse into `T` (ignoring unknown fields for forward/backward schema edits).
pub fn loadZon(comptime T: type, io: Io, gpa: Allocator, arena: Allocator, path: []const u8) !T {
    const file = try Io.Dir.openFileAbsolute(io, path, .{ .mode = .read_only });
    defer file.close(io);

    var rbuf: [4096]u8 = undefined;
    var reader = file.readerStreaming(io, &rbuf);
    const bytes = try reader.interface.allocRemaining(gpa, .limited(4 * 1024 * 1024));
    defer gpa.free(bytes);

    // Null-terminate for std.zon.parse.fromSlice
    const source = try arena.dupeSentinel(u8, bytes, 0);

    var diagnostics: std.zon.parse.Diagnostics = undefined;
    return std.zon.parse.fromSlice(T, .{
        .gpa = gpa,
        .arena = arena,
        .source = source,
        .diagnostics = &diagnostics,
        .ignore_unknown_fields = true,
    });
}

/// If `Module` implements `Snapshot` + `loadSnapshot` and `PHOSPHOR_STATE_FILE` is set,
/// load the ZON snapshot and hydrate `model`. Missing or malformed files are ignored gracefully.
pub fn maybeLoadSnapshot(
    comptime Module: type,
    model: anytype,
    io: Io,
    gpa: Allocator,
    env: *const std.process.Environ.Map,
) void {
    if (!@hasDecl(Module, "Snapshot") or !@hasDecl(Module, "loadSnapshot")) return;
    const path = env.get(STATE_ENV_VAR) orelse return;
    if (path.len == 0) return;

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();

    const snap = loadZon(Module.Snapshot, io, gpa, arena_state.allocator(), path) catch return;
    Module.loadSnapshot(model, snap);
}

/// If `Module` implements `Snapshot` + `saveSnapshot` and `PHOSPHOR_STATE_FILE` is set,
/// serialize `Module.saveSnapshot(model)` as ZON to `PHOSPHOR_STATE_FILE`.
pub fn maybeSaveSnapshot(
    comptime Module: type,
    model: anytype,
    io: Io,
    gpa: Allocator,
    env: *const std.process.Environ.Map,
) void {
    if (!@hasDecl(Module, "Snapshot") or !@hasDecl(Module, "saveSnapshot")) return;
    const path = env.get(STATE_ENV_VAR) orelse return;
    if (path.len == 0) return;

    const snap = Module.saveSnapshot(model);
    saveZon(io, gpa, path, snap) catch {};
}

// ─────────────────────────────────────────────────────────────
// Tests
// ─────────────────────────────────────────────────────────────

test "live_reload: ZON round-trip and schema evolution" {
    const OldSnap = struct {
        active_tab: usize = 0,
        selected_theme: usize = 0,
        split_col: u16 = 26,
        label: []const u8 = "",
        removed_field: u32 = 99,
    };

    const NewSnap = struct {
        active_tab: usize = 0,
        selected_theme: usize = 0,
        split_col: u16 = 26,
        label: []const u8 = "",
        added_field: bool = true,
    };

    const path = "/tmp/phosphor_live_reload_test.zon";
    defer Io.Dir.deleteFileAbsolute(std.testing.io, path) catch {};

    try saveZon(std.testing.io, std.testing.allocator, path, OldSnap{
        .active_tab = 1,
        .selected_theme = 4,
        .split_col = 34,
        .label = "CRT glow",
        .removed_field = 123,
    });

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const loaded = try loadZon(NewSnap, std.testing.io, std.testing.allocator, arena.allocator(), path);
    try std.testing.expectEqual(@as(usize, 1), loaded.active_tab);
    try std.testing.expectEqual(@as(usize, 4), loaded.selected_theme);
    try std.testing.expectEqual(@as(u16, 34), loaded.split_col);
    try std.testing.expectEqualStrings("CRT glow", loaded.label);
    try std.testing.expectEqual(true, loaded.added_field);
}
