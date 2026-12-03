const std = @import("std");
const Allocator = std.mem.Allocator;
const layout = @import("../layout.zig");
const render_commands = @import("../render_commands.zig");
const effect_mod = @import("../effect.zig");
const hit_test = @import("../hit_test.zig");
const box_mod = @import("box.zig");
const button_mod = @import("button.zig");
const Key = @import("thermite").terminal.Key;

const LayoutNode = layout.LayoutNode;
const LocalWidgetVTable = layout.LocalWidgetVTable;
const LayoutSize = layout.Size;
const Rect = layout.Rect;
const Sizing = layout.Sizing;
const RenderResult = layout.RenderResult;
const WidgetPosition = layout.WidgetPosition;
const DrawCommand = render_commands.DrawCommand;
const Style = render_commands.Style;
const StyleColor = render_commands.StyleColor;
const Effect = effect_mod.Effect;
const HitMap = hit_test.HitMap;
pub const BorderStyle = box_mod.BorderStyle;
pub const Button = button_mod.Button;

/// Centered confirmation dialog with a rounded border, backdrop clear,
/// word-wrapped message body, and interactive Confirm / Cancel buttons
/// registered in `HitMap` via `renderWithPositionsFn`.
pub const ConfirmDialog = struct {
    pub const Action = enum {
        none,
        confirmed,
        cancelled,
    };

    pub const Focus = enum {
        confirm,
        cancel,
    };

    pub const Options = struct {
        confirm_label: []const u8 = "Confirm",
        cancel_label: []const u8 = "Cancel",
        confirm_variant: Button.Variant = .primary,
        cancel_kind: Button.Kind = .rounded,
        cancel_variant: Button.Variant = .default,
        focused_btn: Focus = .confirm,
        max_width: u16 = 54,
        max_height: u16 = 14,
        border: BorderStyle = .rounded,
        border_style: ?Style = null,
        title_style: ?Style = .{ .fg = StyleColor.fromRgb(0xF8, 0xFA, 0xFC), .bold = true },
        message_style: Style = .{ .fg = StyleColor.fromRgb(0xE2, 0xE8, 0xF0) },
        clear_backdrop: bool = true,
    };

    title: []const u8,
    message: []const u8,
    confirm_btn: Button,
    cancel_btn: Button,
    focused_btn: Focus = .confirm,
    max_width: u16 = 54,
    max_height: u16 = 14,
    border: BorderStyle = .rounded,
    border_style: Style = .{ .fg = StyleColor.fromRgb(0x60, 0xA5, 0xFA) },
    title_style: ?Style = .{ .fg = StyleColor.fromRgb(0xF8, 0xFA, 0xFC), .bold = true },
    message_style: Style = .{ .fg = StyleColor.fromRgb(0xE2, 0xE8, 0xF0) },
    clear_backdrop: bool = true,

    pub fn init(title: []const u8, message: []const u8, opts: Options) ConfirmDialog {
        const resolved_border_style: Style = opts.border_style orelse .{
            .fg = .{ .rgb = opts.confirm_variant.accentRgb() },
        };
        return .{
            .title = title,
            .message = message,
            .confirm_btn = Button.init(opts.confirm_label, .{
                .kind = .textual,
                .variant = opts.confirm_variant,
                .focused = opts.focused_btn == .confirm,
            }),
            .cancel_btn = Button.init(opts.cancel_label, .{
                .kind = opts.cancel_kind,
                .variant = opts.cancel_variant,
                .focused = opts.focused_btn == .cancel,
            }),
            .focused_btn = opts.focused_btn,
            .max_width = opts.max_width,
            .max_height = opts.max_height,
            .border = opts.border,
            .border_style = resolved_border_style,
            .title_style = opts.title_style,
            .message_style = opts.message_style,
            .clear_backdrop = opts.clear_backdrop,
        };
    }

    /// Stable widget pointer for `HitMap.contains` / hover / click hit-testing of the Confirm button.
    pub fn confirmBtnPtr(self: *const ConfirmDialog) *const anyopaque {
        return @ptrCast(&self.confirm_btn);
    }

    /// Stable widget pointer for `HitMap.contains` / hover / click hit-testing of the Cancel button.
    pub fn cancelBtnPtr(self: *const ConfirmDialog) *const anyopaque {
        return @ptrCast(&self.cancel_btn);
    }

    /// Update button hover states from the current frame's `HitMap`.
    pub fn updateHover(self: *ConfirmDialog, hits: HitMap, x: u16, y: u16) void {
        self.confirm_btn.hovered = hits.contains(self.confirmBtnPtr(), x, y);
        self.cancel_btn.hovered = hits.contains(self.cancelBtnPtr(), x, y);
    }

    /// Handle a primary mouse click at screen coordinates `(x, y)` using `HitMap`.
    pub fn handleClick(self: *ConfirmDialog, hits: HitMap, x: u16, y: u16) Action {
        if (hits.contains(self.confirmBtnPtr(), x, y)) {
            self.setFocus(.confirm);
            return .confirmed;
        }
        if (hits.contains(self.cancelBtnPtr(), x, y)) {
            self.setFocus(.cancel);
            return .cancelled;
        }
        return .none;
    }

    /// Set which button currently has keyboard focus.
    pub fn setFocus(self: *ConfirmDialog, target: Focus) void {
        self.focused_btn = target;
        self.confirm_btn.focused = (target == .confirm);
        self.cancel_btn.focused = (target == .cancel);
    }

    /// Pure key handler:
    /// - `Left` / `Right` / `Tab`: switch focus between Confirm and Cancel
    /// - `Enter` / `Space`: activate the focused button
    /// - `Escape`: return `.cancelled`
    pub fn handleKey(self: *ConfirmDialog, key: Key) Action {
        switch (key) {
            .left, .right, .tab => {
                self.setFocus(if (self.focused_btn == .confirm) .cancel else .confirm);
                return .none;
            },
            .enter => {
                return if (self.focused_btn == .confirm) .confirmed else .cancelled;
            },
            .char => |c| {
                if (c == ' ') {
                    return if (self.focused_btn == .confirm) .confirmed else .cancelled;
                }
                return .none;
            },
            .escape => return .cancelled,
            else => return .none,
        }
    }

    /// TEA helper returning `Effect(Msg)` on confirm or cancel.
    pub fn handleKeyEffect(
        self: *ConfirmDialog,
        comptime Msg: type,
        key: Key,
        on_confirm: ?Msg,
        on_cancel: ?Msg,
    ) Effect(Msg) {
        return switch (self.handleKey(key)) {
            .confirmed => if (on_confirm) |m| .{ .dispatch = m } else .none,
            .cancelled => if (on_cancel) |m| .{ .dispatch = m } else .none,
            .none => .none,
        };
    }

    /// Compute the centered dialog rectangle within `size`.
    pub fn dialogRect(self: *const ConfirmDialog, size: LayoutSize) Rect {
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

    pub fn localWidget(self: *const ConfirmDialog) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
            .renderWithPositionsFn = renderWithPositions,
        };
    }

    pub fn node(self: *const ConfirmDialog) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn nodeSized(self: *const ConfirmDialog, sizing: Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    fn getPreferredWidth(ptr: *anyopaque) u16 {
        const self: *const ConfirmDialog = @ptrCast(@alignCast(ptr));
        return self.max_width;
    }

    fn getPreferredHeight(ptr: *anyopaque, _: u16) u16 {
        const self: *const ConfirmDialog = @ptrCast(@alignCast(ptr));
        return self.max_height;
    }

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
            try commands.append(allocator, .{ .move_cursor = .{ .x = rect.x, .y = rect.y +| row } });
            try commands.append(allocator, .{ .draw_text = .{ .text = spaces } });
        }
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const res = try renderWithPositions(ptr, size, allocator);
        allocator.free(res.widget_positions);
        return res.commands;
    }

    fn renderWithPositions(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) !RenderResult {
        const self: *const ConfirmDialog = @ptrCast(@alignCast(ptr));
        var commands: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer commands.deinit(allocator);
        var positions: std.ArrayListUnmanaged(WidgetPosition) = .empty;
        errdefer positions.deinit(allocator);

        const rect = self.dialogRect(size);
        if (rect.w == 0 or rect.h == 0) {
            return .{
                .commands = try commands.toOwnedSlice(allocator),
                .widget_positions = try positions.toOwnedSlice(allocator),
            };
        }

        if (self.clear_backdrop) {
            try emitClearRect(&commands, rect, allocator);
        }

        const has_border = self.border != .none and rect.w >= 2 and rect.h >= 2;
        if (has_border) {
            try self.emitBorder(&commands, rect, allocator);
        }

        const inner_x: u16 = if (has_border) rect.x +| 1 else rect.x;
        const inner_y: u16 = if (has_border) rect.y +| 1 else rect.y;
        const inner_w: u16 = if (has_border) rect.w -| 2 else rect.w;
        const inner_h: u16 = if (has_border) rect.h -| 2 else rect.h;

        if (inner_w == 0 or inner_h == 0) {
            // Degenerate tiny box (e.g. 1x1, 2x2): border or truncated title only
            if (!has_border and self.title.len > 0) {
                const shown = layout.sliceToCols(self.title, rect.w).slice;
                if (shown.len > 0) {
                    try commands.append(allocator, .{ .move_cursor = .{ .x = rect.x, .y = rect.y } });
                    if (self.title_style) |ts| try commands.append(allocator, .{ .set_style = ts });
                    try commands.append(allocator, .{ .draw_text = .{ .text = shown } });
                    try commands.append(allocator, .reset_attributes);
                }
            }
            return .{
                .commands = try commands.toOwnedSlice(allocator),
                .widget_positions = try positions.toOwnedSlice(allocator),
            };
        }

        const pref_btn_h = @max(self.confirm_btn.measureHeight(), self.cancel_btn.measureHeight());
        const btn_h: u16 = if (inner_h >= pref_btn_h + 1) pref_btn_h else if (inner_h >= 1) 1 else 0;
        const top_pad: u16 = if (inner_h >= btn_h + 3) 1 else 0;
        const bot_pad: u16 = if (inner_h >= btn_h + 4) 1 else 0;
        const gap_above_btns: u16 = if (inner_h >= btn_h + top_pad + bot_pad + 2) 1 else 0;
        const msg_rows: u16 = inner_h -| top_pad -| bot_pad -| btn_h -| gap_above_btns;

        // Render word-wrapped message body
        if (msg_rows > 0 and self.message.len > 0) {
            const h_pad: u16 = if (inner_w >= 8) 2 else if (inner_w >= 4) 1 else 0;
            const msg_w: u16 = inner_w -| (h_pad * 2);
            if (msg_w > 0) {
                const wrapped = try layout.wrapText(allocator, self.message, msg_w);
                defer allocator.free(wrapped);

                const has_msg_style = !self.message_style.isEmpty();
                if (has_msg_style) {
                    try commands.append(allocator, .{ .set_style = self.message_style });
                }

                const draw_lines = @min(wrapped.len, @as(usize, msg_rows));
                for (0..draw_lines) |i| {
                    const line = wrapped[i];
                    if (line.len == 0) continue;
                    const shown = layout.sliceToCols(line, msg_w).slice;
                    try commands.append(allocator, .{ .move_cursor = .{
                        .x = inner_x +| h_pad,
                        .y = inner_y +| top_pad +| @as(u16, @intCast(i)),
                    } });
                    try commands.append(allocator, .{ .draw_text = .{ .text = shown } });
                }

                if (has_msg_style) {
                    try commands.append(allocator, .reset_attributes);
                }
            }
        }

        // Render Confirm & Cancel buttons and bubble their HitMap positions
        if (btn_h > 0) {
            const btn_y: u16 = inner_y +| inner_h -| bot_pad -| btn_h;

            var c_btn = self.confirm_btn;
            c_btn.focused = (self.focused_btn == .confirm);
            var x_btn = self.cancel_btn;
            x_btn.focused = (self.focused_btn == .cancel);

            const pref_c = c_btn.measureWidth();
            const pref_x = x_btn.measureWidth();

            var c_w: u16 = 0;
            var x_w: u16 = 0;
            var btn_gap: u16 = 0;

            if (pref_c +| pref_x +| 3 <= inner_w) {
                c_w = pref_c;
                x_w = pref_x;
                btn_gap = 3;
            } else if (pref_c +| pref_x +| 1 <= inner_w) {
                c_w = pref_c;
                x_w = pref_x;
                btn_gap = 1;
            } else if (inner_w >= 3) {
                btn_gap = 1;
                const avail = inner_w - 1;
                c_w = (avail + 1) / 2;
                x_w = avail - c_w;
            } else if (inner_w == 2) {
                c_w = 1;
                x_w = 1;
                btn_gap = 0;
            } else {
                // inner_w == 1: render whichever button is focused
                if (self.focused_btn == .confirm) {
                    c_w = 1;
                } else {
                    x_w = 1;
                }
            }

            const total_btn_w = c_w +| btn_gap +| x_w;
            const start_x: u16 = inner_x +| ((inner_w -| total_btn_w) / 2);

            if (c_w > 0) {
                const c_cmds = try c_btn.localWidget().view(.{ .w = c_w, .h = btn_h }, allocator);
                defer allocator.free(c_cmds);
                layout.translateCommands(c_cmds, start_x, btn_y);
                try commands.appendSlice(allocator, c_cmds);
                try positions.append(allocator, .{
                    .widget_ptr = @constCast(@ptrCast(&self.confirm_btn)),
                    .bounds = .{ .x = start_x, .y = btn_y, .w = c_w, .h = btn_h },
                });
            }

            if (x_w > 0) {
                const x_x: u16 = start_x +| c_w +| btn_gap;
                const x_cmds = try x_btn.localWidget().view(.{ .w = x_w, .h = btn_h }, allocator);
                defer allocator.free(x_cmds);
                layout.translateCommands(x_cmds, x_x, btn_y);
                try commands.appendSlice(allocator, x_cmds);
                try positions.append(allocator, .{
                    .widget_ptr = @constCast(@ptrCast(&self.cancel_btn)),
                    .bounds = .{ .x = x_x, .y = btn_y, .w = x_w, .h = btn_h },
                });
            }
        }

        return .{
            .commands = try commands.toOwnedSlice(allocator),
            .widget_positions = try positions.toOwnedSlice(allocator),
        };
    }

    fn emitBorder(
        self: *const ConfirmDialog,
        commands: *std.ArrayListUnmanaged(DrawCommand),
        rect: Rect,
        allocator: Allocator,
    ) !void {
        const c = self.border.chars();
        const has_style = !self.border_style.isEmpty();
        const inner_span: usize = @as(usize, rect.w) - 2;

        if (has_style) {
            try commands.append(allocator, .{ .set_style = self.border_style });
        }

        // Top border with optional title
        try commands.append(allocator, .{ .move_cursor = .{ .x = rect.x, .y = rect.y } });
        if (self.title.len > 0 and inner_span >= 2) {
            const max_title = inner_span -| 2;
            const shown = layout.sliceToCols(self.title, max_title);
            const has_pad = inner_span >= shown.cols + 3;

            var left_buf: std.ArrayListUnmanaged(u8) = .empty;
            try left_buf.appendSlice(allocator, c.top_left);
            if (has_pad) {
                try left_buf.appendSlice(allocator, c.horizontal);
                try left_buf.append(allocator, ' ');
            } else if (inner_span > shown.cols) {
                try left_buf.appendSlice(allocator, c.horizontal);
            }
            try commands.append(allocator, .{ .draw_text = .{ .text = try left_buf.toOwnedSlice(allocator) } });

            if (self.title_style) |tstyle| {
                try commands.append(allocator, .{ .set_style = tstyle });
            }
            try commands.append(allocator, .{ .draw_text = .{ .text = shown.slice } });
            if (has_style) {
                try commands.append(allocator, .{ .set_style = self.border_style });
            } else {
                try commands.append(allocator, .reset_attributes);
            }

            const left_used: usize = if (has_pad) 2 else if (inner_span > shown.cols) 1 else 0;
            const trail_space: usize = if (has_pad) 1 else 0;
            const rem: usize = inner_span -| (left_used + shown.cols + trail_space);

            var right_buf: std.ArrayListUnmanaged(u8) = .empty;
            if (has_pad) try right_buf.append(allocator, ' ');
            try appendRepeated(&right_buf, allocator, c.horizontal, rem);
            try right_buf.appendSlice(allocator, c.top_right);
            try commands.append(allocator, .{ .draw_text = .{ .text = try right_buf.toOwnedSlice(allocator) } });
        } else {
            var top_buf: std.ArrayListUnmanaged(u8) = .empty;
            try top_buf.appendSlice(allocator, c.top_left);
            try appendRepeated(&top_buf, allocator, c.horizontal, inner_span);
            try top_buf.appendSlice(allocator, c.top_right);
            try commands.append(allocator, .{ .draw_text = .{ .text = try top_buf.toOwnedSlice(allocator) } });
        }

        // Side borders
        var row: u16 = 1;
        while (row + 1 < rect.h) : (row += 1) {
            try commands.append(allocator, .{ .move_cursor = .{ .x = rect.x, .y = rect.y +| row } });
            try commands.append(allocator, .{ .draw_text = .{ .text = c.vertical } });
            try commands.append(allocator, .{ .move_cursor = .{ .x = rect.x +| rect.w -| 1, .y = rect.y +| row } });
            try commands.append(allocator, .{ .draw_text = .{ .text = c.vertical } });
        }

        // Bottom border
        var bot_buf: std.ArrayListUnmanaged(u8) = .empty;
        try bot_buf.appendSlice(allocator, c.bottom_left);
        try appendRepeated(&bot_buf, allocator, c.horizontal, inner_span);
        try bot_buf.appendSlice(allocator, c.bottom_right);
        try commands.append(allocator, .{ .move_cursor = .{ .x = rect.x, .y = rect.y +| rect.h -| 1 } });
        try commands.append(allocator, .{ .draw_text = .{ .text = try bot_buf.toOwnedSlice(allocator) } });

        if (has_style) {
            try commands.append(allocator, .reset_attributes);
        }
    }
};

