const std = @import("std");
const Allocator = std.mem.Allocator;

const backend_mod = @import("backend.zig");
const layout = @import("layout.zig");
const effect_mod = @import("effect.zig");
const subs_mod = @import("subs.zig");
const render_commands = @import("render_commands.zig");
const hit_test = @import("hit_test.zig");
const thermite = @import("thermite");
const Separator = @import("widgets/separator.zig").Separator;

pub const MemoryBackend = backend_mod.MemoryBackend;
pub const Key = backend_mod.Key;
pub const MouseEvent = subs_mod.MouseEvent;
pub const HitResult = hit_test.HitResult;
pub const LayoutNode = layout.LayoutNode;
pub const Rect = layout.Rect;
pub const WidgetPosition = layout.WidgetPosition;
pub const Effect = effect_mod.Effect;
pub const Subs = subs_mod.Subs;
pub const SubSize = subs_mod.Size;
pub const DrawCommand = render_commands.DrawCommand;

/// Cursor coordinates on the virtual screen (0-based).
pub const CursorPos = struct {
    x: u16,
    y: u16,
};

/// Options for initializing a headless `TestApp`.
pub const Options = struct {
    width: u16 = 80,
    height: u16 = 24,
    initial_time_ms: i64 = 0,
};

/// Lightweight declarative UI builder compatible with `LayoutNode`-based TEA apps.
/// Matches the unified `Ui` interface (`ally: Allocator`, layout helpers returning `LayoutNode`).
pub const Ui = struct {
    ally: Allocator,

    pub fn vbox(self: *Ui, children: anytype) LayoutNode {
        return self.boxImpl(.vertical, children);
    }

    pub fn hbox(self: *Ui, children: anytype) LayoutNode {
        return self.boxImpl(.horizontal, children);
    }

    fn boxImpl(self: *Ui, direction: layout.Direction, children: anytype) LayoutNode {
        const ChildType = @TypeOf(children);
        const child_info = @typeInfo(ChildType);

        if (child_info == .@"struct" and child_info.@"struct".is_tuple) {
            const field_names = child_info.@"struct".field_names;
            const nodes = self.ally.alloc(LayoutNode, field_names.len) catch @panic("OOM");
            inline for (field_names, 0..) |name, i| {
                nodes[i] = @field(children, name);
            }
            return .{ .direction = direction, .content = .{ .children = nodes } };
        } else {
            const nodes = self.ally.dupe(LayoutNode, children) catch @panic("OOM");
            return .{ .direction = direction, .content = .{ .children = nodes } };
        }
    }

    pub fn text(_: *Ui, str: []const u8) LayoutNode {
        return LayoutNode.text(str);
    }

    pub fn textFmt(self: *Ui, comptime fmt: []const u8, args: anytype) LayoutNode {
        const str = std.fmt.allocPrint(self.ally, fmt, args) catch @panic("OOM");
        return LayoutNode.text(str);
    }

    pub fn spacer(_: *Ui) LayoutNode {
        return layout.Spacer.node();
    }

    pub fn separator(_: *Ui) LayoutNode {
        return Separator.node();
    }

    pub fn justified(self: *Ui, left: []const u8, right: []const u8) LayoutNode {
        const row = self.ally.create(layout.JustifiedRow) catch @panic("OOM");
        row.* = layout.JustifiedRow.init(left, right);
        return row.node();
    }

    pub fn widget(_: *Ui, w: anytype) LayoutNode {
        var node = LayoutNode.localWidget(w.localWidget());
        node.sizing.h = .{ .fit = .{} };
        return node;
    }

    pub fn widgetSized(_: *Ui, w: anytype, sizing: layout.Sizing) LayoutNode {
        return LayoutNode.localWidgetSized(w.localWidget(), sizing);
    }

    pub fn widgetGrow(_: *Ui, w: anytype) LayoutNode {
        var node = LayoutNode.localWidget(w.localWidget());
        node.sizing.h = .{ .grow = .{} };
        return node;
    }

    pub fn widgetFixed(_: *Ui, w: anytype, height: u16) LayoutNode {
        var node = LayoutNode.localWidget(w.localWidget());
        node.sizing.h = .{ .fixed = height };
        return node;
    }
};

