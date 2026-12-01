//! Phosphor Widgets Showcase — interactive TEA demo with 24-bit RGB styling,
//! layout-driven HitMap mouse handling (zero hardcoded coordinates), word-wrapping
//! & reflowing table cells, sleek rounded shared-border SplitPane, SGR 1006 mouse,
//! and deterministic TestApp coverage.
const std = @import("std");
const phosphor = @import("phosphor");

const App = phosphor.App;
const Effect = phosphor.Effect;
const Subs = phosphor.Subs;
const Ui = phosphor.Ui;
const LayoutNode = phosphor.LayoutNode;
const LocalWidgetVTable = phosphor.LocalWidgetVTable;
const LayoutSize = phosphor.LayoutSize;
const Rect = phosphor.Rect;
const RenderResult = phosphor.RenderResult;
const WidgetPosition = phosphor.WidgetPosition;
const DrawCommand = phosphor.DrawCommand;
const Size = phosphor.Size;
const Key = phosphor.Key;
const MouseEvent = phosphor.MouseEvent;
const Style = phosphor.Style;
const Padding = phosphor.Padding;

const Tabs = phosphor.Tabs;
const Box = phosphor.Box;
const TextInput = phosphor.TextInput;
const Button = phosphor.Button;
const List = phosphor.List;
const ProgressBar = phosphor.ProgressBar;
const Spinner = phosphor.Spinner;

const tab_labels = [_][]const u8{ "Controls", "Themes", "Progress" };

const Theme = struct {
    name: []const u8,
    short_name: []const u8,
    tagline: []const u8,
    border: u32,
    accent: u32,
    secondary: u32,
    text: u32,
    muted: u32,
    surface_hover: u32,
    surface_active: u32,
    bar_filled: u32,
    bar_empty: u32,
    hex_primary: []const u8,
    hex_accent: []const u8,
    hex_muted: []const u8,
};

