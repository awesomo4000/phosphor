const std = @import("std");
const thermite = @import("thermite");
const Allocator = std.mem.Allocator;
const Queue = @import("queue.zig").Queue;
const input_mod = @import("input.zig");
const InputSource = input_mod.InputSource;
const TerminalInput = input_mod.TerminalInput;
pub const Key = input_mod.Key;

/// Read-only context passed to update() - snapshot of world state
pub const Context = struct {
    /// Timestamp when this update started (milliseconds since epoch)
    time_ms: i64,
    /// Frame number (monotonically increasing)
    frame: u64,
    /// Terminal size in cells
    size: Size,
};

pub const Size = struct {
    w: u32,
    h: u32,
};

/// Runtime configuration
pub const Config = struct {
    /// Target frames per second (0 = unlimited)
    target_fps: u32 = 60,
    /// Run in headless mode (no real terminal) - for testing
    headless: bool = false,
    /// Initial terminal size (used in headless mode)
    initial_size: Size = .{ .w = 80, .h = 24 },
};

/// Time source - can be real or mocked for testing
pub const TimeSource = union(enum) {
    real: std.Io,
    mocked: struct {
        current_ms: i64 = 0,
    },

    pub fn now(self: *TimeSource) i64 {
        return switch (self.*) {
            .real => |io| std.Io.Timestamp.now(io, .real).toMilliseconds(),
            .mocked => |m| m.current_ms,
        };
    }

    pub fn advance(self: *TimeSource, ms: i64) void {
        switch (self.*) {
            .real => {}, // Can't advance real time
            .mocked => |*m| m.current_ms += ms,
        }
    }

    pub fn set(self: *TimeSource, ms: i64) void {
        switch (self.*) {
            .real => {}, // Can't set real time
            .mocked => |*m| m.current_ms = ms,
        }
    }
};