/// Deterministic headless test harness for TEA (The Elm Architecture) apps.
/// Runs with zero terminal I/O and zero background threads.
pub fn TestApp(comptime Module: type) type {
    const init_info = @typeInfo(@TypeOf(Module.init)).@"fn";
    const init_takes_allocator = init_info.param_types.len > 0 and init_info.param_types[0].? == Allocator;
    const InitRet = init_info.return_type.?;
    const init_returns_error = @typeInfo(InitRet) == .error_union;
    const ModelType = if (init_returns_error) @typeInfo(InitRet).error_union.payload else InitRet;

    const update_info = @typeInfo(@TypeOf(Module.update)).@"fn";
    const MsgType = update_info.param_types[1].?;
    const update_takes_allocator = update_info.param_types.len >= 3;

    return struct {
        const Self = @This();
        pub const Model = ModelType;
        pub const Msg = MsgType;

        allocator: Allocator,
        frame_arena: std.heap.ArenaAllocator,
        /// Heap-allocated model so widget pointers (e.g. for `Effect.after.set_cursor`
        /// and `widgetBounds`) remain stable across `init()` return-by-value.
        model: *Model,
        backend: MemoryBackend,
        time_ms: i64,
        last_positions: []WidgetPosition,
        saved_positions: std.ArrayList(WidgetPosition),
        frame_count: u64,
        quit_requested: bool,
        pending_after_paint: std.ArrayList(Effect(Msg).AfterPaint),

        /// Initialize the app model, virtual screen buffer, and render the initial frame.
        pub fn init(allocator: Allocator, opts: Options) !Self {
            var mem = try MemoryBackend.init(allocator, opts.width, opts.height);
            errdefer mem.deinit();

            const model = try allocator.create(Model);
            errdefer allocator.destroy(model);

            model.* = if (init_takes_allocator)
                (if (init_returns_error) try Module.init(allocator) else Module.init(allocator))
            else
                (if (init_returns_error) try Module.init() else Module.init());
            errdefer deinitModel(model, allocator);

            var self = Self{
                .allocator = allocator,
                .frame_arena = std.heap.ArenaAllocator.init(allocator),
                .model = model,
                .backend = mem,
                .time_ms = opts.initial_time_ms,
                .last_positions = &.{},
                .saved_positions = .empty,
                .frame_count = 0,
                .quit_requested = false,
                .pending_after_paint = .empty,
            };

            // Deliver initial resize if the module subscribes to resize events,
            // matching the live App runtime lifecycle.
            if (self.resizeMsg(opts.width, opts.height)) |msg| {
                try self.runUpdateAndEffects(msg);
            }

            if (!self.quit_requested) {
                try self.render();
            }

            return self;
        }

        pub fn deinit(self: *Self) void {
            visualCleanupIfEnabled();
            hit_test.setCurrentPositions(&.{});
            self.saved_positions.deinit(self.allocator);
            self.pending_after_paint.deinit(self.allocator);
            self.frame_arena.deinit();
            self.backend.deinit();
            deinitModel(self.model, self.allocator);
            self.allocator.destroy(self.model);
        }

        fn deinitModel(model: *Model, allocator: Allocator) void {
            if (@hasDecl(Model, "deinit")) {
                const deinit_params = @typeInfo(@TypeOf(Model.deinit)).@"fn".param_types;
                if (deinit_params.len > 1 and deinit_params[1].? == Allocator) {
                    model.deinit(allocator);
                } else {
                    model.deinit();
                }
            }
        }

        // ─────────────────────────────────────────────────────────────
        // Event injection & time control
        // ─────────────────────────────────────────────────────────────

        /// Dispatch a message directly into `Module.update`, drain effects, and re-render.
        pub fn dispatch(self: *Self, msg: Msg) !void {
            if (self.quit_requested) return;
            try self.runUpdateAndEffects(msg);
            try self.render();
        }

        /// Inject a key event via `Module.subs` (or `Msg.key` fallback) and re-render.
        pub fn sendKey(self: *Self, key: Key) !void {
            if (self.quit_requested) return;
            if (self.keyMsg(key)) |msg| {
                try self.runUpdateAndEffects(msg);
                try self.render();
            }
        }

        /// Inject a mouse event via `Module.subs` (or `Msg.mouse` fallback) and re-render.
        pub fn sendMouse(self: *Self, event: MouseEvent) !void {
            if (self.quit_requested) return;
            if (self.mouseMsg(event)) |msg| {
                try self.runUpdateAndEffects(msg);
                try self.render();
            }
        }

        /// Convenience: decode UTF-8 `text` and send each codepoint as `.{ .char = cp }`.
        pub fn sendText(self: *Self, text: []const u8) !void {
            var i: usize = 0;
            while (i < text.len and !self.quit_requested) {
                const byte = text[i];
                const cp_len = std.unicode.utf8ByteSequenceLength(byte) catch 1;
                const valid_len = if (i + cp_len <= text.len) cp_len else 1;
                const cp: u21 = if (i + cp_len <= text.len)
                    std.unicode.utf8Decode(text[i..][0..cp_len]) catch byte
                else
                    byte;
                try self.sendKey(.{ .char = cp });
                i += valid_len;
            }
        }

        /// Resize the virtual terminal, notify the app if subscribed, and re-render.
        pub fn sendResize(self: *Self, w: u16, h: u16) !void {
            if (self.quit_requested) return;
            try self.backend.resize(w, h);
            if (self.resizeMsg(w, h)) |msg| {
                try self.runUpdateAndEffects(msg);
            }
            try self.render();
        }

        /// Advance the mocked clock by `dt` seconds, fire `animation_frame` if subscribed, and re-render.
        pub fn tick(self: *Self, dt: f32) !void {
            if (self.quit_requested) return;
            self.time_ms += @intFromFloat(@round(@as(f64, dt) * 1000.0));
            if (self.tickMsg(dt)) |msg| {
                try self.runUpdateAndEffects(msg);
            }
            try self.render();
        }

        /// Advance the mocked clock by `ms` milliseconds, fire `animation_frame` if subscribed, and re-render.
        pub fn advanceTime(self: *Self, ms: i64) !void {
            if (self.quit_requested) return;
            self.time_ms += ms;
            const dt: f32 = @as(f32, @floatFromInt(ms)) / 1000.0;
            if (self.tickMsg(dt)) |msg| {
                try self.runUpdateAndEffects(msg);
            }
            try self.render();
        }

        /// Force a re-render without sending an event.
        pub fn render(self: *Self) !void {
            _ = self.frame_arena.reset(.retain_capacity);
            const arena = self.frame_arena.allocator();

            const view_info = @typeInfo(@TypeOf(Module.view)).@"fn";
            const view_result = blk: {
                if (view_info.param_types.len == 1) {
                    break :blk Module.view(self.model);
                }
                if (view_info.param_types[1]) |P1| {
                    const UiType = @typeInfo(P1).pointer.child;
                    var ui: UiType = .{ .ally = arena };
                    break :blk Module.view(self.model, &ui);
                } else {
                    var ui: Ui = .{ .ally = arena };
                    break :blk Module.view(self.model, &ui);
                }
            };

            const root_node = extractLayoutNode(&view_result);

            self.backend.clear();
            self.backend.cursor_visible = false;

            if (root_node) |node| {
                const bounds = Rect{
                    .x = 0,
                    .y = 0,
                    .w = self.backend.width,
                    .h = self.backend.height,
                };
                const result = try layout.renderTreeWithPositions(node, bounds, arena);
                self.backend.execute(result.commands);
                self.saved_positions.clearRetainingCapacity();
                try self.saved_positions.appendSlice(self.allocator, result.widget_positions);
                self.last_positions = self.saved_positions.items;
                hit_test.setCurrentPositions(self.saved_positions.items);
            } else {
                self.saved_positions.clearRetainingCapacity();
                self.last_positions = &.{};
                hit_test.setCurrentPositions(&.{});
            }

            // Apply post-paint effects (cursor positioning resolved against widget_positions)
            for (self.pending_after_paint.items) |ap| {
                self.applyAfterPaint(ap);
            }
            self.pending_after_paint.clearRetainingCapacity();

            self.frame_count += 1;

            // Optional headed/visual test mode: set PHOSPHOR_VISUAL_TEST=1 to watch
            // TestApp frames play live in a terminal/tmux pane!
            visualPresentIfEnabled(&self.backend, self.frame_count, self.time_ms, arena);
        }

        // ─────────────────────────────────────────────────────────────
        // Inspection helpers
        // ─────────────────────────────────────────────────────────────

        pub fn screenText(self: *const Self, allocator: Allocator) ![]u8 {
            return self.backend.screenText(allocator);
        }

        pub fn line(self: *const Self, y: u16, allocator: Allocator) ![]u8 {
            return self.backend.rowText(y, allocator);
        }

        pub fn cellAt(self: *const Self, x: u16, y: u16) MemoryBackend.Cell {
            return self.backend.getCell(x, y);
        }

        pub fn containsText(self: *const Self, needle: []const u8) bool {
            return self.backend.containsText(needle);
        }

        pub fn cursorPos(self: *const Self) CursorPos {
            return .{
                .x = self.backend.cursor_x,
                .y = self.backend.cursor_y,
            };
        }

        pub fn isCursorVisible(self: *const Self) bool {
            return self.backend.cursor_visible;
        }

        pub fn widgetBounds(self: *const Self, widget_ptr: *const anyopaque) ?Rect {
            return hit_test.findWidgetBounds(self.last_positions, widget_ptr);
        }

        pub fn hitTest(self: *const Self, x: u16, y: u16) ?HitResult {
            return hit_test.hitTest(self.last_positions, x, y);
        }

        pub fn hasQuit(self: *const Self) bool {
            return self.quit_requested;
        }

        // ─────────────────────────────────────────────────────────────
        // Internal: subscription resolution & effect processing
        // ─────────────────────────────────────────────────────────────

        fn keyMsg(self: *Self, key: Key) ?Msg {
            if (@hasDecl(Module, "subs")) {
                const s = Module.subs(self.model);
                const SType = @TypeOf(s);
                if (@hasField(SType, "keyboard")) {
                    const FieldType = @FieldType(SType, "keyboard");
                    if (FieldType == bool) {
                        if (s.keyboard and @hasField(Msg, "key")) {
                            return @unionInit(Msg, "key", key);
                        }
                        return null;
                    } else {
                        if (s.keyboard) |wrapper| {
                            return wrapper(key);
                        }
                        return null;
                    }
                }
            }
            if (@hasField(Msg, "key")) {
                return @unionInit(Msg, "key", key);
            }
            return null;
        }

        fn mouseMsg(self: *Self, event: MouseEvent) ?Msg {
            if (@hasDecl(Module, "subs")) {
                const s = Module.subs(self.model);
                const SType = @TypeOf(s);
                if (@hasField(SType, "mouse")) {
                    if (s.mouse) |wrapper| {
                        return wrapper(event);
                    }
                    return null;
                }
            }
            if (@hasField(Msg, "mouse")) {
                return @unionInit(Msg, "mouse", event);
            }
            return null;
        }

        fn resizeMsg(self: *Self, w: u16, h: u16) ?Msg {
            if (@hasDecl(Module, "subs")) {
                const s = Module.subs(self.model);
                const SType = @TypeOf(s);
                if (@hasField(SType, "resize")) {
                    if (s.resize) |wrapper| {
                        return wrapper(.{ .w = w, .h = h });
                    }
                    return null;
                }
            }
            if (@hasField(Msg, "resize")) {
                const Payload = @FieldType(Msg, "resize");
                if (@hasField(Payload, "w") and @hasField(Payload, "h")) {
                    return @unionInit(Msg, "resize", .{ .w = w, .h = h });
                } else if (@hasField(Payload, "cols") and @hasField(Payload, "rows")) {
                    return @unionInit(Msg, "resize", .{ .cols = w, .rows = h });
                }
            }
            return null;
        }

        fn tickMsg(self: *Self, dt: f32) ?Msg {
            if (@hasDecl(Module, "subs")) {
                const s = Module.subs(self.model);
                const SType = @TypeOf(s);
                if (@hasField(SType, "animation_frame")) {
                    const FieldType = @FieldType(SType, "animation_frame");
                    if (FieldType == bool) {
                        if (s.animation_frame and @hasField(Msg, "tick")) {
                            return @unionInit(Msg, "tick", dt);
                        }
                        return null;
                    } else {
                        if (s.animation_frame) |wrapper| {
                            return wrapper(dt);
                        }
                        return null;
                    }
                }
            }
            if (@hasField(Msg, "tick")) {
                return @unionInit(Msg, "tick", dt);
            }
            return null;
        }

        fn callUpdate(self: *Self, msg: Msg) Effect(Msg) {
            if (update_takes_allocator) {
                return Module.update(self.model, msg, self.allocator);
            } else {
                return Module.update(self.model, msg);
            }
        }

        fn runUpdateAndEffects(self: *Self, initial_msg: Msg) !void {
            var msg_queue: std.ArrayList(Msg) = .empty;
            defer msg_queue.deinit(self.allocator);

            try msg_queue.append(self.allocator, initial_msg);

            var head: usize = 0;
            while (head < msg_queue.items.len and !self.quit_requested) : (head += 1) {
                const msg = msg_queue.items[head];
                const eff = self.callUpdate(msg);
                try self.collectEffect(eff, &msg_queue);
            }
        }

        fn collectEffect(self: *Self, eff: Effect(Msg), msg_queue: *std.ArrayList(Msg)) !void {
            switch (eff) {
                .none => {},
                .quit => {
                    self.quit_requested = true;
                },
                .dispatch => |next_msg| {
                    try msg_queue.append(self.allocator, next_msg);
                },
                .batch => |effects| {
                    for (effects) |sub_eff| {
                        if (self.quit_requested) break;
                        try self.collectEffect(sub_eff, msg_queue);
                    }
                },
                .after => |ap| {
                    try self.pending_after_paint.append(self.allocator, ap);
                },
            }
        }

        fn applyAfterPaint(self: *Self, ap: Effect(Msg).AfterPaint) void {
            switch (ap) {
                .set_cursor => |c| {
                    var abs_x: u16 = c.x;
                    var abs_y: u16 = c.y;
                    for (self.last_positions) |wp| {
                        if (wp.widget_ptr == c.widget) {
                            abs_x = wp.bounds.x + c.x;
                            abs_y = wp.bounds.y + c.y;
                            break;
                        }
                    }
                    self.backend.execute(&.{
                        .{ .move_cursor = .{ .x = abs_x, .y = abs_y } },
                        .{ .show_cursor = .{ .visible = true } },
                    });
                },
                .show_cursor => {
                    self.backend.execute(&.{.{ .show_cursor = .{ .visible = true } }});
                },
                .hide_cursor => {
                    self.backend.execute(&.{.{ .show_cursor = .{ .visible = false } }});
                },
            }
        }

        fn extractLayoutNode(view_result_ptr: anytype) ?*const LayoutNode {
            const ResultPtrType = @TypeOf(view_result_ptr);
            const ResultType = @typeInfo(ResultPtrType).pointer.child;

            if (ResultType == LayoutNode) {
                return view_result_ptr;
            }
            if (ResultType == *const LayoutNode or ResultType == *LayoutNode) {
                return view_result_ptr.*;
            }
            // Compatibility with legacy `*Node` wrappers that carry `.data.layout.node`
            if (@typeInfo(ResultType) == .pointer) {
                const Child = @typeInfo(ResultType).pointer.child;
                if (@typeInfo(Child) == .@"struct" and @hasField(Child, "data")) {
                    return findLegacyLayout(view_result_ptr.*);
                }
            }
            @compileError("Module.view must return LayoutNode, *const LayoutNode, or a legacy *Node");
        }

        fn findLegacyLayout(node: anytype) ?*const LayoutNode {
            switch (node.data) {
                .layout => |ref| return ref.node,
                .column => |children| {
                    for (children) |child| {
                        if (findLegacyLayout(child)) |found| return found;
                    }
                },
                .row => |children| {
                    for (children) |child| {
                        if (findLegacyLayout(child)) |found| return found;
                    }
                },
                .flex => |f| return findLegacyLayout(f.child),
                .fixed => |f| return findLegacyLayout(f.child),
                else => {},
            }
            return null;
        }
    };
}

