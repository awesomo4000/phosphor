const std = @import("std");
const Allocator = std.mem.Allocator;
const Queue = @import("queue.zig").Queue;

/// Unique identifier for a spawned background task.
pub const TaskId = u64;

/// Lifecycle state of a background task.
pub const TaskState = enum(u8) {
    pending,
    running,
    cancelling,
    completed,
    cancelled,
    failed,

    /// Returns true if the task has not yet reached a terminal state.
    pub fn isActive(self: TaskState) bool {
        return switch (self) {
            .pending, .running, .cancelling => true,
            .completed, .cancelled, .failed => false,
        };
    }

    /// Returns true if the task has finished executing.
    pub fn isTerminal(self: TaskState) bool {
        return !self.isActive();
    }
};

/// Thread-safe cooperative cancellation token backed by an atomic boolean.
pub const CancelToken = struct {
    cancelled: std.atomic.Value(bool),

    pub fn init() CancelToken {
        return .{
            .cancelled = std.atomic.Value(bool).init(false),
        };
    }

    pub fn isCancelled(self: *const CancelToken) bool {
        return self.cancelled.load(.acquire);
    }

    pub fn requestCancel(self: *CancelToken) void {
        self.cancelled.store(true, .release);
    }
};

/// Context passed to a background task worker function.
///
/// Workers communicate back to the main Elm update loop exclusively by calling
/// `emit(msg)`, and cooperate with cancellation via `isCancelled()` or
/// `sleepCheckCancel()`.
pub fn TaskContext(comptime Msg: type) type {
    return struct {
        const Self = @This();

        id: TaskId,
        cancel: *const CancelToken,
        io: std.Io,
        queue: *Queue(Msg),

        /// Push a message onto the runner's queue, immediately waking any
        /// consumer blocked in `waitForMessages`.
        pub fn emit(self: *const Self, msg: Msg) void {
            self.queue.push(msg);
        }

        /// Returns true if cancellation has been requested for this task.
        pub fn isCancelled(self: *const Self) bool {
            return self.cancel.isCancelled();
        }

        /// Sleep for up to `ms` milliseconds in <=10ms slices, checking for
        /// cancellation between slices.
        ///
        /// Returns `true` if cancelled before the full duration elapsed, or
        /// `false` if the full duration completed without cancellation.
        pub fn sleepCheckCancel(self: *const Self, ms: u64) bool {
            if (self.isCancelled()) return true;
            if (ms == 0) return false;

            const slice_limit_ms: u64 = 10;
            const start_ms = std.Io.Timestamp.now(self.io, .awake).toMilliseconds();
            const clamped_ms: i64 = @intCast(@min(ms, @as(u64, std.math.maxInt(i64))));
            const target_ms = start_ms +| clamped_ms;

            while (true) {
                if (self.isCancelled()) return true;

                const now_ms = std.Io.Timestamp.now(self.io, .awake).toMilliseconds();
                if (now_ms >= target_ms) return self.isCancelled();

                const remaining: u64 = @intCast(target_ms - now_ms);
                const step_ms: i64 = @intCast(@min(remaining, slice_limit_ms));
                self.io.sleep(.fromMilliseconds(step_ms), .awake) catch {};
            }
        }
    };
}