const themes = [_]Theme{
    .{
        .name = "Green Phosphor",
        .short_name = "Green Phosphor",
        .tagline = "Classic oscilloscope CRT glow with crisp emerald luminance.",
        .border = 0x26583E,
        .accent = 0x33FF88,
        .secondary = 0x88E8B0,
        .text = 0xD8F8E6,
        .muted = 0x568068,
        .surface_hover = 0x1A1A1A,
        .surface_active = 0x242424,
        .bar_filled = 0x33FF88,
        .bar_empty = 0x1A3324,
        .hex_primary = "#33FF88",
        .hex_accent = "#88E8B0",
        .hex_muted = "#568068",
    },
    .{
        .name = "Amber Phosphor",
        .short_name = "Amber Phosphor",
        .tagline = "Warm vintage terminal amber easy on late-night eyes.",
        .border = 0x6B481E,
        .accent = 0xFFBB33,
        .secondary = 0xF0CE78,
        .text = 0xF8EBD0,
        .muted = 0x8F6D42,
        .surface_hover = 0x1A1A1A,
        .surface_active = 0x242424,
        .bar_filled = 0xFFAA22,
        .bar_empty = 0x382610,
        .hex_primary = "#FFBB33",
        .hex_accent = "#F0CE78",
        .hex_muted = "#8F6D42",
    },
    .{
        .name = "Monochrome White",
        .short_name = "Monochrome White",
        .tagline = "High-contrast studio CRT white with cool slate grays.",
        .border = 0x4A5564,
        .accent = 0xF0F6FC,
        .secondary = 0xBCC8D6,
        .text = 0xDFE8F2,
        .muted = 0x6E7B8B,
        .surface_hover = 0x1A1A1A,
        .surface_active = 0x262626,
        .bar_filled = 0xE2ECF5,
        .bar_empty = 0x2A323C,
        .hex_primary = "#F0F6FC",
        .hex_accent = "#BCC8D6",
        .hex_muted = "#6E7B8B",
    },
    .{
        .name = "Cyberpunk Cyan",
        .short_name = "Cyberpunk Cyan",
        .tagline = "Electric neon cyan paired with razor-sharp magenta.",
        .border = 0x1C5D70,
        .accent = 0x00E5FF,
        .secondary = 0xFF4D94,
        .text = 0xDCF6FC,
        .muted = 0x4C7685,
        .surface_hover = 0x181818,
        .surface_active = 0x242424,
        .bar_filled = 0xFF4D94,
        .bar_empty = 0x1C323E,
        .hex_primary = "#00E5FF",
        .hex_accent = "#FF4D94",
        .hex_muted = "#4C7685",
    },
    .{
        .name = "Synthwave Sunset",
        .short_name = "Synthwave Sunset",
        .tagline = "80s outrun horizon: hot pink, ultraviolet, and gold.",
        .border = 0x6A326E,
        .accent = 0xFF66CC,
        .secondary = 0xFFD166,
        .text = 0xF8E4F4,
        .muted = 0x8D6196,
        .surface_hover = 0x1C1C1C,
        .surface_active = 0x282828,
        .bar_filled = 0xFFD166,
        .bar_empty = 0x361E42,
        .hex_primary = "#FF66CC",
        .hex_accent = "#FFD166",
        .hex_muted = "#8D6196",
    },
    .{
        .name = "Nord Frost",
        .short_name = "Nord Frost",
        .tagline = "Calm arctic palette inspired by polar twilight.",
        .border = 0x434C5E,
        .accent = 0x88C0D0,
        .secondary = 0xA3BE8C,
        .text = 0xE5E9F0,
        .muted = 0x67748C,
        .surface_hover = 0x1C1C1C,
        .surface_active = 0x262626,
        .bar_filled = 0x88C0D0,
        .bar_empty = 0x333B4A,
        .hex_primary = "#88C0D0",
        .hex_accent = "#A3BE8C",
        .hex_muted = "#67748C",
    },
    .{
        .name = "Dracula",
        .short_name = "Dracula",
        .tagline = "Vibrant violet, neon mint, and crisp vampire contrast.",
        .border = 0x524873,
        .accent = 0xBD93F9,
        .secondary = 0x50FA7B,
        .text = 0xF4F4EE,
        .muted = 0x6D78A3,
        .surface_hover = 0x1C1C1C,
        .surface_active = 0x262626,
        .bar_filled = 0x50FA7B,
        .bar_empty = 0x36394D,
        .hex_primary = "#BD93F9",
        .hex_accent = "#50FA7B",
        .hex_muted = "#6D78A3",
    },
    .{
        .name = "Gruvbox Warm",
        .short_name = "Gruvbox Warm",
        .tagline = "Earthy retro groove with burnt orange and mustard gold.",
        .border = 0x665C54,
        .accent = 0xFABD2F,
        .secondary = 0xFE8019,
        .text = 0xEBDBB2,
        .muted = 0x928374,
        .surface_hover = 0x1E1E1E,
        .surface_active = 0x2A2A2A,
        .bar_filled = 0xFE8019,
        .bar_empty = 0x3C3836,
        .hex_primary = "#FABD2F",
        .hex_accent = "#FE8019",
        .hex_muted = "#928374",
    },
    .{
        .name = "Tokyo Night",
        .short_name = "Tokyo Night",
        .tagline = "Midnight neon indigo and serene rain-washed teal.",
        .border = 0x3B4261,
        .accent = 0x7AA2F7,
        .secondary = 0x73DACA,
        .text = 0xC0CAF5,
        .muted = 0x5E6894,
        .surface_hover = 0x1A1A1A,
        .surface_active = 0x262626,
        .bar_filled = 0x73DACA,
        .bar_empty = 0x262B42,
        .hex_primary = "#7AA2F7",
        .hex_accent = "#73DACA",
        .hex_muted = "#5E6894",
    },
    .{
        .name = "Solarized Dark",
        .short_name = "Solarized Dark",
        .tagline = "Precision-engineered Lab color harmony for long sessions.",
        .border = 0x26525C,
        .accent = 0x2AA198,
        .secondary = 0xB58900,
        .text = 0xA8B8B8,
        .muted = 0x586E75,
        .surface_hover = 0x1A1A1A,
        .surface_active = 0x242424,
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

fn sliceToCols(str: []const u8, max_cols: usize) struct { slice: []const u8, cols: usize } {
    var bytes: usize = 0;
    var cols: usize = 0;
    while (bytes < str.len and cols < max_cols) {
        const cp_len = std.unicode.utf8ByteSequenceLength(str[bytes]) catch 1;
        if (bytes + cp_len > str.len) break;
        bytes += cp_len;
        cols += 1;
    }
    return .{ .slice = str[0..bytes], .cols = cols };
}

fn appendRepeated(buf: *std.ArrayList(u8), allocator: std.mem.Allocator, glyph: []const u8, count: usize) !void {
    for (0..count) |_| {
        try buf.appendSlice(allocator, glyph);
    }
}

/// Sleek single-line rounded SplitPane sharing ONE continuous vertical divider (`┬`/`│`/`┴`)
/// between left and right panes. Bubbles up child `widget_positions` + registers the sizer
/// hit region so mouse handling uses `phosphor.hitMap()` with zero hardcoded coordinates.
const SplitPane = struct {
    left: *const LayoutNode,
    right: *const LayoutNode,
    sizer_id: *const anyopaque,
    left_title: []const u8,
    right_title: []const u8,
    split_col: u16,
    border_style: Style,
    title_style: Style,
    divider_style: Style,

    pub fn localWidget(self: *const SplitPane) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = null,
            .getPreferredHeightFn = null,
            .viewFn = render,
            .renderWithPositionsFn = renderWithPositions,
        };
    }

    pub fn node(self: *const SplitPane) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    fn emitTopSegment(
        cmds: *std.ArrayList(DrawCommand),
        allocator: std.mem.Allocator,
        start_x: u16,
        span: usize,
        title: []const u8,
        border_style: Style,
        title_style: Style,
    ) !void {
        if (span == 0) return;
        try cmds.append(allocator, .{ .move_cursor = .{ .x = start_x, .y = 0 } });
        if (title.len > 0 and span >= 4) {
            const shown = sliceToCols(title, span - 3);
            try cmds.append(allocator, .{ .set_style = border_style });
            try cmds.append(allocator, .{ .draw_text = .{ .text = "─ " } });
            try cmds.append(allocator, .{ .set_style = title_style });
            try cmds.append(allocator, .{ .draw_text = .{ .text = shown.slice } });
            var rem_buf: std.ArrayList(u8) = .empty;
            try rem_buf.append(allocator, ' ');
            const used = 2 + shown.cols + 1;
            try appendRepeated(&rem_buf, allocator, "─", span -| used);
            try cmds.append(allocator, .{ .set_style = border_style });
            try cmds.append(allocator, .{ .draw_text = .{ .text = try rem_buf.toOwnedSlice(allocator) } });
        } else {
            var seg: std.ArrayList(u8) = .empty;
            try appendRepeated(&seg, allocator, "─", span);
            try cmds.append(allocator, .{ .set_style = border_style });
            try cmds.append(allocator, .{ .draw_text = .{ .text = try seg.toOwnedSlice(allocator) } });
        }
        try cmds.append(allocator, .reset_attributes);
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: std.mem.Allocator) ![]DrawCommand {
        const res = try renderWithPositions(ptr, size, allocator);
        allocator.free(res.widget_positions);
        return res.commands;
    }

    fn renderWithPositions(ptr: *anyopaque, size: LayoutSize, allocator: std.mem.Allocator) !RenderResult {
        const self: *const SplitPane = @ptrCast(@alignCast(ptr));
        var cmds: std.ArrayList(DrawCommand) = .empty;
        errdefer cmds.deinit(allocator);
        var positions: std.ArrayList(WidgetPosition) = .empty;
        errdefer positions.deinit(allocator);

        if (size.w < 10 or size.h < 3) {
            return .{
                .commands = try cmds.toOwnedSlice(allocator),
                .widget_positions = try positions.toOwnedSlice(allocator),
            };
        }

        const div_x: u16 = std.math.clamp(self.split_col, 4, size.w - 5);
        const left_span: usize = div_x - 1;
        const right_span: usize = (size.w - 1) - (div_x + 1);

        // Register 3-column grab target centered on the shared divider for HitMap
        try positions.append(allocator, .{
            .widget_ptr = @constCast(self.sizer_id),
            .bounds = .{ .x = div_x -| 1, .y = 0, .w = 3, .h = size.h },
        });

        // Top border: ╭─ left_title ───┬─ right_title ───╮
        try cmds.append(allocator, .{ .move_cursor = .{ .x = 0, .y = 0 } });
        try cmds.append(allocator, .{ .set_style = self.border_style });
        try cmds.append(allocator, .{ .draw_text = .{ .text = "╭" } });
        try emitTopSegment(&cmds, allocator, 1, left_span, self.left_title, self.border_style, self.title_style);

        try cmds.append(allocator, .{ .move_cursor = .{ .x = div_x, .y = 0 } });
        try cmds.append(allocator, .{ .set_style = self.divider_style });
        try cmds.append(allocator, .{ .draw_text = .{ .text = "┬" } });

        try emitTopSegment(&cmds, allocator, div_x + 1, right_span, self.right_title, self.border_style, self.title_style);

        try cmds.append(allocator, .{ .move_cursor = .{ .x = size.w - 1, .y = 0 } });
        try cmds.append(allocator, .{ .set_style = self.border_style });
        try cmds.append(allocator, .{ .draw_text = .{ .text = "╮" } });

        // Side borders & shared continuous vertical divider
        var y: u16 = 1;
        while (y < size.h - 1) : (y += 1) {
            try cmds.append(allocator, .{ .set_style = self.border_style });
            try cmds.append(allocator, .{ .move_cursor = .{ .x = 0, .y = y } });
            try cmds.append(allocator, .{ .draw_text = .{ .text = "│" } });
            try cmds.append(allocator, .{ .move_cursor = .{ .x = size.w - 1, .y = y } });
            try cmds.append(allocator, .{ .draw_text = .{ .text = "│" } });

            try cmds.append(allocator, .{ .set_style = self.divider_style });
            try cmds.append(allocator, .{ .move_cursor = .{ .x = div_x, .y = y } });
            try cmds.append(allocator, .{ .draw_text = .{ .text = "│" } });
        }

        // Bottom border: ╰───────────┴───────────────╯
        try cmds.append(allocator, .{ .set_style = self.border_style });
        try cmds.append(allocator, .{ .move_cursor = .{ .x = 0, .y = size.h - 1 } });
        var bot_left: std.ArrayList(u8) = .empty;
        try bot_left.appendSlice(allocator, "╰");
        try appendRepeated(&bot_left, allocator, "─", left_span);
        try cmds.append(allocator, .{ .draw_text = .{ .text = try bot_left.toOwnedSlice(allocator) } });

        try cmds.append(allocator, .{ .set_style = self.divider_style });
        try cmds.append(allocator, .{ .move_cursor = .{ .x = div_x, .y = size.h - 1 } });
        try cmds.append(allocator, .{ .draw_text = .{ .text = "┴" } });

        try cmds.append(allocator, .{ .set_style = self.border_style });
        try cmds.append(allocator, .{ .move_cursor = .{ .x = div_x + 1, .y = size.h - 1 } });
        var bot_right: std.ArrayList(u8) = .empty;
        try appendRepeated(&bot_right, allocator, "─", right_span);
        try bot_right.appendSlice(allocator, "╯");
        try cmds.append(allocator, .{ .draw_text = .{ .text = try bot_right.toOwnedSlice(allocator) } });
        try cmds.append(allocator, .reset_attributes);

        const inner_h: u16 = size.h - 2;
        if (left_span > 2 and inner_h > 0) {
            const left_bounds = Rect{
                .x = 2,
                .y = 1,
                .w = @intCast(left_span - 2),
                .h = inner_h,
            };
            const left_res = try phosphor.renderTreeWithPositions(self.left, left_bounds, allocator);
            defer allocator.free(left_res.commands);
            defer allocator.free(left_res.widget_positions);
            try cmds.appendSlice(allocator, left_res.commands);
            try positions.appendSlice(allocator, left_res.widget_positions);
        }

        if (right_span > 2 and inner_h > 0) {
            const right_bounds = Rect{
                .x = div_x + 2,
                .y = 1,
                .w = @intCast(right_span - 2),
                .h = inner_h,
            };
            const right_res = try phosphor.renderTreeWithPositions(self.right, right_bounds, allocator);
            defer allocator.free(right_res.commands);
            defer allocator.free(right_res.widget_positions);
            try cmds.appendSlice(allocator, right_res.commands);
            try positions.appendSlice(allocator, right_res.widget_positions);
        }

        return .{
            .commands = try cmds.toOwnedSlice(allocator),
            .widget_positions = try positions.toOwnedSlice(allocator),
        };
    }
};

