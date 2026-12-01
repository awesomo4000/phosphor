//! Phosphor Widgets Showcase — interactive TEA demo with 24-bit RGB styling,
//! SGR 1006 mouse support, and deterministic TestApp coverage.
const std = @import("std");
const phosphor = @import("phosphor");

const App = phosphor.App;
const Effect = phosphor.Effect;
const Subs = phosphor.Subs;
const Ui = phosphor.Ui;
const LayoutNode = phosphor.LayoutNode;
const Size = phosphor.Size;
const Key = phosphor.Key;
const MouseEvent = phosphor.MouseEvent;
const Style = phosphor.Style;
const StyleColor = phosphor.StyleColor;
const Padding = phosphor.Padding;

const Tabs = phosphor.Tabs;
const Box = phosphor.Box;
const TextInput = phosphor.TextInput;
const Button = phosphor.Button;
const List = phosphor.List;
const ProgressBar = phosphor.ProgressBar;
const Spinner = phosphor.Spinner;

const tab_labels = [_][]const u8{ "1:Controls", "2:List", "3:Progress" };

const list_items = [_][]const u8{
    "P1  Green Phosphor (Classic Oscilloscope)",
    "P3  Amber Phosphor (Warm Terminal Glow)",
    "P4  White Phosphor (Monochrome CRT)",
    "P31 Bright Green (High Persistence)",
    "P39 Long-Persistence Green",
    "VT100 Escape Sequence Engine",
    "SGR 1006 Mouse Tracking Protocol",
    "24-Bit TrueColor Differential Renderer",
    "Unicode Grapheme Width (zg 0.18)",
    "Zero-Thread Deterministic TestApp",
    "DECAWM + SIGWINCH Atomic Resize",
    "Zig 0.17.1 TEA Runtime",
};

const FocusTarget = enum { input, boost_btn, reset_btn };

pub const Model = struct {
    allocator: std.mem.Allocator,
    size: Size = .{ .w = 80, .h = 24 },
    tabs: Tabs,
    input: TextInput,
    boost_btn: Button,
    reset_btn: Button,
    list: List,
    progress: ProgressBar,
    spinner: Spinner,
    focus: FocusTarget = .input,
    anim_accum: f32 = 0.0,
    click_count: u32 = 0,
    last_submitted: std.ArrayList(u8) = .empty,
    last_mouse: ?MouseEvent = null,

    pub fn initModel(allocator: std.mem.Allocator) Model {
        return .{
            .allocator = allocator,
            .tabs = Tabs.init(&tab_labels, .{
                .wrap = true,
                .active_style = .{
                    .fg = StyleColor.fromRgb(0x33, 0xFF, 0x88),
                    .bold = true,
                    .underline = true,
                },
                .inactive_style = .{
                    .fg = StyleColor.fromRgb(0x88, 0x99, 0xAA),
                    .dim = true,
                },
            }),
            .input = TextInput.init(allocator, .{
                .placeholder = "Type a message and press Enter...",
                .focused = true,
                .focused_style = .{
                    .fg = StyleColor.fromRgb(0xEE, 0xFF, 0xEE),
                    .bold = true,
                },
            }),
            .boost_btn = Button.init("+10% Progress", .{
                .style = .{ .fg = StyleColor.fromRgb(0x33, 0xFF, 0x88) },
                .focused_style = .{
                    .fg = StyleColor.fromRgb(0x00, 0x18, 0x08),
                    .bg = StyleColor.fromRgb(0x33, 0xFF, 0x88),
                    .bold = true,
                },
            }),
            .reset_btn = Button.init("Reset", .{
                .style = .{ .fg = StyleColor.fromRgb(0xFF, 0xAA, 0x44) },
                .focused_style = .{
                    .fg = StyleColor.fromRgb(0x18, 0x0C, 0x00),
                    .bg = StyleColor.fromRgb(0xFF, 0xAA, 0x44),
                    .bold = true,
                },
            }),
            .list = List.init(&list_items, .{
                .page_size = 6,
                .highlight_style = .{
                    .fg = StyleColor.fromRgb(0x00, 0x1A, 0x22),
                    .bg = StyleColor.fromRgb(0x55, 0xEE, 0xFF),
                    .bold = true,
                },
            }),
            .progress = ProgressBar.init(.{
                .ratio = 0.35,
                .label = "Phosphor Charge",
                .filled_style = .{ .fg = StyleColor.fromRgb(0x33, 0xFF, 0x88) },
                .empty_style = .{ .fg = StyleColor.fromRgb(0x33, 0x55, 0x44) },
            }),
            .spinner = Spinner.init(.{
                .kind = .braille,
                .label = "CRT electron beam active",
                .style = .{ .fg = StyleColor.fromRgb(0x55, 0xEE, 0xFF), .bold = true },
            }),
        };
    }

    pub fn deinit(self: *Model) void {
        self.input.deinit();
        self.last_submitted.deinit(self.allocator);
    }

    fn syncFocus(self: *Model) void {
        self.input.focused = (self.tabs.active == 0 and self.focus == .input);
        self.boost_btn.focused = (self.tabs.active == 0 and self.focus == .boost_btn);
        self.reset_btn.focused = (self.tabs.active == 0 and self.focus == .reset_btn);
        self.list.focused = (self.tabs.active == 1);
    }
};

