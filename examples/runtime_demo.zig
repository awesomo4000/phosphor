/// Runtime Demo - Minimal TEA app demonstrating the unified Phosphor API
///
/// This demo validates:
/// - Single `@import("phosphor")` entry point
/// - `Subs(Msg)` with `phosphor.wrap`
/// - `Effect(Msg)` returning `.quit` on 'q' or Ctrl-C
/// - `view() LayoutNode` returning layout trees directly
const std = @import("std");
const phosphor = @import("phosphor");

const Effect = phosphor.Effect;
const Subs = phosphor.Subs;
const Ui = phosphor.Ui;
const LayoutNode = phosphor.LayoutNode;
const Key = phosphor.Key;
const Size = phosphor.Size;

// ─────────────────────────────────────────────────────────────
// Model
// ─────────────────────────────────────────────────────────────

pub const Model = struct {
    last_key: ?Key = null,
    key_count: u32 = 0,
    size: Size = .{ .w = 80, .h = 24 },
};

pub fn init() Model {
    return .{};
}

// ─────────────────────────────────────────────────────────────
// Messages
// ─────────────────────────────────────────────────────────────

pub const Msg = union(enum) {
    key: Key,
    resize: Size,
};

// ─────────────────────────────────────────────────────────────
// Update
// ─────────────────────────────────────────────────────────────

pub fn update(model: *Model, msg: Msg, _: std.mem.Allocator) Effect(Msg) {
    switch (msg) {
        .key => |key| {
            model.last_key = key;
            model.key_count += 1;

            switch (key) {
                .char => |c| {
                    if (c == 'q') return .quit;
                },
                .ctrl_c => return .quit,
                else => {},
            }
        },
        .resize => |size| {
            model.size = size;
        },
    }

    return .none;
}

// ─────────────────────────────────────────────────────────────
// View
// ─────────────────────────────────────────────────────────────

pub fn view(model: *Model, ui: *Ui) LayoutNode {
    const size_text = std.fmt.allocPrint(ui.ally, "{d}x{d}", .{ model.size.w, model.size.h }) catch "??x??";
    const status = if (model.last_key) |key|
        ui.textFmt("Keys pressed: {d} | Last key: {s}", .{ model.key_count, @tagName(key) })
    else
        ui.text("Press any key ('q' or Ctrl+C to quit)...");

    return ui.vbox(.{
        ui.justified("Phosphor Runtime Demo", size_text),
        ui.separator(),
        status,
        ui.spacer(),
    });
}

// ─────────────────────────────────────────────────────────────
// Subscriptions
// ─────────────────────────────────────────────────────────────

pub fn subs(_: *Model) Subs(Msg) {
    return .{
        .keyboard = phosphor.wrap(Msg, .key),
        .resize = phosphor.wrap(Msg, .resize),
    };
}

// ─────────────────────────────────────────────────────────────
// Main
// ─────────────────────────────────────────────────────────────

pub fn main(proc: std.process.Init) !void {
    try phosphor.App(@This()).run(proc, .{
        .backend = .thermite_threaded,
        .target_fps = 30,
    });
}

// ─────────────────────────────────────────────────────────────
// Tests
// ─────────────────────────────────────────────────────────────

test "runtime demo: update counts keys and quits on q" {
    var model = init();

    try std.testing.expectEqual(Effect(Msg).none, update(&model, .{ .key = .{ .char = 'a' } }, std.testing.allocator));
    try std.testing.expectEqual(Effect(Msg).none, update(&model, .{ .key = .{ .char = 'b' } }, std.testing.allocator));
    try std.testing.expectEqual(@as(u32, 2), model.key_count);

    try std.testing.expectEqual(Effect(Msg).quit, update(&model, .{ .key = .{ .char = 'q' } }, std.testing.allocator));
}