/// Right-hand themed preview pane with dynamic word-wrapping & reflowing prose,
/// multi-line wrapped table cells, breathing input box, and layout-registered button bounds.
const ThemePreview = struct {
    theme: Theme,
    ratio: f32,
    sample_text: []const u8,
    primary_btn_id: *const anyopaque,
    secondary_btn_id: *const anyopaque,
    hover_primary_btn: bool = false,
    hover_secondary_btn: bool = false,

    pub fn localWidget(self: *const ThemePreview) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = null,
            .getPreferredHeightFn = null,
            .viewFn = render,
            .renderWithPositionsFn = renderWithPositions,
        };
    }

    pub fn node(self: *const ThemePreview) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    fn drawStyledLine(
        cmds: *std.ArrayList(DrawCommand),
        allocator: std.mem.Allocator,
        x: u16,
        y: u16,
        max_w: u16,
        style: Style,
        text: []const u8,
    ) !void {
        const clipped = sliceToCols(text, max_w);
        try cmds.append(allocator, .{ .move_cursor = .{ .x = x, .y = y } });
        try cmds.append(allocator, .{ .set_style = style });
        if (style.bg != null and clipped.cols < max_w) {
            const pad = max_w - clipped.cols;
            var buf = try allocator.alloc(u8, clipped.slice.len + pad);
            @memcpy(buf[0..clipped.slice.len], clipped.slice);
            @memset(buf[clipped.slice.len..], ' ');
            try cmds.append(allocator, .{ .draw_text = .{ .text = buf } });
        } else {
            try cmds.append(allocator, .{ .draw_text = .{ .text = clipped.slice } });
        }
        try cmds.append(allocator, .reset_attributes);
    }

    fn drawWrappedBlock(
        cmds: *std.ArrayList(DrawCommand),
        allocator: std.mem.Allocator,
        row: *u16,
        max_h: u16,
        max_w: u16,
        prefix: []const u8,
        cont_prefix: []const u8,
        style: Style,
        text: []const u8,
    ) !void {
        const prefix_cols = sliceToCols(prefix, max_w).cols;
        const avail: u16 = @intCast(@max(@as(usize, max_w) -| prefix_cols, 4));
        const wrapped = try phosphor.wrapText(allocator, text, avail);
        for (wrapped, 0..) |line, idx| {
            if (row.* >= max_h) break;
            const p = if (idx == 0) prefix else cont_prefix;
            const full = try std.fmt.allocPrint(allocator, "{s}{s}", .{ p, line });
            try drawStyledLine(cmds, allocator, 0, row.*, max_w, style, full);
            row.* += 1;
        }
    }

    fn drawWrappedTableRow(
        cmds: *std.ArrayList(DrawCommand),
        allocator: std.mem.Allocator,
        row: *u16,
        max_h: u16,
        col0_w: u16,
        col1_w: u16,
        col2_w: u16,
        style: Style,
        sep_style: Style,
        c0: []const u8,
        c1: []const u8,
        c2: []const u8,
    ) !void {
        const l0 = try phosphor.wrapText(allocator, c0, @max(col0_w, 1));
        const l1 = try phosphor.wrapText(allocator, c1, @max(col1_w, 1));
        const l2 = try phosphor.wrapText(allocator, c2, @max(col2_w, 1));
        const height = @max(l0.len, @max(l1.len, l2.len));

        const sep1_x = col0_w + 1;
        const col1_x = sep1_x + 2;
        const sep2_x = col1_x + col1_w + 1;
        const col2_x = sep2_x + 2;

        for (0..height) |line_idx| {
            if (row.* >= max_h) break;
            const t0 = if (line_idx < l0.len) l0[line_idx] else "";
            const t1 = if (line_idx < l1.len) l1[line_idx] else "";
            const t2 = if (line_idx < l2.len) l2[line_idx] else "";

            try drawStyledLine(cmds, allocator, 0, row.*, col0_w, style, t0);
            try drawStyledLine(cmds, allocator, sep1_x, row.*, 1, sep_style, "│");
            try drawStyledLine(cmds, allocator, col1_x, row.*, col1_w, style, t1);
            try drawStyledLine(cmds, allocator, sep2_x, row.*, 1, sep_style, "│");
            try drawStyledLine(cmds, allocator, col2_x, row.*, col2_w, style, t2);
            row.* += 1;
        }
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: std.mem.Allocator) ![]DrawCommand {
        const res = try renderWithPositions(ptr, size, allocator);
        allocator.free(res.widget_positions);
        return res.commands;
    }

    fn renderWithPositions(ptr: *anyopaque, size: LayoutSize, allocator: std.mem.Allocator) !RenderResult {
        const self: *const ThemePreview = @ptrCast(@alignCast(ptr));
        const th = self.theme;
        var cmds: std.ArrayList(DrawCommand) = .empty;
        errdefer cmds.deinit(allocator);
        var positions: std.ArrayList(WidgetPosition) = .empty;
        errdefer positions.deinit(allocator);

        if (size.w < 12 or size.h < 2) {
            return .{
                .commands = try cmds.toOwnedSlice(allocator),
                .widget_positions = try positions.toOwnedSlice(allocator),
            };
        }

        var row: u16 = 0;

        // Clean heading (bold accent, no underline)
        if (row < size.h) {
            try drawStyledLine(&cmds, allocator, 0, row, size.w, .{
                .fg = .{ .rgb = th.accent },
                .bold = true,
            }, th.name);
            row += 1;
        }

        // Wrapped italic tagline (reflows everything below as sizer moves!)
        try drawWrappedBlock(
            &cmds,
            allocator,
            &row,
            size.h,
            size.w,
            "│ ",
            "│ ",
            .{ .fg = .{ .rgb = th.muted }, .italic = true },
            th.tagline,
        );
        row += 1;

        // Wrapped overview bullets
        if (row < size.h) {
            try drawStyledLine(&cmds, allocator, 0, row, size.w, .{
                .fg = .{ .rgb = th.secondary },
                .bold = true,
            }, "Overview");
            row += 1;
        }
        try drawWrappedBlock(
            &cmds,
            allocator,
            &row,
            size.h,
            size.w,
            "· ",
            "  ",
            .{ .fg = .{ .rgb = th.text } },
            "24-bit TrueColor with layout-driven HitMap mouse tracking",
        );
        try drawWrappedBlock(
            &cmds,
            allocator,
            &row,
            size.h,
            size.w,
            "· ",
            "  ",
            .{ .fg = .{ .rgb = th.text } },
            "Shared rounded border & draggable │ divider (or [ / ])",
        );
        row += 1;

        // Responsive wrapped table (Token │ Hex │ Role)
        // Layout: [col0] " │ " [col1] " │ " [col2]  (6 cols of separators)
        const col0_w: u16 = @min(@as(u16, 10), size.w / 4);
        const col1_w: u16 = @min(@as(u16, 7), size.w / 4);
        const used_w: u16 = col0_w + col1_w + 6;
        const col2_w: u16 = if (size.w > used_w) size.w - used_w else 4;
        const sep_st: Style = .{ .fg = .{ .rgb = th.border } };

        try drawWrappedTableRow(
            &cmds,
            allocator,
            &row,
            size.h,
            col0_w,
            col1_w,
            col2_w,
            .{ .fg = .{ .rgb = th.accent }, .bold = true },
            sep_st,
            "Token",
            "Hex",
            "Role",
        );

        // Horizontal table rule aligned with column widths
        if (row < size.h) {
            var rule: std.ArrayList(u8) = .empty;
            try appendRepeated(&rule, allocator, "─", col0_w + 1);
            try rule.appendSlice(allocator, "┼");
            try appendRepeated(&rule, allocator, "─", col1_w + 2);
            try rule.appendSlice(allocator, "┼");
            try appendRepeated(&rule, allocator, "─", col2_w + 1);
            try drawStyledLine(&cmds, allocator, 0, row, size.w, sep_st, try rule.toOwnedSlice(allocator));
            row += 1;
        }

        try drawWrappedTableRow(
            &cmds,
            allocator,
            &row,
            size.h,
            col0_w,
            col1_w,
            col2_w,
            .{ .fg = .{ .rgb = th.accent } },
            sep_st,
            "Accent",
            th.hex_primary,
            "Active focus & headings",
        );
        try drawWrappedTableRow(
            &cmds,
            allocator,
            &row,
            size.h,
            col0_w,
            col1_w,
            col2_w,
            .{ .fg = .{ .rgb = th.secondary } },
            sep_st,
            "Secondary",
            th.hex_accent,
            "Hover states & highlights",
        );
        try drawWrappedTableRow(
            &cmds,
            allocator,
            &row,
            size.h,
            col0_w,
            col1_w,
            col2_w,
            .{ .fg = .{ .rgb = th.muted } },
            sep_st,
            "Muted",
            th.hex_muted,
            "Captions, hints & chrome",
        );
        row += 1;

        // Breathing 3-row sample input (only inputs use a dark charcoal surface bg)
        const input_w: u16 = @min(size.w, 38);
        const input_bg: Style = .{ .fg = .{ .rgb = th.text }, .bg = .{ .rgb = th.surface_hover } };
        if (row < size.h) {
            try drawStyledLine(&cmds, allocator, 0, row, input_w, input_bg, "");
            row += 1;
        }
        if (row < size.h) {
            const sample = if (self.sample_text.len > 0) self.sample_text else "hello phosphor";
            const input_line = try std.fmt.allocPrint(allocator, "  {s}▏", .{sample});
            try drawStyledLine(&cmds, allocator, 0, row, input_w, input_bg, input_line);
            row += 1;
        }
        if (row < size.h) {
            try drawStyledLine(&cmds, allocator, 0, row, input_w, input_bg, "");
            row += 2;
        }

        // Sample Buttons — registered in HitMap at their exact reflowed row!
        if (row < size.h) {
            const p_label = "[ Apply Theme ]";
            const p_w: u16 = @intCast(@min(p_label.len, size.w));
            try positions.append(allocator, .{
                .widget_ptr = @constCast(self.primary_btn_id),
                .bounds = .{ .x = 0, .y = row, .w = p_w, .h = 1 },
            });

            try cmds.append(allocator, .{ .move_cursor = .{ .x = 0, .y = row } });
            const p_style: Style = if (self.hover_primary_btn)
                .{ .fg = .{ .rgb = th.accent }, .bold = true }
            else
                .{ .fg = .{ .rgb = th.text }, .bold = true };
            try cmds.append(allocator, .{ .set_style = p_style });
            try cmds.append(allocator, .{ .draw_text = .{ .text = sliceToCols(p_label, size.w).slice } });
            try cmds.append(allocator, .reset_attributes);

            const sec_x: u16 = p_w + 3;
            if (size.w > sec_x + 4) {
                const s_label = "[ Secondary ]";
                const s_w: u16 = @intCast(@min(s_label.len, size.w - sec_x));
                try positions.append(allocator, .{
                    .widget_ptr = @constCast(self.secondary_btn_id),
                    .bounds = .{ .x = sec_x, .y = row, .w = s_w, .h = 1 },
                });

                try cmds.append(allocator, .{ .move_cursor = .{ .x = sec_x, .y = row } });
                const s_style: Style = if (self.hover_secondary_btn)
                    .{ .fg = .{ .rgb = th.secondary } }
                else
                    .{ .fg = .{ .rgb = th.muted } };
                try cmds.append(allocator, .{ .set_style = s_style });
                try cmds.append(allocator, .{ .draw_text = .{ .text = sliceToCols(s_label, size.w - sec_x).slice } });
                try cmds.append(allocator, .reset_attributes);
            }
            row += 2;
        }

        // Sleek thin progress bar
        if (row < size.h) {
            const pct: u8 = @intFromFloat(@round(std.math.clamp(self.ratio, 0.0, 1.0) * 100.0));
            const bar_w: usize = if (size.w > 18) @min(@as(usize, size.w - 15), 28) else 6;
            const filled: usize = @intFromFloat(@round(std.math.clamp(self.ratio, 0.0, 1.0) * @as(f32, @floatFromInt(bar_w))));
            const empty = bar_w - filled;

            try cmds.append(allocator, .{ .move_cursor = .{ .x = 0, .y = row } });
            try cmds.append(allocator, .{ .set_style = .{ .fg = .{ .rgb = th.muted } } });
            try cmds.append(allocator, .{ .draw_text = .{ .text = "Charge " } });
            try cmds.append(allocator, .{ .set_style = .{ .fg = .{ .rgb = th.bar_filled } } });
            for (0..filled) |_| {
                try cmds.append(allocator, .{ .draw_text = .{ .text = "━" } });
            }
            try cmds.append(allocator, .{ .set_style = .{ .fg = .{ .rgb = th.bar_empty } } });
            for (0..empty) |_| {
                try cmds.append(allocator, .{ .draw_text = .{ .text = "─" } });
            }
            const pct_str = try std.fmt.allocPrint(allocator, " {d: >3}%", .{pct});
            try cmds.append(allocator, .{ .set_style = .{ .fg = .{ .rgb = th.accent } } });
            try cmds.append(allocator, .{ .draw_text = .{ .text = pct_str } });
            try cmds.append(allocator, .reset_attributes);
        }

        return .{
            .commands = try cmds.toOwnedSlice(allocator),
            .widget_positions = try positions.toOwnedSlice(allocator),
        };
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
    // Stable marker addresses for HitMap registration of SplitPane sizer & Preview buttons
    sizer_hit: u8 = 0,
    preview_primary_hit: u8 = 0,
    preview_secondary_hit: u8 = 0,
    focus: FocusTarget = .input,
    anim_accum: f32 = 0.0,
    click_count: u32 = 0,
    split_col: u16 = 24,
    dragging_sizer: bool = false,
    hover_sizer: bool = false,
    hover_preview_primary: bool = false,
    hover_preview_secondary: bool = false,
    last_submitted: std.ArrayList(u8) = .empty,
    last_mouse: ?MouseEvent = null,

    pub fn initModel(allocator: std.mem.Allocator) Model {
        var m = Model{
            .allocator = allocator,
            .tabs = Tabs.init(&tab_labels, .{
                .wrap = true,
                .separator = "  ",
            }),
            .input = TextInput.init(allocator, .{
                .placeholder = "Type a message and press Enter...",
                .focused = true,
            }),
            .boost_btn = Button.init("+10% Progress", .{}),
            .reset_btn = Button.init("Reset", .{}),
            .list = List.init(&theme_names, .{
                .page_size = 8,
                .prefix_selected = "▸ ",
                .prefix_normal = "  ",
            }),
            .progress = ProgressBar.init(.{
                .ratio = 0.35,
                .label = "Phosphor Charge",
                .filled_char = "━",
                .empty_char = "─",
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
        // Minimalist, transparent-background styling everywhere (only inputs get a subtle bg)
        self.tabs.active_style = .{
            .fg = .{ .rgb = th.accent },
            .bold = true,
        };
        self.tabs.hover_style = .{
            .fg = .{ .rgb = th.text },
        };
        self.tabs.inactive_style = .{
            .fg = .{ .rgb = th.muted },
        };
        self.tabs.separator_style = .{
            .fg = .{ .rgb = th.border },
        };
        self.input.style = .{
            .fg = .{ .rgb = th.muted },
            .bg = .{ .rgb = th.surface_hover },
        };
        self.input.focused_style = .{
            .fg = .{ .rgb = th.text },
            .bg = .{ .rgb = th.surface_hover },
        };
        self.input.placeholder_style = .{
            .fg = .{ .rgb = th.muted },
            .bg = .{ .rgb = th.surface_hover },
            .italic = true,
        };
        self.boost_btn.style = .{
            .fg = .{ .rgb = th.muted },
        };
        self.boost_btn.hover_style = .{
            .fg = .{ .rgb = th.text },
        };
        self.boost_btn.focused_style = .{
            .fg = .{ .rgb = th.accent },
            .bold = true,
        };
        self.reset_btn.style = .{
            .fg = .{ .rgb = th.muted },
        };
        self.reset_btn.hover_style = .{
            .fg = .{ .rgb = th.text },
        };
        self.reset_btn.focused_style = .{
            .fg = .{ .rgb = th.secondary },
            .bold = true,
        };
        self.list.style = .{
            .fg = .{ .rgb = th.muted },
        };
        self.list.hover_style = .{
            .fg = .{ .rgb = th.text },
        };
        self.list.highlight_style = .{
            .fg = .{ .rgb = th.accent },
            .bold = true,
        };
        self.progress.filled_style = .{ .fg = .{ .rgb = th.bar_filled } };
        self.progress.empty_style = .{ .fg = .{ .rgb = th.bar_empty } };
        self.progress.label_style = .{ .fg = .{ .rgb = th.muted } };
        self.spinner.style = .{ .fg = .{ .rgb = th.accent } };
        self.spinner.label_style = .{ .fg = .{ .rgb = th.text } };
    }

    fn clampSplit(self: *Model, desired: u16) u16 {
        const w: u16 = @intCast(@min(self.size.w, 65535));
        const min_left: u16 = 16;
        const max_left: u16 = w -| 22;
        if (max_left <= min_left) return w / 2;
        return std.math.clamp(desired, min_left, max_left);
    }

    fn splitInnerHeight(self: *const Model) usize {
        if (phosphor.hitMap().boundsOf(&self.list)) |b| {
            return @max(b.h, 1);
        }
        return @intCast(@max(self.size.h -| 9, 1));
    }

    fn syncFocus(self: *Model) void {
        self.input.focused = (self.tabs.active == 0 and self.focus == .input);
        self.boost_btn.focused = (self.tabs.active == 0 and self.focus == .boost_btn);
        self.reset_btn.focused = (self.tabs.active == 0 and self.focus == .reset_btn);
        self.list.focused = (self.tabs.active == 1);
    }

    /// Pure layout-driven hover detection via `phosphor.hitMap()` — zero hardcoded coordinates!
    fn updateHover(self: *Model, x: u16, y: u16) void {
        const hits = phosphor.hitMap();

        // Tab bar hover
        if (hits.localPos(&self.tabs, x, y)) |pos| {
            self.tabs.hovered = self.tabs.tabAtX(pos.x);
        } else {
            self.tabs.hovered = null;
        }

        // Controls tab buttons
        self.boost_btn.hovered = hits.contains(&self.boost_btn, x, y);
        self.reset_btn.hovered = hits.contains(&self.reset_btn, x, y);

        // Themes tab: sizer, list rows, and dynamically reflowed preview buttons
        self.hover_sizer = hits.contains(&self.sizer_hit, x, y);

        if (!self.hover_sizer) {
            if (hits.localPos(&self.list, x, y)) |pos| {
                const idx = self.list.scroll_offset + pos.y;
                self.list.hovered = if (idx < self.list.items.len) idx else null;
            } else {
                self.list.hovered = null;
            }
        } else {
            self.list.hovered = null;
        }

        self.hover_preview_primary = hits.contains(&self.preview_primary_hit, x, y);
        self.hover_preview_secondary = hits.contains(&self.preview_secondary_hit, x, y);
    }
};

pub fn init(allocator: std.mem.Allocator) Model {
    return Model.initModel(allocator);
}

/// Stage 1 & 2 Live Reload snapshot — serialized as ZON across rebuilds.
pub const Snapshot = struct {
    active_tab: usize = 0,
    selected_theme: usize = 0,
    split_col: u16 = 24,
    progress_ratio: f32 = 0.35,
    click_count: u32 = 0,
    input_text: []const u8 = "",
    last_submitted: []const u8 = "",
};

pub fn saveSnapshot(model: *const Model) Snapshot {
    return .{
        .active_tab = model.tabs.active,
        .selected_theme = model.list.selected,
        .split_col = model.split_col,
        .progress_ratio = model.progress.ratio,
        .click_count = model.click_count,
        .input_text = model.input.text(),
        .last_submitted = model.last_submitted.items,
    };
}

pub fn loadSnapshot(model: *Model, snap: Snapshot) void {
    model.tabs.active = @min(snap.active_tab, tab_labels.len - 1);
    model.list.selected = @min(snap.selected_theme, themes.len - 1);
    model.split_col = model.clampSplit(snap.split_col);
    model.progress.setRatio(snap.progress_ratio);
    model.click_count = snap.click_count;
    model.input.setText(snap.input_text) catch {};
    model.last_submitted.clearRetainingCapacity();
    model.last_submitted.appendSlice(model.allocator, snap.last_submitted) catch {};
    model.applyTheme();
    model.syncFocus();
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
            model.list.setViewportHeight(@intCast(@max(new_size.h -| 9, 1)));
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
            model.progress.setRatio(model.progress.ratio + 0.10);
        },
        .reset_progress => {
            model.click_count = 0;
            model.progress.setRatio(0.0);
            model.input.clear();
            model.last_submitted.clearRetainingCapacity();
        },
        .mouse => |ev| {
            model.last_mouse = ev;
            const hits = phosphor.hitMap();

            if (model.dragging_sizer) {
                if (ev.kind == .release) {
                    model.dragging_sizer = false;
                } else if (ev.kind == .drag or ev.kind == .move) {
                    model.split_col = model.clampSplit(ev.x);
                }
                model.updateHover(ev.x, ev.y);
                return .none;
            }

            model.updateHover(ev.x, ev.y);

            if (ev.kind == .scroll) {
                if (model.tabs.active == 1) {
                    model.list.setViewportHeight(model.splitInnerHeight());
                    _ = model.list.handleKey(if (ev.button == .wheel_up) .down else .up);
                    model.applyTheme();
                } else {
                    const delta: f32 = if (ev.button == .wheel_up) -0.05 else 0.05;
                    model.progress.setRatio(model.progress.ratio + delta);
                }
            } else if (ev.kind == .press and ev.button == .left) {
                if (hits.localPos(&model.tabs, ev.x, ev.y)) |pos| {
                    if (model.tabs.tabAtX(pos.x)) |tab_idx| {
                        model.tabs.active = tab_idx;
                        model.syncFocus();
                        model.updateHover(ev.x, ev.y);
                    }
                } else if (hits.contains(&model.boost_btn, ev.x, ev.y)) {
                    model.focus = .boost_btn;
                    model.syncFocus();
                    return .{ .dispatch = .boost_progress };
                } else if (hits.contains(&model.reset_btn, ev.x, ev.y)) {
                    model.focus = .reset_btn;
                    model.syncFocus();
                    return .{ .dispatch = .reset_progress };
                } else if (hits.contains(&model.input, ev.x, ev.y)) {
                    model.focus = .input;
                    model.syncFocus();
                } else if (hits.contains(&model.sizer_hit, ev.x, ev.y)) {
                    model.dragging_sizer = true;
                } else if (hits.localPos(&model.list, ev.x, ev.y)) |pos| {
                    const idx = model.list.scroll_offset + pos.y;
                    if (idx < model.list.items.len) {
                        model.list.selected = idx;
                        model.applyTheme();
                    }
                } else if (hits.contains(&model.preview_primary_hit, ev.x, ev.y)) {
                    return .{ .dispatch = .boost_progress };
                } else if (hits.contains(&model.preview_secondary_hit, ev.x, ev.y)) {
                    return .{ .dispatch = .reset_progress };
                }
            }
        },
        .key => |key| {
            if (key == .ctrl_c) return .quit;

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
                    model.list.setViewportHeight(model.splitInnerHeight());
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
        std.fmt.allocPrint(ui.ally, "{s}  ·  {d},{d}  ·  {d}x{d}", .{ th.short_name, m.x, m.y, model.size.w, model.size.h }) catch "??x??"
    else
        std.fmt.allocPrint(ui.ally, "{s}  ·  {d}x{d}", .{ th.short_name, model.size.w, model.size.h }) catch "??x??";

    const header = ui.justified("Phosphor Widgets Showcase", right_hdr);

    const body = switch (model.tabs.active) {
        0 => buildControlsTab(model, ui),
        1 => buildThemesTab(model, ui),
        else => buildProgressTab(model, ui),
    };

    const mouse_status = if (model.last_mouse) |m|
        std.fmt.allocPrint(ui.ally, "Mouse: {s} {s} ({d},{d})  ·  Split: {d}  ·  Clicks: {d}", .{
            @tagName(m.kind),
            @tagName(m.button),
            m.x,
            m.y,
            model.split_col,
            model.click_count,
        }) catch ""
    else
        std.fmt.allocPrint(ui.ally, "Hover tabs, list items, buttons, or drag the │ divider  ·  Split: {d}", .{
            model.split_col,
        }) catch "";

    return ui.vbox(.{
        header,
        ui.separator(),
        ui.widget(&model.tabs),
        ui.separator(),
        body,
        ui.separator(),
        ui.text(mouse_status),
        ui.text("Tab: focus  ·  1-3/Arrows: tabs  ·  [/] or drag │: split  ·  =/+/-: charge  ·  q: quit"),
    });
}

fn buildControlsTab(model: *Model, ui: *Ui) LayoutNode {
    const th = model.currentTheme();
    const input_inner = ui.ally.create(LayoutNode) catch @panic("OOM");
    input_inner.* = ui.widget(&model.input);

    const input_box = ui.ally.create(Box) catch @panic("OOM");
    input_box.* = Box.init(input_inner, .{
        .border = .rounded,
        .title = "TextInput",
        .padding = Padding.xy(1, 1),
        .style = .{ .fg = .{ .rgb = th.border } },
        .title_style = .{ .fg = .{ .rgb = th.accent } },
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
        input_box.nodeSized(.{ .w = .{ .grow = .{} }, .h = .{ .fixed = 5 } }),
        ui.text(submitted_line),
        ui.text(""),
        btn_row,
        ui.text(""),
        ui.widget(&model.progress),
        ui.spacer(),
    });
}

fn brightenRgb(rgb: u32, delta: u8) u32 {
    const r: u32 = @min(((rgb >> 16) & 0xFF) + delta, 0xFF);
    const g: u32 = @min(((rgb >> 8) & 0xFF) + delta, 0xFF);
    const b: u32 = @min((rgb & 0xFF) + delta, 0xFF);
    return (r << 16) | (g << 8) | b;
}

fn buildThemesTab(model: *Model, ui: *Ui) LayoutNode {
    const th = model.currentTheme();
    const split_x = model.clampSplit(model.split_col);

    const left_node = ui.ally.create(LayoutNode) catch @panic("OOM");
    left_node.* = ui.widgetGrow(&model.list);

    const preview = ui.ally.create(ThemePreview) catch @panic("OOM");
    preview.* = .{
        .theme = th,
        .ratio = model.progress.ratio,
        .sample_text = model.last_submitted.items,
        .primary_btn_id = &model.preview_primary_hit,
        .secondary_btn_id = &model.preview_secondary_hit,
        .hover_primary_btn = model.hover_preview_primary,
        .hover_secondary_btn = model.hover_preview_secondary,
    };

    const right_node = ui.ally.create(LayoutNode) catch @panic("OOM");
    right_node.* = preview.node();

    const preview_title = std.fmt.allocPrint(ui.ally, "Preview · {s}", .{th.name}) catch "Preview";

    const divider_style: Style = if (model.dragging_sizer)
        .{ .fg = .{ .rgb = brightenRgb(th.border, 80) } }
    else if (model.hover_sizer)
        .{ .fg = .{ .rgb = brightenRgb(th.border, 38) } }
    else
        .{ .fg = .{ .rgb = th.border } };

    const split = ui.ally.create(SplitPane) catch @panic("OOM");
    split.* = .{
        .left = left_node,
        .right = right_node,
        .sizer_id = &model.sizer_hit,
        .left_title = "Themes",
        .right_title = preview_title,
        .split_col = split_x,
        .border_style = .{ .fg = .{ .rgb = th.border } },
        .title_style = .{ .fg = .{ .rgb = th.secondary } },
        .divider_style = divider_style,
    };

    return split.node();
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
        .border = .rounded,
        .title = "Live Animation & Progress",
        .padding = Padding.all(1),
        .style = .{ .fg = .{ .rgb = th.border } },
        .title_style = .{ .fg = .{ .rgb = th.accent } },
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

test "widgets_demo: HitMap mouse routing, word-wrap reflow, sizer drag" {
    var t = try phosphor.TestApp(@This()).init(std.testing.allocator, .{
        .width = 90,
        .height = 30,
    });
    defer t.deinit();

    // Initial render shows clean tab labels (no N: prefix)
    try std.testing.expect(t.containsText("Phosphor Widgets Showcase"));
    try std.testing.expect(t.containsText("Controls"));
    try std.testing.expect(!t.containsText("1:Controls"));

    // Hover over "Themes" tab using HitMap-derived bounds
    const tabs_bounds = t.widgetBounds(&t.model.tabs).?;
    try t.sendMouse(.{ .x = tabs_bounds.x + 14, .y = tabs_bounds.y, .button = .none, .kind = .move });
    try std.testing.expectEqual(@as(?usize, 1), t.model.tabs.hovered);

    // Type into TextInput and submit
    try t.sendText("CRT glow");
    try std.testing.expect(t.containsText("CRT glow"));
    try t.sendKey(.enter);
    try std.testing.expect(t.containsText("Last submitted: \"CRT glow\""));

    // Click "+10% Progress" button using its layout-computed bounds!
    const boost_bounds = t.widgetBounds(&t.model.boost_btn).?;
    try t.sendMouse(.{ .x = boost_bounds.x + 2, .y = boost_bounds.y, .button = .left, .kind = .press });
    try std.testing.expectEqual(@as(u32, 1), t.model.click_count);
    try t.sendKey(.{ .char = '=' });
    try std.testing.expectEqual(@as(u32, 2), t.model.click_count);
    try std.testing.expect(t.containsText("55%"));

    // Click "Themes" tab via HitMap
    try t.sendMouse(.{ .x = tabs_bounds.x + 14, .y = tabs_bounds.y, .button = .left, .kind = .press });
    try std.testing.expectEqual(@as(usize, 1), t.model.tabs.active);
    try std.testing.expect(t.containsText("Preview · Green Phosphor"));
    try std.testing.expect(!t.containsText("P1 Green"));

    // Hover list item 1 and shared sizer using their layout-computed bounds
    const list_bounds = t.widgetBounds(&t.model.list).?;
    try t.sendMouse(.{ .x = list_bounds.x + 2, .y = list_bounds.y + 1, .button = .none, .kind = .move });
    try std.testing.expectEqual(@as(?usize, 1), t.model.list.hovered);

    const sizer_bounds = t.widgetBounds(&t.model.sizer_hit).?;
    try t.sendMouse(.{ .x = sizer_bounds.x + 1, .y = sizer_bounds.y + 4, .button = .none, .kind = .move });
    try std.testing.expect(t.model.hover_sizer);

    // Drag sizer wider to 36
    try t.sendMouse(.{ .x = sizer_bounds.x + 1, .y = sizer_bounds.y + 4, .button = .left, .kind = .press });
    try std.testing.expect(t.model.dragging_sizer);
    try t.sendMouse(.{ .x = 36, .y = sizer_bounds.y + 4, .button = .left, .kind = .drag });
    try t.sendMouse(.{ .x = 36, .y = sizer_bounds.y + 4, .button = .left, .kind = .release });
    try std.testing.expect(!t.model.dragging_sizer);
    try std.testing.expectEqual(@as(u16, 36), t.model.split_col);

    // Hover Preview's dynamically reflowed [ Secondary ] button using its registered HitMap bounds!
    const sec_bounds = t.widgetBounds(&t.model.preview_secondary_hit).?;
    try t.sendMouse(.{ .x = sec_bounds.x + 2, .y = sec_bounds.y, .button = .none, .kind = .move });
    try std.testing.expect(t.model.hover_preview_secondary);

    // Scroll list down with natural wheel_up -> advances to Amber Phosphor
    try t.sendMouse(.{ .x = list_bounds.x + 2, .y = list_bounds.y + 1, .button = .wheel_up, .kind = .scroll });
    try std.testing.expectEqual(@as(usize, 1), t.model.list.selected);
    try std.testing.expect(t.containsText("Preview · Amber Phosphor"));

    // Switch to Progress tab and tick spinner deterministically
    try t.sendKey(.{ .char = '3' });
    try std.testing.expectEqual(@as(usize, 2), t.model.tabs.active);
    const frame_before = t.model.spinner.frame;
    try t.tick(0.15);
    try std.testing.expect(t.model.spinner.frame != frame_before);

    // Quit via 'q'
    try t.sendKey(.{ .char = 'q' });
    try std.testing.expect(t.hasQuit());
}

test "widgets_demo: list scroll clamping on tall/short panes, hover clear on arrow, charge clamp" {
    var t = try phosphor.TestApp(@This()).init(std.testing.allocator, .{
        .width = 90,
        .height = 40,
    });
    defer t.deinit();

    try t.sendKey(.tab);
    try t.sendKey(.{ .char = '2' });

    // Tall pane: navigating to end must NEVER scroll
    for (0..12) |_| try t.sendKey(.down);
    try std.testing.expectEqual(@as(usize, themes.len - 1), t.model.list.selected);
    try std.testing.expectEqual(@as(usize, 0), t.model.list.scroll_offset);

    // Short pane (height 14 -> 5 inner rows for 10 themes)
    try t.sendResize(90, 14);
    try std.testing.expectEqual(@as(usize, 5), t.model.list.page_size);
    try std.testing.expectEqual(@as(usize, 5), t.model.list.scroll_offset);

    // Hover second visible row via HitMap -> index 6
    const lb = t.widgetBounds(&t.model.list).?;
    try t.sendMouse(.{ .x = lb.x + 2, .y = lb.y + 1, .button = .none, .kind = .move });
    try std.testing.expectEqual(@as(?usize, 6), t.model.list.hovered);

    // Pressing Up clears stale mouse hover and scrolls up once past top of window
    try t.sendKey(.up);
    try std.testing.expectEqual(@as(?usize, null), t.model.list.hovered);
    for (0..6) |_| try t.sendKey(.up);
    try std.testing.expectEqual(@as(usize, 2), t.model.list.selected);
    try std.testing.expectEqual(@as(usize, 2), t.model.list.scroll_offset);

    // Narrow window resize (30..37 cols and <16 cols) must never panic
    try t.sendResize(34, 20);
    try t.sendResize(14, 10);

    // Charge clamps strictly at 100%
    t.model.progress.setRatio(1.0);
    try t.sendKey(.{ .char = '=' });
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), t.model.progress.ratio, 0.001);
}

test "widgets_demo: crazy fast resize + mouse/key fuzzing across all tabs (zero panics/leaks)" {
    var t = try phosphor.TestApp(@This()).init(std.testing.allocator, .{
        .width = 80,
        .height = 24,
    });
    defer t.deinit();

    // 1. Exhaustive edge-case sizes across all 3 tabs
    const edge_sizes = [_][2]u16{
        .{ 1, 1 },   .{ 2, 2 },   .{ 3, 3 },   .{ 5, 4 },   .{ 8, 5 },
        .{ 10, 6 },  .{ 15, 8 },  .{ 20, 10 }, .{ 29, 12 }, .{ 30, 12 },
        .{ 31, 15 }, .{ 35, 18 }, .{ 37, 20 }, .{ 38, 20 }, .{ 40, 12 },
        .{ 80, 24 }, .{ 160, 60 }, .{ 200, 10 }, .{ 12, 80 }, .{ 90, 30 },
    };

    for (0..3) |tab_idx| {
        t.model.tabs.active = tab_idx;
        t.model.syncFocus();
        for (edge_sizes) |sz| {
            try t.sendResize(sz[0], sz[1]);
            // Verify every registered HitMap rect stays within screen bounds
            for (t.last_positions) |wp| {
                try std.testing.expect(wp.bounds.x <= sz[0]);
                try std.testing.expect(wp.bounds.y <= sz[1]);
            }
        }
    }

    // 2. Deterministic rapid random resize + mouse + sizer drag + key fuzzing (120 steps)
    var prng = std.Random.DefaultPrng.init(0x50484F53);
    const rng = prng.random();
    t.model.tabs.active = 1;
    t.model.syncFocus();

    for (0..120) |step| {
        const w: u16 = rng.intRangeAtMost(u16, 1, 160);
        const h: u16 = rng.intRangeAtMost(u16, 1, 65);
        try t.sendResize(w, h);

        const mx: u16 = rng.intRangeLessThan(u16, 0, w);
        const my: u16 = rng.intRangeLessThan(u16, 0, h);
        switch (step % 5) {
            0 => try t.sendMouse(.{ .x = mx, .y = my, .button = .none, .kind = .move }),
            1 => try t.sendMouse(.{ .x = mx, .y = my, .button = .left, .kind = .press }),
            2 => try t.sendMouse(.{ .x = mx, .y = my, .button = .left, .kind = .drag }),
            3 => try t.sendMouse(.{ .x = mx, .y = my, .button = .left, .kind = .release }),
            4 => try t.sendMouse(.{ .x = mx, .y = my, .button = if (step % 2 == 0) .wheel_up else .wheel_down, .kind = .scroll }),
            else => unreachable,
        }

        switch (step % 4) {
            0 => try t.sendKey(.down),
            1 => try t.sendKey(.up),
            2 => try t.sendKey(.{ .char = '[' }),
            3 => try t.sendKey(.{ .char = ']' }),
            else => unreachable,
        }
    }

    // Return to normal size and verify clean render
    try t.sendResize(90, 30);
    try std.testing.expect(t.containsText("Phosphor Widgets Showcase"));
}