/// The runtime - manages queue, threads, and main loop
///
/// Type parameters:
/// - Msg: The application's message type (optional `.key: Key` and `.resize: Size` fields)
pub fn Runtime(comptime Msg: type) type {
    const has_key_field = if (@hasField(Msg, "key")) @FieldType(Msg, "key") == Key else false;
    const has_resize_field = if (@hasField(Msg, "resize")) @FieldType(Msg, "resize") == Size else false;

    return struct {
        const Self = @This();

        allocator: Allocator,
        io: std.Io,
        queue: Queue(Msg),
        config: Config,
        time: TimeSource,
        frame: u64 = 0,
        rendered_frames: u64 = 0,
        last_view: ?ViewResult = null,
        size: Size,
        running: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),

        // Input source (null in headless mode until started)
        input: ?InputSource = null,

        // Thread handle (null in headless mode)
        input_thread: ?std.Thread = null,

        pub fn init(allocator: Allocator, io: std.Io, config: Config) Self {
            return .{
                .allocator = allocator,
                .io = io,
                .queue = Queue(Msg).init(allocator, io),
                .config = config,
                .time = if (config.headless) .{ .mocked = .{} } else .{ .real = io },
                .size = config.initial_size,
            };
        }

        pub fn deinit(self: *Self) void {
            self.stop();
            self.queue.deinit();
            if (self.input) |*inp| {
                inp.deinit();
            }
        }

        /// Get current context snapshot
        pub fn context(self: *Self) Context {
            return .{
                .time_ms = self.time.now(),
                .frame = self.frame,
                .size = self.size,
            };
        }

        /// Push a message to the queue (thread-safe)
        pub fn send(self: *Self, msg: Msg) void {
            self.queue.push(msg);
        }

        /// Push multiple messages (useful for test injection)
        pub fn sendAll(self: *Self, msgs: []const Msg) void {
            self.queue.pushSlice(msgs);
        }

        /// Drain all pending messages
        pub fn drainMessages(self: *Self, out: []Msg) []Msg {
            return self.queue.drain(out);
        }

        /// Check if there are pending messages
        pub fn hasPendingMessages(self: *Self) bool {
            return !self.queue.isEmpty();
        }

        /// Advance time (only works with mocked time)
        pub fn advanceTime(self: *Self, ms: i64) void {
            self.time.advance(ms);
        }

        /// Set time (only works with mocked time)
        pub fn setTime(self: *Self, ms: i64) void {
            self.time.set(ms);
        }

        /// Advance to next frame
        pub fn nextFrame(self: *Self) void {
            self.frame += 1;
        }

        /// Resize terminal and enqueue a `.resize` message when `Msg` supports it
        pub fn resize(self: *Self, new_size: Size) void {
            self.size = new_size;
            if (has_resize_field) {
                self.send(@unionInit(Msg, "resize", new_size));
            }
        }

        /// Check if running
        pub fn isRunning(self: *Self) bool {
            return self.running.load(.acquire);
        }

        /// Stop the runtime
        pub fn stop(self: *Self) void {
            self.running.store(false, .release);

            // Wait for input thread if running
            if (self.input_thread) |thread| {
                thread.join();
                self.input_thread = null;
            }
        }

        /// Start the input thread (call before run loop)
        pub fn start(self: *Self) !void {
            self.running.store(true, .release);

            if (!self.config.headless) {
                // Initialize terminal input
                self.input = .{ .terminal = try TerminalInput.init(self.io) };

                // Start input thread
                self.input_thread = try std.Thread.spawn(.{}, inputThreadFn, .{self});
            }
        }

        /// Run the main loop with user-provided functions
        /// This is the core runtime loop: drain → update → view
        pub fn run(
            self: *Self,
            model: anytype,
            comptime UpdateFn: fn (*@TypeOf(model.*), Msg, Context) Effect(Msg),
            comptime ViewFn: fn (*const @TypeOf(model.*), Context) ViewResult,
        ) !void {
            try self.start();
            defer self.stop();

            while (self.isRunning()) {
                const frame_start_ms = self.time.now();

                const should_continue = try self.stepWithView(model, UpdateFn, ViewFn);
                if (!should_continue) break;

                // Frame pacing (real-time terminal mode only)
                if (!self.config.headless and self.config.target_fps > 0) {
                    const frame_time_ms: i64 = @divFloor(1000, self.config.target_fps);
                    const elapsed = self.time.now() - frame_start_ms;
                    if (elapsed < frame_time_ms) {
                        self.io.sleep(.fromMilliseconds(frame_time_ms - elapsed), .awake) catch {};
                    }
                }
            }
        }

        /// Run a single step of the runtime without a view callback (for testing)
        /// Returns true if should continue, false if quit
        pub fn step(
            self: *Self,
            model: anytype,
            comptime UpdateFn: fn (*@TypeOf(model.*), Msg, Context) Effect(Msg),
        ) !bool {
            var ctx = self.context();

            var msg_buf: [256]Msg = undefined;
            const messages = self.drainMessages(&msg_buf);

            for (messages) |msg| {
                if (has_resize_field and std.meta.activeTag(msg) == .resize) {
                    self.size = @field(msg, "resize");
                    ctx.size = self.size;
                }
                const effect = UpdateFn(model, msg, ctx);
                if (!self.processEffect(effect)) return false;
            }

            self.nextFrame();
            return true;
        }

        /// Run a single step of the runtime including the view callback.
        /// Returns true if should continue, false if quit.
        pub fn stepWithView(
            self: *Self,
            model: anytype,
            comptime UpdateFn: fn (*@TypeOf(model.*), Msg, Context) Effect(Msg),
            comptime ViewFn: fn (*const @TypeOf(model.*), Context) ViewResult,
        ) !bool {
            var ctx = self.context();

            var msg_buf: [256]Msg = undefined;
            const messages = self.drainMessages(&msg_buf);

            for (messages) |msg| {
                if (has_resize_field and std.meta.activeTag(msg) == .resize) {
                    self.size = @field(msg, "resize");
                    ctx.size = self.size;
                }
                const effect = UpdateFn(model, msg, ctx);
                if (!self.processEffect(effect)) return false;
            }

            const view_result = ViewFn(model, ctx);
            self.last_view = view_result;
            if (view_result.dirty) {
                self.rendered_frames += 1;
            }

            self.nextFrame();
            return true;
        }

        fn processEffect(self: *Self, effect: Effect(Msg)) bool {
            switch (effect) {
                .none => return true,
                .quit => {
                    self.running.store(false, .release);
                    return false;
                },
                .dispatch => |msg| {
                    self.send(msg);
                    return true;
                },
                .batch => |effects| {
                    var should_continue = true;
                    for (effects) |e| {
                        if (!self.processEffect(e)) {
                            should_continue = false;
                        }
                    }
                    return should_continue;
                },
            }
        }

        fn inputThreadFn(self: *Self) void {
            while (self.isRunning()) {
                if (self.input) |*inp| {
                    // Poll with short timeout so we can check running flag
                    const poll_result = inp.poll(50) catch .timeout;

                    switch (poll_result) {
                        .ready => {
                            if (inp.readKey()) |key| {
                                // Convert key to message if Msg has .key field
                                if (has_key_field) {
                                    self.send(@unionInit(Msg, "key", key));
                                }
                            }
                        },
                        .resize => {
                            if (inp.* == .terminal) {
                                const fd = inp.terminal.getFd();
                                const new_size: ?Size = if (thermite.terminal.checkResize(fd)) |sz|
                                    .{ .w = sz.width, .h = sz.height }
                                else if (thermite.terminal.getCurrentSize(fd)) |sz|
                                    .{ .w = sz.width, .h = sz.height }
                                else
                                    null;
                                if (new_size) |sz| {
                                    if (has_resize_field) {
                                        self.send(@unionInit(Msg, "resize", sz));
                                    }
                                }
                            }
                        },
                        .timeout => {},
                    }
                } else {
                    // Headless mode - just sleep
                    self.io.sleep(.fromMilliseconds(10), .awake) catch {};
                }
            }
        }
    };
}

