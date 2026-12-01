//! Phosphor Widgets Showcase — interactive TEA demo with 24-bit RGB styling,
//! SGR 1006 mouse support, draggable split-pane Theme Explorer, and deterministic TestApp coverage.
const std = @import("std");
const phosphor = @import("phosphor");

const App = phosphor.App;
const Effect = phosphor.Effect;
const Subs = phosphor.Subs;
const Ui = phosphor.Ui;
const LayoutNode = phosphor.LayoutNode;
const LocalWidgetVTable = phosphor.LocalWidgetVTable;
const LayoutSize = phosphor.LayoutSize;
const DrawCommand = phosphor.DrawCommand;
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

const tab_labels = [_][]const u8{ "1:Controls", "2:Themes", "3:Progress" };

const Theme = struct {
    name: []const u8,
    short_name: []const u8,
    tagline: []const u8,
    border: u32,
    accent: u32,
    secondary: u32,
    text: u32,
    muted: u32,
    highlight_fg: u32,
    highlight_bg: u32,
    bar_filled: u32,
    bar_empty: u32,
    hex_primary: []const u8,
    hex_accent: []const u8,
    hex_muted: []const u8,
};

const themes = [_]Theme{
    .{
        .name = "P1 Green Phosphor",
        .short_name = "P1 Green Phosphor",
        .tagline = "Classic oscilloscope CRT glow with crisp emerald luminance.",
        .border = 0x2ECC71,
        .accent = 0x33FF88,
        .secondary = 0x88FFBB,
        .text = 0xD8FFE8,
        .muted = 0x4E8866,
        .highlight_fg = 0x001A0A,
        .highlight_bg = 0x33FF88,
        .bar_filled = 0x33FF88,
        .bar_empty = 0x1F4430,
        .hex_primary = "#33FF88",
        .hex_accent = "#88FFBB",
        .hex_muted = "#4E8866",
    },
    .{
        .name = "P3 Amber Phosphor",
        .short_name = "P3 Amber Phosphor",
        .tagline = "Warm vintage terminal amber easy on late-night eyes.",
        .border = 0xDD8822,
        .accent = 0xFFBB33,
        .secondary = 0xFFDD77,
        .text = 0xFFF0CC,
        .muted = 0x996633,
        .highlight_fg = 0x1F1100,
        .highlight_bg = 0xFFBB33,
        .bar_filled = 0xFFAA22,
        .bar_empty = 0x4A3010,
        .hex_primary = "#FFBB33",
        .hex_accent = "#FFDD77",
        .hex_muted = "#996633",
    },
    .{
        .name = "P4 Monochrome White",
        .short_name = "P4 Monochrome White",
        .tagline = "High-contrast studio CRT white with cool slate grays.",
        .border = 0x99AABB,
        .accent = 0xFFFFFF,
        .secondary = 0xCCDDEE,
        .text = 0xE8F0F8,
        .muted = 0x667788,
        .highlight_fg = 0x0A1018,
        .highlight_bg = 0xE8F0F8,
        .bar_filled = 0xE8F0F8,
        .bar_empty = 0x333D48,
        .hex_primary = "#FFFFFF",
        .hex_accent = "#CCDDEE",
        .hex_muted = "#667788",
    },
    .{
        .name = "Cyberpunk Cyan",
        .short_name = "Cyberpunk Cyan",
        .tagline = "Electric neon cyan paired with razor-sharp magenta.",
        .border = 0x00D8FF,
        .accent = 0xFF2A85,
        .secondary = 0x55F0FF,
        .text = 0xE6FAFF,
        .muted = 0x4E7A8C,
        .highlight_fg = 0x001822,
        .highlight_bg = 0x00F0FF,
        .bar_filled = 0xFF2A85,
        .bar_empty = 0x203848,
        .hex_primary = "#00D8FF",
        .hex_accent = "#FF2A85",
        .hex_muted = "#4E7A8C",
    },
    .{
        .name = "Synthwave Sunset",
        .short_name = "Synthwave Sunset",
        .tagline = "80s outrun horizon: hot pink, ultraviolet, and gold.",
        .border = 0xFF44CC,
        .accent = 0xFFCC33,
        .secondary = 0xFF77DD,
        .text = 0xFFE8FA,
        .muted = 0x8A5599,
        .highlight_fg = 0x220028,
        .highlight_bg = 0xFF44CC,
        .bar_filled = 0xFFCC33,
        .bar_empty = 0x442055,
        .hex_primary = "#FF44CC",
        .hex_accent = "#FFCC33",
        .hex_muted = "#8A5599",
    },
    .{
        .name = "Nord Frost",
        .short_name = "Nord Frost",
        .tagline = "Calm arctic palette inspired by polar twilight.",
        .border = 0x81A1C1,
        .accent = 0x88C0D0,
        .secondary = 0xA3BE8C,
        .text = 0xECEFF4,
        .muted = 0x616E88,
        .highlight_fg = 0x2E3440,
        .highlight_bg = 0x88C0D0,
        .bar_filled = 0x88C0D0,
        .bar_empty = 0x3B4252,
        .hex_primary = "#88C0D0",
        .hex_accent = "#A3BE8C",
        .hex_muted = "#616E88",
    },
    .{
        .name = "Dracula",
        .short_name = "Dracula",
        .tagline = "Vibrant violet, neon mint, and crisp vampire contrast.",
        .border = 0xBD93F9,
        .accent = 0x50FA7B,
        .secondary = 0xFF79C6,
        .text = 0xF8F8F2,
        .muted = 0x6272A4,
        .highlight_fg = 0x282A36,
        .highlight_bg = 0xBD93F9,
        .bar_filled = 0x50FA7B,
        .bar_empty = 0x44475A,
        .hex_primary = "#BD93F9",
        .hex_accent = "#50FA7B",
        .hex_muted = "#6272A4",
    },
    .{
        .name = "Gruvbox Warm",
        .short_name = "Gruvbox Warm",
        .tagline = "Earthy retro groove with burnt orange and mustard gold.",
        .border = 0xFE8019,
        .accent = 0xFABD2F,
        .secondary = 0xB8BB26,
        .text = 0xEBDBB2,
        .muted = 0x928374,
        .highlight_fg = 0x282828,
        .highlight_bg = 0xFABD2F,
        .bar_filled = 0xFE8019,
        .bar_empty = 0x504945,
        .hex_primary = "#FE8019",
        .hex_accent = "#FABD2F",
        .hex_muted = "#928374",
    },
    .{
        .name = "Tokyo Night",
        .short_name = "Tokyo Night",
        .tagline = "Midnight neon indigo and serene rain-washed teal.",
        .border = 0x7AA2F7,
        .accent = 0x73DACA,
        .secondary = 0xBB9AF7,
        .text = 0xC0CAF5,
        .muted = 0x565F89,
        .highlight_fg = 0x1A1B26,
        .highlight_bg = 0x7AA2F7,
        .bar_filled = 0x73DACA,
        .bar_empty = 0x292E42,
        .hex_primary = "#7AA2F7",
        .hex_accent = "#73DACA",
        .hex_muted = "#565F89",
    },
    .{
        .name = "Solarized Dark",
        .short_name = "Solarized Dark",
        .tagline = "Precision-engineered Lab color harmony for long sessions.",
        .border = 0x2AA198,
        .accent = 0xB58900,
        .secondary = 0x268BD2,
        .text = 0x93A1A1,
        .muted = 0x586E75,
        .highlight_fg = 0x002B36,
        .highlight_bg = 0x2AA198,
        .bar_filled = 0x2AA198,
        .bar_empty = 0x073642,
        .hex_primary = "#2AA198",
        .hex_accent = "#B58900",
        .hex_muted = "#586E75",
    },
};