const VISUAL_RESTORE_SEQ = "\x1b[?2026l\x1b[0m\x1b[?25h\r\n";
var visual_signals_installed: bool = false;

fn visualCleanupSignalHandler(sig: std.posix.SIG) callconv(.c) void {
    const fd = std.c.open("/dev/tty", .{ .ACCMODE = .WRONLY }, @as(std.posix.mode_t, 0));
    if (fd >= 0) {
        _ = std.posix.system.write(fd, VISUAL_RESTORE_SEQ, VISUAL_RESTORE_SEQ.len);
        _ = std.c.close(fd);
    }
    var act = std.posix.Sigaction{
        .handler = .{ .handler = std.posix.SIG.DFL },
        .mask = std.posix.sigemptyset(),
        .flags = 0,
    };
    _ = std.posix.sigaction(sig, &act, null);
    _ = std.posix.raise(sig) catch {};
}

fn ensureVisualSignalCleanup() void {
    if (visual_signals_installed) return;
    visual_signals_installed = true;
    var act = std.posix.Sigaction{
        .handler = .{ .handler = visualCleanupSignalHandler },
        .mask = std.posix.sigemptyset(),
        .flags = 0,
    };
    _ = std.posix.sigaction(std.posix.SIG.INT, &act, null);
    _ = std.posix.sigaction(std.posix.SIG.TERM, &act, null);
    _ = std.posix.sigaction(std.posix.SIG.HUP, &act, null);
    _ = std.posix.sigaction(std.posix.SIG.ABRT, &act, null);
}

