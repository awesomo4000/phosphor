const std = @import("std");

/// Effect - declarative side effects returned from update
/// Effects tell the runtime what to do, rather than doing it directly.
/// This enables pure update functions and predictable state management.
pub fn Effect(comptime Msg: type) type {
    return union(enum) {
        /// No effect
        none,

        /// Exit the application
        quit,

        /// Queue a message for the next update cycle
        /// This goes through the message queue, maintaining proper ordering
        dispatch: Msg,

        /// Combine multiple effects
        batch: []const Effect(Msg),

        /// Effects that MUST run after paint completes
        after: AfterPaint,

        const Self = @This();

        /// Effects executed after rendering is complete
        pub const AfterPaint = union(enum) {
            /// Position the terminal cursor (for text input, etc.)
            /// Coordinates are local to widget; runtime resolves to screen position
            set_cursor: struct {
                widget: *anyopaque, // Widget pointer for position lookup
                x: u16, // Local x coordinate
                y: u16, // Local y coordinate
            },

            /// Show the terminal cursor
            show_cursor,

            /// Hide the terminal cursor
            hide_cursor,

            // Future:
            // ring_bell,
            // set_title: []const u8,
            // copy_to_clipboard: []const u8,
        };

        /// Transform the message type using a mapping function.
        /// Used for child-to-parent message wrapping.
        /// For `.batch` effects, allocates the mapped slice from `allocator`
        /// (prefer passing a frame arena, or free with `deinitMapped`).
        pub fn mapMsg(
            self: Self,
            allocator: std.mem.Allocator,
            comptime NewMsg: type,
            comptime f: *const fn (Msg) NewMsg,
        ) std.mem.Allocator.Error!Effect(NewMsg) {
            return switch (self) {
                .none => .none,
                .quit => .quit,
                .dispatch => |msg| .{ .dispatch = f(msg) },
                .batch => |effects| blk: {
                    const mapped = try allocator.alloc(Effect(NewMsg), effects.len);
                    var mapped_count: usize = 0;
                    errdefer {
                        for (mapped[0..mapped_count]) |child| {
                            child.deinitMapped(allocator);
                        }
                        allocator.free(mapped);
                    }
                    for (effects, 0..) |e, i| {
                        mapped[i] = try e.mapMsg(allocator, NewMsg, f);
                        mapped_count = i + 1;
                    }
                    break :blk .{ .batch = mapped };
                },
                .after => |ap| .{ .after = ap },
            };
        }

        /// Recursively free batch slices allocated by `mapMsg` when not using an arena.
        pub fn deinitMapped(self: Self, allocator: std.mem.Allocator) void {
            switch (self) {
                .batch => |effects| {
                    for (effects) |child| {
                        child.deinitMapped(allocator);
                    }
                    allocator.free(effects);
                },
                else => {},
            }
        }

        /// Convenience for creating cursor effect
        pub fn setCursor(widget: anytype, x: u16, y: u16) Self {
            return .{ .after = .{ .set_cursor = .{
                .widget = @ptrCast(widget),
                .x = x,
                .y = y,
            } } };
        }

        /// Convenience for batching effects
        pub fn batchEffects(effects: []const Self) Self {
            return .{ .batch = effects };
        }
    };
}

// ─────────────────────────────────────────────────────────────
// Tests
// ─────────────────────────────────────────────────────────────

test "effect none" {
    const Msg = enum { foo, bar };
    const e: Effect(Msg) = .none;
    try std.testing.expectEqual(Effect(Msg).none, e);
}

test "effect dispatch" {
    const Msg = union(enum) {
        clicked: u32,
        typed: u8,
    };
    const e: Effect(Msg) = .{ .dispatch = .{ .clicked = 42 } };
    switch (e) {
        .dispatch => |msg| {
            try std.testing.expectEqual(@as(u32, 42), msg.clicked);
        },
        else => try std.testing.expect(false),
    }
}

test "effect after set_cursor" {
    const Msg = enum { foo };
    var dummy: u32 = 0;
    const e = Effect(Msg).setCursor(&dummy, 10, 20);
    switch (e) {
        .after => |ap| switch (ap) {
            .set_cursor => |c| {
                try std.testing.expectEqual(@as(u16, 10), c.x);
                try std.testing.expectEqual(@as(u16, 20), c.y);
            },
            else => try std.testing.expect(false),
        },
        else => try std.testing.expect(false),
    }
}

test "effect mapMsg nested batch has zero leaks with explicit allocator and arena" {
    const ChildMsg = enum { a, b };
    const ParentMsg = union(enum) { child: ChildMsg };
    const wrapChild = struct {
        fn f(m: ChildMsg) ParentMsg {
            return .{ .child = m };
        }
    }.f;

    const inner = [_]Effect(ChildMsg){
        .{ .dispatch = .a },
        .quit,
    };
    const outer = [_]Effect(ChildMsg){
        .{ .batch = &inner },
        .{ .dispatch = .b },
    };
    const root: Effect(ChildMsg) = .{ .batch = &outer };

    // 1. Direct std.testing.allocator + deinitMapped (zero leaks)
    const mapped = try root.mapMsg(std.testing.allocator, ParentMsg, wrapChild);
    defer mapped.deinitMapped(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 2), mapped.batch.len);
    try std.testing.expectEqual(ParentMsg{ .child = .a }, mapped.batch[0].batch[0].dispatch);
    try std.testing.expectEqual(ParentMsg{ .child = .b }, mapped.batch[1].dispatch);

    // 2. ArenaAllocator pattern (single arena.deinit frees everything)
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const arena_mapped = try root.mapMsg(arena.allocator(), ParentMsg, wrapChild);
    try std.testing.expectEqual(ParentMsg{ .child = .a }, arena_mapped.batch[0].batch[0].dispatch);
}