const theme_names = blk: {
    var names: [themes.len][]const u8 = undefined;
    for (themes, 0..) |t, i| {
        names[i] = t.short_name;
    }
    break :blk names;
};

/// Draggable vertical sizer handle between the theme list and preview pane.
const VerticalSizer = struct {
    dragging: bool = false,
    accent: u32 = 0x33FF88,
    muted: u32 = 0x4E8866,

    pub fn localWidget(self: *const VerticalSizer) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = getWidth,
            .getPreferredHeightFn = null,
            .viewFn = render,
        };
    }

    pub fn node(self: *const VerticalSizer) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .fixed = 1 }, .h = .{ .grow = .{} } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    fn getWidth(_: *anyopaque) u16 {
        return 1;
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: std.mem.Allocator) ![]DrawCommand {
        const self: *const VerticalSizer = @ptrCast(@alignCast(ptr));
        var cmds: std.ArrayList(DrawCommand) = .empty;
        errdefer cmds.deinit(allocator);

        if (size.w == 0 or size.h == 0) return cmds.toOwnedSlice(allocator);

        const style: Style = if (self.dragging)
            .{ .fg = .{ .rgb = self.accent }, .bold = true }
        else
            .{ .fg = .{ .rgb = self.muted } };

        try cmds.append(allocator, .{ .set_style = style });
        const mid = size.h / 2;
        var y: u16 = 0;
        while (y < size.h) : (y += 1) {
            try cmds.append(allocator, .{ .move_cursor = .{ .x = 0, .y = y } });
            const glyph: []const u8 = if (self.dragging)
                "┃"
            else if (y == mid or y + 1 == mid or y == mid + 1)
                "┃"
            else
                "│";
            try cmds.append(allocator, .{ .draw_text = .{ .text = glyph } });
        }
        try cmds.append(allocator, .reset_attributes);
        return cmds.toOwnedSlice(allocator);
    }
};