/// Headed visual test output: when `PHOSPHOR_VISUAL_TEST=1` is set in the environment,
/// renders the `MemoryBackend` cell grid directly to `/dev/tty` with 24-bit RGB colors
/// and sleeps `PHOSPHOR_VISUAL_DELAY_MS` (default 45ms) so you can watch tests run live!
fn visualPresentIfEnabled(backend: *const MemoryBackend, frame: u64, time_ms: i64, arena: Allocator) void {
    const enabled_ptr = std.c.getenv("PHOSPHOR_VISUAL_TEST") orelse return;
    const enabled = std.mem.span(enabled_ptr);
    if (enabled.len == 0 or std.mem.eql(u8, enabled, "0")) return;

    ensureVisualSignalCleanup();

    const delay_ms: u64 = blk: {
        const dp = std.c.getenv("PHOSPHOR_VISUAL_DELAY_MS") orelse break :blk 45;
        break :blk std.fmt.parseInt(u64, std.mem.span(dp), 10) catch 45;
    };

    const fd = std.c.open("/dev/tty", .{ .ACCMODE = .WRONLY }, @as(std.posix.mode_t, 0));
    if (fd < 0) return;
    defer _ = std.c.close(fd);

    const tty_w: u32, const tty_h: u32 = if (thermite.terminal.getCurrentSize(fd)) |s|
        .{ s.width, s.height }
    else
        .{ 120, 40 };
    const max_w: u16 = @intCast(@min(@as(u32, backend.width), tty_w));
    const max_h: u16 = @intCast(@min(@as(u32, backend.height), tty_h -| 1));

    var out: std.ArrayList(u8) = .empty;
    out.appendSlice(arena, "\x1b[?2026h\x1b[?25l\x1b[0m\x1b[H\x1b[2J") catch return;

    // 1-line headed test HUD
    const hud = std.fmt.allocPrint(
        arena,
        "\x1b[38;2;51;255;136m\x1b[1m[VISUAL TEST]\x1b[0m frame #{d}  ·  virtual {d}x{d}  ·  t={d}ms\x1b[K\r\n",
        .{ frame, backend.width, backend.height, time_ms },
    ) catch return;
    out.appendSlice(arena, hud) catch return;

    for (0..max_h) |y| {
        if (y > 0) out.appendSlice(arena, "\x1b[0m\r\n") catch return;
        for (0..max_w) |x| {
            const cell = backend.cells[y][x];
            if (cell.wide_continuation) continue;

            out.appendSlice(arena, "\x1b[0m") catch return;
            if (cell.bold) out.appendSlice(arena, "\x1b[1m") catch return;
            if (cell.dim) out.appendSlice(arena, "\x1b[2m") catch return;
            if (cell.italic) out.appendSlice(arena, "\x1b[3m") catch return;
            if (cell.underline) out.appendSlice(arena, "\x1b[4m") catch return;
            if (cell.reverse) out.appendSlice(arena, "\x1b[7m") catch return;

            if (cell.fg != thermite.DEFAULT_COLOR) {
                const r: u8 = @intCast((cell.fg >> 16) & 0xFF);
                const g: u8 = @intCast((cell.fg >> 8) & 0xFF);
                const b: u8 = @intCast(cell.fg & 0xFF);
                const s = std.fmt.allocPrint(arena, "\x1b[38;2;{d};{d};{d}m", .{ r, g, b }) catch return;
                out.appendSlice(arena, s) catch return;
            }
            if (cell.bg != thermite.DEFAULT_COLOR) {
                const r: u8 = @intCast((cell.bg >> 16) & 0xFF);
                const g: u8 = @intCast((cell.bg >> 8) & 0xFF);
                const b: u8 = @intCast(cell.bg & 0xFF);
                const s = std.fmt.allocPrint(arena, "\x1b[48;2;{d};{d};{d}m", .{ r, g, b }) catch return;
                out.appendSlice(arena, s) catch return;
            }

            var utf8: [4]u8 = undefined;
            const n = std.unicode.utf8Encode(cell.char, &utf8) catch 0;
            if (n > 0) out.appendSlice(arena, utf8[0..n]) catch return;
        }
    }

    out.appendSlice(arena, "\x1b[0m\x1b[?2026l") catch return;

    var written: usize = 0;
    while (written < out.items.len) {
        const rc = std.posix.system.write(fd, out.items[written..].ptr, out.items.len - written);
        if (rc <= 0) break;
        written += @intCast(rc);
    }

    if (delay_ms > 0) {
        var ts = std.c.timespec{
            .sec = @intCast(delay_ms / 1000),
            .nsec = @intCast((delay_ms % 1000) * 1_000_000),
        };
        _ = std.c.nanosleep(&ts, null);
    }
}