pub fn init(allocator: std.mem.Allocator) Model {
    return Model.initModel(allocator);
}

pub const Msg = union(enum) {
    key: Key,
    mouse: MouseEvent,
    resize: Size,
    tick: f32,
    boost_progress,
    reset_progress,
};

pub fn update(model: *Model, msg: Msg, _: std.mem.Allocator) Effect(Msg) {
    switch (msg) {
        .resize => |new_size| {
            model.size = new_size;
        },
        .tick => |dt| {
            model.anim_accum += dt;
            if (model.anim_accum >= 0.12) {
                model.anim_accum = 0.0;
                model.spinner.tick();
            }
        },
        .boost_progress => {
            model.click_count += 1;
            const next = model.progress.ratio + 0.10;
            model.progress.setRatio(if (next > 1.001) 0.10 else next);
        },
        .reset_progress => {
            model.click_count = 0;
            model.progress.setRatio(0.0);
            model.input.clear();
            model.last_submitted.clearRetainingCapacity();
        },
        .mouse => |ev| {
            model.last_mouse = ev;
            if (ev.kind == .scroll) {
                if (model.tabs.active == 1) {
                    _ = model.list.handleKey(if (ev.button == .wheel_up) .up else .down);
                } else {
                    const delta: f32 = if (ev.button == .wheel_up) 0.05 else -0.05;
                    model.progress.setRatio(model.progress.ratio + delta);
                }
            } else if (ev.kind == .press and ev.button == .left) {
                // Click on tab bar (row 2) switches tabs based on x coordinate
                if (ev.y == 2) {
                    if (ev.x < 12) {
                        model.tabs.active = 0;
                    } else if (ev.x < 22) {
                        model.tabs.active = 1;
                    } else if (ev.x < 36) {
                        model.tabs.active = 2;
                    }
                    model.syncFocus();
                } else if (model.tabs.active == 0) {
                    // Clicking in the button row activates the buttons
                    if (ev.y >= 8 and ev.y <= 11) {
                        if (ev.x < 20) {
                            model.focus = .boost_btn;
                            model.syncFocus();
                            return .{ .dispatch = .boost_progress };
                        } else if (ev.x < 34) {
                            model.focus = .reset_btn;
                            model.syncFocus();
                            return .{ .dispatch = .reset_progress };
                        }
                    } else if (ev.y >= 4 and ev.y <= 7) {
                        model.focus = .input;
                        model.syncFocus();
                    }
                } else if (model.tabs.active == 1) {
                    // Clicking an item row in the list selects it
                    if (ev.y >= 5) {
                        const rel_row = ev.y - 5;
                        const idx = model.list.scroll_offset + rel_row;
                        if (idx < model.list.items.len) {
                            model.list.selected = idx;
                        }
                    }
                }
            }
        },
        .key => |key| {
            if (key == .ctrl_c) return .quit;

            // Global quit when not typing in text input
            if (key == .char and key.char == 'q' and !model.input.focused) {
                return .quit;
            }
            if (key == .escape) {
                if (model.input.focused) {
                    model.focus = .boost_btn;
                    model.syncFocus();
                    return .none;
                }
                return .quit;
            }

            // Quick tab switching (1/2/3 when not typing in TextInput, or Ctrl+Left/Right)
            if (!model.input.focused) {
                if (key == .char) {
                    switch (key.char) {
                        '1' => {
                            model.tabs.active = 0;
                            model.syncFocus();
                            return .none;
                        },
                        '2' => {
                            model.tabs.active = 1;
                            model.syncFocus();
                            return .none;
                        },
                        '3' => {
                            model.tabs.active = 2;
                            model.syncFocus();
                            return .none;
                        },
                        '+' => return .{ .dispatch = .boost_progress },
                        '-' => {
                            model.progress.setRatio(model.progress.ratio - 0.10);
                            return .none;
                        },
                        else => {},
                    }
                }
                if (key == .left or key == .right) {
                    _ = model.tabs.handleKey(key);
                    model.syncFocus();
                    return .none;
                }
            }

            // Tab cycles focus on Controls tab, or cycles tabs on other tabs
            if (key == .tab) {
                if (model.tabs.active == 0) {
                    model.focus = switch (model.focus) {
                        .input => .boost_btn,
                        .boost_btn => .reset_btn,
                        .reset_btn => .input,
                    };
                } else {
                    model.tabs.active = (model.tabs.active + 1) % tab_labels.len;
                }
                model.syncFocus();
                return .none;
            }

            // Route to active tab's focused widget
            switch (model.tabs.active) {
                0 => switch (model.focus) {
                    .input => {
                        const action = model.input.handleKey(key) catch .none;
                        if (action == .submitted) {
                            model.last_submitted.clearRetainingCapacity();
                            model.last_submitted.appendSlice(model.allocator, model.input.text()) catch {};
                            model.input.clear();
                        }
                    },
                    .boost_btn => return model.boost_btn.handleKeyEffect(Msg, key, .boost_progress),
                    .reset_btn => return model.reset_btn.handleKeyEffect(Msg, key, .reset_progress),
                },
                1 => {
                    _ = model.list.handleKey(key);
                },
                2 => {
                    if (key == .up) model.progress.setRatio(model.progress.ratio + 0.05);
                    if (key == .down) model.progress.setRatio(model.progress.ratio - 0.05);
                },
                else => {},
            }
        },
    }
    return .none;
}

