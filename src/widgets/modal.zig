const std = @import("std");
const Allocator = std.mem.Allocator;
const layout = @import("../layout.zig");
const render_commands = @import("../render_commands.zig");
const effect_mod = @import("../effect.zig");
const box_mod = @import("box.zig");
const Key = @import("thermite").terminal.Key;

const LayoutNode = layout.LayoutNode;
const LocalWidgetVTable = layout.LocalWidgetVTable;
const LayoutSize = layout.Size;
const Padding = layout.Padding;
const Rect = layout.Rect;
const Sizing = layout.Sizing;
const DrawCommand = render_commands.DrawCommand;
const Style = render_commands.Style;
const StyleColor = render_commands.StyleColor;
const Effect = effect_mod.Effect;
const Box = box_mod.Box;
pub const BorderStyle = box_mod.BorderStyle;

/// Centered dialog container wrapping a child `LayoutNode` with a sleek rounded
/// border, optional title, backdrop clearing, and child position bubbling.
pub const Modal = struct {
    child: *const LayoutNode,
    max_width: u16 = 60,
    max_height: u16 = 20,
    title: ?[]const u8 = null,
    border: BorderStyle = .rounded,
    padding: Padding = Padding.all(1),
    border_style: Style = .{},
    title_style: ?Style = .{ .bold = true },
    clear_backdrop: bool = true,
    /// Backdrop opacity in `[0.0, 1.0]`: `1.0` clears opaquely (default),
    /// values in `(0.0, 1.0)` render a live TrueColor frosted-glass backdrop
    /// tinted toward `backdrop_color` so animated scenes remain visible behind
    /// the modal while text stays sharp and legible.
    backdrop_opacity: f32 = 1.0,
    /// 24-bit RGB tint color used when `backdrop_opacity < 1.0`.
    backdrop_color: u32 = 0x080D14,

    pub const Options = struct {
        max_width: u16 = 60,
        max_height: u16 = 20,
        title: ?[]const u8 = null,
        border: BorderStyle = .rounded,
        padding: Padding = Padding.all(1),
        border_style: Style = .{},
        title_style: ?Style = .{ .bold = true },
        clear_backdrop: bool = true,
        backdrop_opacity: f32 = 1.0,
        backdrop_color: u32 = 0x080D14,
    };

    pub const Action = enum {
        none,
        dismiss,
    };

    pub fn init(child: *const LayoutNode, opts: Options) Modal {
        return .{
            .child = child,
            .max_width = opts.max_width,
            .max_height = opts.max_height,
            .title = opts.title,
            .border = opts.border,
            .padding = opts.padding,
            .border_style = opts.border_style,
            .title_style = opts.title_style,
            .clear_backdrop = opts.clear_backdrop,
            .backdrop_opacity = opts.backdrop_opacity,
            .backdrop_color = opts.backdrop_color,
        };
    }

    /// Compute the centered modal rectangle within `size`.
    pub fn modalRect(self: *const Modal, size: LayoutSize) Rect {
        if (size.w == 0 or size.h == 0) {
            return .{ .x = 0, .y = 0, .w = 0, .h = 0 };
        }
        const w = @min(self.max_width, size.w);
        const h = @min(self.max_height, size.h);
        return .{
            .x = (size.w - w) / 2,
            .y = (size.h - h) / 2,
            .w = w,
            .h = h,
        };
    }

    /// Pure key handler: returns `.dismiss` on `Esc`.
    pub fn handleKey(_: *const Modal, key: Key) Action {
        return switch (key) {
            .escape => .dismiss,
            else => .none,
        };
    }

    /// TEA helper returning `Effect(Msg)` on dismiss.
    pub fn handleKeyEffect(
        self: *const Modal,
        comptime Msg: type,
        key: Key,
        on_dismiss: ?Msg,
    ) Effect(Msg) {
        return switch (self.handleKey(key)) {
            .dismiss => if (on_dismiss) |msg| .{ .dispatch = msg } else .none,
            .none => .none,
        };
    }

    pub fn localWidget(self: *const Modal) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
            .renderWithPositionsFn = renderWithPositions,
        };
    }

    pub fn node(self: *const Modal) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn nodeSized(self: *const Modal, sizing: Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    fn getPreferredWidth(ptr: *anyopaque) u16 {
        const self: *const Modal = @ptrCast(@alignCast(ptr));
        return self.max_width;
    }

    fn getPreferredHeight(ptr: *anyopaque, _: u16) u16 {
        const self: *const Modal = @ptrCast(@alignCast(ptr));
        return self.max_height;
    }

    const translateCommands = layout.translateCommands;

    fn emitClearRect(
        commands: *std.ArrayListUnmanaged(DrawCommand),
        rect: Rect,
        allocator: Allocator,
    ) !void {
        if (rect.w == 0 or rect.h == 0) return;
        try commands.append(allocator, .reset_attributes);
        const spaces = try allocator.alloc(u8, rect.w);
        @memset(spaces, ' ');
        var row: u16 = 0;
        while (row < rect.h) : (row += 1) {
            try commands.append(allocator, .{ .move_cursor = .{ .x = rect.x, .y = rect.y + row } });
            try commands.append(allocator, .{ .draw_text = .{ .text = spaces } });
        }
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const res = try renderWithPositions(ptr, size, allocator);
        allocator.free(res.widget_positions);
        return res.commands;
    }

    fn renderWithPositions(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) !layout.RenderResult {
        const self: *const Modal = @ptrCast(@alignCast(ptr));
        var commands: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer commands.deinit(allocator);
        var positions: std.ArrayListUnmanaged(layout.WidgetPosition) = .empty;
        errdefer positions.deinit(allocator);

        const rect = self.modalRect(size);
        if (rect.w == 0 or rect.h == 0) {
            return .{
                .commands = try commands.toOwnedSlice(allocator),
                .widget_positions = try positions.toOwnedSlice(allocator),
            };
        }

        const translucent = self.backdrop_opacity < 0.999;
        if (translucent) {
            try commands.append(allocator, .{ .tint_rect = .{
                .x = rect.x,
                .y = rect.y,
                .width = rect.w,
                .height = rect.h,
                .color = self.backdrop_color,
                .alpha = std.math.clamp(self.backdrop_opacity, 0.0, 1.0),
                .clear_glyphs = true,
            } });
            try commands.append(allocator, .{ .set_preserve_bg = true });
        } else if (self.clear_backdrop) {
            try emitClearRect(&commands, rect, allocator);
        }

        const box = Box.init(self.child, .{
            .border = self.border,
            .title = self.title,
            .padding = self.padding,
            .style = self.border_style,
            .title_style = self.title_style,
        });
        const box_vtable = box.localWidget();
        const sub = try box_vtable.renderWithPositionsFn.?(box_vtable.ptr, rect.size(), allocator);
        defer allocator.free(sub.commands);
        defer allocator.free(sub.widget_positions);

        translateCommands(sub.commands, rect.x, rect.y);
        try commands.appendSlice(allocator, sub.commands);
        if (translucent) {
            try commands.append(allocator, .{ .set_preserve_bg = false });
        }

        for (sub.widget_positions) |wp| {
            try positions.append(allocator, .{
                .widget_ptr = wp.widget_ptr,
                .bounds = .{
                    .x = wp.bounds.x + rect.x,
                    .y = wp.bounds.y + rect.y,
                    .w = wp.bounds.w,
                    .h = wp.bounds.h,
                },
            });
        }

        return .{
            .commands = try commands.toOwnedSlice(allocator),
            .widget_positions = try positions.toOwnedSlice(allocator),
        };
    }
};