fn appendRepeated(buf: *std.ArrayListUnmanaged(u8), allocator: Allocator, glyph: []const u8, count: usize) !void {
    for (0..count) |_| {
        try buf.appendSlice(allocator, glyph);
    }
}

// ─────────────────────────────────────────────────────────────
// Tests
// ─────────────────────────────────────────────────────────────

test "ConfirmDialog handleKey switches focus and confirms/cancels" {
    var dlg = ConfirmDialog.init("Delete File", "Permanently remove report.log?", .{
        .confirm_label = "Delete",
        .confirm_variant = .danger,
    });

    try std.testing.expectEqual(ConfirmDialog.Focus.confirm, dlg.focused_btn);
    try std.testing.expect(dlg.confirm_btn.focused);
    try std.testing.expect(!dlg.cancel_btn.focused);
    try std.testing.expectEqual(Button.Kind.textual, dlg.confirm_btn.kind);
    try std.testing.expectEqual(Button.Variant.danger, dlg.confirm_btn.variant);

    // Enter activates Confirm
    try std.testing.expectEqual(ConfirmDialog.Action.confirmed, dlg.handleKey(.enter));
    try std.testing.expectEqual(ConfirmDialog.Action.confirmed, dlg.handleKey(.{ .char = ' ' }));

    // Right / Tab switches focus to Cancel
    try std.testing.expectEqual(ConfirmDialog.Action.none, dlg.handleKey(.right));
    try std.testing.expectEqual(ConfirmDialog.Focus.cancel, dlg.focused_btn);
    try std.testing.expect(!dlg.confirm_btn.focused);
    try std.testing.expect(dlg.cancel_btn.focused);

    // Enter / Space now activates Cancel
    try std.testing.expectEqual(ConfirmDialog.Action.cancelled, dlg.handleKey(.enter));
    try std.testing.expectEqual(ConfirmDialog.Action.cancelled, dlg.handleKey(.{ .char = ' ' }));

    // Left / Tab toggles back to Confirm
    try std.testing.expectEqual(ConfirmDialog.Action.none, dlg.handleKey(.tab));
    try std.testing.expectEqual(ConfirmDialog.Focus.confirm, dlg.focused_btn);
    try std.testing.expectEqual(ConfirmDialog.Action.none, dlg.handleKey(.left));
    try std.testing.expectEqual(ConfirmDialog.Focus.cancel, dlg.focused_btn);

    // Escape always cancels regardless of focus
    dlg.setFocus(.confirm);
    try std.testing.expectEqual(ConfirmDialog.Action.cancelled, dlg.handleKey(.escape));

    // Unrelated keys return .none
    try std.testing.expectEqual(ConfirmDialog.Action.none, dlg.handleKey(.{ .char = 'x' }));
}

