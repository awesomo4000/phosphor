const std = @import("std");
const terminal = @import("thermite").terminal;
const Key = terminal.Key;

/// Mouse button (uses thermite.terminal definition when available)
pub const MouseButton = if (@hasDecl(terminal, "MouseButton")) terminal.MouseButton else enum {
    left,
    middle,
    right,
    wheel_up,
    wheel_down,
    none,
};

/// Mouse event kind (uses thermite.terminal definition when available)
pub const MouseKind = if (@hasDecl(terminal, "MouseKind")) terminal.MouseKind else enum {
    press,
    release,
    drag,
    move,
    scroll,
};

/// Key/mouse modifiers (uses thermite.terminal definition when available)
pub const Modifiers = if (@hasDecl(terminal, "Modifiers")) terminal.Modifiers else packed struct(u8) {
    shift: bool = false,
    alt: bool = false,
    ctrl: bool = false,
    _pad: u5 = 0,
};

/// Mouse event (uses thermite.terminal definition when available)
pub const MouseEvent = if (@hasDecl(terminal, "MouseEvent")) terminal.MouseEvent else struct {
    x: u16,
    y: u16,
    button: MouseButton,
    kind: MouseKind,
    mods: Modifiers = .{},
};

/// Widget-level subscription descriptor (legacy compatibility for widgets like Repl)
pub const Sub = union(enum) {
    keyboard,
    focus,
    tick_ms: u32,
    paste,
    resize,
};

/// Terminal size
pub const Size = struct {
    w: u32,
    h: u32,
};

/// Subscriptions - declare what events the app wants and how to wrap them
/// Each subscription specifies a message constructor that wraps the event data.
pub fn Subs(comptime Msg: type) type {
    return struct {
        /// Keyboard events - wrapper takes Key, returns Msg
        keyboard: ?*const fn (Key) Msg = null,

        /// Resize events - wrapper takes Size, returns Msg
        resize: ?*const fn (Size) Msg = null,

        /// Animation frame events - wrapper takes delta time (f32), returns Msg
        animation_frame: ?*const fn (f32) Msg = null,

        /// Paste events (bracketed paste mode)
        paste: ?*const fn ([]const u8) Msg = null,

        /// Mouse events - wrapper takes MouseEvent, returns Msg
        mouse: ?*const fn (MouseEvent) Msg = null,

        // Future:
        // timer: ?*const fn (TimerId) Msg = null,

        const Self = @This();

        /// No subscriptions
        pub const none: Self = .{};

        /// Convenience for keyboard-only subscription
        pub fn keyboardOnly(wrapper: *const fn (Key) Msg) Self {
            return .{ .keyboard = wrapper };
        }

        /// Convenience for bracketed-paste-only subscription
        pub fn pasteOnly(wrapper: *const fn ([]const u8) Msg) Self {
            return .{ .paste = wrapper };
        }

        /// Return a copy of this subscription set with a bracketed-paste handler attached
        pub fn withPaste(self: Self, wrapper: *const fn ([]const u8) Msg) Self {
            var copy = self;
            copy.paste = wrapper;
            return copy;
        }

        /// Convenience for keyboard + resize
        pub fn interactive(
            key_wrapper: *const fn (Key) Msg,
            resize_wrapper: *const fn (Size) Msg,
        ) Self {
            return .{
                .keyboard = key_wrapper,
                .resize = resize_wrapper,
            };
        }

        /// Convenience for animated apps
        pub fn animated(
            key_wrapper: ?*const fn (Key) Msg,
            resize_wrapper: ?*const fn (Size) Msg,
            tick_wrapper: *const fn (f32) Msg,
        ) Self {
            return .{
                .keyboard = key_wrapper,
                .resize = resize_wrapper,
                .animation_frame = tick_wrapper,
            };
        }
    };
}

// ─────────────────────────────────────────────────────────────
// Tests
// ─────────────────────────────────────────────────────────────

test "subs none" {
    const Msg = enum { foo };
    const s = Subs(Msg).none;
    try std.testing.expect(s.keyboard == null);
    try std.testing.expect(s.resize == null);
}

test "subs keyboard wrapper" {
    const Msg = union(enum) {
        key_pressed: Key,
        other,
    };

    const wrapper = struct {
        fn wrap(key: Key) Msg {
            return .{ .key_pressed = key };
        }
    }.wrap;

    const s = Subs(Msg).keyboardOnly(wrapper);
    try std.testing.expect(s.keyboard != null);

    // Test the wrapper works
    const msg = s.keyboard.?(.enter);
    try std.testing.expectEqual(Msg{ .key_pressed = .enter }, msg);
}

test "subs mouse wrapper" {
    const Msg = union(enum) {
        mouse: MouseEvent,
        other,
    };

    const wrapper = struct {
        fn wrap(ev: MouseEvent) Msg {
            return .{ .mouse = ev };
        }
    }.wrap;

    const s = Subs(Msg){ .mouse = wrapper };
    try std.testing.expect(s.mouse != null);

    const ev = MouseEvent{ .x = 10, .y = 5, .button = .left, .kind = .press };
    const msg = s.mouse.?(ev);
    try std.testing.expectEqual(Msg{ .mouse = ev }, msg);
}

test "subs paste wrapper and constructors" {
    const Msg = union(enum) {
        key: Key,
        pasted: []const u8,
    };

    const wrapKey = struct {
        fn f(k: Key) Msg {
            return .{ .key = k };
        }
    }.f;
    const wrapPaste = struct {
        fn f(text: []const u8) Msg {
            return .{ .pasted = text };
        }
    }.f;

    const s1 = Subs(Msg).pasteOnly(wrapPaste);
    try std.testing.expect(s1.keyboard == null);
    try std.testing.expect(s1.paste != null);
    try std.testing.expectEqualStrings("hello\nworld", s1.paste.?("hello\nworld").pasted);

    const s2 = Subs(Msg).keyboardOnly(wrapKey).withPaste(wrapPaste);
    try std.testing.expect(s2.keyboard != null);
    try std.testing.expect(s2.paste != null);
    try std.testing.expectEqual(Msg{ .key = .enter }, s2.keyboard.?(.enter));
    try std.testing.expectEqualStrings("clip", s2.paste.?("clip").pasted);
}