pub fn view(model: *Model, ui: *Ui) LayoutNode {
    const right_hdr = if (model.last_mouse) |m|
        std.fmt.allocPrint(ui.ally, "mouse({d},{d}) {d}x{d}", .{ m.x, m.y, model.size.w, model.size.h }) catch "??x??"
    else
        std.fmt.allocPrint(ui.ally, "{d}x{d}", .{ model.size.w, model.size.h }) catch "??x??";

    const header = ui.justified("Phosphor Widgets Showcase (Zig 0.17.1)", right_hdr);

    const body = switch (model.tabs.active) {
        0 => buildControlsTab(model, ui),
        1 => buildListTab(model, ui),
        else => buildProgressTab(model, ui),
    };

    const mouse_status = if (model.last_mouse) |m|
        std.fmt.allocPrint(ui.ally, "Mouse: {s} {s} @ ({d},{d}) | Clicks: {d}", .{
            @tagName(m.kind),
            @tagName(m.button),
            m.x,
            m.y,
            model.click_count,
        }) catch ""
    else
        std.fmt.allocPrint(ui.ally, "Mouse: waiting for click/scroll... | Clicks: {d}", .{model.click_count}) catch "";

    return ui.vbox(.{
        header,
        ui.separator(),
        ui.widget(&model.tabs),
        ui.separator(),
        body,
        ui.separator(),
        ui.text(mouse_status),
        ui.text("Tab: focus | Esc/1-3/Arrows: tabs | Wheel/+/-: charge | Ctrl+C/q: quit"),
    });
}

fn buildControlsTab(model: *Model, ui: *Ui) LayoutNode {
    const input_inner = ui.ally.create(LayoutNode) catch @panic("OOM");
    input_inner.* = ui.widget(&model.input);

    const input_box = ui.ally.create(Box) catch @panic("OOM");
    input_box.* = Box.init(input_inner, .{
        .border = .rounded,
        .title = "TextInput (Enter to submit, Esc/Tab to switch focus)",
        .padding = Padding.xy(0, 1),
        .style = .{ .fg = StyleColor.fromRgb(0x33, 0xFF, 0x88) },
    });

    const submitted_line = if (model.last_submitted.items.len > 0)
        std.fmt.allocPrint(ui.ally, "Last submitted: \"{s}\"", .{model.last_submitted.items}) catch ""
    else
        "Last submitted: (none yet)";

    var btn_row = ui.hbox(.{
        ui.widget(&model.boost_btn),
        ui.text("   "),
        ui.widget(&model.reset_btn),
    });
    btn_row.sizing.h = .{ .fixed = 1 };

    return ui.vbox(.{
        input_box.nodeSized(.{ .w = .{ .grow = .{} }, .h = .{ .fixed = 3 } }),
        ui.text(submitted_line),
        ui.text(""),
        btn_row,
        ui.text(""),
        ui.widget(&model.progress),
        ui.spacer(),
    });
}