test "ConfirmDialog renders rounded border, wrapped message, and bubbles both buttons into HitMap" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var dlg = ConfirmDialog.init(
        "Confirm Action",
        "Are you sure you want to deploy this release to production right now?",
        .{
            .confirm_label = "Deploy",
            .cancel_label = "Cancel",
            .confirm_variant = .primary,
            .max_width = 48,
            .max_height = 12,
        },
    );

    const root = dlg.node();
    const res = try layout.renderTreeWithPositions(&root, .{ .x = 2, .y = 1, .w = 80, .h = 24 }, alloc);

    var saw_corner = false;
    var saw_title = false;
    var saw_msg_line1 = false;
    var saw_msg_line2 = false;
    var saw_deploy = false;
    var saw_cancel = false;
    for (res.commands) |cmd| {
        if (cmd == .draw_text) {
            const t = cmd.draw_text.text;
            if (std.mem.startsWith(u8, t, "╭")) saw_corner = true;
            if (std.mem.indexOf(u8, t, "Confirm Action") != null) saw_title = true;
            if (std.mem.indexOf(u8, t, "deploy this") != null) saw_msg_line1 = true;
            if (std.mem.indexOf(u8, t, "release to production") != null) saw_msg_line2 = true;
            if (std.mem.indexOf(u8, t, "Deploy") != null) saw_deploy = true;
            if (std.mem.indexOf(u8, t, "Cancel") != null) saw_cancel = true;
        }
    }
    try std.testing.expect(saw_corner);
    try std.testing.expect(saw_title);
    try std.testing.expect(saw_msg_line1);
    try std.testing.expect(saw_msg_line2);
    try std.testing.expect(saw_deploy);
    try std.testing.expect(saw_cancel);

    // Verify both buttons registered in HitMap with non-overlapping bounds
    const hits: HitMap = .{ .positions = res.widget_positions };
    const c_bounds = hits.boundsOf(dlg.confirmBtnPtr()) orelse return error.MissingConfirmHit;
    const x_bounds = hits.boundsOf(dlg.cancelBtnPtr()) orelse return error.MissingCancelHit;
    try std.testing.expect(c_bounds.w > 0 and c_bounds.h == 3);
    try std.testing.expect(x_bounds.w > 0 and x_bounds.h == 3);
    try std.testing.expect(c_bounds.right() <= x_bounds.x);

    // Verify hover & click helpers work with bubbled HitMap bounds
    dlg.updateHover(hits, c_bounds.x, c_bounds.y);
    try std.testing.expect(dlg.confirm_btn.hovered);
    try std.testing.expect(!dlg.cancel_btn.hovered);
    try std.testing.expectEqual(ConfirmDialog.Action.confirmed, dlg.handleClick(hits, c_bounds.x, c_bounds.y));
    try std.testing.expectEqual(ConfirmDialog.Action.cancelled, dlg.handleClick(hits, x_bounds.x, x_bounds.y));
}