fn visualCleanupIfEnabled() void {
    const enabled_ptr = std.c.getenv("PHOSPHOR_VISUAL_TEST") orelse return;
    const enabled = std.mem.span(enabled_ptr);
    if (enabled.len == 0 or std.mem.eql(u8, enabled, "0")) return;

    const fd = std.c.open("/dev/tty", .{ .ACCMODE = .WRONLY }, @as(std.posix.mode_t, 0));
    if (fd < 0) return;
    defer _ = std.c.close(fd);

    _ = std.posix.system.write(fd, VISUAL_RESTORE_SEQ, VISUAL_RESTORE_SEQ.len);
}

// ─────────────────────────────────────────────────────────────
// Deterministic Tests
// ─────────────────────────────────────────────────────────────

const testing = std.testing;

/// Minimal local widget for testing widget bounds and Effect.after.set_cursor resolution.
const TextInputStub = struct {
    buf: [64]u8 = undefined,
    len: usize = 0,
    cursor: u16 = 0,

    pub fn insertChar(self: *TextInputStub, cp: u21) void {
        var tmp: [4]u8 = undefined;
        const n = std.unicode.utf8Encode(cp, &tmp) catch return;
        if (self.len + n > self.buf.len) return;
        @memcpy(self.buf[self.len..][0..n], tmp[0..n]);
        self.len += n;
        self.cursor += 1;
    }

    pub fn backspace(self: *TextInputStub) void {
        if (self.len > 0) {
            self.len -= 1;
            self.cursor -|= 1;
        }
    }

    pub fn text(self: *const TextInputStub) []const u8 {
        return self.buf[0..self.len];
    }

    pub fn localWidget(self: *TextInputStub) layout.LocalWidgetVTable {
        return .{
            .ptr = self,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = viewImpl,
        };
    }

    fn getPreferredHeight(_: *anyopaque, _: u16) u16 {
        return 1;
    }

    fn viewImpl(ptr: *anyopaque, _: layout.Size, allocator: Allocator) ![]DrawCommand {
        const self: *TextInputStub = @ptrCast(@alignCast(ptr));
        const label = try std.fmt.allocPrint(allocator, "> {s}", .{self.text()});
        const cmds = try allocator.alloc(DrawCommand, 2);
        cmds[0] = .{ .move_cursor = .{ .x = 0, .y = 0 } };
        cmds[1] = .{ .draw_text = .{ .text = label } };
        return cmds;
    }
};