/// Right-hand themed preview pane rendering markdown-ish prose, a styled table,
/// and sample input/button/progress controls in the currently selected theme.
const ThemePreview = struct {
    theme: Theme,
    ratio: f32,
    sample_text: []const u8,

    pub fn localWidget(self: *const ThemePreview) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = null,
            .getPreferredHeightFn = null,
            .viewFn = render,
        };
    }

    pub fn node(self: *const ThemePreview) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    fn clip(text: []const u8, max_w: usize) []const u8 {
        if (max_w == 0) return "";
        var cols: usize = 0;
        var i: usize = 0;
        while (i < text.len and cols < max_w) {
            const len = std.unicode.utf8ByteSequenceLength(text[i]) catch 1;
            if (i + len > text.len) break;
            i += len;
            cols += 1;
        }
        return text[0..i];
    }

    fn drawStyledLine(
        cmds: *std.ArrayList(DrawCommand),
        allocator: std.mem.Allocator,
        y: u16,
        max_w: u16,
        style: Style,
        text: []const u8,
    ) !void {
        try cmds.append(allocator, .{ .move_cursor = .{ .x = 0, .y = y } });
        try cmds.append(allocator, .{ .set_style = style });
        try cmds.append(allocator, .{ .draw_text = .{ .text = clip(text, max_w) } });
        try cmds.append(allocator, .reset_attributes);
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: std.mem.Allocator) ![]DrawCommand {
        const self: *const ThemePreview = @ptrCast(@alignCast(ptr));
        const th = self.theme;
        var cmds: std.ArrayList(DrawCommand) = .empty;
        errdefer cmds.deinit(allocator);

        if (size.w < 6 or size.h < 2) return cmds.toOwnedSlice(allocator);

        var row: u16 = 0;

        // Markdown-ish Heading
        if (row < size.h) {
            const heading = try std.fmt.allocPrint(allocator, "# {s}", .{th.name});
            try drawStyledLine(&cmds, allocator, row, size.w, .{
                .fg = .{ .rgb = th.accent },
                .bold = true,
                .underline = true,
            }, heading);
            row += 1;
        }

        // Blockquote tagline
        if (row < size.h) {
            const quote = try std.fmt.allocPrint(allocator, "▌ {s}", .{th.tagline});
            try drawStyledLine(&cmds, allocator, row, size.w, .{
                .fg = .{ .rgb = th.secondary },
                .italic = true,
            }, quote);
            row += 2;
        }

        // Markdown bullets
        if (row < size.h) {
            try drawStyledLine(&cmds, allocator, row, size.w, .{
                .fg = .{ .rgb = th.text },
                .bold = true,
            }, "## Highlights");
            row += 1;
        }
        if (row < size.h) {
            try drawStyledLine(&cmds, allocator, row, size.w, .{ .fg = .{ .rgb = th.text } }, "• TrueColor 24-bit RGB + SGR bold/italic/underline");
            row += 1;
        }
        if (row < size.h) {
            try drawStyledLine(&cmds, allocator, row, size.w, .{ .fg = .{ .rgb = th.text } }, "• Drag the vertical sizer │ or press [ / ] to resize");
            row += 2;
        }

        // Formatted Table
        if (row < size.h) {
            try drawStyledLine(&cmds, allocator, row, size.w, .{
                .fg = .{ .rgb = th.highlight_fg },
                .bg = .{ .rgb = th.highlight_bg },
                .bold = true,
            }, " Token        │ Hex     │ Preview                    ");
            row += 1;
        }
        if (row < size.h) {
            try drawStyledLine(&cmds, allocator, row, size.w, .{ .fg = .{ .rgb = th.muted } }, "──────────────┼─────────┼────────────────────────────");
            row += 1;
        }
        if (row < size.h) {
            const line = try std.fmt.allocPrint(allocator, " Primary      │ {s} │ ████ Active border & focus", .{th.hex_primary});
            try drawStyledLine(&cmds, allocator, row, size.w, .{ .fg = .{ .rgb = th.border } }, line);
            row += 1;
        }
        if (row < size.h) {
            const line = try std.fmt.allocPrint(allocator, " Accent       │ {s} │ ████ Headings & buttons", .{th.hex_accent});
            try drawStyledLine(&cmds, allocator, row, size.w, .{ .fg = .{ .rgb = th.accent } }, line);
            row += 1;
        }
        if (row < size.h) {
            const line = try std.fmt.allocPrint(allocator, " Muted        │ {s} │ ████ Hints & dividers", .{th.hex_muted});
            try drawStyledLine(&cmds, allocator, row, size.w, .{ .fg = .{ .rgb = th.muted } }, line);
            row += 2;
        }

        // Sample Input + Button + Progress widget preview
        if (row < size.h) {
            const input_line = try std.fmt.allocPrint(allocator, "Input: [ {s}▌ ]", .{
                if (self.sample_text.len > 0) self.sample_text else "hello phosphor",
            });
            try drawStyledLine(&cmds, allocator, row, size.w, .{
                .fg = .{ .rgb = th.text },
                .bold = true,
            }, input_line);
            row += 2;
        }
        if (row < size.h) {
            try cmds.append(allocator, .{ .move_cursor = .{ .x = 0, .y = row } });
            try cmds.append(allocator, .{ .set_style = .{
                .fg = .{ .rgb = th.highlight_fg },
                .bg = .{ .rgb = th.highlight_bg },
                .bold = true,
            } });
            try cmds.append(allocator, .{ .draw_text = .{ .text = clip(" [ Apply Theme ] ", size.w) } });
            try cmds.append(allocator, .reset_attributes);
            if (size.w > 20) {
                try cmds.append(allocator, .{ .set_style = .{ .fg = .{ .rgb = th.secondary } } });
                try cmds.append(allocator, .{ .draw_text = .{ .text = clip("   [ Secondary ]", size.w - 17) } });
                try cmds.append(allocator, .reset_attributes);
            }
            row += 2;
        }
        if (row < size.h) {
            const pct: u8 = @intFromFloat(@round(std.math.clamp(self.ratio, 0.0, 1.0) * 100.0));
            const bar_w: usize = if (size.w > 16) @min(@as(usize, size.w - 14), 28) else 6;
            const filled: usize = @intFromFloat(@round(std.math.clamp(self.ratio, 0.0, 1.0) * @as(f32, @floatFromInt(bar_w))));
            const empty = bar_w - filled;

            try cmds.append(allocator, .{ .move_cursor = .{ .x = 0, .y = row } });
            try cmds.append(allocator, .{ .set_style = .{ .fg = .{ .rgb = th.muted } } });
            try cmds.append(allocator, .{ .draw_text = .{ .text = "Charge " } });
            try cmds.append(allocator, .{ .set_style = .{ .fg = .{ .rgb = th.bar_filled } } });
            for (0..filled) |_| {
                try cmds.append(allocator, .{ .draw_text = .{ .text = "█" } });
            }
            try cmds.append(allocator, .{ .set_style = .{ .fg = .{ .rgb = th.bar_empty } } });
            for (0..empty) |_| {
                try cmds.append(allocator, .{ .draw_text = .{ .text = "░" } });
            }
            const pct_str = try std.fmt.allocPrint(allocator, " {d: >3}%", .{pct});
            try cmds.append(allocator, .{ .set_style = .{ .fg = .{ .rgb = th.accent }, .bold = true } });
            try cmds.append(allocator, .{ .draw_text = .{ .text = pct_str } });
            try cmds.append(allocator, .reset_attributes);
        }

        return cmds.toOwnedSlice(allocator);
    }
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
    split_col: u16 = 28,
    dragging_sizer: bool = false,
    last_submitted: std.ArrayList(u8) = .empty,
    last_mouse: ?MouseEvent = null,

    pub fn initModel(allocator: std.mem.Allocator) Model {
        var m = Model{
            .allocator = allocator,
            .tabs = Tabs.init(&tab_labels, .{
                .wrap = true,
            }),
            .input = TextInput.init(allocator, .{
                .placeholder = "Type a message and press Enter...",
                .focused = true,
            }),
            .boost_btn = Button.init("+10% Progress", .{}),
            .reset_btn = Button.init("Reset", .{}),
            .list = List.init(&theme_names, .{
                .page_size = 8,
            }),
            .progress = ProgressBar.init(.{
                .ratio = 0.35,
                .label = "Phosphor Charge",
            }),
            .spinner = Spinner.init(.{
                .kind = .braille,
                .label = "CRT electron beam active",
            }),
        };
        m.applyTheme();
        return m;
    }

    pub fn deinit(self: *Model) void {
        self.input.deinit();
        self.last_submitted.deinit(self.allocator);
    }

    pub fn currentTheme(self: *const Model) Theme {
        const idx = @min(self.list.selected, themes.len - 1);
        return themes[idx];
    }

    fn applyTheme(self: *Model) void {
        const th = self.currentTheme();
        self.tabs.active_style = .{
            .fg = .{ .rgb = th.accent },
            .bold = true,
            .underline = true,
        };
        self.tabs.inactive_style = .{
            .fg = .{ .rgb = th.muted },
            .dim = true,
        };
        self.input.focused_style = .{
            .fg = .{ .rgb = th.text },
            .bold = true,
        };
        self.boost_btn.style = .{ .fg = .{ .rgb = th.accent } };
        self.boost_btn.focused_style = .{
            .fg = .{ .rgb = th.highlight_fg },
            .bg = .{ .rgb = th.highlight_bg },
            .bold = true,
        };
        self.reset_btn.style = .{ .fg = .{ .rgb = th.secondary } };
        self.reset_btn.focused_style = .{
            .fg = .{ .rgb = th.highlight_fg },
            .bg = .{ .rgb = th.secondary },
            .bold = true,
        };
        self.list.style = .{ .fg = .{ .rgb = th.text } };
        self.list.highlight_style = .{
            .fg = .{ .rgb = th.highlight_fg },
            .bg = .{ .rgb = th.highlight_bg },
            .bold = true,
        };
        self.progress.filled_style = .{ .fg = .{ .rgb = th.bar_filled } };
        self.progress.empty_style = .{ .fg = .{ .rgb = th.bar_empty } };
        self.spinner.style = .{ .fg = .{ .rgb = th.accent }, .bold = true };
    }

    fn clampSplit(self: *Model, desired: u16) u16 {
        const w: u16 = @intCast(@min(self.size.w, 65535));
        if (w < 30) return @max(w / 2, 10);
        const min_left: u16 = 16;
        const max_left: u16 = w -| 20;
        return std.math.clamp(desired, min_left, max_left);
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
            model.split_col = model.clampSplit(model.split_col);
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

            // Active sizer drag takes priority
            if (model.dragging_sizer) {
                if (ev.kind == .release) {
                    model.dragging_sizer = false;
                } else if (ev.kind == .drag or ev.kind == .move) {
                    model.split_col = model.clampSplit(ev.x);
                }
                return .none;
            }

            if (ev.kind == .scroll) {
                // Natural scroll direction: wheel_down moves down/increases, wheel_up moves up/decreases
                if (model.tabs.active == 1) {
                    _ = model.list.handleKey(if (ev.button == .wheel_up) .down else .up);
                    model.applyTheme();
                } else {
                    const delta: f32 = if (ev.button == .wheel_up) -0.05 else 0.05;
                    model.progress.setRatio(model.progress.ratio + delta);
                }
            } else if (ev.kind == .press and ev.button == .left) {
                // Click on tab bar (row 2) switches tabs based on x coordinate
                if (ev.y == 2) {
                    if (ev.x < 12) {
                        model.tabs.active = 0;
                    } else if (ev.x < 24) {
                        model.tabs.active = 1;
                    } else if (ev.x < 38) {
                        model.tabs.active = 2;
                    }
                    model.syncFocus();
                } else if (model.tabs.active == 0) {
                    // Clicking in the button row activates the buttons
                    if (ev.y >= 8 and ev.y <= 11) {
                        if (ev.x < 22) {
                            model.focus = .boost_btn;
                            model.syncFocus();
                            return .{ .dispatch = .boost_progress };
                        } else if (ev.x < 64) {
                            model.focus = .reset_btn;
                            model.syncFocus();
                            return .{ .dispatch = .reset_progress };
                        }
                    } else if (ev.y >= 4 and ev.y <= 7) {
                        model.focus = .input;
                        model.syncFocus();
                    }
                } else if (model.tabs.active == 1) {
                    // Grab vertical sizer if clicked within ±1 col of split_col
                    const diff = if (ev.x >= model.split_col) ev.x - model.split_col else model.split_col - ev.x;
                    if (ev.y >= 4 and diff <= 1) {
                        model.dragging_sizer = true;
                        return .none;
                    }
                    // Clicking an item row in the left list selects that theme
                    if (ev.x < model.split_col and ev.y >= 5) {
                        const rel_row = ev.y - 5;
                        const idx = model.list.scroll_offset + rel_row;
                        if (idx < model.list.items.len) {
                            model.list.selected = idx;
                            model.applyTheme();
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

            // Quick shortcuts when not typing in TextInput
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
                        '+', '=' => return .{ .dispatch = .boost_progress },
                        '-', '_' => {
                            model.progress.setRatio(model.progress.ratio - 0.10);
                            return .none;
                        },
                        '[' => {
                            if (model.tabs.active == 1) {
                                model.split_col = model.clampSplit(model.split_col -| 3);
                                return .none;
                            }
                        },
                        ']' => {
                            if (model.tabs.active == 1) {
                                model.split_col = model.clampSplit(model.split_col +| 3);
                                return .none;
                            }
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
                    model.applyTheme();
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
    const th = model.currentTheme();
    const right_hdr = if (model.last_mouse) |m|
        std.fmt.allocPrint(ui.ally, "{s} | mouse({d},{d}) {d}x{d}", .{ th.short_name, m.x, m.y, model.size.w, model.size.h }) catch "??x??"
    else
        std.fmt.allocPrint(ui.ally, "{s} | {d}x{d}", .{ th.short_name, model.size.w, model.size.h }) catch "??x??";

    const header = ui.justified("Phosphor Widgets Showcase (Zig 0.17.1)", right_hdr);

    const body = switch (model.tabs.active) {
        0 => buildControlsTab(model, ui),
        1 => buildThemesTab(model, ui),
        else => buildProgressTab(model, ui),
    };

    const mouse_status = if (model.last_mouse) |m|
        std.fmt.allocPrint(ui.ally, "Mouse: {s} {s} @ ({d},{d}) | Split: {d} | Clicks: {d}", .{
            @tagName(m.kind),
            @tagName(m.button),
            m.x,
            m.y,
            model.split_col,
            model.click_count,
        }) catch ""
    else
        std.fmt.allocPrint(ui.ally, "Mouse: click/scroll or drag │ sizer | Split: {d} | Clicks: {d}", .{
            model.split_col,
            model.click_count,
        }) catch "";

    return ui.vbox(.{
        header,
        ui.separator(),
        ui.widget(&model.tabs),
        ui.separator(),
        body,
        ui.separator(),
        ui.text(mouse_status),
        ui.text("Tab: focus | Esc/1-3/Arrows: tabs | [/] or drag │: split | =/+/-: charge | Ctrl+C/q: quit"),
    });
}

fn buildControlsTab(model: *Model, ui: *Ui) LayoutNode {
    const th = model.currentTheme();
    const input_inner = ui.ally.create(LayoutNode) catch @panic("OOM");
    input_inner.* = ui.widget(&model.input);

    const input_box = ui.ally.create(Box) catch @panic("OOM");
    input_box.* = Box.init(input_inner, .{
        .border = .rounded,
        .title = "TextInput (Enter to submit, Esc/Tab to switch focus)",
        .padding = Padding.xy(0, 1),
        .style = .{ .fg = .{ .rgb = th.border } },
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

fn buildThemesTab(model: *Model, ui: *Ui) LayoutNode {
    const th = model.currentTheme();
    const left_w = model.clampSplit(model.split_col);

    // Left pane: scrollable theme list
    const list_inner = ui.ally.create(LayoutNode) catch @panic("OOM");
    list_inner.* = ui.widgetGrow(&model.list);

    const list_box = ui.ally.create(Box) catch @panic("OOM");
    list_box.* = Box.init(list_inner, .{
        .border = .double,
        .title = "Themes (↑/↓/Wheel)",
        .padding = Padding.xy(0, 1),
        .style = .{ .fg = .{ .rgb = th.border } },
    });

    // Middle: draggable vertical sizer
    const sizer = ui.ally.create(VerticalSizer) catch @panic("OOM");
    sizer.* = .{
        .dragging = model.dragging_sizer,
        .accent = th.accent,
        .muted = th.muted,
    };

    // Right pane: live themed preview (markdown, table, input, buttons, progress)
    const preview = ui.ally.create(ThemePreview) catch @panic("OOM");
    preview.* = .{
        .theme = th,
        .ratio = model.progress.ratio,
        .sample_text = model.last_submitted.items,
    };

    const preview_inner = ui.ally.create(LayoutNode) catch @panic("OOM");
    preview_inner.* = preview.node();

    const preview_title = std.fmt.allocPrint(ui.ally, "Preview: {s}", .{th.name}) catch "Preview";
    const preview_box = ui.ally.create(Box) catch @panic("OOM");
    preview_box.* = Box.init(preview_inner, .{
        .border = .rounded,
        .title = preview_title,
        .padding = Padding.xy(0, 1),
        .style = .{ .fg = .{ .rgb = th.border } },
        .title_style = .{ .fg = .{ .rgb = th.accent }, .bold = true },
    });

    return ui.hbox(.{
        list_box.nodeSized(.{ .w = .{ .fixed = left_w }, .h = .{ .grow = .{} } }),
        sizer.node(),
        preview_box.node(),
    });
}

fn buildProgressTab(model: *Model, ui: *Ui) LayoutNode {
    const th = model.currentTheme();
    const inner = ui.ally.create(LayoutNode) catch @panic("OOM");
    inner.* = ui.vbox(.{
        ui.widget(&model.spinner),
        ui.text(""),
        ui.widget(&model.progress),
        ui.text(""),
        ui.text("Use =/+/- or Up/Down or Mouse Wheel to adjust charge."),
    });

    const box = ui.ally.create(Box) catch @panic("OOM");
    box.* = Box.init(inner, .{
        .border = .heavy,
        .title = "Live Animation & Progress",
        .padding = Padding.all(1),
        .style = .{ .fg = .{ .rgb = th.border } },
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

test "widgets_demo: controls, =/+/-, theme explorer split pane, sizer drag, mouse scroll" {
    var t = try phosphor.TestApp(@This()).init(std.testing.allocator, .{
        .width = 90,
        .height = 28,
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

    // Tab to +10% button and press Enter, then '=' key also boosts
    try t.sendKey(.tab);
    try t.sendKey(.enter);
    try std.testing.expectEqual(@as(u32, 1), t.model.click_count);
    try t.sendKey(.{ .char = '=' });
    try std.testing.expectEqual(@as(u32, 2), t.model.click_count);
    try std.testing.expect(t.containsText("55%"));

    // Switch to Themes tab via mouse click on tab bar (row 2, x=16)
    try t.sendMouse(.{ .x = 16, .y = 2, .button = .left, .kind = .press });
    try std.testing.expectEqual(@as(usize, 1), t.model.tabs.active);
    try std.testing.expect(t.containsText("Preview: P1 Green Phosphor"));
    try std.testing.expect(t.containsText("Highlights"));

    // Scroll list down with natural wheel_up -> advances to P3 Amber Phosphor & updates preview
    try t.sendMouse(.{ .x = 10, .y = 6, .button = .wheel_up, .kind = .scroll });
    try std.testing.expectEqual(@as(usize, 1), t.model.list.selected);
    try std.testing.expect(t.containsText("Preview: P3 Amber Phosphor"));

    // Drag vertical sizer from split_col (28) to 38
    try t.sendMouse(.{ .x = 28, .y = 10, .button = .left, .kind = .press });
    try std.testing.expect(t.model.dragging_sizer);
    try t.sendMouse(.{ .x = 38, .y = 10, .button = .left, .kind = .drag });
    try t.sendMouse(.{ .x = 38, .y = 10, .button = .left, .kind = .release });
    try std.testing.expect(!t.model.dragging_sizer);
    try std.testing.expectEqual(@as(u16, 38), t.model.split_col);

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