/// Elm-style background task runner backed by OS threads and a thread-safe
/// `Queue(Msg)`.
///
/// Each task entry is heap-allocated individually so its `CancelToken` and
/// atomic `TaskState` maintain stable addresses for the entire lifetime of the
/// worker thread regardless of internal list growth.
pub fn TaskRunner(comptime Msg: type) type {
    return struct {
        const Self = @This();

        const TaskEntry = struct {
            id: TaskId,
            name: []u8,
            cancel: CancelToken,
            state: std.atomic.Value(TaskState),
            thread: ?std.Thread,
        };

        allocator: Allocator,
        io: std.Io,
        queue: Queue(Msg),
        mutex: std.Io.Mutex = .init,
        entries: std.ArrayListUnmanaged(*TaskEntry) = .empty,
        next_id: TaskId = 1,

        pub fn init(allocator: Allocator, io: std.Io) Self {
            return .{
                .allocator = allocator,
                .io = io,
                .queue = Queue(Msg).init(allocator, io),
            };
        }

        /// Request cancellation on all active tasks, join all spawned worker
        /// threads, and free all allocated state.
        pub fn deinit(self: *Self) void {
            self.cancelAll();

            // Join all remaining threads and release every entry.
            self.mutex.lockUncancelable(self.io);
            for (self.entries.items) |entry| {
                if (entry.thread) |thread| {
                    entry.thread = null;
                    thread.join();
                }
                self.allocator.free(entry.name);
                self.allocator.destroy(entry);
            }
            self.entries.deinit(self.allocator);
            self.mutex.unlock(self.io);

            self.queue.deinit();
        }

        /// Spawn a new background task running `work_fn(task_ctx, ctx_data)`.
        ///
        /// `work_fn` may return `void` or an error union `!void`:
        /// - Returning an error transitions the task to `.failed`.
        /// - Returning normally when cancelled transitions to `.cancelled`.
        /// - Returning normally otherwise transitions to `.completed`.
        ///
        /// `name` is copied internally; callers do not need to keep it alive.
        pub fn spawn(
            self: *Self,
            name: []const u8,
            ctx_data: anytype,
            comptime work_fn: anytype,
        ) !TaskId {
            const DataType = @TypeOf(ctx_data);

            const Wrapper = struct {
                fn run(
                    entry: *TaskEntry,
                    queue: *Queue(Msg),
                    io: std.Io,
                    data: DataType,
                ) void {
                    // Transition pending -> running. If cancelled before starting,
                    // transition straight to cancelled without invoking work_fn.
                    if (entry.state.cmpxchgStrong(.pending, .running, .acq_rel, .acquire) != null) {
                        entry.state.store(.cancelled, .release);
                        return;
                    }

                    const task_ctx = TaskContext(Msg){
                        .id = entry.id,
                        .cancel = &entry.cancel,
                        .io = io,
                        .queue = queue,
                    };

                    const res = work_fn(&task_ctx, data);
                    const ResType = @TypeOf(res);
                    var failed = false;
                    if (@typeInfo(ResType) == .error_union) {
                        res catch {
                            failed = true;
                        };
                    } else if (ResType == void) {
                        // Completed without error.
                    } else {
                        @compileError("work_fn must return void or !void");
                    }

                    if (failed) {
                        entry.state.store(.failed, .release);
                    } else if (entry.cancel.isCancelled()) {
                        entry.state.store(.cancelled, .release);
                    } else {
                        // Linearize with a concurrent cancel() call: if state is still
                        // .running, mark .completed; if cancel() moved it to .cancelling,
                        // honor cancellation and mark .cancelled.
                        if (entry.state.cmpxchgStrong(.running, .completed, .acq_rel, .acquire) != null) {
                            entry.state.store(.cancelled, .release);
                        }
                    }
                }
            };

            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);

            // Reserve list capacity before spawning so appending cannot fail
            // after the worker thread is already running.
            try self.entries.ensureUnusedCapacity(self.allocator, 1);

            const name_copy = try self.allocator.dupe(u8, name);
            errdefer self.allocator.free(name_copy);

            const entry = try self.allocator.create(TaskEntry);
            errdefer self.allocator.destroy(entry);

            const id = self.next_id;
            entry.* = .{
                .id = id,
                .name = name_copy,
                .cancel = CancelToken.init(),
                .state = std.atomic.Value(TaskState).init(.pending),
                .thread = null,
            };

            entry.thread = try std.Thread.spawn(
                .{},
                Wrapper.run,
                .{ entry, &self.queue, self.io, ctx_data },
            );

            self.next_id += 1;
            self.entries.appendAssumeCapacity(entry);
            return id;
        }

        /// Request cancellation of task `id`.
        ///
        /// Transitions `.pending` or `.running` -> `.cancelling`, sets its
        /// `CancelToken`, and returns `true`. Returns `false` if `id` is
        /// unknown or already cancelling/terminal.
        pub fn cancel(self: *Self, id: TaskId) bool {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);

            for (self.entries.items) |entry| {
                if (entry.id == id) {
                    return cancelEntry(entry);
                }
            }
            return false;
        }

        /// Request cancellation on all active tasks.
        pub fn cancelAll(self: *Self) void {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);

            for (self.entries.items) |entry| {
                _ = cancelEntry(entry);
            }
        }

        /// Drain queued messages emitted by tasks into `out`.
        pub fn drainMessages(self: *Self, out: []Msg) []Msg {
            return self.queue.drain(out);
        }

        /// Count of tasks currently in `.pending`, `.running`, or `.cancelling`.
        pub fn activeCount(self: *Self) usize {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);

            var count: usize = 0;
            for (self.entries.items) |entry| {
                if (entry.state.load(.acquire).isActive()) {
                    count += 1;
                }
            }
            return count;
        }

        /// Return the current lifecycle state of task `id`, or `null` if unknown.
        pub fn statusOf(self: *Self, id: TaskId) ?TaskState {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);

            for (self.entries.items) |entry| {
                if (entry.id == id) {
                    return entry.state.load(.acquire);
                }
            }
            return null;
        }

        /// Return the stored name of task `id`, or `null` if unknown.
        pub fn nameOf(self: *Self, id: TaskId) ?[]const u8 {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);

            for (self.entries.items) |entry| {
                if (entry.id == id) {
                    return entry.name;
                }
            }
            return null;
        }

        /// Join any finished worker threads so OS thread handles do not
        /// accumulate during long sessions, while preserving each task's final
        /// `TaskState` for `statusOf`.
        ///
        /// Returns the number of worker threads joined.
        pub fn reapFinished(self: *Self) usize {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);

            var reaped: usize = 0;
            for (self.entries.items) |entry| {
                if (entry.thread != null and entry.state.load(.acquire).isTerminal()) {
                    const thread = entry.thread.?;
                    entry.thread = null;
                    thread.join();
                    reaped += 1;
                }
            }
            return reaped;
        }

        /// Block until at least one task message is queued or `timeout_ms` elapses.
        pub fn waitForMessages(self: *Self, timeout_ms: u32) bool {
            return self.queue.waitForData(timeout_ms);
        }

        fn cancelEntry(entry: *TaskEntry) bool {
            var cur = entry.state.load(.acquire);
            while (true) {
                switch (cur) {
                    .pending, .running => {
                        if (entry.state.cmpxchgWeak(cur, .cancelling, .acq_rel, .acquire)) |actual| {
                            cur = actual;
                            continue;
                        }
                        entry.cancel.requestCancel();
                        return true;
                    },
                    .cancelling, .completed, .cancelled, .failed => return false,
                }
            }
        }
    };
}