test "TestApp full TEA counter and form app with cursor tracking" {
    const CounterFormApp = struct {
        const Model = struct {
            count: i32 = 0,
            submitted: [64]u8 = undefined,
            submitted_len: usize = 0,
            input: TextInputStub = .{},
        };

        const Msg = union(enum) {
            key: Key,
        };

        fn wrapKey(k: Key) Msg {
            return .{ .key = k };
        }

        pub fn init() Model {
            return .{};
        }

        pub fn subs(_: *const Model) Subs(Msg) {
            return Subs(Msg).keyboardOnly(wrapKey);
        }

        pub fn update(model: *Model, msg: Msg) Effect(Msg) {
            switch (msg) {
                .key => |k| switch (k) {
                    .up => {
                        model.count += 1;
                        return Effect(Msg).setCursor(&model.input, 2 + model.input.cursor, 0);
                    },
                    .down => {
                        model.count -= 1;
                        return Effect(Msg).setCursor(&model.input, 2 + model.input.cursor, 0);
                    },
                    .enter => {
                        const s = model.input.text();
                        @memcpy(model.submitted[0..s.len], s);
                        model.submitted_len = s.len;
                        return Effect(Msg).setCursor(&model.input, 2 + model.input.cursor, 0);
                    },
                    .backspace => {
                        model.input.backspace();
                        return Effect(Msg).setCursor(&model.input, 2 + model.input.cursor, 0);
                    },
                    .char => |cp| {
                        model.input.insertChar(cp);
                        return Effect(Msg).setCursor(&model.input, 2 + model.input.cursor, 0);
                    },
                    .escape => return .quit,
                    else => return .none,
                },
            }
        }

        pub fn view(model: *Model, ui: *Ui) LayoutNode {
            return ui.vbox(.{
                ui.textFmt("Count: {d}", .{model.count}),
                ui.separator(),
                ui.widget(&model.input),
                ui.textFmt("Submitted: {s}", .{model.submitted[0..model.submitted_len]}),
            });
        }
    };

    var app = try TestApp(CounterFormApp).init(testing.allocator, .{ .width = 40, .height = 6 });
    defer app.deinit();

    try testing.expectEqual(@as(u64, 1), app.frame_count);
    try testing.expect(app.containsText("Count: 0"));
    try testing.expect(!app.hasQuit());

    // Check widget bounds resolved by layout (row 0 = Count, row 1 = separator, row 2 = input)
    const input_bounds = app.widgetBounds(&app.model.input).?;
    try testing.expectEqual(@as(u16, 0), input_bounds.x);
    try testing.expectEqual(@as(u16, 2), input_bounds.y);
    try testing.expectEqual(@as(u16, 40), input_bounds.w);
    try testing.expectEqual(@as(u16, 1), input_bounds.h);

    // Send counter keys and form text
    try app.sendKey(.up);
    try app.sendKey(.up);
    try app.sendKey(.down);
    try app.sendText("zig");
    try app.sendKey(.enter);

    try testing.expectEqual(@as(i32, 1), app.model.count);
    try testing.expect(app.containsText("Count: 1"));
    try testing.expect(app.containsText("> zig"));
    try testing.expect(app.containsText("Submitted: zig"));

    // Cursor was positioned via Effect.after.set_cursor(&model.input, 2 + 3, 0) -> screen (5, 2)
    try testing.expect(app.isCursorVisible());
    try testing.expectEqual(CursorPos{ .x = 5, .y = 2 }, app.cursorPos());

    // Backspace updates input and cursor
    try app.sendKey(.backspace);
    try testing.expect(app.containsText("> zi"));
    try testing.expectEqual(CursorPos{ .x = 4, .y = 2 }, app.cursorPos());

    // Escape quits
    try app.sendKey(.escape);
    try testing.expect(app.hasQuit());
}