/// Declarative side effects returned from update()
pub fn Effect(comptime Msg: type) type {
    return union(enum) {
        const Self = @This();

        none,
        quit,
        /// Enqueue a follow-up message onto the runtime queue
        dispatch: Msg,
        /// Process multiple effects in order
        batch: []const Self,
    };
}

/// Result returned by a view callback for a single frame
pub const ViewResult = struct {
    /// Whether this frame produced visible changes
    dirty: bool = true,
    /// Optional rendered output snapshot (for headless tests or custom renderers)
    output: ?[]const u8 = null,
};

// ─────────────────────────────────────────────────────────────
// Tests
// ─────────────────────────────────────────────────────────────

test "Runtime: basic initialization" {
    const TestMsg = union(enum) {
        tick,
        key: Key,
    };

    var rt = Runtime(TestMsg).init(std.testing.allocator, std.testing.io, .{ .headless = true });
    defer rt.deinit();

    try std.testing.expectEqual(@as(u64, 0), rt.frame);
    try std.testing.expectEqual(@as(u32, 80), rt.size.w);
}

test "Runtime: message injection and drain" {
    const TestMsg = union(enum) {
        tick,
        key: Key,
    };

    var rt = Runtime(TestMsg).init(std.testing.allocator, std.testing.io, .{ .headless = true });
    defer rt.deinit();

    rt.send(.tick);
    rt.send(.{ .key = .enter });
    rt.sendAll(&[_]TestMsg{ .{ .key = .tab }, .{ .key = .escape } });

    try std.testing.expectEqual(@as(usize, 4), rt.queue.len());

    var buf: [10]TestMsg = undefined;
    const msgs = rt.drainMessages(&buf);

    try std.testing.expectEqual(@as(usize, 4), msgs.len);
    try std.testing.expectEqual(TestMsg.tick, msgs[0]);
    try std.testing.expectEqual(Key.enter, msgs[1].key);
}

test "Runtime: mocked time" {
    const TestMsg = union(enum) { tick };

    var rt = Runtime(TestMsg).init(std.testing.allocator, std.testing.io, .{ .headless = true });
    defer rt.deinit();

    rt.setTime(1000);
    try std.testing.expectEqual(@as(i64, 1000), rt.context().time_ms);

    rt.advanceTime(500);
    try std.testing.expectEqual(@as(i64, 1500), rt.context().time_ms);
}

test "Runtime: step execution" {
    const TestMsg = union(enum) {
        increment,
        quit,
    };

    const Model = struct {
        count: u32 = 0,
    };

    var rt = Runtime(TestMsg).init(std.testing.allocator, std.testing.io, .{ .headless = true });
    defer rt.deinit();

    var model = Model{};

    const updateFn = struct {
        fn update(m: *Model, msg: TestMsg, _: Context) Effect(TestMsg) {
            switch (msg) {
                .increment => m.count += 1,
                .quit => return .quit,
            }
            return .none;
        }
    }.update;

    // Inject messages
    rt.send(.increment);
    rt.send(.increment);
    rt.send(.increment);

    // Step through them
    const should_continue = try rt.step(&model, updateFn);

    try std.testing.expect(should_continue);
    try std.testing.expectEqual(@as(u32, 3), model.count);
    try std.testing.expectEqual(@as(u64, 1), rt.frame);

    // Test quit
    rt.send(.quit);
    const should_quit = try rt.step(&model, updateFn);
    try std.testing.expect(!should_quit);
}

test "Runtime: context snapshot" {
    const TestMsg = union(enum) { tick };

    var rt = Runtime(TestMsg).init(std.testing.allocator, std.testing.io, .{
        .headless = true,
        .initial_size = .{ .w = 120, .h = 40 },
    });
    defer rt.deinit();

    rt.setTime(5000);
    rt.frame = 42;

    const ctx = rt.context();
    try std.testing.expectEqual(@as(i64, 5000), ctx.time_ms);
    try std.testing.expectEqual(@as(u64, 42), ctx.frame);
    try std.testing.expectEqual(@as(u32, 120), ctx.size.w);
    try std.testing.expectEqual(@as(u32, 40), ctx.size.h);
}