fn buildListTab(model: *Model, ui: *Ui) LayoutNode {
    const list_inner = ui.ally.create(LayoutNode) catch @panic("OOM");
    list_inner.* = ui.widgetGrow(&model.list);

    const list_box = ui.ally.create(Box) catch @panic("OOM");
    list_box.* = Box.init(list_inner, .{
        .border = .double,
        .title = "Scrollable List (Up/Down or Mouse Wheel)",
        .padding = Padding.xy(0, 1),
        .style = .{ .fg = StyleColor.fromRgb(0x55, 0xEE, 0xFF) },
    });

    const sel_line = std.fmt.allocPrint(ui.ally, "Selected [{d}/{d}]: {s}", .{
        model.list.selected + 1,
        model.list.items.len,
        model.list.selectedItem() orelse "",
    }) catch "";

    return ui.vbox(.{
        list_box.node(),
        ui.text(sel_line),
    });
}

fn buildProgressTab(model: *Model, ui: *Ui) LayoutNode {
    const inner = ui.ally.create(LayoutNode) catch @panic("OOM");
    inner.* = ui.vbox(.{
        ui.widget(&model.spinner),
        ui.text(""),
        ui.widget(&model.progress),
        ui.text(""),
        ui.text("Use +/- or Up/Down or Mouse Wheel to adjust charge."),
    });

    const box = ui.ally.create(Box) catch @panic("OOM");
    box.* = Box.init(inner, .{
        .border = .heavy,
        .title = "Live Animation & Progress",
        .padding = Padding.all(1),
        .style = .{ .fg = StyleColor.fromRgb(0xFF, 0xAA, 0x33) },
    });

    return ui.vbox(.{
        box.nodeSized(.{ .w = .{ .grow = .{} }, .h = .{ .fixed = 9 } }),
        ui.spacer(),
    });
}

pub fn subs(_: *Model) Subs(Msg) {
    return .{
        .keyboard = phosphor.wrap(Msg, .key),
        .mouse = phosphor.wrap(Msg, .mouse),
        .resize = phosphor.wrap(Msg, .resize),
        .animation_frame = phosphor.wrap(Msg, .tick),
    };
}

pub fn main(proc: std.process.Init) !void {
    try App(@This()).run(proc, .{
        .backend = .thermite_threaded,
        .target_fps = 30,
    });
}

// ─────────────────────────────────────────────────────────────
// Deterministic TestApp integration tests
// ─────────────────────────────────────────────────────────────

test "widgets_demo: type, submit, button activate, tab switch, mouse scroll" {
    var t = try phosphor.TestApp(@This()).init(std.testing.allocator, .{
        .width = 80,
        .height = 24,
    });
    defer t.deinit();

    // Initial render shows header and Controls tab
    try std.testing.expect(t.containsText("Phosphor Widgets Showcase"));
    try std.testing.expect(t.containsText("1:Controls"));

    // Type into TextInput and submit
    try t.sendText("CRT glow");
    try std.testing.expect(t.containsText("CRT glow"));
    try t.sendKey(.enter);
    try std.testing.expect(t.containsText("Last submitted: \"CRT glow\""));

    // Tab to +10% button and press Enter
    try t.sendKey(.tab);
    try t.sendKey(.enter);
    try std.testing.expectEqual(@as(u32, 1), t.model.click_count);
    try std.testing.expect(t.containsText("45%"));

    // Switch to List tab via mouse click on tab bar (row 2, x=15)
    try t.sendMouse(.{ .x = 15, .y = 2, .button = .left, .kind = .press });
    try std.testing.expectEqual(@as(usize, 1), t.model.tabs.active);
    try std.testing.expect(t.containsText("Scrollable List"));

    // Scroll list down with mouse wheel
    try t.sendMouse(.{ .x = 10, .y = 6, .button = .wheel_down, .kind = .scroll });
    try std.testing.expectEqual(@as(usize, 1), t.model.list.selected);

    // Switch to Progress tab and tick spinner deterministically
    try t.sendKey(.{ .char = '3' });
    try std.testing.expectEqual(@as(usize, 2), t.model.tabs.active);
    const frame_before = t.model.spinner.frame;
    try t.tick(0.15);
    try std.testing.expect(t.model.spinner.frame != frame_before);

    // Resize updates header
    try t.sendResize(100, 30);
    try std.testing.expect(t.containsText("100x30"));

    // Quit via 'q'
    try t.sendKey(.{ .char = 'q' });
    try std.testing.expect(t.hasQuit());
}