test "TestApp Effect.dispatch chaining, Effect.batch, and Effect.quit" {
    const ChainApp = struct {
        const Model = struct {
            trace: [16]u8 = undefined,
            trace_len: usize = 0,
            finished: bool = false,

            fn push(self: *Model, ch: u8) void {
                if (self.trace_len < self.trace.len) {
                    self.trace[self.trace_len] = ch;
                    self.trace_len += 1;
                }
            }
        };

        const Msg = union(enum) {
            start_chain,
            step_a,
            step_b,
            step_c,
            batch_and_quit,
        };

        const batch_effects = [_]Effect(Msg){
            .{ .dispatch = .step_a },
            .{ .dispatch = .step_b },
        };

        const quit_batch = [_]Effect(Msg){
            .{ .dispatch = .step_c },
            .quit,
        };

        pub fn init() Model {
            return .{};
        }

        pub fn update(model: *Model, msg: Msg) Effect(Msg) {
            switch (msg) {
                .start_chain => {
                    model.push('S');
                    return Effect(Msg).batchEffects(&batch_effects);
                },
                .step_a => {
                    model.push('A');
                    return .{ .dispatch = .step_c };
                },
                .step_b => {
                    model.push('B');
                    return .none;
                },
                .step_c => {
                    model.push('C');
                    return .none;
                },
                .batch_and_quit => {
                    model.finished = true;
                    return Effect(Msg).batchEffects(&quit_batch);
                },
            }
        }

        pub fn view(model: *const Model, ui: *Ui) LayoutNode {
            return ui.textFmt("Trace: {s}", .{model.trace[0..model.trace_len]});
        }
    };

    var app = try TestApp(ChainApp).init(testing.allocator, .{ .width = 30, .height = 2 });
    defer app.deinit();

    // FIFO order: S -> batch(A, B) -> A queues C -> B runs -> C runs => "SABC"
    try app.dispatch(.start_chain);
    try testing.expectEqualStrings("SABC", app.model.trace[0..app.model.trace_len]);
    try testing.expect(app.containsText("Trace: SABC"));
    try testing.expect(!app.hasQuit());

    // Batch with .quit sets quit_requested and halts further dispatches
    try app.dispatch(.batch_and_quit);
    try testing.expect(app.hasQuit());
    try testing.expect(app.model.finished);
    // Subsequent dispatches after quit are ignored
    const prev_len = app.model.trace_len;
    try app.dispatch(.step_a);
    try testing.expectEqual(prev_len, app.model.trace_len);
}

test "TestApp resize re-layout verification" {
    const ResizeApp = struct {
        const Model = struct {
            w: u32 = 0,
            h: u32 = 0,
        };

        const Msg = union(enum) {
            resize: SubSize,
        };

        fn wrapResize(sz: SubSize) Msg {
            return .{ .resize = sz };
        }

        pub fn init() Model {
            return .{};
        }

        pub fn subs(_: *const Model) Subs(Msg) {
            return .{ .resize = wrapResize };
        }

        pub fn update(model: *Model, msg: Msg) Effect(Msg) {
            switch (msg) {
                .resize => |sz| {
                    model.w = sz.w;
                    model.h = sz.h;
                    return .none;
                },
            }
        }

        pub fn view(model: *const Model, ui: *Ui) LayoutNode {
            const right = std.fmt.allocPrint(ui.ally, "{d}x{d}", .{ model.w, model.h }) catch "0x0";
            return ui.vbox(.{
                ui.justified("Phosphor", right),
                ui.separator(),
            });
        }
    };

    var app = try TestApp(ResizeApp).init(testing.allocator, .{ .width = 20, .height = 4 });
    defer app.deinit();

    try testing.expectEqual(@as(u32, 20), app.model.w);
    try testing.expectEqual(@as(u32, 4), app.model.h);

    const row0_initial = try app.line(0, testing.allocator);
    defer testing.allocator.free(row0_initial);
    try testing.expectEqualStrings("Phosphor        20x4", row0_initial);

    // Resize to 16x10 and verify re-layout
    try app.sendResize(16, 10);
    try testing.expectEqual(@as(u32, 16), app.model.w);
    try testing.expectEqual(@as(u32, 10), app.model.h);

    const row0_resized = try app.line(0, testing.allocator);
    defer testing.allocator.free(row0_resized);
    try testing.expectEqualStrings("Phosphor   16x10", row0_resized);
}