test "Runtime: dispatch and batch effects" {
    const TestMsg = union(enum) {
        start,
        add: u32,
        finish,
    };

    const Model = struct {
        total: u32 = 0,
        finished: bool = false,
    };

    const batch_effects = [_]Effect(TestMsg){
        .{ .dispatch = .{ .add = 10 } },
        .{ .dispatch = .{ .add = 5 } },
        .{ .dispatch = .finish },
    };

    const updateFn = struct {
        fn update(m: *Model, msg: TestMsg, _: Context) Effect(TestMsg) {
            return switch (msg) {
                .start => .{ .batch = &batch_effects },
                .add => |v| blk: {
                    m.total += v;
                    break :blk .none;
                },
                .finish => blk: {
                    m.finished = true;
                    break :blk .quit;
                },
            };
        }
    }.update;

    var rt = Runtime(TestMsg).init(std.testing.allocator, std.testing.io, .{ .headless = true });
    defer rt.deinit();

    var model = Model{};
    rt.send(.start);

    // Step 1 processes .start and enqueues .add(10), .add(5), .finish via .batch/.dispatch
    try std.testing.expect(try rt.step(&model, updateFn));
    try std.testing.expectEqual(@as(u32, 0), model.total);
    try std.testing.expect(rt.hasPendingMessages());

    // Step 2 drains dispatched messages and quits on .finish
    try std.testing.expect(!(try rt.step(&model, updateFn)));
    try std.testing.expectEqual(@as(u32, 15), model.total);
    try std.testing.expect(model.finished);
}

test "Runtime: resize updates size and enqueues resize message" {
    const TestMsg = union(enum) {
        resize: Size,
    };

    const Model = struct {
        seen_size: Size = .{ .w = 0, .h = 0 },
        ctx_size: Size = .{ .w = 0, .h = 0 },
    };

    const updateFn = struct {
        fn update(m: *Model, msg: TestMsg, ctx: Context) Effect(TestMsg) {
            switch (msg) {
                .resize => |sz| {
                    m.seen_size = sz;
                    m.ctx_size = ctx.size;
                },
            }
            return .none;
        }
    }.update;

    var rt = Runtime(TestMsg).init(std.testing.allocator, std.testing.io, .{ .headless = true });
    defer rt.deinit();

    var model = Model{};
    rt.resize(.{ .w = 132, .h = 43 });

    try std.testing.expectEqual(@as(u32, 132), rt.size.w);
    try std.testing.expectEqual(@as(u32, 43), rt.size.h);

    try std.testing.expect(try rt.step(&model, updateFn));
    try std.testing.expectEqual(@as(u32, 132), model.seen_size.w);
    try std.testing.expectEqual(@as(u32, 43), model.seen_size.h);
    try std.testing.expectEqual(@as(u32, 132), model.ctx_size.w);
    try std.testing.expectEqual(@as(u32, 43), model.ctx_size.h);
}

test "Runtime: headless run loop with view callback" {
    const TestMsg = union(enum) {
        step_one,
        step_two,
        done,
    };

    const Model = struct {
        steps: u32 = 0,
    };

    const updateFn = struct {
        fn update(m: *Model, msg: TestMsg, _: Context) Effect(TestMsg) {
            return switch (msg) {
                .step_one => blk: {
                    m.steps += 1;
                    break :blk .{ .dispatch = .step_two };
                },
                .step_two => blk: {
                    m.steps += 1;
                    break :blk .{ .dispatch = .done };
                },
                .done => .quit,
            };
        }
    }.update;

    const viewFn = struct {
        fn view(m: *const Model, _: Context) ViewResult {
            return .{
                .dirty = m.steps == 1,
                .output = if (m.steps == 1) "step-1" else "step-2",
            };
        }
    }.view;

    var rt = Runtime(TestMsg).init(std.testing.allocator, std.testing.io, .{ .headless = true });
    defer rt.deinit();

    var model = Model{};
    rt.send(.step_one);

    try rt.run(&model, updateFn, viewFn);

    try std.testing.expect(!rt.isRunning());
    try std.testing.expectEqual(@as(u32, 2), model.steps);
    try std.testing.expectEqual(@as(u64, 2), rt.frame);
    try std.testing.expectEqual(@as(u64, 1), rt.rendered_frames);
    try std.testing.expectEqualStrings("step-2", rt.last_view.?.output.?);
}