// ─────────────────────────────────────────────────────────────
// Tests
// ─────────────────────────────────────────────────────────────

test "Modal computes centered rect and clamps to container size" {
    const child = LayoutNode.text("Hello");
    const modal = Modal.init(&child, .{ .max_width = 40, .max_height = 12 });

    // Larger screen -> centered
    const r1 = modal.modalRect(.{ .w = 80, .h = 24 });
    try std.testing.expectEqual(Rect{ .x = 20, .y = 6, .w = 40, .h = 12 }, r1);

    // Smaller screen -> clamped to screen
    const r2 = modal.modalRect(.{ .w = 30, .h = 8 });
    try std.testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 30, .h = 8 }, r2);

    // Degenerate 0x0
    const r0 = modal.modalRect(.{ .w = 0, .h = 0 });
    try std.testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, r0);
}

test "Modal handleKey dismisses on Escape and ignores other keys" {
    const child = LayoutNode.text("Confirm");
    const modal = Modal.init(&child, .{});

    try std.testing.expectEqual(Modal.Action.dismiss, modal.handleKey(.escape));
    try std.testing.expectEqual(Modal.Action.none, modal.handleKey(.enter));
    try std.testing.expectEqual(Modal.Action.none, modal.handleKey(.{ .char = 'q' }));
}

