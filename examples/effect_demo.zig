/// Effect Demo - Demonstrates the new Lustre-style Effect architecture
///
/// This demo shows:
/// - Effect(Msg) for declarative side effects
/// - Repl.handleKeyEffect() returning Effects
/// - Effect.dispatch for message passing
/// - Effect.after for cursor positioning
///
const std = @import("std");
const phosphor = @import("phosphor");

// Re-exports
const Effect = phosphor.Effect;
const Subs = phosphor.Subs;
const Size = phosphor.Size;
const Ui = phosphor.Ui;
const LayoutNode = phosphor.LayoutNode;
const Key = phosphor.Key;

// Widgets
const Repl = phosphor.Repl;
const LogView = phosphor.LogView;

// ─────────────────────────────────────────────────────────────
// Model
// ─────────────────────────────────────────────────────────────

const Model = struct {
    repl: Repl,
    log: LogView,
    size: Size,
    allocator: std.mem.Allocator,

    pub fn create(allocator: std.mem.Allocator) !Model {
        var log = LogView.init(allocator, 1000);
        log.append("Effect Demo - Type commands and press Enter") catch {};
        log.append("Commands: echo <text>, quit") catch {};
        log.append("") catch {};

        return .{
            .repl = try Repl.init(allocator, .{ .prompt = "effect> " }),
            .log = log,
            .size = .{ .w = 80, .h = 24 },
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *Model) void {
        self.repl.deinit();
        self.log.deinit();
    }
};

pub fn init(allocator: std.mem.Allocator) Model {
    return Model.create(allocator) catch @panic("init failed");
}

// ─────────────────────────────────────────────────────────────
// Messages
// ─────────────────────────────────────────────────────────────

const Msg = union(enum) {
    key: Key,
    resize: Size,

    // From Repl widget (via Effect.dispatch)
    got_submit: []const u8,
    got_cancel,
    got_eof,
};

// Repl message configuration - maps Repl events to our Msg type
const repl_config = Repl.MsgConfig(Msg){
    .on_submit = struct {
        fn f(text: []const u8) Msg {
            return .{ .got_submit = text };
        }
    }.f,
    .on_cancel = .got_cancel,
    .on_eof = .got_eof,
};

// ─────────────────────────────────────────────────────────────
// Update - returns Effect(Msg)
// ─────────────────────────────────────────────────────────────

pub fn update(model: *Model, msg: Msg, _: std.mem.Allocator) Effect(Msg) {
    switch (msg) {
        .resize => |new_size| {
            model.size = new_size;
        },
        .key => |key| {
            return model.repl.handleKeyEffect(key, Msg, repl_config) catch .none;
        },
        .got_submit => |text| {
            return handleCommand(model, text);
        },
        .got_cancel => {
            model.log.append("^C") catch {};
        },
        .got_eof => {
            return .quit;
        },
    }

    return .none;
}

fn handleCommand(model: *Model, text: []const u8) Effect(Msg) {
    const trimmed = std.mem.trim(u8, text, " \t\n\r");

    // Echo the command
    model.log.print("effect> {s}", .{trimmed}) catch {};

    if (std.mem.startsWith(u8, trimmed, "echo ")) {
        const echo_text = trimmed[5..];
        model.log.print("  {s}", .{echo_text}) catch {};
    } else if (std.mem.eql(u8, trimmed, "quit")) {
        return .quit;
    } else if (trimmed.len > 0) {
        model.log.print("Unknown: {s}", .{trimmed}) catch {};
    }
    return .none;
}

// ─────────────────────────────────────────────────────────────
// View
// ─────────────────────────────────────────────────────────────

pub fn view(model: *Model, ui: *Ui) LayoutNode {
    return ui.vbox(.{
        ui.text("Effect Demo (Effect-based architecture)"),
        ui.separator(),
        ui.widgetGrow(&model.log), // LogView grows to fill
        ui.widget(&model.repl), // Repl uses preferred height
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