// ─────────────────────────────────────────────────────────────
// Tests
// ─────────────────────────────────────────────────────────────

const TestMsg = union(enum) {
    started: TaskId,
    progress: struct { id: TaskId, step: u32 },
    done: TaskId,
};

fn waitUntilTerminal(runner: *TaskRunner(TestMsg), id: TaskId, io: std.Io, max_ms: u64) ?TaskState {
    const start_ms = std.Io.Timestamp.now(io, .awake).toMilliseconds();
    while (true) {
        if (runner.statusOf(id)) |st| {
            if (st.isTerminal()) return st;
        } else {
            return null;
        }
        const elapsed = std.Io.Timestamp.now(io, .awake).toMilliseconds() - start_ms;
        if (elapsed >= @as(i64, @intCast(max_ms))) return runner.statusOf(id);
        io.sleep(.fromMilliseconds(1), .awake) catch {};
    }
}

test "CancelToken: init and requestCancel" {
    var token = CancelToken.init();
    try std.testing.expect(!token.isCancelled());
    token.requestCancel();
    try std.testing.expect(token.isCancelled());
}

test "TaskRunner: concurrent multi-task progress emission and drainMessages" {
    var runner = TaskRunner(TestMsg).init(std.testing.allocator, std.testing.io);
    defer runner.deinit();

    const num_tasks = 4;
    const steps_per_task = 5;

    const WorkData = struct {
        steps: u32,
    };

    const worker = struct {
        fn run(ctx: *const TaskContext(TestMsg), data: WorkData) void {
            for (0..data.steps) |s| {
                ctx.emit(.{ .progress = .{ .id = ctx.id, .step = @intCast(s) } });
                _ = ctx.sleepCheckCancel(1);
            }
            ctx.emit(.{ .done = ctx.id });
        }
    }.run;

    var ids: [num_tasks]TaskId = undefined;
    for (0..num_tasks) |i| {
        ids[i] = try runner.spawn("progress-worker", WorkData{ .steps = steps_per_task }, worker);
    }

    var progress_counts: [num_tasks]u32 = @splat(0);
    var done_counts: [num_tasks]u32 = @splat(0);
    var total_done: usize = 0;

    var buf: [64]TestMsg = undefined;
    var attempts: usize = 0;
    while (total_done < num_tasks and attempts < 200) : (attempts += 1) {
        _ = runner.waitForMessages(50);
        const msgs = runner.drainMessages(&buf);
        for (msgs) |msg| {
            switch (msg) {
                .progress => |p| {
                    for (ids, 0..) |id, idx| {
                        if (id == p.id) progress_counts[idx] += 1;
                    }
                },
                .done => |done_id| {
                    for (ids, 0..) |id, idx| {
                        if (id == done_id) {
                            done_counts[idx] += 1;
                            total_done += 1;
                        }
                    }
                },
                .started => {},
            }
        }
    }

    try std.testing.expectEqual(@as(usize, num_tasks), total_done);
    for (0..num_tasks) |i| {
        try std.testing.expectEqual(@as(u32, steps_per_task), progress_counts[i]);
        try std.testing.expectEqual(@as(u32, 1), done_counts[i]);
        try std.testing.expectEqual(TaskState.completed, waitUntilTerminal(&runner, ids[i], std.testing.io, 500).?);
    }
    try std.testing.expectEqual(@as(usize, 0), runner.activeCount());
}