test "TestApp tick and animation determinism with mocked clock" {
    const AnimApp = struct {
        const Model = struct {
            elapsed_ms: u64 = 0,
            ticks: u32 = 0,
        };

        const Msg = union(enum) {
            tick: f32,
        };

        fn wrapTick(dt: f32) Msg {
            return .{ .tick = dt };
        }

        pub fn init() Model {
            return .{};
        }

        pub fn subs(_: *const Model) Subs(Msg) {
            return Subs(Msg).animated(null, null, wrapTick);
        }

        pub fn update(model: *Model, msg: Msg) Effect(Msg) {
            switch (msg) {
                .tick => |dt| {
                    model.elapsed_ms += @intFromFloat(@round(@as(f64, dt) * 1000.0));
                    model.ticks += 1;
                    return .none;
                },
            }
        }

        pub fn view(model: *const Model, ui: *Ui) LayoutNode {
            return ui.textFmt("ticks={d} ms={d}", .{ model.ticks, model.elapsed_ms });
        }
    };

    var app = try TestApp(AnimApp).init(testing.allocator, .{ .width = 30, .height = 2, .initial_time_ms = 1000 });
    defer app.deinit();

    try testing.expectEqual(@as(i64, 1000), app.time_ms);
    try testing.expect(app.containsText("ticks=0 ms=0"));

    try app.advanceTime(16);
    try testing.expectEqual(@as(i64, 1016), app.time_ms);
    try testing.expect(app.containsText("ticks=1 ms=16"));

    try app.tick(0.25);
    try testing.expectEqual(@as(i64, 1266), app.time_ms);
    try testing.expect(app.containsText("ticks=2 ms=266"));
}

test "MemoryBackend UTF-8, colors, boxes, and cursor assertions via TestApp" {
    const StyledWidget = struct {
        pub fn localWidget(self: *@This()) layout.LocalWidgetVTable {
            return .{
                .ptr = self,
                .getPreferredHeightFn = getH,
                .viewFn = renderImpl,
            };
        }

        fn getH(_: *anyopaque, _: u16) u16 {
            return 3;
        }

        fn renderImpl(_: *anyopaque, size: layout.Size, allocator: Allocator) ![]DrawCommand {
            const cmds = try allocator.alloc(DrawCommand, 6);
            cmds[0] = .{ .set_color = .{ .fg = .yellow, .bg = .blue } };
            cmds[1] = .{ .draw_box = .{ .x = 0, .y = 0, .width = @min(size.w, 12), .height = 3, .style = .single } };
            cmds[2] = .{ .move_cursor = .{ .x = 2, .y = 1 } };
            cmds[3] = .{ .draw_text = .{ .text = "日本" } };
            cmds[4] = .reset_attributes;
            cmds[5] = .{ .show_cursor = .{ .visible = true } };
            return cmds;
        }
    };

    const StyledApp = struct {
        const Model = struct {
            w: StyledWidget = .{},
        };
        const Msg = enum { noop };

        pub fn init() Model {
            return .{};
        }

        pub fn update(_: *Model, _: Msg) Effect(Msg) {
            return .none;
        }

        pub fn view(model: *Model, ui: *Ui) LayoutNode {
            return ui.widget(&model.w);
        }
    };

    var app = try TestApp(StyledApp).init(testing.allocator, .{ .width = 14, .height = 4 });
    defer app.deinit();

    // Box corners and colors
    const tl = app.cellAt(0, 0);
    try testing.expectEqual(@as(u21, '┌'), tl.char);
    try testing.expectEqual(@as(u32, 0xFFFF55), tl.fg);
    try testing.expectEqual(@as(u32, 0x0000AA), tl.bg);

    // Wide UTF-8 characters inside box
    try testing.expectEqual(@as(u21, '日'), app.cellAt(2, 1).char);
    try testing.expect(app.cellAt(3, 1).wide_continuation);
    try testing.expectEqual(@as(u21, '本'), app.cellAt(4, 1).char);
    try testing.expect(app.cellAt(5, 1).wide_continuation);

    // Cursor visibility & position (after drawing 2 wide chars starting at x=2 -> x=6, y=1)
    try testing.expect(app.isCursorVisible());
    try testing.expectEqual(CursorPos{ .x = 6, .y = 1 }, app.cursorPos());

    // Snapshot text
    const snap = try app.screenText(testing.allocator);
    defer testing.allocator.free(snap);
    try testing.expectEqualStrings(
        "┌──────────┐\n" ++
            "│ 日本     │\n" ++
            "└──────────┘\n",
        snap,
    );
}