test "Modal clears backdrop, renders rounded border, and bubbles child positions" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var marker = layout.LocalText.init("Inner");
    const child = LayoutNode.localWidget(marker.localWidget());
    const modal = Modal.init(&child, .{
        .max_width = 20,
        .max_height = 8,
        .title = "Dialog",
        .border = .rounded,
        .padding = Padding.all(1),
        .clear_backdrop = true,
    });

    const root = modal.node();
    // Screen offset (4, 2), size 40x16 -> modal local rect: x=10, y=4, w=20, h=8
    // Child inside modal: border(1) + pad(1) = +2 -> local (12, 6), screen (16, 8), size 16x4
    const res = try layout.renderTreeWithPositions(&root, .{ .x = 4, .y = 2, .w = 40, .h = 16 }, alloc);

    var saw_clear_spaces = false;
    var saw_rounded_corner = false;
    var saw_title = false;
    for (res.commands) |cmd| {
        if (cmd == .draw_text) {
            const t = cmd.draw_text.text;
            if (t.len == 20 and std.mem.allEqual(u8, t, ' ')) saw_clear_spaces = true;
            if (std.mem.startsWith(u8, t, "╭")) saw_rounded_corner = true;
            if (std.mem.indexOf(u8, t, "Dialog") != null) saw_title = true;
        }
    }
    try std.testing.expect(saw_clear_spaces);
    try std.testing.expect(saw_rounded_corner);
    try std.testing.expect(saw_title);

    var found_marker = false;
    for (res.widget_positions) |wp| {
        if (wp.widget_ptr == @as(*anyopaque, @ptrCast(&marker))) {
            try std.testing.expectEqual(Rect{ .x = 16, .y = 8, .w = 16, .h = 4 }, wp.bounds);
            found_marker = true;
        }
    }
    try std.testing.expect(found_marker);
}

test "Modal handles degenerate sizes 0x0..3x3 cleanly without leaks" {
    const child = LayoutNode.text("Tiny");
    const modal = Modal.init(&child, .{
        .max_width = 30,
        .max_height = 10,
        .title = "Modal Title",
        .padding = Padding.all(1),
    });

    const sizes = [_]LayoutSize{
        .{ .w = 0, .h = 0 },
        .{ .w = 0, .h = 5 },
        .{ .w = 5, .h = 0 },
        .{ .w = 1, .h = 1 },
        .{ .w = 2, .h = 2 },
        .{ .w = 3, .h = 3 },
        .{ .w = 4, .h = 3 },
    };

    for (sizes) |sz| {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        const res = try modal.localWidget().renderWithPositionsFn.?(modal.localWidget().ptr, sz, arena.allocator());
        if (sz.w == 0 or sz.h == 0) {
            try std.testing.expectEqual(@as(usize, 0), res.commands.len);
        } else {
            try std.testing.expect(res.commands.len > 0);
        }
    }
}