test "TaskRunner: mid-flight cancellation transitions cancelling -> cancelled in <50ms" {
    var runner = TaskRunner(TestMsg).init(std.testing.allocator, std.testing.io);
    defer runner.deinit();

    const worker = struct {
        fn run(ctx: *const TaskContext(TestMsg), _: void) void {
            ctx.emit(.{ .started = ctx.id });
            // Sleep for a long time unless cancelled early.
            _ = ctx.sleepCheckCancel(5_000);
        }
    }.run;

    const id = try runner.spawn("cancellable", {}, worker);

    // Wait until the worker emits `.started` so we know it is actively running.
    var started = false;
    var buf: [8]TestMsg = undefined;
    var tries: usize = 0;
    while (!started and tries < 100) : (tries += 1) {
        if (runner.waitForMessages(50)) {
            for (runner.drainMessages(&buf)) |msg| {
                if (msg == .started and msg.started == id) {
                    started = true;
                }
            }
        }
    }
    try std.testing.expect(started);
    try std.testing.expectEqual(TaskState.running, runner.statusOf(id).?);
    try std.testing.expectEqual(@as(usize, 1), runner.activeCount());

    const cancel_start = std.Io.Timestamp.now(std.testing.io, .awake).toMilliseconds();
    try std.testing.expect(runner.cancel(id));

    // Immediately after cancel(), state must be cancelling or already cancelled.
    const immediate_state = runner.statusOf(id).?;
    try std.testing.expect(immediate_state == .cancelling or immediate_state == .cancelled);

    // Second cancel call returns false.
    try std.testing.expect(!runner.cancel(id));

    const final_state = waitUntilTerminal(&runner, id, std.testing.io, 500).?;
    const elapsed_ms = std.Io.Timestamp.now(std.testing.io, .awake).toMilliseconds() - cancel_start;

    try std.testing.expectEqual(TaskState.cancelled, final_state);
    try std.testing.expect(elapsed_ms < 50);
    try std.testing.expectEqual(@as(usize, 0), runner.activeCount());
}

test "TaskRunner: error-returning worker transitions to failed" {
    var runner = TaskRunner(TestMsg).init(std.testing.allocator, std.testing.io);
    defer runner.deinit();

    const worker = struct {
        fn run(ctx: *const TaskContext(TestMsg), should_fail: bool) !void {
            ctx.emit(.{ .started = ctx.id });
            if (should_fail) return error.TaskBoom;
        }
    }.run;

    const fail_id = try runner.spawn("failing-task", true, worker);
    const ok_id = try runner.spawn("ok-task", false, worker);

    try std.testing.expectEqual(TaskState.failed, waitUntilTerminal(&runner, fail_id, std.testing.io, 500).?);
    try std.testing.expectEqual(TaskState.completed, waitUntilTerminal(&runner, ok_id, std.testing.io, 500).?);
    try std.testing.expectEqual(@as(usize, 0), runner.activeCount());
    try std.testing.expectEqual(@as(?TaskState, null), runner.statusOf(999_999));
}