test "ConfirmDialog handles degenerate sizes 0x0..3x3 cleanly without leaks" {
    const dlg = ConfirmDialog.init("Confirm", "This is a longer confirmation message that wraps.", .{
        .confirm_variant = .danger,
    });

    const sizes = [_]LayoutSize{
        .{ .w = 0, .h = 0 },
        .{ .w = 0, .h = 5 },
        .{ .w = 5, .h = 0 },
        .{ .w = 1, .h = 1 },
        .{ .w = 2, .h = 2 },
        .{ .w = 3, .h = 3 },
        .{ .w = 4, .h = 3 },
        .{ .w = 10, .h = 5 },
    };

    for (sizes) |sz| {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        const res = try dlg.localWidget().renderWithPositionsFn.?(dlg.localWidget().ptr, sz, arena.allocator());
        if (sz.w == 0 or sz.h == 0) {
            try std.testing.expectEqual(@as(usize, 0), res.commands.len);
            try std.testing.expectEqual(@as(usize, 0), res.widget_positions.len);
        } else {
            try std.testing.expect(res.commands.len > 0);
        }
    }
}

test "ConfirmDialog nodeSized applies custom sizing" {
    const dlg = ConfirmDialog.init("Quit", "Exit now?", .{});
    const custom: Sizing = .{ .w = .{ .fixed = 50 }, .h = .{ .fixed = 12 } };
    const n = dlg.nodeSized(custom);
    try std.testing.expectEqual(custom, n.sizing);
    try std.testing.expect(n.content == .local_widget);
}