test "TaskRunner: reapFinished joins finished threads while preserving statusOf" {
    var runner = TaskRunner(TestMsg).init(std.testing.allocator, std.testing.io);
    defer runner.deinit();

    const worker = struct {
        fn run(ctx: *const TaskContext(TestMsg), _: void) void {
            ctx.emit(.{ .done = ctx.id });
        }
    }.run;

    const id1 = try runner.spawn("short-1", {}, worker);
    const id2 = try runner.spawn("short-2", {}, worker);

    try std.testing.expectEqual(TaskState.completed, waitUntilTerminal(&runner, id1, std.testing.io, 500).?);
    try std.testing.expectEqual(TaskState.completed, waitUntilTerminal(&runner, id2, std.testing.io, 500).?);

    // First reap joins both finished threads.
    try std.testing.expectEqual(@as(usize, 2), runner.reapFinished());
    // Second reap finds no unjoined finished threads.
    try std.testing.expectEqual(@as(usize, 0), runner.reapFinished());

    // Final status remains queryable after reaping.
    try std.testing.expectEqual(TaskState.completed, runner.statusOf(id1).?);
    try std.testing.expectEqual(TaskState.completed, runner.statusOf(id2).?);
}

test "TaskRunner: deinit while tasks are actively running cancels, joins, and leaks nothing" {
    var runner = TaskRunner(TestMsg).init(std.testing.allocator, std.testing.io);

    const worker = struct {
        fn run(ctx: *const TaskContext(TestMsg), _: void) void {
            ctx.emit(.{ .started = ctx.id });
            while (!ctx.sleepCheckCancel(5_000)) {}
        }
    }.run;

    const num_tasks = 4;
    for (0..num_tasks) |_| {
        _ = try runner.spawn("long-runner", {}, worker);
    }

    // Wait until all tasks have started.
    var started_count: usize = 0;
    var buf: [16]TestMsg = undefined;
    var tries: usize = 0;
    while (started_count < num_tasks and tries < 100) : (tries += 1) {
        if (runner.waitForMessages(50)) {
            for (runner.drainMessages(&buf)) |msg| {
                if (msg == .started) started_count += 1;
            }
        }
    }
    try std.testing.expectEqual(@as(usize, num_tasks), started_count);
    try std.testing.expectEqual(@as(usize, num_tasks), runner.activeCount());

    // deinit must cancel all active tasks, join every thread cleanly, and free
    // all memory with zero leaks under std.testing.allocator.
    const start_ms = std.Io.Timestamp.now(std.testing.io, .awake).toMilliseconds();
    runner.deinit();
    const elapsed_ms = std.Io.Timestamp.now(std.testing.io, .awake).toMilliseconds() - start_ms;
    try std.testing.expect(elapsed_ms < 200);
}

test "TaskRunner: copies task name so caller buffer does not need to stay alive" {
    var runner = TaskRunner(TestMsg).init(std.testing.allocator, std.testing.io);
    defer runner.deinit();

    const worker = struct {
        fn run(_: *const TaskContext(TestMsg), _: void) void {}
    }.run;

    var name_buf = "ephemeral-name".*;
    const id = try runner.spawn(&name_buf, {}, worker);
    @memset(&name_buf, 'X');

    try std.testing.expectEqualStrings("ephemeral-name", runner.nameOf(id).?);
    try std.testing.expectEqual(TaskState.completed, waitUntilTerminal(&runner, id, std.testing.io, 500).?);
}

test "TaskRunner: pointer stability across entries growth and sleepCheckCancel normal completion" {
    var runner = TaskRunner(TestMsg).init(std.testing.allocator, std.testing.io);
    defer runner.deinit();

    const worker = struct {
        fn run(ctx: *const TaskContext(TestMsg), delay_ms: u64) void {
            const cancelled = ctx.sleepCheckCancel(delay_ms);
            if (!cancelled) {
                ctx.emit(.{ .done = ctx.id });
            }
        }
    }.run;

    const total = 24;
    var ids: [total]TaskId = undefined;
    for (0..total) |i| {
        ids[i] = try runner.spawn("growth-worker", @as(u64, 5), worker);
    }

    for (ids) |id| {
        try std.testing.expectEqual(TaskState.completed, waitUntilTerminal(&runner, id, std.testing.io, 1_000).?);
    }

    var buf: [total]TestMsg = undefined;
    const drained = runner.drainMessages(&buf);
    try std.testing.expectEqual(@as(usize, total), drained.len);
    try std.testing.expectEqual(@as(usize, total), runner.reapFinished());
}
