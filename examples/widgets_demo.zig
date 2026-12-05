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
const TextArea = phosphor.TextArea;
const Button = phosphor.Button;
const List = phosphor.List;
const ProgressBar = phosphor.ProgressBar;
const Slider = phosphor.Slider;
const Spinner = phosphor.Spinner;
const SplitPane = phosphor.SplitPane;
const SplitState = phosphor.SplitState;
const Table = phosphor.Table;
const Column = phosphor.Column;
const Paragraph = phosphor.Paragraph;
const ParagraphAlign = phosphor.ParagraphAlign;
const Span = phosphor.Span;
const ScrollView = phosphor.ScrollView;
const Modal = phosphor.Modal;
const FuzzyList = phosphor.FuzzyList;
const KeyBinding = phosphor.KeyBinding;
const Footer = phosphor.Footer;
const Command = phosphor.Command;
const CommandPalette = phosphor.CommandPalette;
const TreeView = phosphor.TreeView;
const TreeNode = phosphor.TreeNode;
const FilePicker = phosphor.FilePicker;
const Card = phosphor.Card;
const Accordion = phosphor.Accordion;
const AccordionSection = phosphor.AccordionSection;
const Checkbox = phosphor.Checkbox;
const Switch = phosphor.Switch;
const RadioGroup = phosphor.RadioGroup;
const Dropdown = phosphor.Dropdown;
const ToastStack = phosphor.ToastStack;
const ToastLevel = phosphor.ToastLevel;
const ConfirmDialog = phosphor.ConfirmDialog;
const Markdown = phosphor.Markdown;
const Grid = phosphor.Grid;
const ChatView = phosphor.ChatView;
const ChatMessage = phosphor.ChatMessage;
const AnsiLogView = phosphor.AnsiLogView;
const StatusBar = phosphor.StatusBar;
const TokenMeter = phosphor.TokenMeter;
const PopupMenu = phosphor.PopupMenu;
const PromptInput = phosphor.PromptInput;
const StepList = phosphor.StepList;
const Step = phosphor.Step;
const WindowManager = phosphor.WindowManager;
const FloatingWindow = phosphor.FloatingWindow;
const WindowBinding = phosphor.WindowBinding;
const DockSlot = phosphor.DockSlot;
const TerminalPane = phosphor.TerminalPane;
const draw2d = phosphor.gfx.draw;
const Sprite = phosphor.Sprite;
const SpriteAnim = phosphor.SpriteAnim;
const ParticleEmitter = phosphor.ParticleEmitter;
const Camera2D = phosphor.Camera2D;
const FractalZoomer = phosphor.FractalZoomer;
const ThreeDRenderer = phosphor.ThreeDRenderer;
const DiodeSim = phosphor.DiodeSim;
const Fx = phosphor.Fx;
const TaskId = phosphor.TaskId;
const TaskState = phosphor.TaskState;
const TaskContext = phosphor.TaskContext;
const TaskRunner = phosphor.TaskRunner;
const chart = phosphor.chart;
const Sparkline = phosphor.Sparkline;
const BarChart = phosphor.BarChart;
const Histogram = phosphor.Histogram;
const Heatmap = phosphor.Heatmap;
const Candlestick = phosphor.Candlestick;
const BoxPlot = phosphor.BoxPlot;
const BoxGroup = phosphor.BoxGroup;
const Timeline = phosphor.Timeline;
const TimelineSpan = phosphor.TimelineSpan;
const Plot = phosphor.Plot;

const demo_data = @import("widgets_demo/data.zig");
const demo_themes = @import("widgets_demo/themes.zig");
const SpriteSandbox = @import("widgets_demo/sprite_sandbox.zig").SpriteSandbox;

const tab_labels = demo_data.tab_labels;
const gfx_demo_names = demo_data.gfx_demo_names;
const chart_demo_names = demo_data.chart_demo_names;
const key_bindings = demo_data.key_bindings;
const palette_commands = demo_data.palette_commands;
const table_columns = demo_data.table_columns;
const table_rows = demo_data.table_rows;
const finder_items = demo_data.finder_items;
const box_api_samples = demo_data.box_api_samples;
const box_auth_samples = demo_data.box_auth_samples;
const box_search_samples = demo_data.box_search_samples;
const box_db_samples = demo_data.box_db_samples;
const timeline_lanes = demo_data.timeline_lanes;
const timeline_spans = demo_data.timeline_spans;
const default_tree_nodes = demo_data.default_tree_nodes;

const Theme = demo_themes.Theme;
const themes = demo_themes.themes;
const theme_names = demo_themes.theme_names;

const empty_scroll_child: LayoutNode = .{
    .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } },
    .content = .{ .text = "" },
};

const radio_perf_options = [_][]const u8{ "60Hz", "120Hz", "Uncapped" };
const dropdown_enc_options = [_][]const u8{ "Octant (2x4)", "Sextant (2x3)", "Quadrant (2x2)", "Braille (2x4)" };
const copy_select_names = [_][]const u8{
    "Tinted Glass",
    "Reverse Video",
    "Neon Edge Rails",
    "Gradient Sweep",
    "Aurora Wash",
    "CRT Scanlines",
};
const copy_fx_names = [_][]const u8{
    "Diagonal Shimmer",
    "Bloom Pulse",
    "Center Ripple",
    "Starfield Sparkle",
    "Pixel Dissolve",
    "Laser Wipe",
};
const copy_sandbox_markdown =
    \\### Copy Styles Sandbox (Drag to Select & Release to Copy!)
    \\Try clicking any **On Select** or **On Copy** style on the left to trigger a live *select → pause → release* preview, or drag across this text directly:
    \\```zig
    \\// Pane-confined selection + theme-matched Copy FX + OSC 52
    \\phosphor.setSelectionStyle(.{
    \\    .mode = .aurora,
    \\    .copy_fx = .shimmer,
    \\});
    \\```
;
const harness_slash_items = [_]PopupMenu.Item{
    .{ .label = "/compact", .detail = "Summarize context window", .tag = "cmd" },
    .{ .label = "/clear", .detail = "Start fresh conversation", .tag = "cmd" },
    .{ .label = "/test", .detail = "Run zig build test", .tag = "cmd" },
    .{ .label = "/model", .detail = "Switch active LLM", .tag = "cmd" },
};
const harness_mention_items = [_]PopupMenu.Item{
    .{ .label = "@src/phosphor.zig", .detail = "Public API exports", .tag = "file" },
    .{ .label = "@src/widgets/chat.zig", .detail = "Streaming ChatView", .tag = "file" },
    .{ .label = "@src/widgets/prompt_input.zig", .detail = "Prompt composer", .tag = "file" },
    .{ .label = "@src/thermite/terminal.zig", .detail = "Bracketed paste & SGR", .tag = "file" },
};
const sample_markdown =
    \\# Phosphor Markdown Viewer
    \\
    \\Zero-dependency **Markdown** rendering inside `ScrollView` with *live syntax highlighting* powered by `src/syntax.zig`!
    \\
    \\## Features
    \\- Headings (`#`, `##`, `###`), **bold**, *italic*, and `inline code`
    \\- Bullet & numbered lists with wrapped hanging indents
    \\- Blockquotes, horizontal rules, and fenced code blocks
    \\
    \\> Pure TEA widgets with zero hidden terminal I/O and layout-driven HitMap routing.
    \\
    \\---
    \\
    \\### Live Highlighted Zig Example
    \\```zig
    \\const phosphor = @import("phosphor");
    \\
    \\pub fn update(model: *Model, msg: Msg) phosphor.Effect(Msg) {
    \\    // Fire an animated out_back toast with 0 heap allocations!
    \\    model.toasts.push(.success, "Saved cleanly!", 2.8);
    \\    return .none;
    \\}
    \\```
;

// ─────────────────────────────────────────────────────────────────────────────
// Async TaskRunner demo helpers (Tab 6 — Progress)
// ─────────────────────────────────────────────────────────────────────────────

var demo_task_io: std.Io.Threaded = .init_single_threaded;

const MAX_ASYNC_SLOTS: usize = 4;

const AsyncTaskMsg = struct {
    id: TaskId,
    slot: u8,
    progress: f32,
};

const AsyncJobSlot = struct {
    id: TaskId = 0,
    label: []const u8 = "(idle slot)",
    progress: f32 = 0.0,
    last_state: TaskState = .pending,
    used: bool = false,
};

const DemoJobConfig = struct {
    slot: u8,
    steps: u8,
    step_ms: u64,
};

fn runDemoBackgroundJob(ctx: *const TaskContext(AsyncTaskMsg), cfg: DemoJobConfig) void {
    const total: f32 = @floatFromInt(@max(cfg.steps, 1));
    for (1..@as(usize, cfg.steps) + 1) |step| {
        if (ctx.sleepCheckCancel(cfg.step_ms)) return;
        ctx.emit(.{
            .id = ctx.id,
            .slot = cfg.slot,
            .progress = @as(f32, @floatFromInt(step)) / total,
        });
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// Widget FX Playground helpers (Tab 7 — Graphics)
// ─────────────────────────────────────────────────────────────────────────────

const FxDemoKind = enum(u8) {
    coalesce,
    decrypt,
    dissolve,
    fade_in,
    sweep_in,
    glitch,
    pulse,
    zalgo,

    fn label(self: FxDemoKind) []const u8 {
        return switch (self) {
            .coalesce => "Coalesce",
            .decrypt => "Decrypt",
            .dissolve => "Dissolve",
            .fade_in => "Fade In",
            .sweep_in => "Sweep In",
            .glitch => "Glitch",
            .pulse => "Pulse",
            .zalgo => "Zalgo Wiggle",
        };
    }

    fn next(self: FxDemoKind) FxDemoKind {
        return switch (self) {
            .coalesce => .decrypt,
            .decrypt => .dissolve,
            .dissolve => .fade_in,
            .fade_in => .sweep_in,
            .sweep_in => .glitch,
            .glitch => .pulse,
            .pulse => .zalgo,
            .zalgo => .coalesce,
        };
    }

    fn prev(self: FxDemoKind) FxDemoKind {
        return switch (self) {
            .coalesce => .zalgo,
            .decrypt => .coalesce,
            .dissolve => .decrypt,
            .fade_in => .dissolve,
            .sweep_in => .fade_in,
            .glitch => .sweep_in,
            .pulse => .glitch,
            .zalgo => .pulse,
        };
    }

    fn makeFx(self: FxDemoKind, elapsed_s: f32, accent_rgb: u32) Fx {
        const accent: phosphor.StyleColor = .{ .rgb = accent_rgb };
        return switch (self) {
            .coalesce => Fx.coalesce(1.10, elapsed_s).withAccent(accent),
            .decrypt => Fx.decrypt(1.25, elapsed_s).withAccent(accent),
            .dissolve => Fx.dissolve(1.10, elapsed_s).withAccent(accent),
            .fade_in => Fx.fadeIn(0.95, elapsed_s).withAccent(accent),
            .sweep_in => Fx.sweepIn(.left, 0.90, elapsed_s).withAccent(accent),
            .glitch => Fx.glitch(1.40, elapsed_s).withAccent(accent),
            .pulse => Fx.pulse(1.60, elapsed_s).withAccent(accent),
            .zalgo => Fx.zalgo(1.20, elapsed_s).withAccent(accent),
        };
    }
};


const sliceToCols = phosphor.sliceToCols;

fn appendRepeated(buf: *std.ArrayList(u8), allocator: std.mem.Allocator, glyph: []const u8, count: usize) !void {
    for (0..count) |_| {
        try buf.appendSlice(allocator, glyph);
    }
}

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
        if (size.h >= 19) row += 1;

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
        if (size.h >= 19) row += 1;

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
        if (size.h >= 19) row += 1;

        // Crisp 1-row sample input (only inputs use a dark charcoal surface bg)
        const input_w: u16 = @min(size.w, 38);
        const input_bg: Style = .{ .fg = .{ .rgb = th.text }, .bg = .{ .rgb = th.surface_hover } };
        if (row < size.h) {
            const sample = if (self.sample_text.len > 0) self.sample_text else "hello phosphor";
            const input_line = try std.fmt.allocPrint(allocator, "  {s}▏", .{sample});
            try drawStyledLine(&cmds, allocator, 0, row, input_w, input_bg, input_line);
            row += 1;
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
            row += 1;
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

/// Minimalist 1-row draggable horizontal sizer bar with layout-driven HitMap registration.
const HorizontalSizer = struct {
    sizer_id: *const anyopaque,
    style: Style = .{},

    pub fn node(self: *const HorizontalSizer) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .fixed = 1 } },
            .content = .{ .local_widget = .{
                .ptr = @constCast(@ptrCast(self)),
                .getPreferredWidthFn = prefW,
                .getPreferredHeightFn = prefH,
                .viewFn = viewOnly,
                .renderWithPositionsFn = renderWithPositions,
            } },
        };
    }

    fn prefW(_: *anyopaque) u16 {
        return 10;
    }

    fn prefH(_: *anyopaque, _: u16) u16 {
        return 1;
    }

    fn viewOnly(ptr: *anyopaque, size: LayoutSize, allocator: std.mem.Allocator) ![]DrawCommand {
        const res = try renderWithPositions(ptr, size, allocator);
        allocator.free(res.widget_positions);
        return res.commands;
    }

    fn renderWithPositions(ptr: *anyopaque, size: LayoutSize, allocator: std.mem.Allocator) !RenderResult {
        const self: *const HorizontalSizer = @ptrCast(@alignCast(ptr));
        var cmds: std.ArrayList(DrawCommand) = .empty;
        errdefer cmds.deinit(allocator);
        var positions: std.ArrayList(WidgetPosition) = .empty;
        errdefer positions.deinit(allocator);

        if (size.w > 0 and size.h > 0) {
            try positions.append(allocator, .{
                .widget_ptr = @constCast(self.sizer_id),
                .bounds = .{ .x = 0, .y = 0, .w = size.w, .h = 1 },
            });
            try cmds.append(allocator, .{ .move_cursor = .{ .x = 0, .y = 0 } });
            try cmds.append(allocator, .{ .set_style = self.style });
            const handle = " ═══ ";
            const handle_cols: usize = 5;
            if (size.w <= handle_cols) {
                for (0..size.w) |_| try cmds.append(allocator, .{ .draw_text = .{ .text = "─" } });
            } else {
                const left_n = (size.w - handle_cols) / 2;
                const right_n = size.w - handle_cols - left_n;
                for (0..left_n) |_| try cmds.append(allocator, .{ .draw_text = .{ .text = "─" } });
                try cmds.append(allocator, .{ .draw_text = .{ .text = handle } });
                for (0..right_n) |_| try cmds.append(allocator, .{ .draw_text = .{ .text = "─" } });
            }
            try cmds.append(allocator, .reset_attributes);
        }

        return .{
            .commands = try cmds.toOwnedSlice(allocator),
            .widget_positions = try positions.toOwnedSlice(allocator),
        };
    }
};

const FocusTarget = enum { boost_btn, paste_btn, reset_btn, modal_btn, vi_btn, input, editor };

pub const Model = struct {
    allocator: std.mem.Allocator,
    size: Size = .{ .w = 80, .h = 24 },
    tabs: Tabs,
    input: TextInput,
    editor: TextArea,
    boost_btn: Button,
    paste_btn: Button,
    reset_btn: Button,
    modal_btn: Button,
    vi_btn: Button,
    modal_boost_btn: Button,
    modal_close_btn: Button,
    // Button Styles Gallery (Tab 1 — Inputs)
    tx_default_btn: Button,
    tx_primary_btn: Button,
    tx_success_btn: Button,
    tx_warning_btn: Button,
    tx_danger_btn: Button,
    tx_disabled_btn: Button,
    rd_default_btn: Button,
    rd_primary_btn: Button,
    rd_success_btn: Button,
    rd_warning_btn: Button,
    rd_danger_btn: Button,
    pill_default_btn: Button,
    pill_primary_btn: Button,
    pill_success_btn: Button,
    pill_danger_btn: Button,
    ghost_info_btn: Button,
    ghost_cancel_btn: Button,
    ghost_disabled_btn: Button,
    last_button_clicked: []const u8 = "(click any button below to test hover, bevel press & HitMap)",
    // Phase 2 Form Controls, ToastStack, ConfirmDialog & Markdown toggle
    form_checkbox: Checkbox,
    form_switch: Switch,
    form_radio: RadioGroup,
    form_dropdown: Dropdown,
    toast_btn: Button,
    confirm_btn: Button,
    toasts: ToastStack = .{},
    toast_seq: u32 = 0,
    confirm_dialog: ConfirmDialog,
    confirm_open: bool = false,
    reader_markdown: bool = false,
    list: List,
    gfx_list: List,
    fractal: FractalZoomer,
    three_d: ThreeDRenderer,
    diode: DiodeSim,
    diode_slider: Slider,
    diode_iv_plot: Plot,
    sandbox: SpriteSandbox,
    // Tab 10 (Explore): TreeView, live FilePicker, Cards & Accordion
    tree_nodes: [default_tree_nodes.len]TreeNode = default_tree_nodes,
    tree: TreeView,
    file_picker: FilePicker,
    explore_show_picker: bool = false,
    explore_last_file: std.ArrayList(u8) = .empty,
    explore_toggle_btn: Button,
    explore_card_btn: Button,
    explore_card_clicks: u32 = 0,
    accordion_sections: [3]AccordionSection = .{
        .{ .title = "Zero-Alloc Syntax Highlighter", .summary = "7 languages · live in Tab 9", .expanded = true, .content_height = 2 },
        .{ .title = "TreeView & FilePicker", .summary = "std.Io.Dir · HitMap click/toggle", .expanded = false, .content_height = 2 },
        .{ .title = "2D Sprite & Particle Kit", .summary = "gfx.draw + SpriteAnim + Camera2D", .expanded = false, .content_height = 2 },
    },
    accordion: Accordion,
    // Tab 11 (Workspace) — Streaming Chat, Prompt Composer, StepList, ANSI Log & StatusBar
    harness_msgs: [4]ChatMessage = .{
        .{ .role = .user, .text = "Wire bracketed paste, Theme.apply, and flush nested SplitPane T-junctions." },
        .{
            .role = .thinking,
            .title = "Planning layout",
            .text = "Using TextArea + ?2004h/?2004l in terminal.zig and Markdown inside ChatView.",
            .collapsed = false,
            .tool_status = .ok,
            .elapsed_s = 1.2,
        },
        .{
            .role = .tool,
            .title = "zig build test --summary all",
            .text = "480+ tests passed · 0 leaks under std.testing.allocator",
            .collapsed = false,
            .tool_status = .ok,
            .elapsed_s = 2.4,
        },
        .{
            .role = .assistant,
            .text = "## Ready\nWired **ChatView**, **StepList**, **AnsiLogView**, **PromptInput**, and **StatusBar**:\n```zig\nth.apply(&model.chat);\nconst trig = prompt.activeTrigger();\n```",
        },
    },
    workspace_steps: [4]Step = .{
        .{ .label = "Consolidate Theme.apply", .status = .done, .elapsed_s = 0.8 },
        .{ .label = "OSC 52/8 & Kitty >1u", .status = .done, .elapsed_s = 1.1 },
        .{ .label = "Flush SplitPane junctions", .status = .done, .elapsed_s = 0.6 },
        .{ .label = "Verify ReleaseFast", .status = .running, .elapsed_s = 1.4 },
    },
    harness_chat: ChatView = ChatView.init(&.{}, .{}),
    harness_log: AnsiLogView = undefined,
    harness_prompt: PromptInput = undefined,
    harness_popup: PopupMenu = PopupMenu.init(&harness_slash_items, .{ .title = "Commands" }),
    harness_popup_dismissed: bool = false,
    harness_tokens_used: u64 = 42_100,
    harness_spinner: u8 = 0,
    harness_hsplit: SplitState = .{ .orientation = .horizontal, .pos = 36, .min_first = 34, .min_second = 20, .from_end = true },
    harness_vsplit: SplitState = .{ .orientation = .vertical, .pos = 3, .min_first = 6, .min_second = 1, .from_end = true },
    workspace_rvsplit: SplitState = .{ .orientation = .vertical, .pos = 5, .min_first = 3, .min_second = 4 },
    explore_hsplit: SplitState = .{ .orientation = .horizontal, .pos = 50, .min_first = 24, .min_second = 26 },
    // Tab 2 (Themes) bottom-half Copy Styles Playground
    themes_vsplit: SplitState = .{ .orientation = .vertical, .pos = 18, .min_first = 15, .min_second = 4 },
    themes_copy_hsplit: SplitState = .{ .orientation = .horizontal, .pos = 24, .min_first = 18, .min_second = 24 },
    themes_copy_lvsplit: SplitState = .{ .orientation = .vertical, .pos = 6, .min_first = 3, .min_second = 3 },
    copy_select_list: List = List.init(&copy_select_names, .{ .page_size = 6, .prefix_selected = "▸ ", .prefix_normal = "  " }),
    copy_fx_list: List = List.init(&copy_fx_names, .{ .page_size = 6, .prefix_selected = "▸ ", .prefix_normal = "  " }),
    copy_sandbox_md: Markdown = Markdown.init(copy_sandbox_markdown, .{}),
    // Tab 12 (Windows) — Floating & Tiling Window Manager + Live PTY Shells + Frosted Glass
    wm: WindowManager = WindowManager.init(),
    wm_shells: [4]TerminalPane = undefined,
    wm_shell_win_ids: [4]u32 = @splat(0),
    wm_inspector_id: u32 = 0,
    wm_notes_id: u32 = 0,
    wm_shell_input: bool = false,
    wm_fractal_bg: bool = false,
    wm_note_seq: u32 = 1,
    wm_new_shell_btn: Button = Button.init("+ Shell", .{ .kind = .pill, .variant = .primary }),
    wm_new_note_btn: Button = Button.init("+ Glass Note", .{ .kind = .pill, .variant = .default }),
    wm_tile_btn: Button = Button.init("Tile 2x2", .{ .kind = .pill, .variant = .default }),
    wm_cascade_btn: Button = Button.init("Cascade", .{ .kind = .pill, .variant = .default }),
    wm_glass_btn: Button = Button.init("Toggle Glass", .{ .kind = .pill, .variant = .success }),
    wm_bg_btn: Button = Button.init("Fractal BG", .{ .kind = .pill, .variant = .warning }),
    editor_snap_buf: std.ArrayList(u8) = .empty,
    // Charts tab (8) state — POD buffers + reusable Plot widget
    chart_list: List,
    telemetry_plot: Plot,
    chart_cpu: [120]f64 = undefined,
    chart_mem: [120]f64 = undefined,
    chart_net: [120]f64 = undefined,
    chart_hist_samples: [96]f64 = undefined,
    chart_heatmap: [8 * 24]f64 = undefined,
    chart_candles: [24]chart.Candle = undefined,
    chart_live: bool = false,
    chart_phase: f64 = 0.0,
    chart_bar_orient: chart.BarOrientation = .horizontal,
    chart_hist_cum: bool = false,
    chart_hm_mode: chart.HeatmapCellMode = .half_block,
    chart_hm_palette: phosphor.Palette = .inferno,
    chart_candle_block: bool = false,
    chart_box_orient: chart.BoxOrientation = .horizontal,
    chart_split_col: u16 = 23,
    chart_sizer_hit: u8 = 0,
    dragging_chart_sizer: bool = false,
    hover_chart_sizer: bool = false,
    table: Table,
    reader_scroll: ScrollView,
    reader_align: ParagraphAlign = .left,
    finder: FuzzyList,
    progress: ProgressBar,
    meter_beam: ProgressBar,
    meter_shader: ProgressBar,
    meter_pool: ProgressBar,
    spinner: Spinner,
    spinner_dots: Spinner,
    spinner_arc: Spinner,
    spinner_pulse: Spinner,
    spinner_bar: Spinner,
    spinner_quadrant: Spinner,
    spinner_circle: Spinner,
    spinner_line: Spinner,
    meters_paused: bool = false,
    // Async TaskRunner state (Tab 6 — Progress)
    task_runner: TaskRunner(AsyncTaskMsg),
    task_slots: [MAX_ASYNC_SLOTS]AsyncJobSlot = @splat(.{}),
    task_bars: [MAX_ASYNC_SLOTS]ProgressBar,
    task_next_slot: u8 = 0,
    task_msgs_received: u32 = 0,
    task_spawn_build_btn: Button,
    task_spawn_sync_btn: Button,
    task_cancel_one_btn: Button,
    task_cancel_all_btn: Button,
    // Widget FX transitions & Playground (Tab 7 — Graphics)
    modal_fx_elapsed: f32 = 1.0,
    palette_fx_elapsed: f32 = 1.0,
    fx_kind: FxDemoKind = .coalesce,
    fx_elapsed: f32 = 0.0,
    fx_playing: bool = false,
    fx_ping_count: u32 = 0,
    fx_next_btn: Button,
    fx_replay_btn: Button,
    fx_ping_btn: Button,
    footer: Footer,
    palette: CommandPalette,
    // Stable marker addresses for HitMap registration of SplitPane sizer & Preview buttons
    sizer_hit: u8 = 0,
    gfx_sizer_hit: u8 = 0,
    editor_sizer_hit: u8 = 0,
    preview_primary_hit: u8 = 0,
    preview_secondary_hit: u8 = 0,
    focus: FocusTarget = .boost_btn,
    modal_open: bool = false,
    anim_accum: f32 = 0.0,
    click_count: u32 = 0,
    split_col: u16 = 24,
    gfx_split_col: u16 = 22,
    editor_top_pad: u16 = 0,
    dragging_sizer: bool = false,
    dragging_gfx_sizer: bool = false,
    dragging_editor_sizer: bool = false,
    editor_drag_start_y: u16 = 0,
    editor_drag_start_pad: u16 = 0,
    hover_sizer: bool = false,
    hover_gfx_sizer: bool = false,
    hover_editor_sizer: bool = false,
    hover_preview_primary: bool = false,
    hover_preview_secondary: bool = false,
    last_submitted: std.ArrayList(u8) = .empty,
    last_table_selected: ?usize = null,
    last_finder_picked: ?usize = null,
    last_mouse: ?MouseEvent = null,
    scroll_cooldown: f32 = 0.0,
    last_scroll_x: u16 = 0,
    last_scroll_y: u16 = 0,
    fps_ema: f32 = 60.0,

    pub fn initModel(allocator: std.mem.Allocator) Model {
        var m = Model{
            .allocator = allocator,
            .tabs = Tabs.init(&tab_labels, .{
                .wrap = true,
                .separator = "  ",
            }),
            .input = TextInput.init(allocator, .{
                .placeholder = "Click here or press Tab to type (supports horizontal scroll & paste)...",
                .focused = false,
            }),
            .editor = TextArea.init(allocator, .{
                .focused = false,
                .vi_enabled = true,
                .show_line_numbers = true,
                .syntax_lang = .zig,
                .placeholder = "Multi-line editor (Vi mode: i/a/o/h/j/k/l/w/b/dd/yy/p/u)...",
            }) catch @panic("editor init failed"),
            .boost_btn = Button.init("+10% Speed", .{}),
            .paste_btn = Button.init("Paste Sample", .{}),
            .reset_btn = Button.init("Clear", .{}),
            .modal_btn = Button.init("Open Modal", .{}),
            .vi_btn = Button.init("Vi Mode: ON", .{}),
            .modal_boost_btn = Button.init("+10% Speed", .{}),
            .modal_close_btn = Button.init("Close", .{}),
            .tx_default_btn = Button.init("Default", .{ .kind = .textual, .variant = .default }),
            .tx_primary_btn = Button.init("Primary", .{ .kind = .textual, .variant = .primary }),
            .tx_success_btn = Button.init("Success", .{ .kind = .textual, .variant = .success }),
            .tx_warning_btn = Button.init("Warning", .{ .kind = .textual, .variant = .warning }),
            .tx_danger_btn = Button.init("Danger", .{ .kind = .textual, .variant = .danger }),
            .tx_disabled_btn = Button.init("Disabled", .{ .kind = .textual, .variant = .default, .disabled = true }),
            .rd_default_btn = Button.init("Default", .{ .kind = .rounded, .variant = .default }),
            .rd_primary_btn = Button.init("Primary", .{ .kind = .rounded, .variant = .primary }),
            .rd_success_btn = Button.init("Success", .{ .kind = .rounded, .variant = .success }),
            .rd_warning_btn = Button.init("Warning", .{ .kind = .rounded, .variant = .warning }),
            .rd_danger_btn = Button.init("Danger", .{ .kind = .rounded, .variant = .danger }),
            .pill_default_btn = Button.init("Default", .{ .kind = .pill, .variant = .default }),
            .pill_primary_btn = Button.init("Deploy", .{ .kind = .pill, .variant = .primary }),
            .pill_success_btn = Button.init("Ready", .{ .kind = .pill, .variant = .success }),
            .pill_danger_btn = Button.init("Abort", .{ .kind = .pill, .variant = .danger }),
            .ghost_info_btn = Button.init("Learn More", .{ .kind = .ghost, .variant = .primary }),
            .ghost_cancel_btn = Button.init("Cancel", .{ .kind = .ghost, .variant = .default }),
            .ghost_disabled_btn = Button.init("Locked", .{ .kind = .ghost, .variant = .default, .disabled = true }),
            .form_checkbox = Checkbox.init("Telemetry", .{ .checked = true }),
            .form_switch = Switch.init("CRT Bloom", .{ .checked = false }),
            .form_radio = RadioGroup.init(&radio_perf_options, .{ .orientation = .horizontal, .selected = 1 }),
            .form_dropdown = Dropdown.init(&dropdown_enc_options, .{ .selected = 0 }),
            .toast_btn = Button.init("Toast!", .{ .kind = .pill, .variant = .primary }),
            .confirm_btn = Button.init("Confirm?", .{ .kind = .pill, .variant = .danger }),
            .confirm_dialog = ConfirmDialog.init(
                "Reset Showcase State?",
                "This confirms destructive actions using Textual beveled buttons with HitMap routing and Esc dismiss.",
                .{ .confirm_label = "Confirm", .cancel_label = "Cancel", .confirm_variant = .danger },
            ),
            .list = List.init(&theme_names, .{
                .page_size = 8,
                .prefix_selected = "▸ ",
                .prefix_normal = "  ",
            }),
            .gfx_list = List.init(&gfx_demo_names, .{
                .page_size = 8,
                .prefix_selected = "▸ ",
                .prefix_normal = "  ",
                .focused = false,
            }),
            .fractal = FractalZoomer.init(allocator),
            .three_d = ThreeDRenderer.init(allocator),
            .diode = DiodeSim.init(allocator),
            .diode_slider = Slider.init(.{
                .min = DiodeSim.MIN_VOLTAGE,
                .max = DiodeSim.MAX_VOLTAGE,
                .value = 0.0,
                .step = 0.1,
                .label = "Bias",
                .unit = "V",
                .bipolar_zero = true,
            }),
            .diode_iv_plot = Plot.init(allocator, .{
                .title = "Shockley I-V Curve (mA vs V)",
                .encoder = .braille,
                .x_domain = .{ DiodeSim.MIN_VOLTAGE, DiodeSim.MAX_VOLTAGE },
                .y_domain = .{ -50.0, 60.0 },
                .show_grid = true,
                .show_legend = true,
            }),
            .sandbox = SpriteSandbox.init(allocator),
            .tree = TreeView.init(&.{}, .{}),
            .file_picker = FilePicker.init(allocator, demo_task_io.io(), ".", .{}) catch @panic("file_picker init failed"),
            .explore_toggle_btn = Button.init("Switch: FilePicker", .{ .kind = .pill, .variant = .primary }),
            .explore_card_btn = Button.init("Card Action +1", .{ .kind = .rounded, .variant = .success }),
            .accordion = Accordion.init(&.{}, .{ .allow_multiple = false }),
            .chart_list = List.init(&chart_demo_names, .{
                .page_size = 8,
                .prefix_selected = "▸ ",
                .prefix_normal = "  ",
                .focused = false,
            }),
            .telemetry_plot = Plot.init(allocator, .{
                .title = "System Telemetry (% Load)",
                .encoder = .braille,
                .y_domain = .{ 0.0, 100.0 },
                .show_grid = true,
                .show_legend = true,
            }),
            .table = Table.init(&table_columns, &table_rows, .{
                .page_size = 8,
                .wrap_cells = true,
                .focused = false,
            }),
            .reader_scroll = ScrollView.init(&empty_scroll_child, .{
                .content_height = 28,
                .viewport_height = 12,
                .show_scrollbar = true,
                .focused = false,
            }),
            .finder = FuzzyList.init(allocator, &finder_items, .{
                .placeholder = "Fuzzy filter widgets & features (e.g. 'splt', 'scrv', 'tbl')...",
                .page_size = 10,
                .focused = false,
            }) catch @panic("finder init failed"),
            .progress = ProgressBar.init(.{
                .ratio = 0.35,
                .label = "Meter Speed     ",
                .filled_char = "━",
                .empty_char = "─",
            }),
            .meter_beam = ProgressBar.init(.{
                .ratio = 0.62,
                .label = "Beam Sync       ",
                .filled_char = "█",
                .empty_char = "░",
            }),
            .meter_shader = ProgressBar.init(.{
                .ratio = 0.80,
                .label = "Shader Cache    ",
                .filled_char = "▰",
                .empty_char = "▱",
            }),
            .meter_pool = ProgressBar.init(.{
                .ratio = 0.45,
                .label = "Memory Pool     ",
                .filled_char = "▓",
                .empty_char = "░",
            }),
            .spinner = Spinner.init(.{ .kind = .braille, .label = "braille  · CRT electron beam" }),
            .spinner_dots = Spinner.init(.{ .kind = .dots, .label = "dots     · differential flush" }),
            .spinner_arc = Spinner.init(.{ .kind = .arc, .label = "arc      · Clay 2-pass layout" }),
            .spinner_pulse = Spinner.init(.{ .kind = .pulse, .label = "pulse    · SGR 1006 HitMap" }),
            .spinner_bar = Spinner.init(.{ .kind = .bar, .label = "bar      · UTF-8 grapheme scan" }),
            .spinner_quadrant = Spinner.init(.{ .kind = .quadrant, .label = "quadrant · dylib hot-reload" }),
            .spinner_circle = Spinner.init(.{ .kind = .circle, .label = "circle   · ZON snapshot sync" }),
            .spinner_line = Spinner.init(.{ .kind = .line, .label = "line     · ASCII fallback" }),
            .task_runner = TaskRunner(AsyncTaskMsg).init(allocator, demo_task_io.io()),
            .task_bars = .{
                ProgressBar.init(.{ .ratio = 0.0, .label = "Slot 1          ", .filled_char = "━", .empty_char = "─" }),
                ProgressBar.init(.{ .ratio = 0.0, .label = "Slot 2          ", .filled_char = "━", .empty_char = "─" }),
                ProgressBar.init(.{ .ratio = 0.0, .label = "Slot 3          ", .filled_char = "━", .empty_char = "─" }),
                ProgressBar.init(.{ .ratio = 0.0, .label = "Slot 4          ", .filled_char = "━", .empty_char = "─" }),
            },
            .task_spawn_build_btn = Button.init("+ Build Job", .{}),
            .task_spawn_sync_btn = Button.init("+ Data Sync", .{}),
            .task_cancel_one_btn = Button.init("Cancel Active", .{}),
            .task_cancel_all_btn = Button.init("Cancel All", .{}),
            .fx_next_btn = Button.init("Next Shader", .{}),
            .fx_replay_btn = Button.init("Replay FX", .{}),
            .fx_ping_btn = Button.init("Ping +1 (HitMap)", .{}),
            .footer = Footer.init(&key_bindings, .{}),
            .palette = CommandPalette.init(allocator, &palette_commands, .{
                .title = "Command Palette",
                .placeholder = "Filter commands...",
                .max_width = 58,
                .max_height = 16,
            }) catch @panic("palette init failed"),
            .harness_log = AnsiLogView.init(allocator, .{ .max_lines = 128 }),
            .harness_prompt = PromptInput.init(allocator, .{
                .min_rows = 1,
                .max_rows = 4,
                .focused = false,
            }) catch @panic("prompt init failed"),
        };
        m.harness_log.appendChunk(
            "\x1b[1;36m$ mise exec -- zig build test\x1b[0m\n" ++
                "\x1b[32m  ✓\x1b[0m chat.zig         (49/49)\n" ++
                "\x1b[32m  ✓\x1b[0m log_view.zig     (30/30)\n" ++
                "\x1b[32m  ✓\x1b[0m status_bar.zig   (31/31)\n" ++
                "\x1b[32m  ✓\x1b[0m prompt_input.zig (35/35)\n" ++
                "\x1b[38;2;51;255;136m[PASS] 455/455 · 0 leaks\x1b[0m\n",
        ) catch {};
        m.editor.setText(
            \\// Phosphor Multi-Line Editor (Vi Mode enabled!)
            \\// Normal: h/j/k/l  w/b/e  0/^/$  gg/G  dd/yy/p  x/D/C  J  u / Ctrl+R
            \\// Insert: i/a/I/A/o/O to edit, Esc -> Normal, Esc again -> exit focus
            \\const phosphor = @import("phosphor");
            \\
            \\pub fn view(model: *Model, ui: *phosphor.Ui) phosphor.LayoutNode {
            \\  return ui.vbox(.{
            \\    ui.justified("Phosphor Editor", model.editor.modeLabel()),
            \\    model.editor.node(),
            \\  });
            \\}
        ) catch {};
        m.syncEditorSnapshot();
        m.seedChartData();
        for (&m.wm_shells) |*sh| sh.* = TerminalPane.init(allocator);
        m.wm_inspector_id = m.wm.addWindow("WM Inspector", .{ .x = 3, .y = 1, .w = 42, .h = 13 }, .{
            .closable = false,
            .translucent = false,
        }) orelse 0;
        m.wm_notes_id = m.wm.addWindow("Glass Notes (Drag Me!)", .{ .x = 30, .y = 5, .w = 48, .h = 14 }, .{
            .closable = true,
            .translucent = true,
            .backdrop_opacity = 0.60,
        }) orelse 0;
        m.applyTheme();
        m.syncFocus();
        return m;
    }

    pub fn deinit(self: *Model) void {
        for (&self.wm_shells) |*sh| sh.deinit();
        self.harness_prompt.deinit();
        self.harness_log.deinit();
        self.task_runner.deinit();
        self.sandbox.deinit();
        self.file_picker.deinit();
        self.explore_last_file.deinit(self.allocator);
        self.diode_iv_plot.deinit();
        self.diode.deinit();
        self.telemetry_plot.deinit();
        self.three_d.deinit();
        self.fractal.deinit();
        self.palette.deinit();
        self.finder.deinit();
        self.editor.deinit();
        self.editor_snap_buf.deinit(self.allocator);
        self.input.deinit();
        self.last_submitted.deinit(self.allocator);
    }

    fn syncEditorSnapshot(self: *Model) void {
        const flat = self.editor.getTextAlloc(self.allocator) catch return;
        self.editor_snap_buf.deinit(self.allocator);
        self.editor_snap_buf = std.ArrayList(u8).fromOwnedSlice(flat);
    }

    fn seedChartData(self: *Model) void {
        // 1. Live telemetry series (120 samples: CPU, Mem, Net)
        for (0..self.chart_cpu.len) |i| {
            const t = @as(f64, @floatFromInt(i)) * 0.14 + self.chart_phase;
            self.chart_cpu[i] = std.math.clamp(46.0 + 26.0 * @sin(t) + 12.0 * @sin(t * 2.7) + 6.0 * @cos(t * 0.45), 4.0, 98.0);
            self.chart_mem[i] = std.math.clamp(58.0 + 11.0 * @sin(t * 0.35 + 1.2) + 4.0 * @cos(t * 1.1), 15.0, 92.0);
            self.chart_net[i] = std.math.clamp(22.0 + 18.0 * @abs(@sin(t * 0.8 + 0.6)) + 8.0 * @sin(t * 3.1), 2.0, 88.0);
        }
        // 2. Latency histogram samples (deterministic bimodal distribution in ms)
        for (0..self.chart_hist_samples.len) |i| {
            const u = @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(self.chart_hist_samples.len));
            const base = if (i % 4 == 0) 18.0 + 6.0 * @sin(u * 19.0) else 6.5 + 3.8 * @sin(u * 31.0) + 2.1 * @cos(u * 13.0);
            self.chart_hist_samples[i] = @max(0.5, base);
        }
        // 3. 8x24 heatmap intensity matrix (core load wave)
        for (0..8) |r| {
            for (0..24) |c| {
                const fr = @as(f64, @floatFromInt(r)) / 7.0;
                const fc = @as(f64, @floatFromInt(c)) / 23.0;
                const v = 0.5 + 0.35 * @sin(fc * 6.283 + fr * 2.4 + self.chart_phase) * @cos(fr * 3.1415 - fc * 1.7);
                self.chart_heatmap[r * 24 + c] = std.math.clamp(v * 100.0, 0.0, 100.0);
            }
        }
        // 4. 24 OHLC candlesticks (deterministic realistic price walk)
        var price: f64 = 142.0;
        for (0..self.chart_candles.len) |i| {
            const fi = @as(f64, @floatFromInt(i));
            const delta = 3.2 * @sin(fi * 0.65 + 0.4) + 1.9 * @cos(fi * 1.45);
            const open = price;
            const close = open + delta;
            const wick_hi = 1.4 + 1.8 * @abs(@sin(fi * 1.9));
            const wick_lo = 1.2 + 1.6 * @abs(@cos(fi * 1.3));
            const high = @max(open, close) + wick_hi;
            const low = @min(open, close) - wick_lo;
            self.chart_candles[i] = .{
                .open = open,
                .high = high,
                .low = low,
                .close = close,
            };
            price = close;
        }
    }

    fn advanceChartTelemetry(self: *Model, dt: f32) void {
        if (!self.chart_live) return;
        self.chart_phase += @as(f64, dt) * 2.2;
        // Shift left by 1 and append fresh sample
        const n = self.chart_cpu.len;
        for (0..n - 1) |i| {
            self.chart_cpu[i] = self.chart_cpu[i + 1];
            self.chart_mem[i] = self.chart_mem[i + 1];
            self.chart_net[i] = self.chart_net[i + 1];
        }
        const t = @as(f64, @floatFromInt(n - 1)) * 0.14 + self.chart_phase;
        self.chart_cpu[n - 1] = std.math.clamp(46.0 + 26.0 * @sin(t) + 12.0 * @sin(t * 2.7) + 6.0 * @cos(t * 0.45), 4.0, 98.0);
        self.chart_mem[n - 1] = std.math.clamp(58.0 + 11.0 * @sin(t * 0.35 + 1.2) + 4.0 * @cos(t * 1.1), 15.0, 92.0);
        self.chart_net[n - 1] = std.math.clamp(22.0 + 18.0 * @abs(@sin(t * 0.8 + 0.6)) + 8.0 * @sin(t * 3.1), 2.0, 88.0);
        for (0..8) |r| {
            for (0..24) |c| {
                const fr = @as(f64, @floatFromInt(r)) / 7.0;
                const fc = @as(f64, @floatFromInt(c)) / 23.0;
                const v = 0.5 + 0.35 * @sin(fc * 6.283 + fr * 2.4 + self.chart_phase) * @cos(fr * 3.1415 - fc * 1.7);
                self.chart_heatmap[r * 24 + c] = std.math.clamp(v * 100.0, 0.0, 100.0);
            }
        }
    }

    pub fn currentTheme(self: *const Model) Theme {
        const idx = @min(self.list.selected, themes.len - 1);
        return themes[idx];
    }

    /// Maps `progress.ratio` (0.0..1.0) to a live animation speed multiplier (0.0x paused at 0%, 0.2x..4.0x otherwise).
    pub fn meterSpeedMultiplier(self: *const Model) f32 {
        const r = self.progress.clampedRatio();
        if (r <= 0.001) return 0.0;
        return 0.2 + r * 3.8;
    }

    /// Spawn a real background OS-thread job via `TaskRunner` without blocking the TUI.
    pub fn spawnDemoTask(self: *Model, label: []const u8, steps: u8, step_ms: u64) void {
        // Prefer an inactive slot; otherwise wrap around.
        var chosen: u8 = self.task_next_slot;
        for (0..MAX_ASYNC_SLOTS) |i| {
            const idx: u8 = @intCast((self.task_next_slot + i) % MAX_ASYNC_SLOTS);
            const slot = &self.task_slots[idx];
            if (!slot.used or slot.last_state == .completed or slot.last_state == .cancelled or slot.last_state == .failed) {
                chosen = idx;
                break;
            }
        }
        // If replacing an active slot, request cancel on its old task first.
        if (self.task_slots[chosen].used) {
            _ = self.task_runner.cancel(self.task_slots[chosen].id);
        }
        const id = self.task_runner.spawn(label, DemoJobConfig{
            .slot = chosen,
            .steps = steps,
            .step_ms = step_ms,
        }, runDemoBackgroundJob) catch return;

        self.task_slots[chosen] = .{
            .id = id,
            .label = label,
            .progress = 0.0,
            .last_state = .running,
            .used = true,
        };
        self.task_bars[chosen].label = label;
        self.task_bars[chosen].setRatio(0.0);
        self.task_next_slot = @intCast((chosen + 1) % MAX_ASYNC_SLOTS);
    }

    pub fn cancelLatestActiveTask(self: *Model) bool {
        for (0..MAX_ASYNC_SLOTS) |i| {
            const slot = &self.task_slots[i];
            if (slot.used) {
                const st = self.task_runner.statusOf(slot.id) orelse slot.last_state;
                if (st == .pending or st == .running) {
                    const ok = self.task_runner.cancel(slot.id);
                    if (ok) slot.last_state = .cancelling;
                    return ok;
                }
            }
        }
        return false;
    }

    pub fn drainTaskEvents(self: *Model) void {
        var buf: [64]AsyncTaskMsg = undefined;
        while (true) {
            const msgs = self.task_runner.drainMessages(&buf);
            if (msgs.len == 0) break;
            for (msgs) |m| {
                self.task_msgs_received += 1;
                if (m.slot < MAX_ASYNC_SLOTS) {
                    var slot = &self.task_slots[m.slot];
                    if (slot.used and slot.id == m.id) {
                        slot.progress = m.progress;
                        self.task_bars[m.slot].setRatio(m.progress);
                    }
                }
            }
        }
        _ = self.task_runner.reapFinished();
        for (&self.task_slots) |*slot| {
            if (slot.used) {
                if (self.task_runner.statusOf(slot.id)) |st| {
                    slot.last_state = st;
                }
            }
        }
    }

    pub fn replayFx(self: *Model) void {
        self.fx_elapsed = 0.0;
        self.fx_playing = true;
    }

    pub fn currentFx(self: *const Model) Fx {
        return self.fx_kind.makeFx(self.fx_elapsed, self.currentTheme().accent);
    }

    /// True only when the active tab has a running animation (drives dynamic `subs.animation_frame`
    /// so idle tabs/paused demos render on demand with 0% CPU and zero idle frame spam).
    pub fn isAnimating(self: *const Model) bool {
        if (@constCast(&self.task_runner).activeCount() > 0) return true;
        if (self.toasts.hasActive()) return true;
        if (self.modal_open and self.modal_fx_elapsed < 0.28) return true;
        if (self.palette.is_open and self.palette_fx_elapsed < 0.28) return true;
        return switch (self.tabs.active) {
            5 => !self.meters_paused and self.meterSpeedMultiplier() > 0.0,
            6 => switch (self.gfx_list.selected) {
                0 => self.fractal.auto_zoom or self.fractal.julia_morph or self.fractal.color_cycle,
                1 => self.three_d.auto_rotate or self.three_d.surface_fx != .none,
                2 => self.diode.running,
                3 => self.fx_playing and self.currentFx().isActive(),
                else => self.sandbox.running or self.sandbox.emitter.activeCount() > 0 or self.sandbox.camera.shake_time > 0.0,
            },
            7 => self.chart_live,
            11 => blk: {
                if (self.wm.isAnimating() or self.wm_fractal_bg) break :blk true;
                for (self.wm_shells) |sh| {
                    if (sh.isRunning()) break :blk true;
                }
                break :blk false;
            },
            else => false,
        };
    }

    fn focusedShellSlot(self: *const Model) ?usize {
        const fid = self.wm.focused_id orelse return null;
        for (self.wm_shell_win_ids, 0..) |wid, i| {
            if (wid != 0 and wid == fid) return i;
        }
        return null;
    }

    fn spawnShellWindow(self: *Model) void {
        var free_slot: ?usize = null;
        for (self.wm_shell_win_ids, 0..) |wid, i| {
            if (wid == 0) {
                free_slot = i;
                break;
            }
        }
        const slot = free_slot orelse {
            self.toasts.push(.warning, "Max 4 live shell windows open", 2.2);
            return;
        };
        const titles = [4][]const u8{ "Shell #1 (zsh)", "Shell #2 (zsh)", "Shell #3 (zsh)", "Shell #4 (zsh)" };
        const vp = self.wm.last_viewport;
        const w: u16 = @max(@min(@as(u16, 56), vp.w -| 4), 28);
        const h: u16 = @max(@min(@as(u16, 16), vp.h -| 4), 8);
        const x: u16 = @min(@as(u16, @intCast(4 + slot * 6)), vp.w -| w);
        const y: u16 = @min(@as(u16, @intCast(2 + slot * 2)), vp.h -| h);
        const wid = self.wm.addWindow(titles[slot], .{ .x = x, .y = y, .w = w, .h = h }, .{
            .translucent = self.wm_fractal_bg,
            .backdrop_opacity = 0.62,
        }) orelse return;
        self.wm_shell_win_ids[slot] = wid;
        if (self.wm_shells[slot].spawnShell(w -| 2, h -| 2)) |_| {
            self.wm_shell_input = true;
            self.toasts.push(.success, "Live shell spawned! (Ctrl+G for WM keys)", 2.6);
        } else |_| {
            self.wm_shells[slot].resizeGrid(w -| 2, h -| 2) catch {};
            self.wm_shells[slot].feedBytes("Shell PTY unavailable in this sandbox.\r\n");
            self.toasts.push(.warning, "PTY unavailable in sandboxed env", 2.4);
        }
    }

    fn spawnNoteWindow(self: *Model) void {
        const vp = self.wm.last_viewport;
        const w: u16 = @max(@min(@as(u16, 40), vp.w -| 4), 24);
        const h: u16 = @max(@min(@as(u16, 11), vp.h -| 4), 7);
        const off: u16 = @intCast((self.wm_note_seq % 5) * 4);
        const x: u16 = @min(8 + off, vp.w -| w);
        const y: u16 = @min(3 + (off / 2), vp.h -| h);
        const titles = [_][]const u8{ "Glass Note #1", "Glass Note #2", "Glass Note #3", "Glass Note #4", "Glass Note #5", "Glass Note #6" };
        const title = titles[self.wm_note_seq % titles.len];
        self.wm_note_seq += 1;
        _ = self.wm.addWindow(title, .{ .x = x, .y = y, .w = w, .h = h }, .{
            .translucent = true,
            .backdrop_opacity = 0.60,
        });
        self.wm_shell_input = false;
    }

    fn applyCopyStyle(self: *Model, trigger_preview: bool) void {
        const th = self.currentTheme();
        const modes = [_]phosphor.SelectionMode{ .tinted, .reverse, .neon_edge, .gradient_sweep, .aurora, .crt_scan };
        const fxs = [_]phosphor.CopyFx{ .shimmer, .pulse, .ripple, .sparkle, .dissolve, .wipe_right };
        var st = phosphor.SelectionStyle.fromColors(th.accent, th.secondary);
        st.mode = modes[@min(self.copy_select_list.selected, modes.len - 1)];
        st.copy_fx = fxs[@min(self.copy_fx_list.selected, fxs.len - 1)];
        phosphor.setSelectionStyle(st);
        if (trigger_preview) {
            if (phosphor.hitMap().boundsOf(&self.copy_sandbox_md)) |b| {
                phosphor.requestSelectionPreview(b, 0.42);
            }
        }
    }

    fn applyTheme(self: *Model) void {
        const th = self.currentTheme();
        self.applyCopyStyle(false);
        th.apply(&self.copy_select_list);
        th.apply(&self.copy_fx_list);
        self.copy_sandbox_md.h1_style = .{ .fg = .{ .rgb = th.accent }, .bold = true };
        self.copy_sandbox_md.h2_style = .{ .fg = .{ .rgb = th.secondary }, .bold = true };
        self.copy_sandbox_md.h3_style = .{ .fg = .{ .rgb = th.accent }, .bold = true };
        self.copy_sandbox_md.text_style = .{ .fg = .{ .rgb = th.text } };
        self.copy_sandbox_md.syntax_theme = th.toPhosphor().toSyntaxTheme();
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
        self.boost_btn.style = .{ .fg = .{ .rgb = th.muted } };
        self.boost_btn.hover_style = .{ .fg = .{ .rgb = th.text } };
        self.boost_btn.focused_style = .{ .fg = .{ .rgb = th.accent }, .bold = true };
        for (&[_]*Button{
            &self.task_spawn_build_btn,
            &self.task_spawn_sync_btn,
            &self.task_cancel_one_btn,
            &self.task_cancel_all_btn,
            &self.fx_next_btn,
            &self.fx_replay_btn,
            &self.fx_ping_btn,
        }) |btn| {
            btn.style = .{ .fg = .{ .rgb = th.muted } };
            btn.hover_style = .{ .fg = .{ .rgb = th.text } };
            btn.focused_style = .{ .fg = .{ .rgb = th.accent }, .bold = true };
        }
        for (&self.task_bars) |*bar| {
            bar.filled_style = .{ .fg = .{ .rgb = th.bar_filled } };
            bar.empty_style = .{ .fg = .{ .rgb = th.bar_empty } };
            bar.label_style = .{ .fg = .{ .rgb = th.text } };
        }
        self.paste_btn.style = .{ .fg = .{ .rgb = th.muted } };
        self.paste_btn.hover_style = .{ .fg = .{ .rgb = th.text } };
        self.paste_btn.focused_style = .{ .fg = .{ .rgb = th.secondary }, .bold = true };
        self.reset_btn.style = .{ .fg = .{ .rgb = th.muted } };
        self.reset_btn.hover_style = .{ .fg = .{ .rgb = th.text } };
        self.reset_btn.focused_style = .{ .fg = .{ .rgb = th.secondary }, .bold = true };
        self.modal_btn.style = .{ .fg = .{ .rgb = th.muted } };
        self.modal_btn.hover_style = .{ .fg = .{ .rgb = th.text } };
        self.modal_btn.focused_style = .{ .fg = .{ .rgb = th.accent }, .bold = true };
        self.vi_btn.style = .{ .fg = .{ .rgb = th.muted } };
        self.vi_btn.hover_style = .{ .fg = .{ .rgb = th.text } };
        self.vi_btn.focused_style = .{ .fg = .{ .rgb = th.secondary }, .bold = true };
        self.editor.style = .{ .fg = .{ .rgb = th.muted } };
        self.editor.focused_style = .{ .fg = .{ .rgb = th.text } };
        self.editor.gutter_style = .{ .fg = .{ .rgb = th.border } };
        self.editor.gutter_active_style = .{ .fg = .{ .rgb = th.accent }, .bold = true };
        self.editor.cursor_normal_style = .{ .fg = .{ .rgb = th.accent }, .reverse = true, .bold = true };
        self.editor.cursor_insert_style = .{ .fg = .{ .rgb = th.secondary }, .reverse = true };
        self.modal_boost_btn.style = .{ .fg = .{ .rgb = th.text } };
        self.modal_boost_btn.hover_style = .{ .fg = .{ .rgb = th.accent }, .bold = true };
        self.modal_boost_btn.focused_style = .{ .fg = .{ .rgb = th.accent }, .bold = true };
        self.modal_close_btn.style = .{ .fg = .{ .rgb = th.muted } };
        self.modal_close_btn.hover_style = .{ .fg = .{ .rgb = th.secondary }, .bold = true };
        self.modal_close_btn.focused_style = .{ .fg = .{ .rgb = th.secondary }, .bold = true };
        self.list.style = .{ .fg = .{ .rgb = th.muted } };
        self.list.hover_style = .{ .fg = .{ .rgb = th.text } };
        self.list.highlight_style = .{ .fg = .{ .rgb = th.accent }, .bold = true };
        self.gfx_list.style = .{ .fg = .{ .rgb = th.muted } };
        self.gfx_list.hover_style = .{ .fg = .{ .rgb = th.text } };
        self.gfx_list.highlight_style = .{ .fg = .{ .rgb = th.accent }, .bold = true };
        self.chart_list.style = .{ .fg = .{ .rgb = th.muted } };
        self.chart_list.hover_style = .{ .fg = .{ .rgb = th.text } };
        self.chart_list.highlight_style = .{ .fg = .{ .rgb = th.accent }, .bold = true };
        self.table.style = .{ .fg = .{ .rgb = th.text } };
        self.table.header_style = .{ .fg = .{ .rgb = th.accent }, .bold = true };
        self.table.border_style = .{ .fg = .{ .rgb = th.border } };
        self.table.highlight_style = .{ .fg = .{ .rgb = th.accent }, .bold = true };
        self.table.hover_style = .{ .fg = .{ .rgb = th.secondary } };
        self.reader_scroll.scrollbar_style = .{ .fg = .{ .rgb = th.border } };
        self.reader_scroll.scrollbar_thumb_style = .{ .fg = .{ .rgb = th.accent } };
        self.finder.item_style = .{ .fg = .{ .rgb = th.muted } };
        self.finder.selected_style = .{ .fg = .{ .rgb = th.accent }, .bold = true };
        self.finder.hover_style = .{ .fg = .{ .rgb = th.text } };
        self.finder.match_style = .{ .fg = .{ .rgb = th.secondary }, .bold = true };
        self.finder.empty_style = .{ .fg = .{ .rgb = th.muted }, .italic = true };
        self.finder.input.style = .{ .fg = .{ .rgb = th.muted }, .bg = .{ .rgb = th.surface_hover } };
        self.finder.input.focused_style = .{ .fg = .{ .rgb = th.text }, .bg = .{ .rgb = th.surface_hover } };
        self.finder.input.placeholder_style = .{ .fg = .{ .rgb = th.muted }, .bg = .{ .rgb = th.surface_hover }, .italic = true };
        self.progress.filled_style = .{ .fg = .{ .rgb = th.bar_filled } };
        self.progress.empty_style = .{ .fg = .{ .rgb = th.bar_empty } };
        self.progress.label_style = .{ .fg = .{ .rgb = th.text } };
        self.diode_slider.label_style = .{ .fg = .{ .rgb = th.text }, .bold = true };
        self.diode_slider.track_style = .{ .fg = .{ .rgb = th.bar_empty } };
        self.diode_slider.fill_style = .{ .fg = .{ .rgb = 0x33FF88 } };
        self.diode_slider.neg_fill_style = .{ .fg = .{ .rgb = 0xFF6688 } };
        self.diode_slider.thumb_style = .{ .fg = .{ .rgb = th.accent }, .bold = true };
        self.diode_slider.value_style = .{ .fg = .{ .rgb = th.secondary }, .bold = true };
        self.meter_beam.filled_style = .{ .fg = .{ .rgb = th.accent } };
        self.meter_beam.empty_style = .{ .fg = .{ .rgb = th.bar_empty } };
        self.meter_beam.label_style = .{ .fg = .{ .rgb = th.muted } };
        self.meter_shader.filled_style = .{ .fg = .{ .rgb = th.secondary } };
        self.meter_shader.empty_style = .{ .fg = .{ .rgb = th.bar_empty } };
        self.meter_shader.label_style = .{ .fg = .{ .rgb = th.muted } };
        self.meter_pool.filled_style = .{ .fg = .{ .rgb = SplitPane.brightenRgb(th.accent, 25) } };
        self.meter_pool.empty_style = .{ .fg = .{ .rgb = th.bar_empty } };
        self.meter_pool.label_style = .{ .fg = .{ .rgb = th.muted } };
        const spinners = [_]*Spinner{
            &self.spinner,
            &self.spinner_dots,
            &self.spinner_arc,
            &self.spinner_pulse,
            &self.spinner_bar,
            &self.spinner_quadrant,
            &self.spinner_circle,
            &self.spinner_line,
        };
        for (spinners, 0..) |sp, idx| {
            sp.style = .{ .fg = .{ .rgb = if (idx % 2 == 0) th.accent else th.secondary } };
            sp.label_style = .{ .fg = .{ .rgb = th.text } };
        }
        self.footer.key_style = .{ .fg = .{ .rgb = th.accent }, .bold = true };
        self.footer.desc_style = .{ .fg = .{ .rgb = th.muted } };
        self.footer.sep_style = .{ .fg = .{ .rgb = th.border } };
        self.palette.border_style = .{ .fg = .{ .rgb = th.border } };
        self.palette.title_style = .{ .fg = .{ .rgb = th.accent }, .bold = true };
        self.palette.hint_style = .{ .fg = .{ .rgb = th.muted } };
        self.palette.list.selected_style = .{ .fg = .{ .rgb = th.accent }, .bold = true };
        self.palette.list.match_style = .{ .fg = .{ .rgb = th.secondary }, .bold = true };
    }

    fn clampSplit(self: *Model, desired: u16) u16 {
        return SplitPane.clampSplit(@intCast(@min(self.size.w, 65535)), desired, 16, 22);
    }

    fn splitInnerHeight(self: *const Model) usize {
        if (phosphor.hitMap().boundsOf(&self.list)) |b| {
            return @max(b.h, 1);
        }
        return @intCast(@max(self.size.h -| 9, 1));
    }

    fn isTextInputFocused(self: *const Model) bool {
        return self.input.focused or self.editor.focused or (self.tabs.active == 4 and self.finder.focused);
    }

    fn galleryButtons(self: *Model) [18]*Button {
        return .{
            &self.tx_default_btn,
            &self.tx_primary_btn,
            &self.tx_success_btn,
            &self.tx_warning_btn,
            &self.tx_danger_btn,
            &self.tx_disabled_btn,
            &self.rd_default_btn,
            &self.rd_primary_btn,
            &self.rd_success_btn,
            &self.rd_warning_btn,
            &self.rd_danger_btn,
            &self.pill_default_btn,
            &self.pill_primary_btn,
            &self.pill_success_btn,
            &self.pill_danger_btn,
            &self.ghost_info_btn,
            &self.ghost_cancel_btn,
            &self.ghost_disabled_btn,
        };
    }

    fn syncFocus(self: *Model) void {
        self.input.focused = (self.tabs.active == 0 and self.focus == .input);
        self.editor.focused = (self.tabs.active == 8 and self.focus == .editor);
        self.boost_btn.focused = (self.tabs.active == 0 and self.focus == .boost_btn);
        self.paste_btn.focused = (self.tabs.active == 0 and self.focus == .paste_btn);
        self.reset_btn.focused = (self.tabs.active == 0 and self.focus == .reset_btn);
        self.modal_btn.focused = (self.tabs.active == 0 and self.focus == .modal_btn);
        self.vi_btn.focused = (self.tabs.active == 8 and self.focus == .vi_btn);
        self.list.focused = (self.tabs.active == 1);
        self.table.focused = (self.tabs.active == 2);
        self.reader_scroll.focused = (self.tabs.active == 3);
        self.finder.setFocused(self.tabs.active == 4);
        self.gfx_list.focused = (self.tabs.active == 6);
        self.chart_list.focused = (self.tabs.active == 7);
        self.harness_prompt.focused = (self.tabs.active == 10);
    }

    /// Pure layout-driven hover detection via `phosphor.hitMap()` — zero hardcoded coordinates!
    fn updateHover(self: *Model, x: u16, y: u16) void {
        const hits = phosphor.hitMap();

        // Modal overlay buttons (when open)
        self.modal_boost_btn.hovered = self.modal_open and hits.contains(&self.modal_boost_btn, x, y);
        self.modal_close_btn.hovered = self.modal_open and hits.contains(&self.modal_close_btn, x, y);

        // Tab bar hover
        if (hits.localPos(&self.tabs, x, y)) |pos| {
            self.tabs.hovered = self.tabs.tabAtX(pos.x);
        } else {
            self.tabs.hovered = null;
        }

        // Inputs tab buttons & horizontal editor sizer
        self.boost_btn.hovered = hits.contains(&self.boost_btn, x, y);
        self.paste_btn.hovered = hits.contains(&self.paste_btn, x, y);
        self.reset_btn.hovered = hits.contains(&self.reset_btn, x, y);
        self.modal_btn.hovered = hits.contains(&self.modal_btn, x, y);
        self.form_checkbox.hovered = self.tabs.active == 0 and hits.contains(&self.form_checkbox, x, y);
        self.form_switch.hovered = self.tabs.active == 0 and hits.contains(&self.form_switch, x, y);
        self.form_dropdown.hovered = self.tabs.active == 0 and hits.contains(&self.form_dropdown, x, y);
        self.toast_btn.hovered = self.tabs.active == 0 and hits.contains(&self.toast_btn, x, y);
        self.confirm_btn.hovered = self.tabs.active == 0 and hits.contains(&self.confirm_btn, x, y);
        self.vi_btn.hovered = self.tabs.active == 8 and hits.contains(&self.vi_btn, x, y);
        for (self.galleryButtons()) |btn| {
            btn.hovered = self.tabs.active == 0 and !btn.disabled and hits.contains(btn, x, y);
        }
        self.task_spawn_build_btn.hovered = self.tabs.active == 5 and hits.contains(&self.task_spawn_build_btn, x, y);
        self.task_spawn_sync_btn.hovered = self.tabs.active == 5 and hits.contains(&self.task_spawn_sync_btn, x, y);
        self.task_cancel_one_btn.hovered = self.tabs.active == 5 and hits.contains(&self.task_cancel_one_btn, x, y);
        self.task_cancel_all_btn.hovered = self.tabs.active == 5 and hits.contains(&self.task_cancel_all_btn, x, y);
        self.fx_next_btn.hovered = self.tabs.active == 6 and self.gfx_list.selected == 3 and hits.contains(&self.fx_next_btn, x, y);
        self.fx_replay_btn.hovered = self.tabs.active == 6 and self.gfx_list.selected == 3 and hits.contains(&self.fx_replay_btn, x, y);
        self.fx_ping_btn.hovered = self.tabs.active == 6 and self.gfx_list.selected == 3 and hits.contains(&self.fx_ping_btn, x, y);
        self.hover_editor_sizer = self.tabs.active == 8 and hits.contains(&self.editor_sizer_hit, x, y);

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

        // Table tab: wrapped-row HitMap hover
        if (hits.boundsOf(&self.table)) |tb| {
            if (hits.localPos(&self.table, x, y)) |pos| {
                self.table.hovered = self.table.rowAtLocalYForWidth(pos.y, tb.w);
            } else {
                self.table.hovered = null;
            }
        } else {
            self.table.hovered = null;
        }

        // Finder tab: FuzzyList filtered-row HitMap hover
        if (hits.localPos(self.finder.listPtr(), x, y)) |pos| {
            const idx = self.finder.scroll_offset + pos.y;
            self.finder.hovered = if (idx < self.finder.filteredCount()) idx else null;
        } else {
            self.finder.hovered = null;
        }

        // Graphics tab: sidebar list, sizer & diode slider HitMap hover
        self.diode_slider.hovered = self.tabs.active == 6 and self.gfx_list.selected == 2 and hits.contains(&self.diode_slider, x, y);
        self.hover_gfx_sizer = hits.contains(&self.gfx_sizer_hit, x, y);
        if (!self.hover_gfx_sizer) {
            if (hits.localPos(&self.gfx_list, x, y)) |pos| {
                const idx = self.gfx_list.scroll_offset + pos.y;
                self.gfx_list.hovered = if (idx < self.gfx_list.items.len) idx else null;
            } else {
                self.gfx_list.hovered = null;
            }
        } else {
            self.gfx_list.hovered = null;
        }

        // Charts tab: sidebar list, sizer & interactive Plot crosshair HitMap hover
        self.hover_chart_sizer = hits.contains(&self.chart_sizer_hit, x, y);
        if (!self.hover_chart_sizer) {
            if (hits.localPos(&self.chart_list, x, y)) |pos| {
                const idx = self.chart_list.scroll_offset + pos.y;
                self.chart_list.hovered = if (idx < self.chart_list.items.len) idx else null;
            } else {
                self.chart_list.hovered = null;
            }
        } else {
            self.chart_list.hovered = null;
        }
        if (self.tabs.active == 7 and self.chart_list.selected == 0) {
            if (hits.localPos(&self.telemetry_plot, x, y)) |pos| {
                self.telemetry_plot.hover = self.telemetry_plot.hitTest(pos.x, pos.y);
            } else {
                self.telemetry_plot.hover = null;
            }
        } else {
            self.telemetry_plot.hover = null;
        }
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
    table_selected: usize = 0,
    reader_offset: usize = 0,
    finder_query: []const u8 = "",
    gfx_demo: usize = 0,
    chart_demo: usize = 0,
    editor_text: []const u8 = "",
    editor_row: usize = 0,
    editor_col: usize = 0,
    editor_vi_enabled: bool = true,
    editor_vi_insert: bool = false,
    fractal: FractalZoomer.Preset = .{},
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
        .table_selected = model.table.selected,
        .reader_offset = model.reader_scroll.offset_y,
        .finder_query = model.finder.query(),
        .gfx_demo = model.gfx_list.selected,
        .chart_demo = model.chart_list.selected,
        .editor_text = model.editor_snap_buf.items,
        .editor_row = model.editor.cursor_row,
        .editor_col = model.editor.cursor_col,
        .editor_vi_enabled = model.editor.vi_enabled,
        .editor_vi_insert = model.editor.vi_mode == .insert,
        .fractal = model.fractal.toPreset(),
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
    model.table.selected = @min(snap.table_selected, table_rows.len - 1);
    model.reader_scroll.offset_y = snap.reader_offset;
    model.finder.setQuery(snap.finder_query) catch {};
    model.gfx_list.selected = @min(snap.gfx_demo, gfx_demo_names.len - 1);
    model.chart_list.selected = @min(snap.chart_demo, chart_demo_names.len - 1);
    model.fractal.applyPreset(snap.fractal);
    if (snap.editor_text.len > 0) {
        model.editor.setText(snap.editor_text) catch {};
        model.editor.cursor_row = @min(snap.editor_row, model.editor.lineCount() -| 1);
        model.editor.cursor_col = @min(snap.editor_col, model.editor.currentLine().len);
        model.editor.vi_enabled = snap.editor_vi_enabled;
        model.editor.vi_mode = if (!snap.editor_vi_enabled or snap.editor_vi_insert) .insert else .normal;
        model.vi_btn.label = if (model.editor.vi_enabled) "Vi Mode: ON" else "Vi Mode: OFF";
        model.syncEditorSnapshot();
    }
    model.applyTheme();
    model.syncFocus();
}

pub const Msg = union(enum) {
    key: Key,
    mouse: MouseEvent,
    resize: Size,
    tick: f32,
    boost_progress,
    paste_sample,
    reset_progress,
    open_modal,
    toggle_vi,
};

pub fn update(model: *Model, msg: Msg, _: std.mem.Allocator) Effect(Msg) {
    switch (msg) {
        .resize => |new_size| {
            model.size = new_size;
            model.split_col = model.clampSplit(model.split_col);
            model.gfx_split_col = SplitPane.clampSplit(@intCast(@min(new_size.w, 65535)), model.gfx_split_col, 16, 20);
            model.chart_split_col = SplitPane.clampSplit(@intCast(@min(new_size.w, 65535)), model.chart_split_col, 16, 20);
            const inner_h: usize = @intCast(@max(new_size.h -| 9, 1));
            model.list.setViewportHeight(inner_h);
            model.gfx_list.setViewportHeight(inner_h);
            model.chart_list.setViewportHeight(inner_h);
            const tbl_w: u16 = @intCast(@max(new_size.w -| 4, 1));
            const tbl_h: u16 = @intCast(@max(new_size.h -| 10, 1));
            model.table.setViewportSize(.{ .w = tbl_w, .h = tbl_h });
            model.reader_scroll.setViewportHeight(@max(inner_h -| 3, 1));
            model.finder.setViewportHeight(@max(inner_h -| 3, 1));
        },
        .tick => |dt| {
            if (dt >= 0.001) {
                const inst_fps = @min(1.0 / dt, 999.0);
                model.fps_ema = model.fps_ema * 0.90 + inst_fps * 0.10;
            }
            if (model.scroll_cooldown > 0.0) {
                model.scroll_cooldown = @max(0.0, model.scroll_cooldown - dt);
            }
            // Drain async background TaskRunner messages (non-blocking across all tabs)
            model.drainTaskEvents();
            model.toasts.tick(dt);
            // Advance Modal / CommandPalette FX transitions (auto-stop at 0.28s for 0% idle CPU)
            if (model.modal_open and model.modal_fx_elapsed < 0.28) {
                model.modal_fx_elapsed = @min(0.28, model.modal_fx_elapsed + dt);
            }
            if (model.palette.is_open and model.palette_fx_elapsed < 0.28) {
                model.palette_fx_elapsed = @min(0.28, model.palette_fx_elapsed + dt);
            }
            if (model.tabs.active == 6) {
                switch (model.gfx_list.selected) {
                    0 => model.fractal.tick(dt),
                    1 => model.three_d.tick(dt),
                    2 => model.diode.tick(dt),
                    3 => {
                        if (model.fx_playing) {
                            model.fx_elapsed += dt;
                            if (!model.currentFx().isActive()) {
                                model.fx_playing = false;
                            }
                        }
                    },
                    else => model.sandbox.tick(dt),
                }
            } else if (model.tabs.active == 7) {
                model.advanceChartTelemetry(dt);
            } else if (model.tabs.active == 11) {
                _ = model.wm.tick(dt);
                for (&model.wm_shells) |*sh| {
                    _ = sh.poll();
                }
                if (model.wm_fractal_bg) {
                    model.fractal.tick(dt);
                }
            }
            model.anim_accum += dt * model.meterSpeedMultiplier();
            var steps: u8 = 0;
            while (model.anim_accum >= 0.10 and steps < 4) : (steps += 1) {
                model.anim_accum -= 0.10;
                model.spinner.tick();
                model.spinner_dots.tick();
                model.spinner_arc.tick();
                model.spinner_pulse.tick();
                model.spinner_bar.tick();
                model.spinner_quadrant.tick();
                model.spinner_circle.tick();
                model.spinner_line.tick();

                if (!model.meters_paused) {
                    const next_beam = model.meter_beam.ratio + 0.015;
                    model.meter_beam.setRatio(if (next_beam > 1.0) 0.0 else next_beam);
                    const next_shader = model.meter_shader.ratio + 0.008;
                    model.meter_shader.setRatio(if (next_shader > 1.0) 0.0 else next_shader);
                    const next_pool = model.meter_pool.ratio + 0.022;
                    model.meter_pool.setRatio(if (next_pool > 1.0) 0.0 else next_pool);
                }
            }
            if (model.anim_accum >= 0.10) model.anim_accum = 0.0;
        },
        .boost_progress => {
            model.click_count += 1;
            model.progress.setRatio(model.progress.ratio + 0.10);
        },
        .paste_sample => {
            _ = model.input.paste("Phosphor TEA · Clay 2-pass layout · SGR 1006 HitMap · 24-bit TrueColor") catch .none;
            model.focus = .input;
            model.syncFocus();
        },
        .reset_progress => {
            model.click_count = 0;
            model.progress.setRatio(0.0);
            model.input.clear();
            model.last_submitted.clearRetainingCapacity();
        },
        .open_modal => {
            model.modal_open = true;
            model.modal_fx_elapsed = 0.10;
        },
        .toggle_vi => {
            model.editor.toggleViMode();
            model.vi_btn.label = if (model.editor.vi_enabled) "Vi Mode: ON" else "Vi Mode: OFF";
        },
        .mouse => |ev| {
            model.last_mouse = ev;
            const hits = phosphor.hitMap();

            if (ev.kind == .release) {
                for (model.galleryButtons()) |btn| btn.pressed = false;
            }
            if (model.dragging_sizer or model.dragging_gfx_sizer or model.dragging_chart_sizer or model.dragging_editor_sizer or model.diode_slider.dragging or model.three_d.dragging or model.fractal.dragging or model.wm.isDraggingOrResizing()) {
                phosphor.suppressTextSelection();
            }
            if (model.tabs.active == 11) {
                if (hits.boundsOf(&model.wm)) |wb| {
                    const in_wm = (ev.x >= wb.x and ev.x < wb.x +| wb.w and ev.y >= wb.y and ev.y < wb.y +| wb.h);
                    if (in_wm or model.wm.isDraggingOrResizing()) {
                        const lx: u16 = ev.x -| wb.x;
                        const ly: u16 = ev.y -| wb.y;
                        const act = model.wm.handleMouse(lx, ly, ev);
                        switch (act) {
                            .consumed, .snapped, .split => {
                                phosphor.suppressTextSelection();
                                return .none;
                            },
                            .closed => |cid| {
                                phosphor.suppressTextSelection();
                                for (&model.wm_shell_win_ids, 0..) |*swid, slot| {
                                    if (swid.* == cid) {
                                        model.wm_shells[slot].stop();
                                        swid.* = 0;
                                    }
                                }
                                model.wm_shell_input = (model.focusedShellSlot() != null);
                                return .none;
                            },
                            .focused => |fid| {
                                model.wm_shell_input = false;
                                for (model.wm_shell_win_ids) |swid| {
                                    if (swid != 0 and swid == fid) {
                                        model.wm_shell_input = true;
                                        break;
                                    }
                                }
                                // Route clicks on Inspector action buttons inside the WM Inspector window!
                                if (fid == model.wm_inspector_id) {
                                    if (hits.contains(&model.wm_new_shell_btn, ev.x, ev.y)) {
                                        model.spawnShellWindow();
                                        return .none;
                                    } else if (hits.contains(&model.wm_new_note_btn, ev.x, ev.y)) {
                                        model.spawnNoteWindow();
                                        return .none;
                                    } else if (hits.contains(&model.wm_tile_btn, ev.x, ev.y)) {
                                        model.wm.tileGrid();
                                        return .none;
                                    } else if (hits.contains(&model.wm_cascade_btn, ev.x, ev.y)) {
                                        model.wm.cascade();
                                        return .none;
                                    } else if (hits.contains(&model.wm_glass_btn, ev.x, ev.y)) {
                                        model.wm.toggleFocusedTranslucent();
                                        return .none;
                                    } else if (hits.contains(&model.wm_bg_btn, ev.x, ev.y)) {
                                        model.wm_fractal_bg = !model.wm_fractal_bg;
                                        if (model.wm_fractal_bg and !model.fractal.julia_morph) {
                                            model.fractal.toggleJuliaMorph();
                                            model.fractal.color_cycle = true;
                                        }
                                        return .none;
                                    }
                                }
                            },
                            .none => {},
                        }
                    }
                }
            }
            if (model.dragging_sizer) {
                if (ev.kind == .release) {
                    model.dragging_sizer = false;
                } else if (ev.kind == .drag or ev.kind == .move) {
                    model.split_col = model.clampSplit(ev.x);
                }
                model.updateHover(ev.x, ev.y);
                return .none;
            }
            if (model.dragging_gfx_sizer) {
                if (ev.kind == .release) {
                    model.dragging_gfx_sizer = false;
                } else if (ev.kind == .drag or ev.kind == .move) {
                    model.gfx_split_col = SplitPane.clampSplit(@intCast(@min(model.size.w, 65535)), ev.x, 16, 20);
                }
                model.updateHover(ev.x, ev.y);
                return .none;
            }
            if (model.dragging_chart_sizer) {
                if (ev.kind == .release) {
                    model.dragging_chart_sizer = false;
                } else if (ev.kind == .drag or ev.kind == .move) {
                    model.chart_split_col = SplitPane.clampSplit(@intCast(@min(model.size.w, 65535)), ev.x, 16, 20);
                }
                model.updateHover(ev.x, ev.y);
                return .none;
            }
            if (model.dragging_editor_sizer) {
                if (ev.kind == .release) {
                    model.dragging_editor_sizer = false;
                } else if (ev.kind == .drag or ev.kind == .move) {
                    const dy: i32 = @as(i32, ev.y) - @as(i32, model.editor_drag_start_y);
                    const max_pad: i32 = @intCast(@max(model.size.h -| 18, 0));
                    const next_pad = std.math.clamp(@as(i32, model.editor_drag_start_pad) + dy, 0, max_pad);
                    model.editor_top_pad = @intCast(next_pad);
                }
                model.updateHover(ev.x, ev.y);
                return .none;
            }
            if (model.diode_slider.dragging) {
                if (ev.kind == .release) {
                    model.diode_slider.dragging = false;
                } else if (ev.kind == .drag or ev.kind == .move) {
                    if (hits.boundsOf(&model.diode_slider)) |sb| {
                        const lx: u16 = ev.x -| sb.x;
                        model.diode_slider.setFromLocalX(lx, sb.w);
                        model.diode.setVoltage(model.diode_slider.value);
                    }
                }
                return .none;
            }
            if (model.three_d.dragging) {
                if (ev.kind == .release) {
                    model.three_d.dragging = false;
                } else if (ev.kind == .drag or ev.kind == .move) {
                    const dx: f32 = @as(f32, @floatFromInt(@as(i32, ev.x) - @as(i32, model.three_d.last_drag_x)));
                    const dy: f32 = @as(f32, @floatFromInt(@as(i32, ev.y) - @as(i32, model.three_d.last_drag_y)));
                    model.three_d.orbitBy(dx * 0.08, dy * 0.12);
                    model.three_d.last_drag_x = ev.x;
                    model.three_d.last_drag_y = ev.y;
                }
                return .none;
            }
            if (model.fractal.dragging) {
                if (ev.kind == .release) {
                    model.fractal.dragging = false;
                    if (!model.fractal.drag_moved) {
                        if (hits.boundsOf(&model.fractal)) |fb| {
                            if (hits.localPos(&model.fractal, ev.x, ev.y)) |pos| {
                                model.fractal.zoomAtCell(pos.x, pos.y, fb.w, fb.h, 1.8);
                            }
                        }
                    }
                } else if (ev.kind == .drag or ev.kind == .move) {
                    const dx_i: i32 = @as(i32, ev.x) - @as(i32, model.fractal.last_drag_x);
                    const dy_i: i32 = @as(i32, ev.y) - @as(i32, model.fractal.last_drag_y);
                    if (dx_i != 0 or dy_i != 0) {
                        model.fractal.drag_moved = true;
                        model.fractal.auto_zoom = false;
                        if (hits.boundsOf(&model.fractal)) |fb| {
                            if (fb.w > 0 and fb.h > 0) {
                                const dx_frac = -@as(f64, @floatFromInt(dx_i)) / @as(f64, @floatFromInt(fb.w));
                                const dy_frac = -@as(f64, @floatFromInt(dy_i)) / @as(f64, @floatFromInt(fb.h));
                                model.fractal.panBy(dx_frac, dy_frac);
                            }
                        }
                        model.fractal.last_drag_x = ev.x;
                        model.fractal.last_drag_y = ev.y;
                    }
                }
                return .none;
            }

            // Suppress hover flicker during 2-finger trackpad scroll & micro-move jitter
            if (ev.kind == .scroll) {
                model.scroll_cooldown = 0.15;
                model.last_scroll_x = ev.x;
                model.last_scroll_y = ev.y;
                model.list.hovered = null;
                model.table.hovered = null;
                model.finder.hovered = null;
            } else if (ev.kind == .move and model.scroll_cooldown > 0.0) {
                const dx: u16 = if (ev.x >= model.last_scroll_x) ev.x - model.last_scroll_x else model.last_scroll_x - ev.x;
                const dy: u16 = if (ev.y >= model.last_scroll_y) ev.y - model.last_scroll_y else model.last_scroll_y - ev.y;
                if (dx +| dy >= 2) {
                    model.scroll_cooldown = 0.0;
                    model.updateHover(ev.x, ev.y);
                }
            } else {
                model.scroll_cooldown = 0.0;
                model.updateHover(ev.x, ev.y);
            }

            // Shared-border draggable sizers (hover lift + grip + drag)
            if (model.tabs.active == 10) {
                if (model.harness_hsplit.handleMouse(hits, ev) or model.harness_vsplit.handleMouse(hits, ev) or model.workspace_rvsplit.handleMouse(hits, ev)) {
                    return .none;
                }
            } else if (model.tabs.active == 9) {
                if (model.explore_hsplit.handleMouse(hits, ev)) {
                    return .none;
                }
            } else if (model.tabs.active == 1) {
                if (model.themes_vsplit.handleMouse(hits, ev) or model.themes_copy_hsplit.handleMouse(hits, ev) or model.themes_copy_lvsplit.handleMouse(hits, ev)) {
                    return .none;
                }
                // Hover & click on Copy Styles lists (On Select / On Copy)
                if (hits.localPos(&model.copy_select_list, ev.x, ev.y)) |pos| {
                    const idx = model.copy_select_list.scroll_offset + pos.y;
                    model.copy_select_list.hovered = if (idx < copy_select_names.len) idx else null;
                    if (ev.kind == .press and ev.button == .left and idx < copy_select_names.len) {
                        model.copy_select_list.selected = idx;
                        model.applyCopyStyle(true);
                        return .none;
                    }
                } else {
                    model.copy_select_list.hovered = null;
                }
                if (hits.localPos(&model.copy_fx_list, ev.x, ev.y)) |pos| {
                    const idx = model.copy_fx_list.scroll_offset + pos.y;
                    model.copy_fx_list.hovered = if (idx < copy_fx_names.len) idx else null;
                    if (ev.kind == .press and ev.button == .left and idx < copy_fx_names.len) {
                        model.copy_fx_list.selected = idx;
                        model.applyCopyStyle(true);
                        return .none;
                    }
                } else {
                    model.copy_fx_list.hovered = null;
                }
            }

            // When ConfirmDialog overlay is open, route clicks only to its buttons
            if (model.confirm_open) {
                model.confirm_dialog.updateHover(hits, ev.x, ev.y);
                if (ev.kind == .press and ev.button == .left) {
                    const act = model.confirm_dialog.handleClick(hits, ev.x, ev.y);
                    switch (act) {
                        .confirmed => {
                            model.confirm_open = false;
                            model.toasts.push(.success, "Confirmed action via ConfirmDialog!", 2.8);
                        },
                        .cancelled => {
                            model.confirm_open = false;
                            model.toasts.push(.info, "Cancelled dialog", 2.2);
                        },
                        .none => {},
                    }
                }
                return .none;
            }

            // When Modal overlay is open, route clicks only to modal buttons
            if (model.modal_open) {
                if (ev.kind == .press and ev.button == .left) {
                    if (hits.contains(&model.modal_close_btn, ev.x, ev.y)) {
                        model.modal_open = false;
                    } else if (hits.contains(&model.modal_boost_btn, ev.x, ev.y)) {
                        return .{ .dispatch = .boost_progress };
                    }
                }
                return .none;
            }

            if (ev.kind == .scroll) {
                if (ev.button != .wheel_up and ev.button != .wheel_down) return .none;
                const is_up = ev.button == .wheel_up;
                switch (model.tabs.active) {
                    0 => {
                        if (hits.contains(&model.editor, ev.x, ev.y)) {
                            model.editor.scrollBy(if (is_up) -2 else 2);
                        } else {
                            const delta: f32 = if (is_up) -0.05 else 0.05;
                            model.progress.setRatio(model.progress.ratio + delta);
                        }
                    },
                    1 => {
                        model.list.setViewportHeight(model.splitInnerHeight());
                        _ = model.list.handleKey(if (is_up) .down else .up);
                        model.applyTheme();
                    },
                    2 => {
                        if (hits.boundsOf(&model.table)) |tb| {
                            model.table.viewport_width = tb.w;
                            model.table.page_size = @max(@as(usize, tb.h -| model.table.headerHeight()), 1);
                        }
                        _ = model.table.scrollBy(if (is_up) 1 else -1);
                    },
                    3 => {
                        const delta: i32 = if (is_up) -1 else 1;
                        _ = model.reader_scroll.scrollBy(delta);
                    },
                    4 => {
                        _ = model.finder.handleKey(if (is_up) .down else .up) catch .none;
                    },
                    6 => {
                        if (model.gfx_list.selected == 0) {
                            // Natural scroll: flick down (wheel_up) brings toward you (zoom in), flick up (wheel_down) zooms out
                            const factor: f64 = if (is_up) 1.25 else 0.80;
                            if (hits.boundsOf(&model.fractal)) |fb| {
                                if (hits.localPos(&model.fractal, ev.x, ev.y)) |pos| {
                                    model.fractal.zoomAtCell(pos.x, pos.y, fb.w, fb.h, factor);
                                } else {
                                    model.fractal.zoomBy(factor);
                                }
                            } else {
                                model.fractal.zoomBy(factor);
                            }
                        } else if (model.gfx_list.selected == 1) {
                            // Natural scroll: flick down (wheel_up) zooms in, flick up (wheel_down) zooms out
                            model.three_d.zoomBy(if (is_up) 1.12 else 0.89);
                        } else {
                            // Scroll adjusts diode bias voltage smoothly
                            model.diode_slider.nudge(if (is_up) 1.0 else -1.0);
                            model.diode.setVoltage(model.diode_slider.value);
                        }
                    },
                    7 => {
                        if (model.chart_list.selected == 0) {
                            // Natural scroll: flick down (wheel_up) zooms X in toward cursor, flick up zooms out
                            const limit = [2]f64{ 0.0, @floatFromInt(model.chart_cpu.len - 1) };
                            const cur = model.telemetry_plot.x_domain orelse limit;
                            const around = if (model.telemetry_plot.hover) |hv| hv.data_x else (cur[0] + cur[1]) * 0.5;
                            const factor: f64 = if (is_up) 0.78 else 1.28;
                            model.telemetry_plot.x_domain = Plot.zoomX(cur, around, factor, limit);
                        }
                    },
                    else => {
                        const delta: f32 = if (is_up) -0.05 else 0.05;
                        model.progress.setRatio(model.progress.ratio + delta);
                    },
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
                } else if (hits.contains(&model.paste_btn, ev.x, ev.y)) {
                    model.focus = .paste_btn;
                    model.syncFocus();
                    return .{ .dispatch = .paste_sample };
                } else if (hits.contains(&model.reset_btn, ev.x, ev.y)) {
                    model.focus = .reset_btn;
                    model.syncFocus();
                    return .{ .dispatch = .reset_progress };
                } else if (hits.contains(&model.modal_btn, ev.x, ev.y)) {
                    model.focus = .modal_btn;
                    model.syncFocus();
                    return .{ .dispatch = .open_modal };
                } else if (hits.contains(&model.vi_btn, ev.x, ev.y)) {
                    model.focus = .vi_btn;
                    model.syncFocus();
                    return .{ .dispatch = .toggle_vi };
                } else if (model.tabs.active == 0 and hits.contains(&model.form_checkbox, ev.x, ev.y)) {
                    _ = model.form_checkbox.handleClick();
                    model.click_count += 1;
                } else if (model.tabs.active == 0 and hits.contains(&model.form_switch, ev.x, ev.y)) {
                    _ = model.form_switch.handleClick();
                    model.click_count += 1;
                } else if (model.tabs.active == 0 and hits.localPos(&model.form_radio, ev.x, ev.y) != null) {
                    if (hits.localPos(&model.form_radio, ev.x, ev.y)) |pos| {
                        _ = model.form_radio.handleClick(pos.x, pos.y);
                        model.click_count += 1;
                    }
                } else if (model.tabs.active == 0 and hits.localPos(&model.form_dropdown, ev.x, ev.y) != null) {
                    if (hits.localPos(&model.form_dropdown, ev.x, ev.y)) |pos| {
                        _ = model.form_dropdown.handleClick(pos.y);
                        model.click_count += 1;
                    }
                } else if (model.tabs.active == 0 and hits.contains(&model.toast_btn, ev.x, ev.y)) {
                    const levels = [_]ToastLevel{ .info, .success, .warning, .danger };
                    const msgs = [_][]const u8{
                        "Phosphor TEA frame synced (0% idle CPU)",
                        "Build complete — 0 leaks verified!",
                        "Narrow viewport detected — reflowing Grid",
                        "Simulated alert — auto-dismissing soon",
                    };
                    const idx = model.toast_seq % levels.len;
                    model.toasts.push(levels[idx], msgs[idx], 3.0);
                    model.toast_seq += 1;
                    model.click_count += 1;
                } else if (model.tabs.active == 0 and hits.contains(&model.confirm_btn, ev.x, ev.y)) {
                    model.confirm_open = true;
                    model.click_count += 1;
                } else if (model.tabs.active == 0 and blk_gal: {
                    for (model.galleryButtons()) |btn| {
                        if (!btn.disabled and hits.contains(btn, ev.x, ev.y)) {
                            btn.pressed = true;
                            model.click_count += 1;
                            model.last_button_clicked = btn.label;
                            break :blk_gal true;
                        }
                    }
                    break :blk_gal false;
                }) {
                    // Handled by Button Styles Gallery click above
                } else if (model.tabs.active == 5 and hits.contains(&model.task_spawn_build_btn, ev.x, ev.y)) {
                    model.spawnDemoTask("Zig ReleaseFast ", 24, 90);
                } else if (model.tabs.active == 5 and hits.contains(&model.task_spawn_sync_btn, ev.x, ev.y)) {
                    model.spawnDemoTask("Index Dataset   ", 32, 75);
                } else if (model.tabs.active == 5 and hits.contains(&model.task_cancel_one_btn, ev.x, ev.y)) {
                    _ = model.cancelLatestActiveTask();
                } else if (model.tabs.active == 5 and hits.contains(&model.task_cancel_all_btn, ev.x, ev.y)) {
                    model.task_runner.cancelAll();
                } else if (model.tabs.active == 6 and model.gfx_list.selected == 3 and hits.contains(&model.fx_next_btn, ev.x, ev.y)) {
                    model.fx_kind = model.fx_kind.next();
                    model.replayFx();
                } else if (model.tabs.active == 6 and model.gfx_list.selected == 3 and hits.contains(&model.fx_replay_btn, ev.x, ev.y)) {
                    model.replayFx();
                } else if (model.tabs.active == 6 and model.gfx_list.selected == 3 and hits.contains(&model.fx_ping_btn, ev.x, ev.y)) {
                    model.fx_ping_count += 1;
                    model.click_count += 1;
                } else if (model.tabs.active == 6 and model.gfx_list.selected == 4 and hits.localPos(&model.sandbox, ev.x, ev.y) != null) {
                    if (hits.localPos(&model.sandbox, ev.x, ev.y)) |pos| {
                        if (hits.boundsOf(&model.sandbox)) |sb| {
                            model.sandbox.triggerBurstAtCell(pos.x, pos.y, sb.w, sb.h);
                            model.click_count += 1;
                        }
                    }
                } else if (model.tabs.active == 9 and hits.contains(&model.explore_toggle_btn, ev.x, ev.y)) {
                    model.explore_show_picker = !model.explore_show_picker;
                    model.explore_toggle_btn.label = if (model.explore_show_picker) "Switch: TreeView" else "Switch: FilePicker";
                    model.click_count += 1;
                } else if (model.tabs.active == 9 and hits.contains(&model.explore_card_btn, ev.x, ev.y)) {
                    model.explore_card_clicks += 1;
                    model.click_count += 1;
                } else if (model.tabs.active == 9 and !model.explore_show_picker and hits.localPos(&model.tree, ev.x, ev.y) != null) {
                    model.tree.nodes = &model.tree_nodes;
                    if (hits.localPos(&model.tree, ev.x, ev.y)) |pos| {
                        if (model.tree.rowAtLocalY(pos.y)) |node_idx| {
                            _ = model.tree.toggleNode(node_idx);
                            model.click_count += 1;
                        }
                    }
                } else if (model.tabs.active == 9 and model.explore_show_picker and hits.localPos(&model.file_picker, ev.x, ev.y) != null) {
                    if (hits.localPos(&model.file_picker, ev.x, ev.y)) |pos| {
                        const act = model.file_picker.clickRow(pos.y) catch .none;
                        if (act == .selected_file) {
                            model.explore_last_file.clearRetainingCapacity();
                            model.explore_last_file.appendSlice(model.allocator, act.selected_file) catch {};
                        }
                        model.click_count += 1;
                    }
                } else if (model.tabs.active == 9 and hits.localPos(&model.accordion, ev.x, ev.y) != null) {
                    model.accordion.sections = &model.accordion_sections;
                    if (hits.localPos(&model.accordion, ev.x, ev.y)) |pos| {
                        if (model.accordion.headerAtLocalY(pos.y)) |sec_idx| {
                            model.accordion.toggle(sec_idx);
                            model.click_count += 1;
                        }
                    }
                } else if (hits.contains(&model.input, ev.x, ev.y)) {
                    model.focus = .input;
                    model.syncFocus();
                } else if (hits.contains(&model.editor_sizer_hit, ev.x, ev.y)) {
                    model.dragging_editor_sizer = true;
                    model.editor_drag_start_y = ev.y;
                    model.editor_drag_start_pad = model.editor_top_pad;
                } else if (hits.localPos(&model.editor, ev.x, ev.y)) |pos| {
                    model.focus = .editor;
                    model.syncFocus();
                    model.editor.clickAt(pos.x, pos.y);
                } else if (hits.contains(&model.sizer_hit, ev.x, ev.y)) {
                    model.dragging_sizer = true;
                } else if (hits.contains(&model.gfx_sizer_hit, ev.x, ev.y)) {
                    model.dragging_gfx_sizer = true;
                } else if (hits.contains(&model.chart_sizer_hit, ev.x, ev.y)) {
                    model.dragging_chart_sizer = true;
                } else if (hits.localPos(&model.gfx_list, ev.x, ev.y)) |pos| {
                    const idx = model.gfx_list.scroll_offset + pos.y;
                    if (idx < model.gfx_list.items.len) {
                        model.gfx_list.selected = idx;
                    }
                } else if (hits.localPos(&model.chart_list, ev.x, ev.y)) |pos| {
                    const idx = model.chart_list.scroll_offset + pos.y;
                    if (idx < model.chart_list.items.len) {
                        model.chart_list.selected = idx;
                    }
                } else if (hits.contains(&model.fractal, ev.x, ev.y)) {
                    model.fractal.dragging = true;
                    model.fractal.drag_moved = false;
                    model.fractal.last_drag_x = ev.x;
                    model.fractal.last_drag_y = ev.y;
                } else if (hits.contains(&model.three_d, ev.x, ev.y)) {
                    model.three_d.dragging = true;
                    model.three_d.last_drag_x = ev.x;
                    model.three_d.last_drag_y = ev.y;
                } else if (hits.localPos(&model.diode_slider, ev.x, ev.y)) |pos| {
                    if (hits.boundsOf(&model.diode_slider)) |sb| {
                        model.diode_slider.dragging = true;
                        model.diode_slider.setFromLocalX(pos.x, sb.w);
                        model.diode.setVoltage(model.diode_slider.value);
                    }
                } else if (hits.localPos(&model.diode, ev.x, ev.y)) |pos| {
                    if (hits.boundsOf(&model.diode)) |db| {
                        model.diode.injectChargeAtCell(pos.x, pos.y, db.w, db.h);
                        model.diode.running = true;
                    }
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
                } else if (hits.boundsOf(&model.table)) |tb| {
                    if (hits.localPos(&model.table, ev.x, ev.y)) |pos| {
                        model.table.setViewportSize(.{ .w = tb.w, .h = tb.h });
                        if (model.table.rowAtLocalYForWidth(pos.y, tb.w)) |row_idx| {
                            model.table.selected = row_idx;
                            model.table.ensureVisible(model.table.page_size);
                            model.last_table_selected = row_idx;
                        }
                    }
                } else if (hits.contains(model.finder.inputPtr(), ev.x, ev.y)) {
                    model.finder.setFocused(true);
                } else if (hits.localPos(model.finder.listPtr(), ev.x, ev.y)) |pos| {
                    const fidx = model.finder.scroll_offset + pos.y;
                    if (fidx < model.finder.filteredCount()) {
                        model.finder.selected = fidx;
                        model.last_finder_picked = model.finder.selectedOriginalIndex();
                    }
                }
            }
        },
        .key => |key| {
            if (key == .ctrl_c) return .quit;

            // Ctrl+P toggles the Command Palette overlay from anywhere
            if (key == .ctrl_p) {
                model.modal_open = false;
                model.palette.toggle();
                if (model.palette.is_open) model.palette_fx_elapsed = 0.10;
                return .none;
            }

            // When Command Palette is open, it owns keyboard input
            if (model.palette.is_open) {
                const action = model.palette.handleKey(key) catch .none;
                switch (action) {
                    .none, .closed => return .none,
                    .executed => |cmd_id| {
                        if (std.mem.eql(u8, cmd_id, "inputs")) {
                            model.tabs.active = 0;
                            model.syncFocus();
                        } else if (std.mem.eql(u8, cmd_id, "themes")) {
                            model.tabs.active = 1;
                            model.syncFocus();
                        } else if (std.mem.eql(u8, cmd_id, "table")) {
                            model.tabs.active = 2;
                            model.syncFocus();
                        } else if (std.mem.eql(u8, cmd_id, "reader")) {
                            model.tabs.active = 3;
                            model.syncFocus();
                        } else if (std.mem.eql(u8, cmd_id, "finder")) {
                            model.tabs.active = 4;
                            model.syncFocus();
                        } else if (std.mem.eql(u8, cmd_id, "progress")) {
                            model.tabs.active = 5;
                            model.syncFocus();
                        } else if (std.mem.eql(u8, cmd_id, "graphics")) {
                            model.tabs.active = 6;
                            model.syncFocus();
                        } else if (std.mem.eql(u8, cmd_id, "charts")) {
                            model.tabs.active = 7;
                            model.syncFocus();
                        } else if (std.mem.eql(u8, cmd_id, "editor")) {
                            model.tabs.active = 8;
                            model.syncFocus();
                        } else if (std.mem.eql(u8, cmd_id, "open_modal")) {
                            model.modal_open = true;
                        } else if (std.mem.eql(u8, cmd_id, "cycle_align")) {
                            model.reader_align = switch (model.reader_align) {
                                .left => .center,
                                .center => .right,
                                .right => .left,
                            };
                        } else if (std.mem.eql(u8, cmd_id, "next_theme")) {
                            model.list.selected = (model.list.selected + 1) % themes.len;
                            model.applyTheme();
                        } else if (std.mem.eql(u8, cmd_id, "boost")) {
                            return .{ .dispatch = .boost_progress };
                        } else if (std.mem.eql(u8, cmd_id, "reset")) {
                            return .{ .dispatch = .reset_progress };
                        } else if (std.mem.eql(u8, cmd_id, "toggle_help")) {
                            model.footer.expanded = !model.footer.expanded;
                        } else if (std.mem.eql(u8, cmd_id, "quit")) {
                            return .quit;
                        }
                        return .none;
                    },
                }
            }

            // When ConfirmDialog overlay is open, route keys to ConfirmDialog
            if (model.confirm_open) {
                switch (model.confirm_dialog.handleKey(key)) {
                    .confirmed => {
                        model.confirm_open = false;
                        model.toasts.push(.success, "Confirmed! Dialog action executed.", 2.6);
                    },
                    .cancelled => {
                        model.confirm_open = false;
                        model.toasts.push(.info, "Cancelled: Dialog dismissed safely.", 2.2);
                    },
                    .none => {},
                }
                return .none;
            }

            // When Modal overlay is open, Esc dismisses it
            if (model.modal_open) {
                if (key == .escape or (key == .char and key.char == 'q')) {
                    model.modal_open = false;
                } else if (key == .enter) {
                    return .{ .dispatch = .boost_progress };
                }
                return .none;
            }

            // Global tab navigation that works even while typing in TextInput / Finder:
            // Shift+Tab always cycles to the next tab across the top bar.
            if (key == .shift_tab) {
                model.tabs.active = (model.tabs.active + 1) % tab_labels.len;
                model.syncFocus();
                return .none;
            }

            // Tab 12 (Windows): handle Esc drag-cancel and live PTY shell keyboard forwarding
            if (model.tabs.active == 11) {
                if (model.wm.handleKey(key)) return .none;
                if (model.wm_shell_input) {
                    if (key == .ctrl_g) {
                        model.wm_shell_input = false;
                        model.toasts.push(.info, "Shell input paused — WM shortcuts active", 2.0);
                        return .none;
                    }
                    if (model.focusedShellSlot()) |slot| {
                        if (model.wm_shells[slot].isRunning()) {
                            model.wm_shells[slot].sendKey(key);
                            return .none;
                        }
                    }
                    model.wm_shell_input = false;
                }
            }

            const typing = model.isTextInputFocused() or (model.tabs.active == 10 and model.harness_prompt.focused);

            if (key == .char and key.char == 'q' and !typing) {
                if (model.footer.expanded) {
                    model.footer.expanded = false;
                    return .none;
                }
                return .quit;
            }
            if (key == .char and key.char == '?' and !typing) {
                model.footer.expanded = !model.footer.expanded;
                return .none;
            }
            if (key == .escape) {
                if (model.footer.expanded) {
                    model.footer.expanded = false;
                } else if (model.editor.focused) {
                    const act = model.editor.handleKey(.escape) catch .none;
                    if (act == .blur) {
                        model.focus = .boost_btn;
                        model.syncFocus();
                    }
                } else if (model.input.focused) {
                    model.focus = .boost_btn;
                    model.syncFocus();
                } else if (model.tabs.active == 4 and model.finder.focused) {
                    model.finder.setFocused(false);
                } else if (model.tabs.active == 10 and model.harness_prompt.focused) {
                    if (model.harness_prompt.activeTrigger() != null and !model.harness_popup_dismissed) {
                        model.harness_popup_dismissed = true;
                    } else {
                        model.harness_prompt.focused = false;
                    }
                }
                return .none;
            }

            if (!typing) {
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
                        '4' => {
                            model.tabs.active = 3;
                            model.syncFocus();
                            return .none;
                        },
                        '5' => {
                            model.tabs.active = 4;
                            model.syncFocus();
                            return .none;
                        },
                        '6' => {
                            model.tabs.active = 5;
                            model.syncFocus();
                            return .none;
                        },
                        '7' => {
                            model.tabs.active = 6;
                            model.syncFocus();
                            return .none;
                        },
                        '8' => {
                            model.tabs.active = 7;
                            model.syncFocus();
                            return .none;
                        },
                        '9' => {
                            model.tabs.active = 8;
                            model.syncFocus();
                            return .none;
                        },
                        '0' => {
                            model.tabs.active = 9;
                            model.syncFocus();
                            return .none;
                        },
                        'h' => {
                            model.tabs.active = 10;
                            model.syncFocus();
                            return .none;
                        },
                        'm' => {
                            if (model.tabs.active == 6 and model.gfx_list.selected == 1) {
                                model.three_d.nextTorusDetail();
                                return .none;
                            }
                            model.modal_open = true;
                            model.modal_fx_elapsed = 0.10;
                            return .none;
                        },
                        'a' => {
                            if (model.tabs.active == 3) {
                                model.reader_align = switch (model.reader_align) {
                                    .left => .center,
                                    .center => .right,
                                    .right => .left,
                                };
                                return .none;
                            }
                        },
                        ' ' => {
                            if (model.tabs.active == 5) {
                                model.meters_paused = !model.meters_paused;
                                return .none;
                            } else if (model.tabs.active == 6) {
                                switch (model.gfx_list.selected) {
                                    0 => model.fractal.toggleAutoZoom(),
                                    1 => model.three_d.toggleAutoRotate(),
                                    2 => model.diode.toggleRunning(),
                                    3 => model.replayFx(),
                                    else => {
                                        model.sandbox.running = !model.sandbox.running;
                                        if (model.sandbox.running) {
                                            model.sandbox.emitter.burst(0.0, 0.0, 24);
                                            model.sandbox.camera.triggerShake(2.0, 0.22);
                                        }
                                    },
                                }
                                return .none;
                            } else if (model.tabs.active == 7) {
                                model.chart_live = !model.chart_live;
                                return .none;
                            }
                        },
                        '/' => {
                            if (model.tabs.active == 4) {
                                model.finder.setFocused(true);
                                return .none;
                            }
                        },
                        '+', '=' => {
                            if (model.tabs.active == 6 and model.gfx_list.selected == 2) {
                                model.diode_slider.nudge(1.0);
                                model.diode.setVoltage(model.diode_slider.value);
                                return .none;
                            }
                            return .{ .dispatch = .boost_progress };
                        },
                        '-', '_' => {
                            if (model.tabs.active == 6 and model.gfx_list.selected == 2) {
                                model.diode_slider.nudge(-1.0);
                                model.diode.setVoltage(model.diode_slider.value);
                                return .none;
                            }
                            model.progress.setRatio(model.progress.ratio - 0.10);
                            return .none;
                        },
                        '[' => {
                            if (model.tabs.active == 1) {
                                model.split_col = model.clampSplit(model.split_col -| 3);
                                return .none;
                            } else if (model.tabs.active == 6) {
                                model.gfx_split_col = SplitPane.clampSplit(@intCast(@min(model.size.w, 65535)), model.gfx_split_col -| 3, 16, 20);
                                return .none;
                            } else if (model.tabs.active == 7) {
                                model.chart_split_col = SplitPane.clampSplit(@intCast(@min(model.size.w, 65535)), model.chart_split_col -| 3, 16, 20);
                                return .none;
                            }
                        },
                        ']' => {
                            if (model.tabs.active == 1) {
                                model.split_col = model.clampSplit(model.split_col +| 3);
                                return .none;
                            } else if (model.tabs.active == 6) {
                                model.gfx_split_col = SplitPane.clampSplit(@intCast(@min(model.size.w, 65535)), model.gfx_split_col +| 3, 16, 20);
                                return .none;
                            } else if (model.tabs.active == 7) {
                                model.chart_split_col = SplitPane.clampSplit(@intCast(@min(model.size.w, 65535)), model.chart_split_col +| 3, 16, 20);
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

            if (key == .tab and !(model.tabs.active == 10 and model.harness_prompt.focused)) {
                if (model.tabs.active == 0) {
                    model.focus = switch (model.focus) {
                        .boost_btn => .paste_btn,
                        .paste_btn => .reset_btn,
                        .reset_btn => .modal_btn,
                        .modal_btn => .input,
                        else => .boost_btn,
                    };
                    model.syncFocus();
                } else if (model.tabs.active == 8) {
                    // When inserting text in the multi-line editor, Tab indents; otherwise Tab toggles focus.
                    if (model.focus == .editor and (!model.editor.vi_enabled or model.editor.vi_mode == .insert)) {
                        _ = model.editor.handleKey(.tab) catch .none;
                        return .none;
                    }
                    model.focus = if (model.focus == .editor) .vi_btn else .editor;
                    model.syncFocus();
                } else if (model.tabs.active == 4) {
                    model.finder.setFocused(!model.finder.focused);
                }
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
                    .paste_btn => return model.paste_btn.handleKeyEffect(Msg, key, .paste_sample),
                    .reset_btn => return model.reset_btn.handleKeyEffect(Msg, key, .reset_progress),
                    .modal_btn => return model.modal_btn.handleKeyEffect(Msg, key, .open_modal),
                    else => {},
                },
                8 => switch (model.focus) {
                    .editor => {
                        const action = model.editor.handleKey(key) catch .none;
                        if (action == .changed) {
                            model.syncEditorSnapshot();
                        } else if (action == .blur) {
                            model.focus = .vi_btn;
                            model.syncFocus();
                        }
                    },
                    .vi_btn => return model.vi_btn.handleKeyEffect(Msg, key, .toggle_vi),
                    else => {},
                },
                9 => {
                    model.tree.nodes = &model.tree_nodes;
                    model.accordion.sections = &model.accordion_sections;
                    if (key == .char and key.char == 't') {
                        model.explore_show_picker = !model.explore_show_picker;
                        model.explore_toggle_btn.label = if (model.explore_show_picker) "Switch: TreeView" else "Switch: FilePicker";
                    } else if (model.explore_show_picker) {
                        const act = model.file_picker.handleKey(key) catch .none;
                        if (act == .selected_file) {
                            model.explore_last_file.clearRetainingCapacity();
                            model.explore_last_file.appendSlice(model.allocator, act.selected_file) catch {};
                        }
                    } else {
                        _ = model.tree.handleKey(key);
                    }
                },
                1 => {
                    model.list.setViewportHeight(model.splitInnerHeight());
                    _ = model.list.handleKey(key);
                    model.applyTheme();
                },
                2 => {
                    if (phosphor.hitMap().boundsOf(&model.table)) |tb| {
                        model.table.setViewportSize(.{ .w = tb.w, .h = tb.h });
                    }
                    const action = model.table.handleKey(key);
                    if (action == .selected) {
                        model.last_table_selected = action.selected;
                    }
                },
                3 => {
                    if (key == .char and key.char == 'd') {
                        model.reader_markdown = !model.reader_markdown;
                        model.reader_scroll.offset_y = 0;
                    } else {
                        _ = model.reader_scroll.handleKey(key);
                    }
                },
                4 => {
                    const action = model.finder.handleKey(key) catch .none;
                    if (action == .selected) {
                        model.last_finder_picked = action.selected;
                    }
                },
                5 => {
                    if (key == .up) model.progress.setRatio(model.progress.ratio + 0.05);
                    if (key == .down) model.progress.setRatio(model.progress.ratio - 0.05);
                    if (key == .char) {
                        switch (key.char) {
                            'b' => model.spawnDemoTask("Zig ReleaseFast ", 24, 90),
                            'd' => model.spawnDemoTask("Index Dataset   ", 32, 75),
                            'c' => _ = model.cancelLatestActiveTask(),
                            'x' => model.task_runner.cancelAll(),
                            else => {},
                        }
                    }
                },
                6 => {
                    if (key == .up or key == .down) {
                        _ = model.gfx_list.handleKey(key);
                    } else if (key == .char) {
                        if (model.gfx_list.selected == 0) {
                            switch (key.char) {
                                'e' => model.fractal.nextEncoder(),
                                'E' => model.fractal.prevEncoder(),
                                'c' => model.fractal.nextPalette(),
                                'C' => model.fractal.prevPalette(),
                                'g' => model.fractal.nextColorMode(),
                                'G' => model.fractal.prevColorMode(),
                                'l' => model.fractal.nextLandmark(),
                                'L' => model.fractal.prevLandmark(),
                                'f' => model.fractal.toggleKind(),
                                'j' => model.fractal.toggleJuliaMorph(),
                                '<' => model.fractal.adjustMorphSpeed(1.0 / 1.35),
                                '>' => model.fractal.adjustMorphSpeed(1.35),
                                ',' => model.fractal.stepJuliaMorph(-1.0),
                                '.' => model.fractal.stepJuliaMorph(1.0),
                                'u' => model.fractal.adjustIterations(1),
                                'U' => model.fractal.adjustIterations(-1),
                                'i' => model.fractal.adjustIterations(4),
                                'I' => model.fractal.adjustIterations(-4),
                                'o' => model.fractal.adjustIterations(32),
                                'O' => model.fractal.adjustIterations(-32),
                                't' => model.fractal.nextDither(),
                                'T' => model.fractal.prevDither(),
                                'k' => model.fractal.adjustDotScale(0.1),
                                'K' => model.fractal.adjustDotScale(-0.1),
                                'b' => model.fractal.adjustBrightness(0.08),
                                'B' => model.fractal.adjustBrightness(-0.08),
                                'v' => model.fractal.adjustContrast(0.15),
                                'V' => model.fractal.adjustContrast(-0.15),
                                'p' => model.fractal.toggleColorCycle(),
                                'S' => {
                                    if (model.fractal.savePresetFile("fractal_preset.zon")) |_| {
                                        model.toasts.push(.success, "Saved fractal_preset.zon!", 2.5);
                                    } else |_| {
                                        model.toasts.push(.warning, "Failed to save fractal_preset.zon", 2.5);
                                    }
                                },
                                'X' => {
                                    if (model.fractal.loadPresetFile("fractal_preset.zon")) |_| {
                                        model.toasts.push(.success, "Loaded fractal_preset.zon!", 2.5);
                                    } else |_| {
                                        model.toasts.push(.warning, "No fractal_preset.zon found (press S to save)", 2.5);
                                    }
                                },
                                'r' => model.fractal.reset(),
                                'w' => model.fractal.panBy(0.0, -0.12),
                                's' => model.fractal.panBy(0.0, 0.12),
                                'a' => model.fractal.panBy(-0.12, 0.0),
                                'd' => model.fractal.panBy(0.12, 0.0),
                                else => {},
                            }
                        } else if (model.gfx_list.selected == 1) {
                            switch (key.char) {
                                'e' => model.three_d.nextEncoder(),
                                'E' => model.three_d.prevEncoder(),
                                'c' => model.three_d.nextPalette(),
                                'C' => model.three_d.prevPalette(),
                                's' => model.three_d.nextMesh(),
                                'S' => model.three_d.prevMesh(),
                                'm' => model.three_d.nextTorusDetail(),
                                'M' => model.three_d.prevTorusDetail(),
                                'd' => model.three_d.nextShading(),
                                'b' => model.three_d.adjustBrightness(0.08),
                                'B' => model.three_d.adjustBrightness(-0.08),
                                'v' => model.three_d.adjustContrast(0.15),
                                'V' => model.three_d.adjustContrast(-0.15),
                                't' => model.three_d.nextDither(),
                                'T' => model.three_d.prevDither(),
                                'k' => model.three_d.adjustDotScale(0.1),
                                'K' => model.three_d.adjustDotScale(-0.1),
                                'p' => model.three_d.nextPostPreset(),
                                'f' => model.three_d.nextSurfaceFx(),
                                'F' => model.three_d.prevSurfaceFx(),
                                'r' => model.three_d.reset(),
                                else => {},
                            }
                        } else if (model.gfx_list.selected == 2) {
                            switch (key.char) {
                                'e' => model.diode.nextEncoder(),
                                'E' => model.diode.prevEncoder(),
                                'p' => model.diode.nextPostPreset(),
                                'f' => {
                                    model.diode_slider.setValue(0.95);
                                    model.diode.setVoltage(0.95);
                                },
                                'b' => {
                                    model.diode_slider.setValue(-2.2);
                                    model.diode.setVoltage(-2.2);
                                },
                                'z' => {
                                    model.diode_slider.setValue(-3.75);
                                    model.diode.setVoltage(-3.75);
                                },
                                '0', 'r' => {
                                    model.diode.reset();
                                    model.diode_slider.setValue(0.0);
                                },
                                else => {},
                            }
                        } else if (model.gfx_list.selected == 3) {
                            switch (key.char) {
                                'n', 'e' => {
                                    model.fx_kind = model.fx_kind.next();
                                    model.replayFx();
                                },
                                'N', 'E' => {
                                    model.fx_kind = model.fx_kind.prev();
                                    model.replayFx();
                                },
                                'r' => model.replayFx(),
                                else => {},
                            }
                        } else {
                            switch (key.char) {
                                'e' => model.sandbox.encoder = model.sandbox.encoder.next(),
                                'E' => model.sandbox.encoder = model.sandbox.encoder.prev(),
                                'p' => model.sandbox.post_preset = model.sandbox.post_preset.next(),
                                'b' => {
                                    model.sandbox.emitter.burst(0.0, 0.0, 36);
                                    model.sandbox.camera.triggerShake(3.0, 0.25);
                                    model.sandbox.burst_count += 1;
                                    model.sandbox.running = true;
                                },
                                else => {},
                            }
                        }
                    }
                },
                7 => {
                    if (key == .up or key == .down) {
                        _ = model.chart_list.handleKey(key);
                    } else if (key == .char) {
                        switch (model.chart_list.selected) {
                            0 => switch (key.char) {
                                'e' => model.telemetry_plot.nextEncoder(),
                                'E' => model.telemetry_plot.prevEncoder(),
                                'g' => model.telemetry_plot.show_grid = !model.telemetry_plot.show_grid,
                                'r', '0' => {
                                    model.telemetry_plot.x_domain = null;
                                    model.telemetry_plot.hover = null;
                                },
                                else => {},
                            },
                            1 => switch (key.char) {
                                'o' => {
                                    model.chart_bar_orient = if (model.chart_bar_orient == .horizontal) .vertical else .horizontal;
                                },
                                'u' => {
                                    model.chart_hist_cum = !model.chart_hist_cum;
                                },
                                else => {},
                            },
                            2 => switch (key.char) {
                                'e' => {
                                    model.chart_hm_mode = switch (model.chart_hm_mode) {
                                        .half_block => .full,
                                        .full => .shade,
                                        .shade => .half_block,
                                    };
                                },
                                'c' => model.chart_hm_palette = model.chart_hm_palette.next(),
                                'C' => model.chart_hm_palette = model.chart_hm_palette.prev(),
                                'b' => model.chart_candle_block = !model.chart_candle_block,
                                else => {},
                            },
                            else => switch (key.char) {
                                'o' => {
                                    model.chart_box_orient = if (model.chart_box_orient == .horizontal) .vertical else .horizontal;
                                },
                                else => {},
                            },
                        }
                    }
                },
                10 => {
                    if (model.harness_prompt.activeTrigger()) |trig| {
                        if (!model.harness_popup_dismissed) {
                            model.harness_popup.items = if (trig.kind == .slash) &harness_slash_items else &harness_mention_items;
                            model.harness_popup.title = if (trig.kind == .slash) "Slash Commands" else "Files (@mention)";
                            model.harness_popup.setQuery(trig.query);
                            if (key == .up or key == .down or key == .tab or key == .enter) {
                                switch (model.harness_popup.handleKey(key)) {
                                    .selected => |idx| {
                                        if (idx < model.harness_popup.items.len) {
                                            model.harness_prompt.applyCompletion(model.harness_popup.items[idx].label) catch {};
                                            _ = model.harness_prompt.handleKey(.{ .char = ' ' }) catch .none;
                                        }
                                        model.harness_popup_dismissed = false;
                                        return .none;
                                    },
                                    .dismissed => {
                                        model.harness_popup_dismissed = true;
                                        return .none;
                                    },
                                    .none => if (key == .up or key == .down) return .none,
                                }
                            }
                        }
                    }
                    const act = model.harness_prompt.handleKey(key) catch .none;
                    if (act == .changed) {
                        model.harness_popup_dismissed = false;
                    }
                    if (act == .submit) {
                        const txt = model.harness_prompt.getTextAlloc(model.allocator) catch null;
                        if (txt) |t| {
                            defer model.allocator.free(t);
                            if (t.len > 0) {
                                model.harness_prompt.pushHistory(t) catch {};
                                model.harness_tokens_used += @as(u64, @intCast(t.len * 4 + 250));
                                model.harness_log.appendChunk("\x1b[36m[USER]\x1b[0m ") catch {};
                                model.harness_log.appendChunk(t) catch {};
                                model.harness_log.appendChunk("\n") catch {};
                                model.harness_prompt.clear() catch {};
                                model.toasts.push(.success, "Prompt submitted!", 2.4);
                            }
                        }
                    }
                },
                11 => {
                    if (key == .tab) {
                        model.wm.focusNext();
                        model.wm_shell_input = (model.focusedShellSlot() != null);
                        return .none;
                    } else if (key == .char) {
                        switch (key.char) {
                            's' => model.spawnShellWindow(),
                            'n' => model.spawnNoteWindow(),
                            'g' => model.wm.toggleFocusedTranslucent(),
                            'b' => {
                                model.wm_fractal_bg = !model.wm_fractal_bg;
                                if (model.wm_fractal_bg and !model.fractal.julia_morph) {
                                    model.fractal.toggleJuliaMorph();
                                    model.fractal.color_cycle = true;
                                }
                            },
                            't' => model.wm.tileGrid(),
                            'c' => model.wm.cascade(),
                            'h' => model.wm.snapFocused(.left_half),
                            'l' => model.wm.snapFocused(.right_half),
                            'k' => model.wm.snapFocused(.top_half),
                            'j' => model.wm.snapFocused(.bottom_half),
                            'f' => model.wm.snapFocused(.floating),
                            'z' => {
                                if (model.wm.focusedWindow()) |fw| {
                                    model.wm.snapFocused(if (fw.dock == .maximized) .floating else .maximized);
                                }
                            },
                            else => {},
                        }
                    }
                },
                else => {},
            }
        },
    }
    return .none;
}

pub fn view(model: *Model, ui: *Ui) LayoutNode {
    const th = model.currentTheme();
    const fps_int: u16 = @intFromFloat(@round(std.math.clamp(model.fps_ema, 0.0, 999.0)));
    const fps_str = if (model.isAnimating())
        std.fmt.allocPrint(ui.ally, "{d: >3} fps", .{fps_int}) catch " -- fps"
    else
        "   idle";
    const right_hdr = if (model.last_mouse) |m|
        std.fmt.allocPrint(ui.ally, "{s}  ·  {s}  ·  {d: >3},{d: >3}  ·  {d: >3}x{d: >3}", .{ th.short_name, fps_str, m.x, m.y, model.size.w, model.size.h }) catch "??x??"
    else
        std.fmt.allocPrint(ui.ally, "{s}  ·  {s}  ·   --,--   ·  {d: >3}x{d: >3}", .{ th.short_name, fps_str, model.size.w, model.size.h }) catch "??x??";

    const header = ui.justified("Phosphor Widgets Showcase", right_hdr);

    const body = switch (model.tabs.active) {
        0 => buildInputsTab(model, ui),
        1 => buildThemesTab(model, ui),
        2 => buildTableTab(model, ui),
        3 => buildReaderTab(model, ui),
        4 => buildFinderTab(model, ui),
        5 => buildProgressTab(model, ui),
        6 => buildGraphicsTab(model, ui),
        7 => buildChartsTab(model, ui),
        8 => buildEditorTab(model, ui),
        9 => buildExploreTab(model, ui),
        10 => buildHarnessTab(model, ui),
        else => buildWindowsTab(model, ui),
    };

    const copy_suffix = if (phosphor.lastCopyNotice()) |cn|
        std.fmt.allocPrint(ui.ally, "  ·  ✓ {d} bytes copied", .{cn.bytes}) catch ""
    else
        "";
    const mouse_status = if (model.last_mouse) |m|
        std.fmt.allocPrint(ui.ally, "Mouse: {s: <7} {s: <10} ({d: >3},{d: >3})  ·  Split: {d: >3}  ·  Clicks: {d: >3}{s}", .{
            @tagName(m.kind),
            @tagName(m.button),
            m.x,
            m.y,
            model.split_col,
            model.click_count,
            copy_suffix,
        }) catch ""
    else
        std.fmt.allocPrint(ui.ally, "Mouse: idle    none       ( --, --)  ·  Split: {d: >3}  ·  Clicks: {d: >3}{s}", .{
            model.split_col,
            model.click_count,
            copy_suffix,
        }) catch "";

    const base = ui.vbox(.{
        header,
        ui.separator(),
        ui.widget(&model.tabs),
        ui.separator(),
        body,
        ui.separator(),
        ui.text(mouse_status),
        ui.widget(&model.footer),
    });

    var out = base;
    if (model.palette.is_open) {
        const pal_node = if (model.palette_fx_elapsed < 0.28)
            ui.fx(model.palette.node(), Fx.fadeIn(0.28, model.palette_fx_elapsed))
        else
            model.palette.node();
        out = ui.overlay(out, pal_node);
    } else if (model.confirm_open) {
        out = ui.overlayTransparent(out, model.confirm_dialog.node());
    } else if (model.modal_open) {
        const on_fractal = (model.tabs.active == 6 and model.gfx_list.selected == 0);
        if (on_fractal) {
            out = ui.overlayTransparent(out, buildModalOverlay(model, ui, true));
        } else {
            const modal_node = if (model.modal_fx_elapsed < 0.28)
                ui.fx(buildModalOverlay(model, ui, false), Fx.fadeIn(0.28, model.modal_fx_elapsed))
            else
                buildModalOverlay(model, ui, false);
            out = ui.overlay(out, modal_node);
        }
    }
    if (model.toasts.hasActive()) {
        out = ui.overlayTransparent(out, model.toasts.node());
    }
    return out;
}

fn buildInputsTab(model: *Model, ui: *Ui) LayoutNode {
    const th = model.currentTheme();

    var btn_row = ui.hbox(.{
        ui.widget(&model.boost_btn),
        ui.text("   "),
        ui.widget(&model.paste_btn),
        ui.text("   "),
        ui.widget(&model.reset_btn),
        ui.text("   "),
        ui.widget(&model.modal_btn),
    });
    btn_row.sizing.h = .{ .fixed = 1 };

    const input_node = ui.boxSized(
        ui.widget(&model.input),
        .{ .w = .{ .grow = .{} }, .h = .{ .fixed = 3 } },
        .{
            .border = .rounded,
            .title = if (model.input.focused) "Quick Input (Enter to submit · Esc to exit)" else "Quick Input (Click or Tab)",
            .padding = Padding.xy(0, 1),
            .style = .{ .fg = .{ .rgb = if (model.input.focused) th.accent else th.border } },
            .title_style = .{ .fg = .{ .rgb = th.accent } },
        },
    );

    const submitted_line = if (model.last_submitted.items.len > 0)
        std.fmt.allocPrint(ui.ally, "Last submitted: \"{s}\"", .{model.last_submitted.items}) catch ""
    else
        "Last submitted: (none yet — press Enter while editing Quick Input)";

    var textual_row = ui.hbox(.{
        model.tx_default_btn.node(),
        ui.text("  "),
        model.tx_primary_btn.node(),
        ui.text("  "),
        model.tx_success_btn.node(),
        ui.text("  "),
        model.tx_warning_btn.node(),
        ui.text("  "),
        model.tx_danger_btn.node(),
        ui.text("  "),
        model.tx_disabled_btn.node(),
    });
    textual_row.sizing.h = .{ .fixed = 3 };

    var rounded_row = ui.hbox(.{
        model.rd_default_btn.node(),
        ui.text("  "),
        model.rd_primary_btn.node(),
        ui.text("  "),
        model.rd_success_btn.node(),
        ui.text("  "),
        model.rd_warning_btn.node(),
        ui.text("  "),
        model.rd_danger_btn.node(),
    });
    rounded_row.sizing.h = .{ .fixed = 3 };

    var inline_row = ui.hbox(.{
        model.pill_default_btn.node(),
        ui.text("  "),
        model.pill_primary_btn.node(),
        ui.text("  "),
        model.pill_success_btn.node(),
        ui.text("  "),
        model.pill_danger_btn.node(),
        ui.text("    "),
        model.ghost_info_btn.node(),
        ui.text("  "),
        model.ghost_cancel_btn.node(),
        ui.text("  "),
        model.ghost_disabled_btn.node(),
    });
    inline_row.sizing.h = .{ .fixed = 1 };

    var form_row1 = ui.hbox(.{
        model.form_checkbox.node(),
        ui.text("   "),
        model.form_switch.node(),
        ui.text("   "),
        model.form_radio.node(),
    });
    form_row1.sizing.h = .{ .fixed = 1 };

    const drop_h: u16 = if (model.form_dropdown.open) model.form_dropdown.measureHeight() else 1;
    var form_row2 = ui.hbox(.{
        model.form_dropdown.node(),
        ui.text("   "),
        model.toast_btn.node(),
        ui.text("  "),
        model.confirm_btn.node(),
    });
    form_row2.sizing.h = .{ .fixed = drop_h };

    const form_box_h: u16 = 1 + drop_h + 2;
    const form_box = ui.boxSized(
        ui.vbox(.{
            form_row1,
            form_row2,
        }),
        .{ .w = .{ .grow = .{} }, .h = .{ .fixed = form_box_h } },
        .{
            .border = .rounded,
            .title = "Form Controls & Overlays (Checkbox · Switch · Radio · Dropdown · Toast · Confirm)",
            .padding = Padding.xy(0, 1),
            .style = .{ .fg = .{ .rgb = th.border } },
            .title_style = .{ .fg = .{ .rgb = th.accent } },
        },
    );

    const gallery_status = std.fmt.allocPrint(
        ui.ally,
        "Last button: {s}  ·  Editor: Tab 9  ·  Explore Grid: Tab 0",
        .{model.last_button_clicked},
    ) catch "";

    const buttons_gallery = ui.boxSized(
        ui.vbox(.{
            ui.text("Textual Beveled (3-row thin 1/8-block ▔/▁ bevels · tactile press inversion):"),
            textual_row,
            ui.text("Minimalist Rounded (3-row thin ╭─╮ border · transparent background):"),
            rounded_row,
            ui.text("Inline Pills & Ghost Actions (1-row):"),
            inline_row,
            ui.text(gallery_status),
        }),
        .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } },
        .{
            .border = .rounded,
            .title = "Button Styles Gallery (Hover & Click to Test States)",
            .padding = Padding.xy(0, 2),
            .style = .{ .fg = .{ .rgb = th.border } },
            .title_style = .{ .fg = .{ .rgb = th.secondary } },
        },
    );

    return ui.vbox(.{
        btn_row,
        input_node,
        ui.text(submitted_line),
        form_box,
        buttons_gallery,
    });
}

fn buildEditorTab(model: *Model, ui: *Ui) LayoutNode {
    const th = model.currentTheme();

    var top_row = ui.hbox(.{
        ui.widget(&model.vi_btn),
        ui.text("  ·  Drag divider to resize · Tab focus · Hot-reload safe"),
    });
    top_row.sizing.h = .{ .fixed = 1 };

    const op_str = model.editor.pending_op.label();
    const editor_title = if (model.editor.focused)
        std.fmt.allocPrint(ui.ally, "Editor [{s}{s}] · Ln {d}, Col {d} · {d} lines (Esc: Normal/Exit)", .{
            model.editor.modeLabel(),
            if (op_str.len > 0) op_str else "",
            model.editor.cursor_row + 1,
            model.editor.cursorDisplayCol() + 1,
            model.editor.lineCount(),
        }) catch "Editor"
    else
        std.fmt.allocPrint(ui.ally, "Editor [{s}] · {d} lines (Click or Tab to edit · Vi keys supported)", .{
            model.editor.modeLabel(),
            model.editor.lineCount(),
        }) catch "Editor";

    const editor_node = ui.boxSized(
        model.editor.node(),
        .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } },
        .{
            .border = .rounded,
            .title = editor_title,
            .padding = Padding.xy(0, 1),
            .style = .{ .fg = .{ .rgb = if (model.editor.focused) th.accent else th.border } },
            .title_style = .{ .fg = .{ .rgb = if (model.editor.focused) th.secondary else th.accent } },
        },
    );

    const hint_line = if (model.editor.vi_enabled)
        "Vi keys: h/j/k/l · w/b/e · 0/^/$ · gg/G · i/a/I/A/o/O · x/dd/D/yy/cc/p/P/J · u / Ctrl+R · Esc"
    else
        "Editor (Standard): Arrows/Home/End/PgUp/PgDn · Enter (auto-indent) · Tab · Ctrl+A/E/K/U/W/Z/R · Esc";

    const sizer_style: Style = if (model.dragging_editor_sizer)
        .{ .fg = .{ .rgb = SplitPane.brightenRgb(th.border, 85) }, .bold = true }
    else if (model.hover_editor_sizer)
        .{ .fg = .{ .rgb = SplitPane.brightenRgb(th.border, 42) } }
    else
        .{ .fg = .{ .rgb = th.border } };
    const editor_sizer = ui.ally.create(HorizontalSizer) catch @panic("OOM");
    editor_sizer.* = .{
        .sizer_id = &model.editor_sizer_hit,
        .style = sizer_style,
    };

    const pad_h: u16 = @min(model.editor_top_pad, @as(u16, @intCast(@min(model.size.h -| 12, 65535))));
    var pad_node = LayoutNode{
        .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .fixed = pad_h } },
        .content = .empty,
    };
    _ = &pad_node;

    return ui.vbox(.{
        top_row,
        pad_node,
        editor_sizer.node(),
        editor_node,
        ui.text(hint_line),
    });
}

fn buildExploreTab(model: *Model, ui: *Ui) LayoutNode {
    const th = model.currentTheme();

    // Keep slice pointers bound to the live model struct address
    model.tree.nodes = &model.tree_nodes;
    model.tree.focused = !model.explore_show_picker;
    model.tree.selected_style = .{ .fg = .{ .rgb = th.accent }, .bold = true };
    model.tree.guide_style = .{ .fg = .{ .rgb = th.border } };
    model.tree.tag_style = .{ .fg = .{ .rgb = th.muted }, .dim = true };

    model.file_picker.focused = model.explore_show_picker;
    model.file_picker.selected_style = .{ .fg = .{ .rgb = th.accent }, .bold = true };
    model.file_picker.dir_style = .{ .fg = .{ .rgb = th.secondary }, .bold = true };
    model.file_picker.size_style = .{ .fg = .{ .rgb = th.muted }, .dim = true };

    var left_hdr = ui.hbox(.{
        model.explore_toggle_btn.node(),
        ui.text("  [t] toggle · click rows"),
    });
    left_hdr.sizing.h = .{ .fixed = 1 };

    const left_body = if (model.explore_show_picker)
        model.file_picker.node()
    else
        model.tree.node();

    const picked_str = if (model.explore_last_file.items.len > 0)
        std.fmt.allocPrint(ui.ally, "Picked: {s}", .{model.explore_last_file.items}) catch ""
    else
        "Picked: (click a file in FilePicker or toggle tree branches)";

    const left_pane = ui.vbox(.{
        left_hdr,
        ui.text(""),
        left_body,
        ui.text(picked_str),
    });

    // Right pane: Responsive Grid of Composable Cards + Collapsible Accordion
    const card_inner = ui.ally.create(LayoutNode) catch @panic("OOM");
    card_inner.* = ui.vbox(.{
        ui.textFmt("Clicks inside Card (HitMap bubbled): {d}", .{model.explore_card_clicks}),
        model.explore_card_btn.node(),
    });

    const card1 = ui.ally.create(Card) catch @panic("OOM");
    card1.* = Card.init(card_inner, .{
        .title = "Surface Card",
        .subtitle = "HitMap bubbling",
        .badge = "LIVE",
        .selected = model.explore_card_clicks > 0,
        .border_style = .{ .fg = .{ .rgb = th.border } },
        .selected_border_style = .{ .fg = .{ .rgb = th.accent }, .bold = true },
        .title_style = .{ .fg = .{ .rgb = th.text }, .bold = true },
        .subtitle_style = .{ .fg = .{ .rgb = th.muted } },
        .badge_style = .{ .fg = .{ .rgb = th.secondary }, .bold = true },
    });

    const card2_inner = ui.ally.create(LayoutNode) catch @panic("OOM");
    card2_inner.* = ui.text("Auto-reflows 1..4 cols on resize!");
    const card2 = ui.ally.create(Card) catch @panic("OOM");
    card2.* = Card.init(card2_inner, .{
        .title = "Grid Layout",
        .subtitle = "min_col_width: 24",
        .badge = "GRID",
        .border_style = .{ .fg = .{ .rgb = th.border } },
        .title_style = .{ .fg = .{ .rgb = th.text }, .bold = true },
        .subtitle_style = .{ .fg = .{ .rgb = th.muted } },
        .badge_style = .{ .fg = .{ .rgb = th.accent }, .bold = true },
    });

    const grid_items = ui.ally.alloc(LayoutNode, 2) catch @panic("OOM");
    grid_items[0] = card1.node();
    grid_items[1] = card2.node();
    const card_grid = ui.ally.create(Grid) catch @panic("OOM");
    card_grid.* = Grid.init(grid_items, .{
        .min_col_width = 24,
        .col_gap = 1,
        .row_gap = 1,
        .row_height = 8,
    });

    const sec0_node = ui.ally.create(LayoutNode) catch @panic("OOM");
    sec0_node.* = ui.text("Zig, Rust, Python, JSON, Markdown & Shell tokenized with 0 heap allocs.");
    const sec1_node = ui.ally.create(LayoutNode) catch @panic("OOM");
    sec1_node.* = ui.text("Click any folder in TreeView or toggle FilePicker to browse real files.");
    const sec2_node = ui.ally.create(LayoutNode) catch @panic("OOM");
    sec2_node.* = ui.text("Open Tab 7 -> 2D Sprite Sandbox to fire particle bursts & camera shake!");

    model.accordion_sections[0].content = sec0_node;
    model.accordion_sections[1].content = sec1_node;
    model.accordion_sections[2].content = sec2_node;
    model.accordion.sections = &model.accordion_sections;
    model.accordion.header_style = .{ .fg = .{ .rgb = th.text } };
    model.accordion.active_header_style = .{ .fg = .{ .rgb = th.accent }, .bold = true };
    model.accordion.summary_style = .{ .fg = .{ .rgb = th.muted }, .dim = true };
    model.accordion.border_style = .{ .fg = .{ .rgb = th.border } };

    const acc_box = ui.boxSized(
        model.accordion.node(),
        .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } },
        .{
            .border = .rounded,
            .title = "Accordion (Click Headers to Collapse/Expand)",
            .padding = Padding.xy(0, 1),
            .style = .{ .fg = .{ .rgb = th.border } },
            .title_style = .{ .fg = .{ .rgb = th.secondary } },
        },
    );

    const right_pane = ui.vbox(.{
        card_grid.node(),
        acc_box,
    });

    return ui.splitH(left_pane, right_pane, &model.explore_hsplit, .{
        .left_title = if (model.explore_show_picker) "FilePicker (std.Io.Dir)" else "TreeView (Project Hierarchy)",
        .right_title = "Cards Grid & Accordion",
        .border_style = .{ .fg = .{ .rgb = th.border } },
        .title_style = .{ .fg = .{ .rgb = th.accent } },
        .divider_style = model.explore_hsplit.dividerStyle(th.border, th.accent),
    });
}

fn buildHarnessTab(model: *Model, ui: *Ui) LayoutNode {
    const th = model.currentTheme();

    model.harness_chat.messages = &model.harness_msgs;
    th.apply(&model.harness_chat);
    th.apply(&model.harness_prompt);

    const has_trigger = model.harness_prompt.activeTrigger() != null and !model.harness_popup_dismissed;
    if (has_trigger) {
        if (model.harness_prompt.activeTrigger()) |trig| {
            model.harness_popup.items = if (trig.kind == .slash) &harness_slash_items else &harness_mention_items;
            model.harness_popup.title = if (trig.kind == .slash) "Slash Commands" else "Files (@mention)";
            model.harness_popup.setQuery(trig.query);
            th.apply(&model.harness_popup);
        }
    }

    const chat_top = if (has_trigger)
        ui.vbox(.{
            model.harness_chat.node(),
            model.harness_popup.node(),
        })
    else
        model.harness_chat.node();

    // Nested borderless vertical split: ChatView (top) / flush draggable divider / PromptInput (bottom)
    const left_split = ui.splitV(chat_top, model.harness_prompt.node(), &model.harness_vsplit, .{
        .outer_border = false,
        .right_title = if (model.harness_prompt.focused)
            "PromptInput (Enter: send · Shift+Enter: newline · / cmd · @ file)"
        else
            "PromptInput (Click or press 'h' to focus)",
        .border_style = .{ .fg = .{ .rgb = th.border } },
        .title_style = .{ .fg = .{ .rgb = if (model.harness_prompt.focused) th.accent else th.secondary } },
        .divider_style = model.harness_vsplit.dividerStyle(th.border, th.accent),
    });

    // Right pane: nested borderless vertical split with StepList (top) / AnsiLogView (bottom)
    const step_list = ui.ally.create(StepList) catch @panic("OOM");
    step_list.* = StepList.init(&model.workspace_steps, .{
        .spinner_frame = model.harness_spinner,
    });
    const right_split = ui.splitV(step_list.node(), model.harness_log.node(), &model.workspace_rvsplit, .{
        .outer_border = false,
        .right_title = "AnsiLogView (SGR)",
        .border_style = .{ .fg = .{ .rgb = th.border } },
        .title_style = .{ .fg = .{ .rgb = th.secondary } },
        .divider_style = model.workspace_rvsplit.dividerStyle(th.border, th.accent),
    });

    // Outer horizontal split with automatic flush T-junctions (├ / ┤ / ┼)!
    const main_split = ui.splitH(left_split, right_split, &model.harness_hsplit, .{
        .left_title = "ChatView (Streaming Markdown · Collapsible Blocks)",
        .right_title = "StepList & Log",
        .border_style = .{ .fg = .{ .rgb = th.border } },
        .title_style = .{ .fg = .{ .rgb = th.accent } },
        .divider_style = model.harness_hsplit.dividerStyle(th.border, th.accent),
    });

    const left_segs = ui.ally.alloc(StatusBar.Segment, 2) catch @panic("OOM");
    left_segs[0] = .{ .text = "phosphor", .badge = true, .priority = 3, .style = .{ .fg = .{ .rgb = th.accent }, .bold = true } };
    left_segs[1] = .{ .text = "git:main", .priority = 2, .style = .{ .fg = .{ .rgb = th.muted } } };

    const status_bar = ui.ally.create(StatusBar) catch @panic("OOM");
    status_bar.* = StatusBar.init(.{
        .left = left_segs,
        .streaming_label = "Ready",
        .spinner_frame = model.harness_spinner,
        .token_meter = TokenMeter{
            .used_tokens = model.harness_tokens_used,
            .max_tokens = 200_000,
            .accent_rgb = th.accent,
        },
    });

    return ui.vbox(.{
        main_split,
        status_bar.node(),
    });
}

fn buildWindowsTab(model: *Model, ui: *Ui) LayoutNode {
    const th = model.currentTheme();

    // Sync WindowManager theme styling
    model.wm.border_style = .{ .fg = .{ .rgb = th.border } };
    model.wm.focused_border_style = .{ .fg = .{ .rgb = th.accent } };
    model.wm.hover_edge_style = .{ .fg = .{ .rgb = th.secondary } };
    model.wm.title_style = .{ .fg = .{ .rgb = th.muted } };
    model.wm.focused_title_style = .{ .fg = .{ .rgb = th.accent }, .bold = true };
    model.wm.preview_color = th.accent;
    model.wm.preview_border_style = .{ .fg = .{ .rgb = th.secondary }, .bold = true };

    // Build per-window LayoutNode bindings for all currently open windows
    const bindings = ui.ally.alloc(WindowBinding, model.wm.count) catch @panic("OOM");
    var b_idx: usize = 0;

    for (model.wm.windows[0..model.wm.count]) |w| {
        const content_ptr = ui.ally.create(LayoutNode) catch @panic("OOM");
        if (w.id == model.wm_inspector_id) {
            const focused_str = if (model.wm.focusedWindow()) |fw|
                std.fmt.allocPrint(ui.ally, "Focus: {s} (#{d}) · {d}x{d} @ ({d},{d})", .{
                    fw.title,
                    fw.id,
                    fw.rect.w,
                    fw.rect.h,
                    fw.rect.x,
                    fw.rect.y,
                }) catch ""
            else
                "Focus: (none)";
            const dock_str = if (model.wm.focusedWindow()) |fw|
                std.fmt.allocPrint(ui.ally, "Slot:  {s} · Glass: {s} · Windows: {d}", .{
                    fw.dock.label(),
                    if (fw.translucent) "ON" else "off",
                    model.wm.count,
                }) catch ""
            else
                "Slot:  (none)";

            var row1 = ui.hbox(.{
                model.wm_new_shell_btn.node(),
                ui.text(" "),
                model.wm_new_note_btn.node(),
                ui.text(" "),
                model.wm_glass_btn.node(),
            });
            row1.sizing.h = .{ .fixed = 1 };

            var row2 = ui.hbox(.{
                model.wm_tile_btn.node(),
                ui.text(" "),
                model.wm_cascade_btn.node(),
                ui.text(" "),
                model.wm_bg_btn.node(),
            });
            row2.sizing.h = .{ .fixed = 1 };

            const tip_spans = ui.ally.alloc(Span, 1) catch @panic("OOM");
            tip_spans[0] = .{
                .text = "Drag titlebars to move, edges/corners to resize. Drag to screen edges/corners for halves & quadrants (blanks allowed!), or drag onto another window for a live split shadow!",
                .style = .{ .fg = .{ .rgb = th.muted } },
            };

            content_ptr.* = ui.vbox(.{
                ui.text(focused_str),
                ui.text(dock_str),
                ui.text(""),
                row1,
                row2,
                ui.text(""),
                ui.paragraph(tip_spans, .{ .wrap = true }),
            });
        } else if (w.id == model.wm_notes_id) {
            const md = ui.ally.create(Markdown) catch @panic("OOM");
            md.* = Markdown.init(
                \\# Frosted-Glass Floating Window
                \\Drag this window over **WM Inspector**, over a live **Shell**, or toggle **`[b]` Fractal BG** to watch live TrueColor glass refraction!
                \\
                \\- **Split Shadow**: Drag onto any window's left/right/top/bottom edge
                \\- **Screen Snap**: Drag to screen edges or corners (4 quadrants!)
                \\- **Esc**: Cancels any active drag or resize
            , .{
                .h1_style = .{ .fg = .{ .rgb = th.accent }, .bold = true },
                .text_style = .{ .fg = .{ .rgb = th.text } },
                .inline_code_style = .{ .fg = .{ .rgb = th.secondary }, .bold = true },
            });
            content_ptr.* = md.nodeSized(.{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } });
        } else {
            // Check if this window is bound to a live PTY TerminalPane
            var shell_slot: ?usize = null;
            for (model.wm_shell_win_ids, 0..) |swid, si| {
                if (swid != 0 and swid == w.id) {
                    shell_slot = si;
                    break;
                }
            }
            if (shell_slot) |slot| {
                model.wm_shells[slot].focused = (model.wm_shell_input and model.wm.focused_id == w.id);
                content_ptr.* = model.wm_shells[slot].node();
            } else {
                const note_spans = ui.ally.alloc(Span, 1) catch @panic("OOM");
                note_spans[0] = .{
                    .text = std.fmt.allocPrint(ui.ally, "Floating Glass Window #{d}\n\nDrag onto another window's edge to trigger a live split shadow, or press [g] to toggle frosted glass.", .{w.id}) catch "",
                    .style = .{ .fg = .{ .rgb = th.text } },
                };
                content_ptr.* = ui.paragraph(note_spans, .{ .wrap = true });
            }
        }
        bindings[b_idx] = .{ .id = w.id, .content = content_ptr };
        b_idx += 1;
    }
    model.wm.bindings = bindings[0..b_idx];

    const desktop = if (model.wm_fractal_bg)
        ui.overlayTransparent(model.fractal.node(), model.wm.node())
    else
        model.wm.node();

    const mode_badge = if (model.wm_shell_input) "SHELL INPUT (Ctrl+G: WM keys)" else "WM KEYS";
    const hud_text = std.fmt.allocPrint(
        ui.ally,
        "[{s}] · [s] +Shell · [n] +Glass Note · [g] glass · [b] fractal bg:{s} · [t] tile · [c] cascade · [h/l/k/j] snap · [z] max · [f] float · [Tab] next · [Esc] cancel drag",
        .{
            mode_badge,
            if (model.wm_fractal_bg) "on" else "off",
        },
    ) catch "";
    const hud_spans = ui.ally.alloc(Span, 1) catch @panic("OOM");
    hud_spans[0] = .{ .text = hud_text, .style = .{ .fg = .{ .rgb = if (model.wm_shell_input) th.accent else th.muted } } };

    return ui.vbox(.{
        desktop,
        ui.paragraph(hud_spans, .{ .wrap = true }),
    });
}

fn buildTableTab(model: *Model, ui: *Ui) LayoutNode {
    const th = model.currentTheme();
    const tbl_node = ui.box(ui.widgetGrow(&model.table), .{
        .border = .rounded,
        .title = "Table · Clay Column Sizing & Per-Cell Word Wrap",
        .padding = Padding.xy(1, 0),
        .style = .{ .fg = .{ .rgb = th.border } },
        .title_style = .{ .fg = .{ .rgb = th.accent } },
    });

    const detail_line = if (model.table.selectedRow()) |row| blk: {
        const picked_tag = if (model.last_table_selected) |idx|
            (if (idx == model.table.selected) " [selected]" else "")
        else
            "";
        break :blk std.fmt.allocPrint(
            ui.ally,
            "Row {d: >2}/{d: >2}: {s} ({s}){s}  ·  Up/Down, Wheel, or Click row",
            .{ model.table.selected + 1, table_rows.len, row[0], row[1], picked_tag },
        ) catch "";
    } else "No rows";

    return ui.vbox(.{
        tbl_node,
        ui.text(detail_line),
    });
}

fn buildReaderTab(model: *Model, ui: *Ui) LayoutNode {
    const th = model.currentTheme();

    const spans = ui.ally.create([34]Span) catch @panic("OOM");
    spans.* = .{
        .{ .text = "Phosphor Architecture & Field Guide\n\n", .style = .{ .fg = .{ .rgb = th.accent }, .bold = true } },
        .{ .text = "Phosphor is a Zig 0.17 TUI library built on ", .style = .{ .fg = .{ .rgb = th.text } } },
        .{ .text = "The Elm Architecture (TEA)", .style = .{ .fg = .{ .rgb = th.secondary }, .bold = true } },
        .{ .text = ": pure state transitions in ", .style = .{ .fg = .{ .rgb = th.text } } },
        .{ .text = "update(model, msg)", .style = .{ .fg = .{ .rgb = th.accent } } },
        .{ .text = " paired with declarative ", .style = .{ .fg = .{ .rgb = th.text } } },
        .{ .text = "view(model, ui)", .style = .{ .fg = .{ .rgb = th.accent } } },
        .{ .text = " trees and explicit ", .style = .{ .fg = .{ .rgb = th.text } } },
        .{ .text = "Subs(Msg)", .style = .{ .fg = .{ .rgb = th.accent } } },
        .{ .text = " + ", .style = .{ .fg = .{ .rgb = th.text } } },
        .{ .text = "Effect(Msg)", .style = .{ .fg = .{ .rgb = th.accent } } },
        .{ .text = " boundaries. Widgets are pure data structures with zero hidden terminal I/O.\n\n", .style = .{ .fg = .{ .rgb = th.text } } },

        .{ .text = "1. Clay-Style 2-Pass Layout Engine\n", .style = .{ .fg = .{ .rgb = th.secondary }, .bold = true } },
        .{ .text = "Pass 1 resolves widths across fixed, fit, weighted grow, and percent constraints. Pass 2 measures wrapped text and widget heights against those final widths, so styled paragraphs and multi-line table cells reflow automatically whenever the terminal or SplitPane divider moves. Pass 3 applies main/cross Alignment, scissor Clip rects, and Overlay backdrop clearing.\n\n", .style = .{ .fg = .{ .rgb = th.text } } },

        .{ .text = "2. Layout-Driven HitMap & SGR 1006 Mouse Tracking\n", .style = .{ .fg = .{ .rgb = th.secondary }, .bold = true } },
        .{ .text = "Every rendered widget registers its screen-space Rect in the frame HitMap, and containers like Box, SplitPane, ScrollView, and Modal bubble child bounds automatically — zero hardcoded mouse coordinates anywhere. Horizontal 2-finger trackpad drift (wheel_left / wheel_right) is decoded separately from vertical scroll, and burst coalescing keeps trackpad gestures smooth and predictable.\n\n", .style = .{ .fg = .{ .rgb = th.text } } },

        .{ .text = "3. Thermite Differential Renderer & Terminal Hygiene\n", .style = .{ .fg = .{ .rgb = th.secondary }, .bold = true } },
        .{ .text = "Thermite diffs front and back cell planes and emits atomic cursor-hidden differential updates with 24-bit TrueColor, DEC 2026 synchronized output, DECAWM wrap suppression, SIGWINCH coalescing via ioctl(TIOCGWINSZ), and signal-safe cleanup on SIGINT, SIGTERM, SIGHUP, and SIGABRT so your terminal cursor and mouse mode are always restored cleanly.\n\n", .style = .{ .fg = .{ .rgb = th.text } } },

        .{ .text = "4. Live Reload & Time-Travel Debugging\n", .style = .{ .fg = .{ .rgb = th.secondary }, .bold = true } },
        .{ .text = "Phosphor ships three stages of live iteration: Stage 1 saves and restores ZON state snapshots across SIGUSR1 rebuilds; Stage 2 loads your app as a ", .style = .{ .fg = .{ .rgb = th.text } } },
        .{ .text = ".dylib hot-reload module", .style = .{ .fg = .{ .rgb = th.accent }, .italic = true } },
        .{ .text = " inside phosphor-hot with zero terminal flicker; Stage 3 records an event ring buffer so you can scrub backward and forward through frames with ", .style = .{ .fg = .{ .rgb = th.text } } },
        .{ .text = "F7 / F8 / F9", .style = .{ .fg = .{ .rgb = th.accent }, .bold = true } },
        .{ .text = ".\n\n", .style = .{ .fg = .{ .rgb = th.text } } },

        .{ .text = "5. Deterministic TestApp & Visual Headed Testing\n", .style = .{ .fg = .{ .rgb = th.secondary }, .bold = true } },
        .{ .text = "Every widget and showcase app runs headlessly in memory under std.testing.allocator with zero leaks, scripted keyboard/mouse/resize events, and rapid 1x1..200x60 resize fuzzers. Set PHOSPHOR_VISUAL_TEST=1 (or run zig build test-visual) to watch the exact same deterministic test suite play out live in your terminal or tmux pane.\n\n", .style = .{ .fg = .{ .rgb = th.text } } },

        .{ .text = "6. Minimalist Visual Aesthetic\n", .style = .{ .fg = .{ .rgb = th.secondary }, .bold = true } },
        .{ .text = "Phosphor respects your terminal's native background by default — no harsh inverse video blocks or noisy underlines. Only text inputs use a subtle neutral charcoal surface (#1A1A1A) that quantizes cleanly even on 256-color tmux palettes, while dividers stay crisp non-bold single-line Unicode with subtle same-hue brightness lift on hover and drag.\n\n", .style = .{ .fg = .{ .rgb = th.text } } },

        .{ .text = "7. Tier 1 & Tier 2 Widget Suite\n", .style = .{ .fg = .{ .rgb = th.secondary }, .bold = true } },
        .{ .text = "Out of the box: Box, SplitPane, Table (fixed/percent/grow/min columns + wrapped cells), Paragraph (inline Spans + alignment), ScrollView + Scrollbar, Modal, TextInput (horizontal scroll + UTF-8 + paste), Button, List, Tabs, ProgressBar, Spinner (8 styles), FuzzyList (subsequence matcher), CommandPalette (Ctrl+P), and KeyMap / Footer.\n\n", .style = .{ .fg = .{ .rgb = th.text } } },

        .{ .text = "8. Next Up: Pixel Graphics, Gradients & Charts\n", .style = .{ .fg = .{ .rgb = th.secondary }, .bold = true } },
        .{ .text = "Coming next: Elm-style time-as-data animations (phosphor.anim timelines, springs, and easing), swappable pixel scene encoders (half-block, quadrant, octant, braille, kitty graphics in phosphor.gfx), RGB gradients & cell shaders (phosphor.fx), and Ratatui-style Sparkline, BarChart, and line/scatter Chart widgets.\n\n", .style = .{ .fg = .{ .rgb = th.text } } },

        .{ .text = "Scroll Controls & Alignment\n", .style = .{ .fg = .{ .rgb = th.secondary }, .bold = true } },
        .{ .text = "You made it to the bottom of the Reader! Use Up/Down, PageUp/PageDown, Home/End, or 2-finger trackpad scrolling to glide smoothly through this document, and press 'a' anytime to cycle left, center, and right paragraph alignment.\n", .style = .{ .fg = .{ .rgb = th.muted }, .italic = true } },
    };

    const scroll_bounds = phosphor.hitMap().boundsOf(&model.reader_scroll);
    const avail_w: u16 = if (scroll_bounds) |sb|
        @max(sb.w -| 1, 8)
    else
        @max(@as(u16, @intCast(@min(model.size.w, 65535))) -| 6, 8);
    const view_h: usize = if (scroll_bounds) |sb|
        @max(@as(usize, sb.h), 1)
    else
        @intCast(@max(model.size.h -| 11, 1));

    const scroll_child = ui.ally.create(LayoutNode) catch @panic("OOM");
    var content_h: usize = 1;
    if (model.reader_markdown) {
        const md = ui.ally.create(Markdown) catch @panic("OOM");
        md.* = Markdown.init(sample_markdown, .{
            .h1_style = .{ .fg = .{ .rgb = th.accent }, .bold = true },
            .h2_style = .{ .fg = .{ .rgb = th.secondary }, .bold = true },
            .text_style = .{ .fg = .{ .rgb = th.text } },
            .inline_code_style = .{ .fg = .{ .rgb = th.secondary }, .bg = .{ .rgb = 0x1E2631 } },
            .syntax_theme = phosphor.syntax.SyntaxTheme.fromAccent(th.accent, th.secondary, th.text, th.muted),
        });
        content_h = @as(usize, md.measureHeight(avail_w));
        scroll_child.* = md.nodeSized(.{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } });
    } else {
        const para = ui.ally.create(Paragraph) catch @panic("OOM");
        para.* = Paragraph.init(spans, .{
            .alignment = model.reader_align,
            .wrap = true,
            .style = .{ .fg = .{ .rgb = th.text } },
        });
        content_h = @as(usize, para.measureHeight(avail_w));
        scroll_child.* = para.nodeSized(.{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } });
    }
    model.reader_scroll.setViewportHeight(view_h);
    model.reader_scroll.setContentHeight(content_h);
    model.reader_scroll.child = scroll_child;

    const sv_node = ui.ally.create(LayoutNode) catch @panic("OOM");
    sv_node.* = model.reader_scroll.node();

    const reader_box = ui.ally.create(Box) catch @panic("OOM");
    reader_box.* = Box.init(sv_node, .{
        .border = .rounded,
        .title = if (model.reader_markdown)
            "Reader · Markdown Viewer (Syntax-Highlighted Fenced Code · 'd' Prose)"
        else
            "Reader · Paragraph (Spans) + ScrollView + Scrollbar ('d' Markdown)",
        .padding = Padding.xy(1, 0),
        .style = .{ .fg = .{ .rgb = th.border } },
        .title_style = .{ .fg = .{ .rgb = th.accent } },
    });

    const status = std.fmt.allocPrint(
        ui.ally,
        "Scroll: {d: >3}/{d: >3}  ·  Mode: {s: <8} ('d')  ·  Align: {s: <6} ('a')  ·  Up/Down/PgUp/PgDn/Wheel",
        .{
            model.reader_scroll.offset_y,
            model.reader_scroll.maxOffset(),
            if (model.reader_markdown) "Markdown" else "Prose",
            @tagName(model.reader_align),
        },
    ) catch "";

    return ui.vbox(.{
        reader_box.node(),
        ui.text(status),
    });
}

fn buildFinderTab(model: *Model, ui: *Ui) LayoutNode {
    const th = model.currentTheme();
    const fl_node = ui.box(ui.widgetGrow(&model.finder), .{
        .border = .rounded,
        .title = "Finder · FuzzyList Subsequence Matcher",
        .padding = Padding.xy(1, 0),
        .style = .{ .fg = .{ .rgb = th.border } },
        .title_style = .{ .fg = .{ .rgb = th.accent } },
    });

    const picked_line = if (model.last_finder_picked) |idx|
        std.fmt.allocPrint(ui.ally, "Matches: {d: >2}/{d: >2}  ·  Picked: {s}", .{
            model.finder.filteredCount(),
            finder_items.len,
            finder_items[idx],
        }) catch ""
    else
        std.fmt.allocPrint(ui.ally, "Matches: {d: >2}/{d: >2}  ·  Type to filter, Enter/Click to pick, Esc to unfocus", .{
            model.finder.filteredCount(),
            finder_items.len,
        }) catch "";

    return ui.vbox(.{
        fl_node,
        ui.text(picked_line),
    });
}

fn buildModalOverlay(model: *Model, ui: *Ui, translucent: bool) LayoutNode {
    const th = model.currentTheme();

    const modal_spans = [_]Span{
        .{ .text = "This centered ", .style = .{ .fg = .{ .rgb = th.text } } },
        .{ .text = "Modal", .style = .{ .fg = .{ .rgb = th.accent }, .bold = true } },
        .{ .text = " renders via ", .style = .{ .fg = .{ .rgb = th.text } } },
        .{ .text = if (translucent) "ui.overlayTransparent() + frosted glass" else "ui.overlay()", .style = .{ .fg = .{ .rgb = th.secondary }, .bold = true } },
        .{ .text = " with HitMap button bubbling. Click a button below or press Esc to dismiss.", .style = .{ .fg = .{ .rgb = th.text } } },
    };

    const charge_pct: u8 = @intFromFloat(@round(std.math.clamp(model.progress.ratio, 0.0, 1.0) * 100.0));
    const info_line = std.fmt.allocPrint(ui.ally, "Current theme: {s}  ·  Speed: {d}%", .{
        th.name,
        charge_pct,
    }) catch "";

    var btn_row = ui.hbox(.{
        ui.widget(&model.modal_boost_btn),
        ui.text("   "),
        ui.widget(&model.modal_close_btn),
    });
    btn_row.sizing.h = .{ .fixed = 1 };

    const fade_t: f32 = std.math.clamp(model.modal_fx_elapsed / 0.28, 0.15, 1.0);
    return ui.modal(ui.vbox(.{
        ui.paragraph(&modal_spans, .{ .wrap = true, .style = .{ .fg = .{ .rgb = th.text } } }),
        ui.text(""),
        ui.text(info_line),
        ui.text(""),
        btn_row,
    }), .{
        .title = if (translucent) "Phosphor Frosted-Glass Modal" else "Phosphor Modal Dialog",
        .max_width = 56,
        .max_height = 14,
        .border = .rounded,
        .padding = Padding.xy(2, 1),
        .border_style = .{ .fg = .{ .rgb = th.accent } },
        .title_style = .{ .fg = .{ .rgb = th.accent }, .bold = true },
        .backdrop_opacity = if (translucent) 0.56 * fade_t else 1.0,
        .backdrop_color = 0x060A10,
    });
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
        .{ .fg = .{ .rgb = SplitPane.brightenRgb(th.border, 80) } }
    else if (model.hover_sizer)
        .{ .fg = .{ .rgb = SplitPane.brightenRgb(th.border, 38) } }
    else
        .{ .fg = .{ .rgb = th.border } };

    const split = ui.ally.create(SplitPane) catch @panic("OOM");
    split.* = .{
        .left = left_node,
        .right = right_node,
        .outer_border = false,
        .sizer_id = &model.sizer_hit,
        .left_title = "Themes",
        .right_title = preview_title,
        .split_col = split_x,
        .min_left = 16,
        .min_right = 22,
        .border_style = .{ .fg = .{ .rgb = th.border } },
        .title_style = .{ .fg = .{ .rgb = th.secondary } },
        .divider_style = divider_style,
    };

    // Bottom half: Copy Styles Playground (left: On Select / On Copy lists, right: live Copy Sandbox!)
    const copy_lists_split = ui.splitV(
        ui.widgetGrow(&model.copy_select_list),
        ui.widgetGrow(&model.copy_fx_list),
        &model.themes_copy_lvsplit,
        .{
            .outer_border = false,
            .right_title = "On Copy",
            .border_style = .{ .fg = .{ .rgb = th.border } },
            .title_style = .{ .fg = .{ .rgb = th.secondary } },
            .divider_style = model.themes_copy_lvsplit.dividerStyle(th.border, th.accent),
        },
    );

    const copy_playground = ui.splitH(
        copy_lists_split,
        model.copy_sandbox_md.nodeSized(.{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } }),
        &model.themes_copy_hsplit,
        .{
            .outer_border = false,
            .left_title = "On Select",
            .right_title = "Copy Sandbox",
            .border_style = .{ .fg = .{ .rgb = th.border } },
            .title_style = .{ .fg = .{ .rgb = th.accent } },
            .divider_style = model.themes_copy_hsplit.dividerStyle(th.border, th.accent),
        },
    );

    return ui.splitV(split.node(), copy_playground, &model.themes_vsplit, .{
        .left_title = "Themes",
        .right_title = "",
        .border_style = .{ .fg = .{ .rgb = th.border } },
        .title_style = .{ .fg = .{ .rgb = th.accent } },
        .divider_style = model.themes_vsplit.dividerStyle(th.border, th.accent),
    });
}

fn buildProgressTab(model: *Model, ui: *Ui) LayoutNode {
    const th = model.currentTheme();

    // 2-column Spinners Gallery (8 distinct 1-col Unicode & ASCII spinners)
    const spin_left = ui.vbox(.{
        ui.widget(&model.spinner),
        ui.widget(&model.spinner_dots),
        ui.widget(&model.spinner_arc),
        ui.widget(&model.spinner_pulse),
    });
    const spin_right = ui.vbox(.{
        ui.widget(&model.spinner_bar),
        ui.widget(&model.spinner_quadrant),
        ui.widget(&model.spinner_circle),
        ui.widget(&model.spinner_line),
    });

    const spinners_node = ui.boxSized(
        ui.hbox(.{
            spin_left,
            ui.text("   "),
            spin_right,
        }),
        .{ .w = .{ .grow = .{} }, .h = .{ .fixed = 6 } },
        .{
            .border = .rounded,
            .title = "Spinners Gallery (8 Styles)",
            .padding = Padding.xy(0, 1),
            .style = .{ .fg = .{ .rgb = th.border } },
            .title_style = .{ .fg = .{ .rgb = th.accent } },
        },
    );

    const speed = model.meterSpeedMultiplier();
    const is_paused = model.meters_paused or speed == 0.0;
    const meters_title = std.fmt.allocPrint(
        ui.ally,
        "Progress Meters ({s} · {d:.1}x)",
        .{ if (is_paused) "Paused" else "Live", speed },
    ) catch "Progress Meters";

    const pause_label = if (is_paused)
        "Space: resume live meters  ·  =/+/- or Up/Down or Wheel: adjust Meter Speed (0% pauses)"
    else
        "Space: pause live meters   ·  =/+/- or Up/Down or Wheel: adjust Meter Speed (0% pauses)";

    const meters_node = ui.boxSized(
        ui.vbox(.{
            ui.widget(&model.progress),
            ui.widget(&model.meter_beam),
            ui.widget(&model.meter_shader),
            ui.widget(&model.meter_pool),
            ui.text(pause_label),
        }),
        .{ .w = .{ .grow = .{} }, .h = .{ .fixed = 7 } },
        .{
            .border = .rounded,
            .title = meters_title,
            .padding = Padding.xy(0, 1),
            .style = .{ .fg = .{ .rgb = th.border } },
            .title_style = .{ .fg = .{ .rgb = th.secondary } },
        },
    );

    // Explicit Elm-style Async TaskRunner Panel (OS threads + CancelToken + Queue)
    const active_tasks = model.task_runner.activeCount();
    const tasks_title = std.fmt.allocPrint(
        ui.ally,
        "Async TaskRunner (Active: {d} · Events: {d} · UI 100% Responsive)",
        .{ active_tasks, model.task_msgs_received },
    ) catch "Async TaskRunner";

    var task_btn_row = ui.hbox(.{
        ui.widget(&model.task_spawn_build_btn),
        ui.text("   "),
        ui.widget(&model.task_spawn_sync_btn),
        ui.text("   "),
        ui.widget(&model.task_cancel_one_btn),
        ui.text("   "),
        ui.widget(&model.task_cancel_all_btn),
    });
    task_btn_row.sizing.h = .{ .fixed = 1 };

    var slot_rows: [MAX_ASYNC_SLOTS]LayoutNode = undefined;
    for (0..MAX_ASYNC_SLOTS) |i| {
        const slot = &model.task_slots[i];
        const badge: []const u8 = if (!slot.used)
            " [IDLE]      "
        else switch (slot.last_state) {
            .pending => " [PENDING]   ",
            .running => " [RUNNING]   ",
            .cancelling => " [CANCELLING]",
            .completed => " [DONE]      ",
            .cancelled => " [CANCELLED] ",
            .failed => " [FAILED]    ",
        };
        var row = ui.hbox(.{
            ui.widget(&model.task_bars[i]),
            ui.text(badge),
        });
        row.sizing.h = .{ .fixed = 1 };
        slot_rows[i] = row;
    }

    const tasks_node = ui.boxSized(
        ui.vbox(.{
            task_btn_row,
            slot_rows[0],
            slot_rows[1],
            slot_rows[2],
            slot_rows[3],
            ui.text("[b] spawn build  ·  [d] spawn sync  ·  [c] cancel active  ·  [x] cancel all  ·  switch tabs while jobs run!"),
        }),
        .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } },
        .{
            .border = .rounded,
            .title = tasks_title,
            .padding = Padding.xy(0, 1),
            .style = .{ .fg = .{ .rgb = if (active_tasks > 0) th.accent else th.border } },
            .title_style = .{ .fg = .{ .rgb = th.accent } },
        },
    );

    return ui.vbox(.{
        spinners_node,
        meters_node,
        tasks_node,
    });
}

fn buildGraphicsTab(model: *Model, ui: *Ui) LayoutNode {
    const th = model.currentTheme();
    const split_x = SplitPane.clampSplit(@intCast(@min(model.size.w, 65535)), model.gfx_split_col, 16, 20);

    const left_node = ui.ally.create(LayoutNode) catch @panic("OOM");
    left_node.* = ui.widgetGrow(&model.gfx_list);

    const demo_idx = model.gfx_list.selected;
    const right_title = switch (demo_idx) {
        0 => std.fmt.allocPrint(ui.ally, "{s} · {s} ({s})", .{
            model.fractal.kind.name(),
            model.fractal.landmark.name(),
            model.fractal.encoder.name(),
        }) catch "Fractal Zoomer",
        1 => std.fmt.allocPrint(ui.ally, "3D · {s} ({s} · FX: {s} · Post: {s})", .{
            model.three_d.mesh.name(),
            model.three_d.encoder.name(),
            model.three_d.surface_fx.name(),
            model.three_d.post_preset.label(),
        }) catch "3D Multi-Renderer",
        2 => std.fmt.allocPrint(ui.ally, "PN Diode Lab ({s} · FX: {s}) · V={d: >5.2}V · I={d: >6.1} mA", .{
            model.diode.encoder.name(),
            model.diode.post_preset.label(),
            model.diode.bias_v,
            DiodeSim.currentMa(model.diode.bias_v),
        }) catch "PN Diode Lab",
        3 => std.fmt.allocPrint(ui.ally, "FX Playground · {s} ({d:.0}%)", .{
            model.fx_kind.label(),
            model.currentFx().progress() * 100.0,
        }) catch "FX Playground",
        else => std.fmt.allocPrint(ui.ally, "2D Sprite Sandbox ({s} · Particles: {d})", .{
            model.sandbox.encoder.name(),
            model.sandbox.emitter.activeCount(),
        }) catch "2D Sprite Sandbox",
    };

    const zoom_str = if (model.fractal.zoom >= 1.0e5)
        std.fmt.allocPrint(ui.ally, "{e:.1}x", .{model.fractal.zoom}) catch "deep"
    else
        std.fmt.allocPrint(ui.ally, "{d: >7.1}x", .{model.fractal.zoom}) catch "1.0x";

    const right_node = ui.ally.create(LayoutNode) catch @panic("OOM");
    right_node.* = switch (demo_idx) {
        0 => blk: {
            const hud_text = std.fmt.allocPrint(
                ui.ally,
                "[f] {s} · [g/G] {s} · [c/C] {s} · [l/L] {s} · [e/E] {s} · [u/i/o] iter:{d} · Zoom:{s}\n[b/B] brt:{d:.2} · [v/V] ctr:{d:.2} · [t/T] {s} · [k/K] dot:{d:.1} · [j] morph:{s} · [</>] spd:{d:.2}x · [,/.] step · [p] cycle:{s} · [wasd] pan · [Space] zoom · [S] save · [X] load · [r] reset",
                .{
                    model.fractal.kind.name(),
                    model.fractal.color_mode.name(),
                    model.fractal.palette.name(),
                    model.fractal.landmark.name(),
                    model.fractal.encoder.name(),
                    model.fractal.max_iter,
                    zoom_str,
                    model.fractal.brightness,
                    model.fractal.contrast,
                    model.fractal.dither_mode.name(),
                    model.fractal.dot_scale,
                    if (model.fractal.julia_morph) "on" else "off",
                    model.fractal.morph_speed,
                    if (model.fractal.color_cycle) "on" else "off",
                },
            ) catch "";
            const spans = ui.ally.alloc(Span, 1) catch @panic("OOM");
            spans[0] = .{ .text = hud_text, .style = .{ .fg = .{ .rgb = th.muted } } };
            break :blk ui.vbox(.{
                model.fractal.node(),
                ui.paragraph(spans, .{ .wrap = true }),
            });
        },
        1 => blk: {
            const hud_text = std.fmt.allocPrint(
                ui.ally,
                "[s/S] {s} · [e/E] {s} · [c/C] {s} · [d] {s} · [f/F] fx:{s} · [p] post:{s} · [m/M] {s}\n[b/B] brt:{d:.2} · [v/V] ctr:{d:.2} · [t/T] {s} · [k/K] dot:{d:.1} · [Space] {s} · [drag] orbit · [r] reset",
                .{
                    model.three_d.mesh.name(),
                    model.three_d.encoder.name(),
                    model.three_d.palette.name(),
                    model.three_d.shading.name(),
                    model.three_d.surface_fx.name(),
                    model.three_d.post_preset.label(),
                    model.three_d.torusDetailLabel(),
                    model.three_d.brightness,
                    model.three_d.contrast,
                    model.three_d.dither_mode.name(),
                    model.three_d.dot_scale,
                    if (model.three_d.auto_rotate) "spin" else "paused",
                },
            ) catch "";
            const spans = ui.ally.alloc(Span, 1) catch @panic("OOM");
            spans[0] = .{ .text = hud_text, .style = .{ .fg = .{ .rgb = th.muted } } };
            break :blk ui.vbox(.{
                model.three_d.node(),
                ui.paragraph(spans, .{ .wrap = true }),
            });
        },
        2 => blk: {
            // Wire live Shockley I-V curve + knee rule + live operating point into Plot!
            const layers = ui.ally.alloc(chart.PlotLayer, 4) catch @panic("OOM");
            layers[0] = .{ .rule_y = .{
                .value = 0.0,
                .color = phosphor.Rgb.fromHex(th.border),
            } };
            layers[1] = .{ .rule_x = .{
                .value = DiodeSim.KNEE_VOLTAGE,
                .color = phosphor.Rgb.fromHex(0xFFCC44),
                .label = "0.7V",
            } };
            layers[2] = .{ .line = .{
                .series = .{
                    .name = "I(V)",
                    .ys = &model.diode.iv_i,
                    .xs = &model.diode.iv_v,
                    .color = phosphor.Rgb.fromHex(0x44EEFF),
                },
            } };
            layers[3] = .{ .scatter = .{
                .series = .{
                    .name = "Bias",
                    .xs = &model.diode.op_v,
                    .ys = &model.diode.op_i,
                    .color = phosphor.Rgb.fromHex(0xFF6688),
                },
            } };
            model.diode_iv_plot.layers = layers;
            model.diode_iv_plot.axis_style = .{ .fg = .{ .rgb = th.border } };
            model.diode_iv_plot.label_style = .{ .fg = .{ .rgb = th.muted } };
            model.diode_iv_plot.title_style = .{ .fg = .{ .rgb = th.accent }, .bold = true };
            model.diode_iv_plot.grid_style = .{ .fg = .{ .rgb = th.border }, .dim = true };

            const hud_line = std.fmt.allocPrint(
                ui.ally,
                "[click] inject +/- · [drag/-/+] bias · [f/b/z] preset · [p] fx:{s: <12} · [e] {s: <10} · [Space] {s: <6}",
                .{
                    model.diode.post_preset.label(),
                    model.diode.encoder.name(),
                    if (model.diode.running) "live" else "paused",
                },
            ) catch "";

            const region_hdr = ui.justified("  P-type (+ holes)  [click left]", "[click right]  N-type (- electrons)  ");
            break :blk ui.vbox(.{
                region_hdr,
                model.diode.nodeSized(.{ .w = .{ .grow = .{} }, .h = .{ .grow = .{ .weight = 3 } } }),
                ui.widget(&model.diode_slider),
                model.diode_iv_plot.nodeSized(.{ .w = .{ .grow = .{} }, .h = .{ .grow = .{ .weight = 2 } } }),
                ui.text(hud_line),
            });
        },
        3 => blk: {
            var ctrl_row = ui.hbox(.{
                ui.widget(&model.fx_next_btn),
                ui.text("   "),
                ui.widget(&model.fx_replay_btn),
                ui.text("   "),
                ui.textFmt("Active Shader: {s}", .{model.fx_kind.label()}),
            });
            ctrl_row.sizing.h = .{ .fixed = 1 };

            const ping_line = std.fmt.allocPrint(
                ui.ally,
                "Interactive HitMap Pings through ui.fx(): {d}",
                .{model.fx_ping_count},
            ) catch "Pings: 0";

            const card_inner = ui.vbox(.{
                ui.paragraph(&.{
                    .{ .text = "phosphor.fx ", .style = .{ .fg = .{ .rgb = th.accent }, .bold = true } },
                    .{ .text = "wraps ANY LayoutNode subtree with a pure cell shader — without modifying widgets or breaking HitMap routing!", .style = .{ .fg = .{ .rgb = th.text } } },
                }, .{}),
                ui.text(""),
                ui.widget(&model.progress),
                ui.text(""),
                ui.hbox(.{
                    ui.widget(&model.fx_ping_btn),
                    ui.text("   "),
                    ui.text(ping_line),
                }),
            });

            const styled_card = ui.boxSized(
                card_inner,
                .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } },
                .{
                    .border = .rounded,
                    .title = "Composable Widget Card (Wrapped in ui.fx)",
                    .padding = Padding.xy(1, 2),
                    .style = .{ .fg = .{ .rgb = th.accent } },
                    .title_style = .{ .fg = .{ .rgb = th.secondary }, .bold = true },
                },
            );

            const fx_card = if (model.fx_playing or model.fx_elapsed > 0.0)
                ui.fx(styled_card, model.currentFx())
            else
                styled_card;

            const hud_line = std.fmt.allocPrint(
                ui.ally,
                "[n/e] shader:{s: <10} · [Space/r] replay · [click Ping] test HitMap bubbling · Modal & Ctrl+P also use ui.fx!",
                .{model.fx_kind.label()},
            ) catch "";

            break :blk ui.vbox(.{
                ctrl_row,
                ui.text(""),
                fx_card,
                ui.text(hud_line),
            });
        },
        else => blk: {
            const hud_line = std.fmt.allocPrint(
                ui.ally,
                "[click/b] burst+shake ({d}) · [Space] {s: <6} · [e] {s: <10} · [p] fx:{s: <12} · gfx.draw + SpriteAnim + Camera2D",
                .{
                    model.sandbox.burst_count,
                    if (model.sandbox.running) "live" else "paused",
                    model.sandbox.encoder.name(),
                    model.sandbox.post_preset.label(),
                },
            ) catch "";
            break :blk ui.vbox(.{
                model.sandbox.node(),
                ui.text(hud_line),
            });
        },
    };

    const divider_style: Style = if (model.dragging_gfx_sizer)
        .{ .fg = .{ .rgb = SplitPane.brightenRgb(th.border, 80) } }
    else if (model.hover_gfx_sizer)
        .{ .fg = .{ .rgb = SplitPane.brightenRgb(th.border, 38) } }
    else
        .{ .fg = .{ .rgb = th.border } };

    const split = ui.ally.create(SplitPane) catch @panic("OOM");
    split.* = .{
        .left = left_node,
        .right = right_node,
        .sizer_id = &model.gfx_sizer_hit,
        .left_title = "Graphics",
        .right_title = right_title,
        .split_col = split_x,
        .min_left = 16,
        .min_right = 20,
        .border_style = .{ .fg = .{ .rgb = th.border } },
        .title_style = .{ .fg = .{ .rgb = th.secondary } },
        .divider_style = divider_style,
    };

    return split.node();
}

fn buildChartsTab(model: *Model, ui: *Ui) LayoutNode {
    const th = model.currentTheme();
    const split_x = SplitPane.clampSplit(@intCast(@min(model.size.w, 65535)), model.chart_split_col, 16, 20);

    const left_node = ui.ally.create(LayoutNode) catch @panic("OOM");
    left_node.* = ui.widgetGrow(&model.chart_list);

    const right_title: []const u8 = switch (model.chart_list.selected) {
        0 => std.fmt.allocPrint(ui.ally, "Live Telemetry Plot ({s})", .{model.telemetry_plot.encoder.name()}) catch "Live Telemetry Plot",
        1 => "Cell Charts · Sparkline, BarChart & Histogram",
        2 => std.fmt.allocPrint(ui.ally, "Heatmap ({s}) & OHLC Candlesticks", .{@tagName(model.chart_hm_mode)}) catch "Heatmap & Candles",
        else => std.fmt.allocPrint(ui.ally, "BoxPlot ({s}) & Trace Timeline", .{@tagName(model.chart_box_orient)}) catch "BoxPlot & Timeline",
    };

    const right_content: LayoutNode = switch (model.chart_list.selected) {
        0 => blk: {
            const layers = ui.ally.alloc(chart.PlotLayer, 4) catch @panic("OOM");
            layers[0] = .{ .area = .{
                .series = .{
                    .name = "CPU",
                    .ys = &model.chart_cpu,
                    .color = phosphor.Rgb.fromHex(th.accent),
                },
                .fill_alpha = 0.30,
            } };
            layers[1] = .{ .line = .{
                .series = .{
                    .name = "Mem",
                    .ys = &model.chart_mem,
                    .color = phosphor.Rgb.fromHex(th.secondary),
                },
            } };
            layers[2] = .{ .line = .{
                .series = .{
                    .name = "Net",
                    .ys = &model.chart_net,
                    .color = phosphor.Rgb.fromHex(0x55CCFF),
                },
            } };
            layers[3] = .{ .rule_y = .{
                .value = 85.0,
                .color = phosphor.Rgb.fromHex(0xFF5566),
                .label = "limit",
            } };
            model.telemetry_plot.layers = layers;
            model.telemetry_plot.axis_style = .{ .fg = .{ .rgb = th.border } };
            model.telemetry_plot.label_style = .{ .fg = .{ .rgb = th.muted } };
            model.telemetry_plot.title_style = .{ .fg = .{ .rgb = th.accent }, .bold = true };
            model.telemetry_plot.grid_style = .{ .fg = .{ .rgb = th.border }, .dim = true };

            const hud = std.fmt.allocPrint(
                ui.ally,
                "[e] {s: <10} · [g] grid:{s: <3} · [wheel] zoom X · [hover] crosshair · [r] reset · [Space] {s: <6}",
                .{
                    model.telemetry_plot.encoder.name(),
                    if (model.telemetry_plot.show_grid) "on" else "off",
                    if (model.chart_live) "live" else "paused",
                },
            ) catch "";

            break :blk ui.vbox(.{
                model.telemetry_plot.node(),
                ui.text(hud),
            });
        },
        1 => blk: {
            const spark_blocks = ui.ally.create(Sparkline) catch @panic("OOM");
            spark_blocks.* = Sparkline.init(.{
                .values = &model.chart_cpu,
                .style = .blocks,
                .min = 0.0,
                .max = 100.0,
                .palette = .inferno,
            });
            const spark_braille = ui.ally.create(Sparkline) catch @panic("OOM");
            spark_braille.* = Sparkline.init(.{
                .values = &model.chart_mem,
                .style = .braille,
                .min = 0.0,
                .max = 100.0,
                .color = .{ .rgb = th.accent },
            });

            const bar_items = ui.ally.alloc(chart.BarItem, 5) catch @panic("OOM");
            bar_items[0] = .{ .label = "SIMD Fractal", .value = 94.0, .color = .{ .rgb = th.accent } };
            bar_items[1] = .{ .label = "3D Torus", .value = 82.0, .color = .{ .rgb = th.secondary } };
            bar_items[2] = .{ .label = "Clay Layout", .value = 98.0, .color = .{ .rgb = 0x55CCFF } };
            bar_items[3] = .{ .label = "Thermite", .value = 91.0, .color = .{ .rgb = 0xFFCC44 } };
            bar_items[4] = .{ .label = "Hot Reload", .value = 87.0, .color = .{ .rgb = 0xBB88FF } };

            const bar_chart = ui.ally.create(BarChart) catch @panic("OOM");
            bar_chart.* = BarChart.init(.{
                .bars = bar_items,
                .orientation = model.chart_bar_orient,
                .bar_width = 6,
                .gap = 2,
                .show_values = true,
                .max = 100.0,
                .default_color = .{ .rgb = th.accent },
                .label_style = .{ .fg = .{ .rgb = th.text } },
                .value_style = .{ .fg = .{ .rgb = th.muted } },
            });

            const hist = ui.ally.create(Histogram) catch @panic("OOM");
            hist.* = Histogram.init(.{
                .values = &model.chart_hist_samples,
                .bins = .auto,
                .cumulative = model.chart_hist_cum,
                .show_axis = true,
                .palette = .plasma,
                .axis_style = .{ .fg = .{ .rgb = th.muted } },
            });

            const hud = std.fmt.allocPrint(
                ui.ally,
                "[o] bars:{s: <10} · [u] hist:{s: <10} · [Space] {s: <6}",
                .{
                    @tagName(model.chart_bar_orient),
                    if (model.chart_hist_cum) "cumulative" else "density",
                    if (model.chart_live) "live" else "paused",
                },
            ) catch "";

            break :blk ui.vbox(.{
                ui.boxSized(
                    ui.vbox(.{
                        ui.hbox(.{
                            ui.text("CPU (blocks)  "),
                            spark_blocks.nodeSized(.{ .w = .{ .grow = .{} }, .h = .{ .fixed = 2 } }),
                        }),
                        ui.hbox(.{
                            ui.text("Mem (braille) "),
                            spark_braille.nodeSized(.{ .w = .{ .grow = .{} }, .h = .{ .fixed = 2 } }),
                        }),
                    }),
                    .{ .w = .{ .grow = .{} }, .h = .{ .fixed = 6 } },
                    .{
                        .border = .rounded,
                        .title = "Sparklines (Eighth-Blocks & Braille)",
                        .style = .{ .fg = .{ .rgb = th.border } },
                        .title_style = .{ .fg = .{ .rgb = th.accent } },
                    },
                ),
                ui.hbox(.{
                    ui.boxSized(
                        bar_chart.nodeSized(.{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } }),
                        .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } },
                        .{
                            .border = .rounded,
                            .title = "BarChart",
                            .style = .{ .fg = .{ .rgb = th.border } },
                            .title_style = .{ .fg = .{ .rgb = th.secondary } },
                        },
                    ),
                    ui.boxSized(
                        hist.node(),
                        .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } },
                        .{
                            .border = .rounded,
                            .title = "Latency Histogram (ms)",
                            .style = .{ .fg = .{ .rgb = th.border } },
                            .title_style = .{ .fg = .{ .rgb = th.accent } },
                        },
                    ),
                }),
                ui.text(hud),
            });
        },
        2 => blk: {
            const hm_rows = [_][]const u8{ "C0", "C1", "C2", "C3", "C4", "C5", "C6", "C7" };
            const hm = ui.ally.create(Heatmap) catch @panic("OOM");
            hm.* = Heatmap.init(.{
                .values = &model.chart_heatmap,
                .rows = 8,
                .cols = 24,
                .row_labels = &hm_rows,
                .min = 0.0,
                .max = 100.0,
                .palette = model.chart_hm_palette,
                .cell_mode = model.chart_hm_mode,
                .label_style = .{ .fg = .{ .rgb = th.muted } },
            });

            const candles = ui.ally.create(Candlestick) catch @panic("OOM");
            candles.* = Candlestick.init(.{
                .candles = &model.chart_candles,
                .up_color = .{ .rgb = 0x33FF88 },
                .down_color = .{ .rgb = 0xFF5566 },
                .body_style = if (model.chart_candle_block) .block else .heavy_line,
                .show_y_axis = true,
                .show_x_labels = false,
                .label_style = .{ .fg = .{ .rgb = th.muted } },
            });

            const hud = std.fmt.allocPrint(
                ui.ally,
                "[e] heatmap:{s: <10} · [c] {s: <12} · [b] candle:{s: <10} · [Space] {s: <6}",
                .{
                    @tagName(model.chart_hm_mode),
                    model.chart_hm_palette.name(),
                    if (model.chart_candle_block) "block" else "heavy_line",
                    if (model.chart_live) "live" else "paused",
                },
            ) catch "";

            break :blk ui.vbox(.{
                ui.boxSized(
                    hm.node(),
                    .{ .w = .{ .grow = .{} }, .h = .{ .fixed = 8 } },
                    .{
                        .border = .rounded,
                        .title = "Core Load Heatmap (8×24)",
                        .style = .{ .fg = .{ .rgb = th.border } },
                        .title_style = .{ .fg = .{ .rgb = th.accent } },
                    },
                ),
                ui.boxSized(
                    candles.node(),
                    .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } },
                    .{
                        .border = .rounded,
                        .title = "PHOS / USD · OHLC Candlesticks",
                        .style = .{ .fg = .{ .rgb = th.border } },
                        .title_style = .{ .fg = .{ .rgb = th.secondary } },
                    },
                ),
                ui.text(hud),
            });
        },
        else => blk: {
            const groups = ui.ally.alloc(BoxGroup, 4) catch @panic("OOM");
            groups[0] = .{ .label = "API GW", .values = &box_api_samples, .color = .{ .rgb = th.accent } };
            groups[1] = .{ .label = "Auth", .values = &box_auth_samples, .color = .{ .rgb = 0x33FF88 } };
            groups[2] = .{ .label = "Search", .values = &box_search_samples, .color = .{ .rgb = 0xFF6688 } };
            groups[3] = .{ .label = "DB Pool", .values = &box_db_samples, .color = .{ .rgb = 0x55CCFF } };

            const bp = ui.ally.create(BoxPlot) catch @panic("OOM");
            bp.* = BoxPlot.init(.{
                .groups = groups,
                .orientation = model.chart_box_orient,
                .show_axis = true,
                .show_outliers = true,
                .show_labels = true,
                .axis_label = "ms",
                .axis_style = .{ .fg = .{ .rgb = th.muted } },
                .label_style = .{ .fg = .{ .rgb = th.text } },
            });

            const tl = ui.ally.create(Timeline) catch @panic("OOM");
            tl.* = Timeline.init(.{
                .lanes = &timeline_lanes,
                .spans = &timeline_spans,
                .unit = "ms",
                .show_axis = true,
                .show_labels = true,
                .axis_style = .{ .fg = .{ .rgb = th.muted } },
            });

            const hud = std.fmt.allocPrint(
                ui.ally,
                "[o] BoxPlot:{s: <10} · Tukey 1.5×IQR whiskers & outliers · Eighth-block trace spans (ms)",
                .{@tagName(model.chart_box_orient)},
            ) catch "";

            break :blk ui.vbox(.{
                ui.boxSized(
                    bp.node(),
                    .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } },
                    .{
                        .border = .rounded,
                        .title = "Service Latency Distribution · BoxPlot (ms)",
                        .style = .{ .fg = .{ .rgb = th.border } },
                        .title_style = .{ .fg = .{ .rgb = th.accent } },
                    },
                ),
                ui.boxSized(
                    tl.node(),
                    .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } },
                    .{
                        .border = .rounded,
                        .title = "Distributed Request Trace · Timeline (ms)",
                        .style = .{ .fg = .{ .rgb = th.border } },
                        .title_style = .{ .fg = .{ .rgb = th.secondary } },
                    },
                ),
                ui.text(hud),
            });
        },
    };

    const right_node = ui.ally.create(LayoutNode) catch @panic("OOM");
    right_node.* = right_content;

    const divider_style: Style = if (model.dragging_chart_sizer)
        .{ .fg = .{ .rgb = SplitPane.brightenRgb(th.border, 80) } }
    else if (model.hover_chart_sizer)
        .{ .fg = .{ .rgb = SplitPane.brightenRgb(th.border, 38) } }
    else
        .{ .fg = .{ .rgb = th.border } };

    const split = ui.ally.create(SplitPane) catch @panic("OOM");
    split.* = .{
        .left = left_node,
        .right = right_node,
        .sizer_id = &model.chart_sizer_hit,
        .left_title = "Charts",
        .right_title = right_title,
        .split_col = split_x,
        .min_left = 16,
        .min_right = 20,
        .border_style = .{ .fg = .{ .rgb = th.border } },
        .title_style = .{ .fg = .{ .rgb = th.secondary } },
        .divider_style = divider_style,
    };

    return split.node();
}

pub fn subs(model: *Model) Subs(Msg) {
    return .{
        .keyboard = phosphor.wrap(Msg, .key),
        .mouse = phosphor.wrap(Msg, .mouse),
        .resize = phosphor.wrap(Msg, .resize),
        .animation_frame = if (model.isAnimating()) phosphor.wrap(Msg, .tick) else null,
    };
}

pub fn main(proc: std.process.Init) !void {
    try App(@This()).run(proc, .{
        .backend = .thermite_threaded,
        .target_fps = 0,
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

    // Initial render shows clean tab labels (no N: prefix) and TextInput is NOT focused
    // so 1-6 tab switching works immediately on startup!
    try std.testing.expect(t.containsText("Phosphor Widgets Showcase"));
    try std.testing.expect(t.containsText("Inputs"));
    try std.testing.expect(!t.containsText("1:Inputs"));
    try std.testing.expect(!t.model.input.focused);

    // Hover over "Themes" tab using HitMap-derived bounds ("Inputs  Themes" -> x+10)
    const tabs_bounds = t.widgetBounds(&t.model.tabs).?;
    try t.sendMouse(.{ .x = tabs_bounds.x + 10, .y = tabs_bounds.y, .button = .none, .kind = .move });
    try std.testing.expectEqual(@as(?usize, 1), t.model.tabs.hovered);

    // Click TextInput via HitMap to focus it, then type and submit
    const input_bounds = t.widgetBounds(&t.model.input).?;
    try t.sendMouse(.{ .x = input_bounds.x + 2, .y = input_bounds.y, .button = .left, .kind = .press });
    try std.testing.expect(t.model.input.focused);
    try t.sendText("CRT glow");
    try std.testing.expect(t.containsText("CRT glow"));
    try t.sendKey(.enter);
    try std.testing.expect(t.containsText("Last submitted: \"CRT glow\""));

    // Shift+Tab cycles the top tab bar even while TextInput is focused!
    try t.sendKey(.shift_tab);
    try std.testing.expectEqual(@as(usize, 1), t.model.tabs.active);
    // '1' jumps back to Inputs tab directly (since Themes isn't a text input)
    try t.sendKey(.{ .char = '1' });
    try std.testing.expectEqual(@as(usize, 0), t.model.tabs.active);

    // Click "+10% Charge" button using its layout-computed bounds!
    const boost_bounds = t.widgetBounds(&t.model.boost_btn).?;
    try t.sendMouse(.{ .x = boost_bounds.x + 2, .y = boost_bounds.y, .button = .left, .kind = .press });
    try std.testing.expectEqual(@as(u32, 1), t.model.click_count);
    try t.sendKey(.{ .char = '=' });
    try std.testing.expectEqual(@as(u32, 2), t.model.click_count);

    // Click "Themes" tab via HitMap
    try t.sendMouse(.{ .x = tabs_bounds.x + 10, .y = tabs_bounds.y, .button = .left, .kind = .press });
    try std.testing.expectEqual(@as(usize, 1), t.model.tabs.active);
    try std.testing.expect(t.containsText("Preview · Green Phosphor"));
    try std.testing.expect(!t.containsText("P1 Green"));
    try std.testing.expect(t.containsText("55%"));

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

    // Switch to Progress tab (tab 6, index 5), tick spinners & live meters, verify Meter Speed scales rate, and pause via Space
    try t.sendKey(.{ .char = '6' });
    try std.testing.expectEqual(@as(usize, 5), t.model.tabs.active);
    try std.testing.expect(t.containsText("Spinners Gallery"));
    try std.testing.expect(t.containsText("Progress Meters"));
    try std.testing.expect(t.containsText("Meter Speed"));

    // 0% speed pauses completely; 100% turbo speed advances rapidly
    t.model.progress.setRatio(0.0);
    t.model.anim_accum = 0.0;
    const beam_zero_start = t.model.meter_beam.ratio;
    try t.tick(0.25);
    try std.testing.expectApproxEqAbs(beam_zero_start, t.model.meter_beam.ratio, 0.0001);

    t.model.progress.setRatio(1.0);
    t.model.anim_accum = 0.0;
    const frame_before = t.model.spinner.frame;
    const beam_fast_start = t.model.meter_beam.ratio;
    try t.tick(0.10);
    const fast_delta = t.model.meter_beam.ratio - beam_fast_start;
    try std.testing.expect(t.model.spinner.frame != frame_before);
    try std.testing.expect(fast_delta > 0.0);

    try t.sendKey(.{ .char = ' ' });
    try std.testing.expect(t.model.meters_paused);
    const beam_paused = t.model.meter_beam.ratio;
    try t.tick(0.12);
    try std.testing.expectApproxEqAbs(beam_paused, t.model.meter_beam.ratio, 0.0001);

    // Open Command Palette with Ctrl+P, fuzzy-search "next", execute "Next Theme"
    try t.sendKey(.ctrl_p);
    try std.testing.expect(t.model.palette.is_open);
    try std.testing.expect(t.containsText("Command Palette"));
    try t.sendText("next");
    try t.sendKey(.enter);
    try std.testing.expect(!t.model.palette.is_open);
    try std.testing.expectEqual(@as(usize, 2), t.model.list.selected);

    // Quit via 'q'
    try t.sendKey(.{ .char = 'q' });
    try std.testing.expect(t.hasQuit());
}

test "widgets_demo: Table, Reader (Paragraph+ScrollView), Finder (FuzzyList), Modal, Footer" {
    var t = try phosphor.TestApp(@This()).init(std.testing.allocator, .{
        .width = 96,
        .height = 28,
    });
    defer t.deinit();

    // 1. Inputs tab: Click "Paste Sample" button via HitMap -> pastes long text & focuses TextInput
    const paste_bounds = t.widgetBounds(&t.model.paste_btn).?;
    try t.sendMouse(.{ .x = paste_bounds.x + 2, .y = paste_bounds.y, .button = .left, .kind = .press });
    try std.testing.expect(t.model.input.focused);
    try std.testing.expect(t.model.input.text().len > 50);
    try t.sendKey(.enter);
    try std.testing.expect(t.containsText("Last submitted:"));

    // Click "Open Modal" button via HitMap -> opens centered Modal overlay
    const modal_btn_bounds = t.widgetBounds(&t.model.modal_btn).?;
    try t.sendMouse(.{ .x = modal_btn_bounds.x + 2, .y = modal_btn_bounds.y, .button = .left, .kind = .press });
    try std.testing.expect(t.model.modal_open);
    try std.testing.expect(t.containsText("Phosphor Modal Dialog"));

    // Click "+10% Charge" inside Modal (verifies Modal child HitMap bubbling!)
    const modal_boost_bounds = t.widgetBounds(&t.model.modal_boost_btn).?;
    const clicks_before = t.model.click_count;
    try t.sendMouse(.{ .x = modal_boost_bounds.x + 2, .y = modal_boost_bounds.y, .button = .left, .kind = .press });
    try std.testing.expectEqual(clicks_before + 1, t.model.click_count);

    // Click "Close" inside Modal via HitMap -> dismisses modal
    const modal_close_bounds = t.widgetBounds(&t.model.modal_close_btn).?;
    try t.sendMouse(.{ .x = modal_close_bounds.x + 1, .y = modal_close_bounds.y, .button = .left, .kind = .press });
    try std.testing.expect(!t.model.modal_open);

    // Reopen Modal via 'm' key and dismiss with Esc
    try t.sendKey(.{ .char = 'm' });
    try std.testing.expect(t.model.modal_open);
    try t.sendKey(.escape);
    try std.testing.expect(!t.model.modal_open);

    // 2. Table tab ('3'): wrapped cells, scrolling into view, bottom clamping, HitMap hover & click
    try t.sendKey(.{ .char = '3' });
    try std.testing.expectEqual(@as(usize, 2), t.model.tabs.active);
    try std.testing.expect(t.containsText("SplitPane"));
    try std.testing.expect(t.containsText("Capabilities"));

    // Navigate down twice and press Enter
    try t.sendKey(.down);
    try t.sendKey(.down);
    try std.testing.expectEqual(@as(usize, 2), t.model.table.selected);
    try t.sendKey(.enter);
    try std.testing.expectEqual(@as(?usize, 2), t.model.last_table_selected);

    // Resize to compact height (80x20) and jump to bottom -> wrapped rows MUST scroll & clamp at bottom!
    try t.sendResize(80, 20);
    try t.sendKey(.end);
    try std.testing.expectEqual(@as(usize, table_rows.len - 1), t.model.table.selected);
    try std.testing.expect(t.model.table.scroll_offset > 0);
    const bottom_offset = t.model.table.scroll_offset;
    try t.sendKey(.down);
    try t.sendKey(.down);
    try std.testing.expectEqual(@as(usize, table_rows.len - 1), t.model.table.selected);
    try std.testing.expectEqual(bottom_offset, t.model.table.scroll_offset);

    // Jump back to top and restore size for HitMap row click test
    try t.sendKey(.home);
    try t.sendResize(96, 28);

    // Hover and click row 0 via Table HitMap bounds (below 2-line header)
    const tbl_bounds = t.widgetBounds(&t.model.table).?;
    try t.sendMouse(.{ .x = tbl_bounds.x + 3, .y = tbl_bounds.y + 2, .button = .none, .kind = .move });
    try std.testing.expectEqual(@as(?usize, 0), t.model.table.hovered);
    try t.sendMouse(.{ .x = tbl_bounds.x + 3, .y = tbl_bounds.y + 2, .button = .left, .kind = .press });
    try std.testing.expectEqual(@as(usize, 0), t.model.table.selected);

    // Arrow key clears stale mouse hover
    try t.sendKey(.down);
    try std.testing.expectEqual(@as(?usize, null), t.model.table.hovered);
    try std.testing.expectEqual(@as(usize, 1), t.model.table.selected);

    // Mouse wheel scrolls table viewport smoothly (without jumping selection)
    try t.sendResize(80, 20);
    const tbl_b2 = t.widgetBounds(&t.model.table).?;
    const offset_before = t.model.table.scroll_offset;
    try t.sendMouse(.{ .x = tbl_b2.x + 3, .y = tbl_b2.y + 3, .button = .wheel_up, .kind = .scroll });
    try std.testing.expectEqual(offset_before + 1, t.model.table.scroll_offset);
    try std.testing.expectEqual(@as(usize, 1), t.model.table.selected);
    try t.sendResize(96, 28);

    // 3. Reader tab ('4'): styled Paragraph + ScrollView + Scrollbar + alignment toggle
    try t.sendKey(.{ .char = '4' });
    try std.testing.expectEqual(@as(usize, 3), t.model.tabs.active);
    try std.testing.expect(t.containsText("Phosphor Architecture"));

    // Resize slightly shorter to ensure ScrollView overflows and scrolls cleanly
    try t.sendResize(72, 20);
    try std.testing.expect(t.model.reader_scroll.maxOffset() > 0);
    try t.sendKey(.down);
    try t.sendKey(.down);
    try std.testing.expectEqual(@as(usize, 2), t.model.reader_scroll.offset_y);

    // Mouse wheel scrolls Reader down further (natural scroll: wheel_down moves content up / offset down)
    const sv_bounds = t.widgetBounds(&t.model.reader_scroll).?;
    try t.sendMouse(.{ .x = sv_bounds.x + 4, .y = sv_bounds.y + 2, .button = .wheel_down, .kind = .scroll });
    try std.testing.expect(t.model.reader_scroll.offset_y >= 3);

    // Home returns to top; 'a' cycles alignment left -> center -> right -> left
    try t.sendKey(.home);
    try std.testing.expectEqual(@as(usize, 0), t.model.reader_scroll.offset_y);
    try std.testing.expectEqual(ParagraphAlign.left, t.model.reader_align);
    try t.sendKey(.{ .char = 'a' });
    try std.testing.expectEqual(ParagraphAlign.center, t.model.reader_align);
    try t.sendKey(.{ .char = 'a' });
    try std.testing.expectEqual(ParagraphAlign.right, t.model.reader_align);
    try t.sendKey(.{ .char = 'a' });
    try std.testing.expectEqual(ParagraphAlign.left, t.model.reader_align);

    // 4. Finder tab ('5'): FuzzyList live subsequence filtering, Enter pick, HitMap click
    try t.sendResize(96, 28);
    try t.sendKey(.{ .char = '5' });
    try std.testing.expectEqual(@as(usize, 4), t.model.tabs.active);
    try std.testing.expect(t.model.finder.focused);
    try std.testing.expectEqual(finder_items.len, t.model.finder.filteredCount());

    // Type fuzzy query "scrv" -> matches ScrollView
    try t.sendText("scrv");
    try std.testing.expect(t.model.finder.filteredCount() >= 1);
    try std.testing.expect(t.model.finder.filteredCount() < finder_items.len);
    try t.sendKey(.enter);
    try std.testing.expect(t.model.last_finder_picked != null);
    try std.testing.expect(t.containsText("Picked:"));

    // Clear query via Ctrl+U and click second filtered row via HitMap
    try t.sendKey(.ctrl_u);
    try std.testing.expectEqual(finder_items.len, t.model.finder.filteredCount());
    const fl_bounds = t.widgetBounds(t.model.finder.listPtr()).?;
    try t.sendMouse(.{ .x = fl_bounds.x + 4, .y = fl_bounds.y + 1, .button = .left, .kind = .press });
    try std.testing.expectEqual(@as(?usize, 1), t.model.last_finder_picked);

    // Esc unfocuses Finder input so '?' toggles expanded Footer help;
    // when help is up, q / Esc / ? closes help BEFORE quitting the app.
    try t.sendKey(.escape);
    try std.testing.expect(!t.model.finder.focused);
    try std.testing.expect(!t.model.footer.expanded);
    try t.sendKey(.{ .char = '?' });
    try std.testing.expect(t.model.footer.expanded);
    try t.sendKey(.{ .char = 'q' });
    try std.testing.expect(!t.model.footer.expanded);
    try std.testing.expect(!t.hasQuit());
    try t.sendKey(.{ .char = '?' });
    try std.testing.expect(t.model.footer.expanded);
    try t.sendKey(.escape);
    try std.testing.expect(!t.model.footer.expanded);
    try std.testing.expect(!t.hasQuit());
}

test "widgets_demo: Graphics tab (Fractal Zoomer & 3D Multi-Renderer with swappable encoders)" {
    var t = try phosphor.TestApp(@This()).init(std.testing.allocator, .{
        .width = 96,
        .height = 28,
    });
    defer t.deinit();

    // Switch to Graphics tab ('7', index 6) -> Fractal Zoomer active by default
    try t.sendKey(.{ .char = '7' });
    try std.testing.expectEqual(@as(usize, 6), t.model.tabs.active);
    try std.testing.expect(t.containsText("Fractal Zoomer"));
    try std.testing.expect(t.containsText("3D Multi-Renderer"));
    try std.testing.expect(t.containsText("Half-Block"));

    // Animation & color cycling are off by default (header shows idle, subs.animation_frame == null); Space toggles auto-zoom on
    try std.testing.expect(!t.model.fractal.auto_zoom);
    try std.testing.expect(!t.model.fractal.color_cycle);
    try std.testing.expect(!t.model.isAnimating());
    try std.testing.expect(t.containsText("idle"));
    const zoom_before = t.model.fractal.zoom;
    try t.tick(0.25);
    try std.testing.expectEqual(zoom_before, t.model.fractal.zoom);
    try t.sendKey(.{ .char = ' ' });
    try std.testing.expect(t.model.fractal.auto_zoom);
    try std.testing.expect(t.model.isAnimating());
    try std.testing.expect(t.containsText("fps"));
    try t.tick(0.25);
    try std.testing.expect(t.model.fractal.zoom > zoom_before);

    try t.sendKey(.{ .char = 'e' });
    try std.testing.expectEqual(phosphor.Encoder.quadrant, t.model.fractal.encoder);
    try t.sendKey(.{ .char = 'c' });
    try std.testing.expectEqual(phosphor.Palette.plasma, t.model.fractal.palette);
    try t.sendKey(.{ .char = 'l' });
    try std.testing.expectEqual(phosphor.FractalLandmark.elephant_valley, t.model.fractal.landmark);
    try std.testing.expect(t.model.fractal.zoom > 10.0);

    // 'u'/'U' (±1), 'i'/'I' (±4), 'o'/'O' (±32) adjust max_iter; 'f' switches Mandelbrot <-> Julia; Space freezes Julia completely
    const iter_before = t.model.fractal.max_iter;
    try t.sendKey(.{ .char = 'u' });
    try std.testing.expectEqual(iter_before + 1, t.model.fractal.max_iter);
    try t.sendKey(.{ .char = 'U' });
    try std.testing.expectEqual(iter_before, t.model.fractal.max_iter);
    try t.sendKey(.{ .char = 'i' });
    try std.testing.expectEqual(iter_before + 4, t.model.fractal.max_iter);
    try t.sendKey(.{ .char = 'I' });
    try std.testing.expectEqual(iter_before, t.model.fractal.max_iter);
    try t.sendKey(.{ .char = 'o' });
    try std.testing.expectEqual(iter_before + 32, t.model.fractal.max_iter);
    try t.sendKey(.{ .char = 'O' });
    try std.testing.expectEqual(iter_before, t.model.fractal.max_iter);
    try t.sendKey(.{ .char = 'f' });
    try std.testing.expectEqual(phosphor.FractalKind.julia, t.model.fractal.kind);
    try t.sendKey(.{ .char = ' ' });
    try std.testing.expect(!t.model.fractal.auto_zoom);
    const j_re_frozen = t.model.fractal.julia_c_re;
    try t.tick(0.5);
    try std.testing.expectEqual(j_re_frozen, t.model.fractal.julia_c_re);
    // 'j' toggles Julia morphing WITHOUT zooming!
    const j_zoom_before = t.model.fractal.zoom;
    try t.sendKey(.{ .char = 'j' });
    try std.testing.expect(t.model.fractal.julia_morph);
    try std.testing.expect(!t.model.fractal.auto_zoom);
    try t.tick(0.5);
    try std.testing.expect(t.model.fractal.julia_c_re != j_re_frozen);
    try std.testing.expectEqual(j_zoom_before, t.model.fractal.zoom);
    try t.sendKey(.{ .char = 'j' });
    try std.testing.expect(!t.model.fractal.julia_morph);
    try t.sendKey(.{ .char = 'f' });
    try std.testing.expectEqual(phosphor.FractalKind.mandelbrot, t.model.fractal.kind);

    // Clean click inside Fractal viewport via HitMap -> zooms in; drag -> pans!
    const fb = t.widgetBounds(&t.model.fractal).?;
    const z_click_before = t.model.fractal.zoom;
    try t.sendMouse(.{ .x = fb.x + fb.w / 2, .y = fb.y + fb.h / 2, .button = .left, .kind = .press });
    try t.sendMouse(.{ .x = fb.x + fb.w / 2, .y = fb.y + fb.h / 2, .button = .left, .kind = .release });
    try std.testing.expect(t.model.fractal.zoom > z_click_before);

    // Natural scroll: flick down (wheel_up) = zoom in toward cursor; flick up (wheel_down) = zoom out
    const z_wheel_before = t.model.fractal.zoom;
    const cx_before = t.model.fractal.center_x;
    try t.sendMouse(.{ .x = fb.x + 2, .y = fb.y + 2, .button = .wheel_up, .kind = .scroll });
    try std.testing.expect(t.model.fractal.zoom > z_wheel_before);
    try std.testing.expect(t.model.fractal.center_x != cx_before);
    const z_after_in = t.model.fractal.zoom;
    try t.sendMouse(.{ .x = fb.x + 2, .y = fb.y + 2, .button = .wheel_down, .kind = .scroll });
    try std.testing.expect(t.model.fractal.zoom < z_after_in);

    // Drag inside Fractal viewport -> pans center and pauses auto_zoom
    const pan_cx_before = t.model.fractal.center_x;
    try t.sendMouse(.{ .x = fb.x + 10, .y = fb.y + 5, .button = .left, .kind = .press });
    try t.sendMouse(.{ .x = fb.x + 18, .y = fb.y + 8, .button = .left, .kind = .drag });
    try t.sendMouse(.{ .x = fb.x + 18, .y = fb.y + 8, .button = .left, .kind = .release });
    try std.testing.expect(t.model.fractal.center_x != pan_cx_before);
    try std.testing.expect(!t.model.fractal.auto_zoom);
    try std.testing.expect(t.containsText("idle"));

    // Click "3D Multi-Renderer" in sidebar via HitMap
    const glb = t.widgetBounds(&t.model.gfx_list).?;
    try t.sendMouse(.{ .x = glb.x + 2, .y = glb.y + 1, .button = .left, .kind = .press });
    try std.testing.expectEqual(@as(usize, 1), t.model.gfx_list.selected);
    try std.testing.expect(t.containsText("Torus"));

    // Auto-rotate is off by default; Space toggles it on, then tick rotates
    try std.testing.expect(!t.model.three_d.auto_rotate);
    const rot_before = t.model.three_d.rot_y;
    try t.tick(0.20);
    try std.testing.expectEqual(rot_before, t.model.three_d.rot_y);
    try t.sendKey(.{ .char = ' ' });
    try std.testing.expect(t.model.three_d.auto_rotate);
    try t.tick(0.20);
    try std.testing.expect(t.model.three_d.rot_y != rot_before);

    // Defaults: Quadrant / Torus / Solid / Plasma
    try std.testing.expectEqual(phosphor.Encoder.quadrant, t.model.three_d.encoder);
    try std.testing.expectEqual(phosphor.ShadingMode.solid, t.model.three_d.shading);
    try std.testing.expectEqual(phosphor.Palette.plasma, t.model.three_d.palette);

    try t.sendKey(.{ .char = 'm' });
    try std.testing.expectEqual(@as(u8, 2), t.model.three_d.torus_detail);
    try std.testing.expect(!t.model.modal_open);
    try t.sendKey(.{ .char = 'M' });
    try std.testing.expectEqual(@as(u8, 1), t.model.three_d.torus_detail);

    // Cycle dither modes ('t'/'T': Color -> Grayscale -> Bayer -> Fractal 1-Bit -> Fractal Color -> Fractal Wash -> Fractal Ink)
    try std.testing.expectEqual(phosphor.DitherMode.none, t.model.three_d.dither_mode);
    try t.sendKey(.{ .char = 't' });
    try std.testing.expectEqual(phosphor.DitherMode.grayscale, t.model.three_d.dither_mode);
    try t.sendKey(.{ .char = 't' });
    try std.testing.expectEqual(phosphor.DitherMode.bayer, t.model.three_d.dither_mode);
    try t.sendKey(.{ .char = 't' });
    try std.testing.expectEqual(phosphor.DitherMode.fractal_mono, t.model.three_d.dither_mode);
    try t.sendKey(.{ .char = 't' });
    try std.testing.expectEqual(phosphor.DitherMode.fractal_color, t.model.three_d.dither_mode);
    try t.sendKey(.{ .char = 't' });
    try std.testing.expectEqual(phosphor.DitherMode.fractal_wash, t.model.three_d.dither_mode);
    try t.sendKey(.{ .char = 't' });
    try std.testing.expectEqual(phosphor.DitherMode.fractal_ink, t.model.three_d.dither_mode);
    try t.sendKey(.{ .char = 'k' });
    try std.testing.expect(t.model.three_d.dot_scale > 4.0);
    try t.sendKey(.{ .char = 't' });
    try std.testing.expectEqual(phosphor.DitherMode.none, t.model.three_d.dither_mode);

    try t.sendKey(.{ .char = 's' });
    try std.testing.expectEqual(phosphor.MeshKind.starfighter, t.model.three_d.mesh);
    try t.sendKey(.{ .char = 'd' });
    try std.testing.expectEqual(phosphor.ShadingMode.wireframe, t.model.three_d.shading);
    try t.sendKey(.{ .char = 'e' });
    try std.testing.expectEqual(phosphor.Encoder.sextant, t.model.three_d.encoder);
    try t.sendKey(.{ .char = 'b' });
    try std.testing.expect(t.model.three_d.brightness > 0.0);
    try t.sendKey(.{ .char = 'v' });
    try std.testing.expect(t.model.three_d.contrast > 1.0);

    // Natural scroll: flick down (wheel_up) zooms 3D in; flick up (wheel_down) zooms 3D out
    const tb3 = t.widgetBounds(&t.model.three_d).?;
    const z3_before = t.model.three_d.zoom;
    try t.sendMouse(.{ .x = tb3.x + 5, .y = tb3.y + 5, .button = .wheel_up, .kind = .scroll });
    try std.testing.expect(t.model.three_d.zoom > z3_before);

    // Drag inside 3D viewport via HitMap -> orbits cleanly
    const orbit_before = t.model.three_d.rot_y;
    try t.sendMouse(.{ .x = tb3.x + 5, .y = tb3.y + 5, .button = .left, .kind = .press });
    try t.sendMouse(.{ .x = tb3.x + 12, .y = tb3.y + 7, .button = .left, .kind = .drag });
    try t.sendMouse(.{ .x = tb3.x + 12, .y = tb3.y + 7, .button = .left, .kind = .release });
    try std.testing.expect(t.model.three_d.rot_y != orbit_before);
}

test "widgets_demo: Charts tab (Live Telemetry Plot, Sparklines & Bars, Heatmap & Candles)" {
    var t = try phosphor.TestApp(@This()).init(std.testing.allocator, .{
        .width = 104,
        .height = 30,
    });
    defer t.deinit();

    // Switch to Charts tab ('8', index 7) -> Live Telemetry Plot active, paused by default
    try t.sendKey(.{ .char = '8' });
    try std.testing.expectEqual(@as(usize, 7), t.model.tabs.active);
    try std.testing.expect(!t.model.chart_live);
    try std.testing.expect(t.containsText("Live Telemetry Plot"));
    try std.testing.expect(t.containsText("Sparklines & Bars"));
    try std.testing.expect(t.containsText("Heatmap & Candles"));

    // Cycle Plot encoders, toggle grid, hover crosshair, and wheel zoom X via HitMap
    try std.testing.expectEqual(phosphor.Encoder.braille, t.model.telemetry_plot.encoder);
    try t.sendKey(.{ .char = 'e' });
    try std.testing.expectEqual(phosphor.Encoder.shade, t.model.telemetry_plot.encoder);
    try t.sendKey(.{ .char = 'E' });
    try std.testing.expectEqual(phosphor.Encoder.braille, t.model.telemetry_plot.encoder);
    try t.sendKey(.{ .char = 'g' });
    try std.testing.expect(!t.model.telemetry_plot.show_grid);
    try t.sendKey(.{ .char = 'g' });

    const pb = t.widgetBounds(&t.model.telemetry_plot).?;
    try t.sendMouse(.{ .x = pb.x + pb.w / 2, .y = pb.y + pb.h / 2, .button = .none, .kind = .move });
    try std.testing.expect(t.model.telemetry_plot.hover != null);

    try t.sendMouse(.{ .x = pb.x + pb.w / 2, .y = pb.y + pb.h / 2, .button = .wheel_up, .kind = .scroll });
    try std.testing.expect(t.model.telemetry_plot.x_domain != null);
    try t.sendKey(.{ .char = 'r' });
    try std.testing.expectEqual(@as(?[2]f64, null), t.model.telemetry_plot.x_domain);

    // Space toggles live streaming telemetry
    const cpu_before = t.model.chart_cpu[t.model.chart_cpu.len - 1];
    try t.sendKey(.{ .char = ' ' });
    try std.testing.expect(t.model.chart_live);
    try t.tick(0.20);
    try std.testing.expect(t.model.chart_cpu[t.model.chart_cpu.len - 1] != cpu_before);
    try t.sendKey(.{ .char = ' ' });
    try std.testing.expect(!t.model.chart_live);

    // Click "Sparklines & Bars" in sidebar via HitMap -> toggle bar orientation & cumulative histogram
    const clb = t.widgetBounds(&t.model.chart_list).?;
    try t.sendMouse(.{ .x = clb.x + 2, .y = clb.y + 1, .button = .left, .kind = .press });
    try std.testing.expectEqual(@as(usize, 1), t.model.chart_list.selected);
    try std.testing.expect(t.containsText("BarChart"));
    try std.testing.expect(t.containsText("Latency Histogram"));
    try t.sendKey(.{ .char = 'o' });
    try std.testing.expectEqual(chart.BarOrientation.vertical, t.model.chart_bar_orient);
    try t.sendKey(.{ .char = 'u' });
    try std.testing.expect(t.model.chart_hist_cum);

    // Click "Heatmap & Candles" in sidebar via HitMap -> cycle cell mode, palette, candle style
    try t.sendMouse(.{ .x = clb.x + 2, .y = clb.y + 2, .button = .left, .kind = .press });
    try std.testing.expectEqual(@as(usize, 2), t.model.chart_list.selected);
    try std.testing.expect(t.containsText("Core Load Heatmap"));
    try std.testing.expect(t.containsText("OHLC Candlesticks"));
    try t.sendKey(.{ .char = 'e' });
    try std.testing.expectEqual(chart.HeatmapCellMode.full, t.model.chart_hm_mode);
    try t.sendKey(.{ .char = 'b' });
    try std.testing.expect(t.model.chart_candle_block);
}

test "widgets_demo: Tab 9 dedicated multi-line TextArea editor with Vi mode & mouse click" {
    var t = try phosphor.TestApp(@This()).init(std.testing.allocator, .{
        .width = 96,
        .height = 28,
    });
    defer t.deinit();

    // Switch to dedicated Editor tab (9)
    try t.sendKey(.{ .char = '9' });
    try std.testing.expectEqual(@as(usize, 8), t.model.tabs.active);
    try std.testing.expect(t.containsText("Vi Mode: ON"));
    try std.testing.expect(t.containsText("Editor [NORMAL]"));

    // Click inside Editor via HitMap -> focuses editor in Vi Normal mode
    const eb = t.widgetBounds(&t.model.editor).?;
    try t.sendMouse(.{ .x = eb.x + 8, .y = eb.y + 1, .button = .left, .kind = .press });
    try std.testing.expect(t.model.editor.focused);
    try std.testing.expectEqual(@as(usize, 1), t.model.editor.cursor_row);

    // Vi Normal: j moves down, dd deletes line, u restores it
    const lines_before = t.model.editor.lineCount();
    try t.sendKey(.{ .char = 'j' });
    try std.testing.expectEqual(@as(usize, 2), t.model.editor.cursor_row);
    try t.sendKey(.{ .char = 'd' });
    try t.sendKey(.{ .char = 'd' });
    try std.testing.expectEqual(lines_before - 1, t.model.editor.lineCount());
    try t.sendKey(.{ .char = 'u' });
    try std.testing.expectEqual(lines_before, t.model.editor.lineCount());

    // Enter Insert mode with 'o', type text, Esc -> Normal, Esc -> blur focus
    try t.sendKey(.{ .char = 'o' });
    try std.testing.expectEqual(phosphor.ViMode.insert, t.model.editor.vi_mode);
    try t.sendText("const ok = true;");
    try t.sendKey(.escape);
    try std.testing.expectEqual(phosphor.ViMode.normal, t.model.editor.vi_mode);
    try std.testing.expect(t.model.editor.focused);
    try t.sendKey(.escape);
    try std.testing.expect(!t.model.editor.focused);

    // Click "Vi Mode: ON" button via HitMap -> toggles to Standard mode
    const vb = t.widgetBounds(&t.model.vi_btn).?;
    try t.sendMouse(.{ .x = vb.x + 2, .y = vb.y, .button = .left, .kind = .press });
    try std.testing.expect(!t.model.editor.vi_enabled);
    try std.testing.expect(t.containsText("Vi Mode: OFF"));

    // Drag horizontal editor sizer down by 4 rows -> shrinks editor cleanly!
    const esb = t.widgetBounds(&t.model.editor_sizer_hit).?;
    const eb_before = t.widgetBounds(&t.model.editor).?;
    try t.sendMouse(.{ .x = esb.x + 5, .y = esb.y, .button = .left, .kind = .press });
    try std.testing.expect(t.model.dragging_editor_sizer);
    try t.sendMouse(.{ .x = esb.x + 5, .y = esb.y + 4, .button = .left, .kind = .drag });
    try t.sendMouse(.{ .x = esb.x + 5, .y = esb.y + 4, .button = .left, .kind = .release });
    try std.testing.expect(!t.model.dragging_editor_sizer);
    try std.testing.expectEqual(@as(u16, 4), t.model.editor_top_pad);
    const eb_after = t.widgetBounds(&t.model.editor).?;
    try std.testing.expect(eb_after.h < eb_before.h);

    // Snapshot round-trip preserves editor text, cursor, and Vi mode across hot-reload!
    const snap = saveSnapshot(t.model);
    var m2 = init(std.testing.allocator);
    defer m2.deinit();
    loadSnapshot(&m2, snap);
    try std.testing.expect(!m2.editor.vi_enabled);
    const restored = try m2.editor.getTextAlloc(std.testing.allocator);
    defer std.testing.allocator.free(restored);
    try std.testing.expect(std.mem.indexOf(u8, restored, "const ok = true;") != null);
}

test "widgets_demo: PN Diode Lab (DiodeSim + Voltage Slider + live Shockley I-V Plot)" {
    var t = try phosphor.TestApp(@This()).init(std.testing.allocator, .{
        .width = 104,
        .height = 32,
    });
    defer t.deinit();

    // Switch to Graphics tab ('7') and click "PN Diode Lab" in sidebar via HitMap
    try t.sendKey(.{ .char = '7' });
    const glb = t.widgetBounds(&t.model.gfx_list).?;
    try t.sendMouse(.{ .x = glb.x + 2, .y = glb.y + 2, .button = .left, .kind = .press });
    try std.testing.expectEqual(@as(usize, 2), t.model.gfx_list.selected);
    try std.testing.expect(t.containsText("PN Diode Lab"));
    try std.testing.expect(t.containsText("Shockley I-V Curve"));

    // Click inside DiodeSim via HitMap to inject charge on P-side and N-side (auto-starts sim!)
    try std.testing.expect(!t.model.diode.running);
    const db = t.widgetBounds(&t.model.diode).?;
    try t.sendMouse(.{ .x = db.x + 3, .y = db.y + db.h / 2, .button = .left, .kind = .press });
    try std.testing.expect(t.model.diode.running);
    try t.sendMouse(.{ .x = db.x + db.w - 3, .y = db.y + db.h / 2, .button = .left, .kind = .press });

    // Forward bias preset ('f') -> positive voltage, narrow depletion, high current
    try t.sendKey(.{ .char = 'f' });
    try std.testing.expect(t.model.diode.bias_v > 0.7);
    try std.testing.expect(DiodeSim.currentMa(t.model.diode.bias_v) > 5.0);

    // Reverse bias preset ('b') -> negative voltage, wider depletion
    const dep_fwd = DiodeSim.depletionFraction(t.model.diode.bias_v);
    try t.sendKey(.{ .char = 'b' });
    try std.testing.expect(t.model.diode.bias_v < -1.0);
    try std.testing.expect(DiodeSim.depletionFraction(t.model.diode.bias_v) > dep_fwd);

    // Click/drag Voltage Slider via HitMap -> updates diode bias_v
    const sb = t.widgetBounds(&t.model.diode_slider).?;
    try t.sendMouse(.{ .x = sb.x + sb.w - 8, .y = sb.y, .button = .left, .kind = .press });
    try t.sendMouse(.{ .x = sb.x + sb.w - 8, .y = sb.y, .button = .left, .kind = .release });
    try std.testing.expect(t.model.diode.bias_v > 0.0);

    // Space toggles simulation pause/resume; tick advances sim_time; 'e' cycles encoder
    try t.sendKey(.{ .char = ' ' });
    try std.testing.expect(!t.model.diode.running);
    try t.sendKey(.{ .char = ' ' });
    try std.testing.expect(t.model.diode.running);
    try t.tick(0.15);
    try std.testing.expect(t.model.diode.sim_time > 0.0);
    try t.sendKey(.{ .char = 'e' });
    try std.testing.expectEqual(phosphor.Encoder.quadrant, t.model.diode.encoder);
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

test "widgets_demo: crazy fast resize + mouse/key fuzzing across all 6 tabs and overlays (zero panics/leaks)" {
    var t = try phosphor.TestApp(@This()).init(std.testing.allocator, .{
        .width = 80,
        .height = 24,
    });
    defer t.deinit();

    // 1. Exhaustive edge-case sizes across all 6 tabs
    const edge_sizes = [_][2]u16{
        .{ 1, 1 },   .{ 2, 2 },   .{ 3, 3 },   .{ 5, 4 },   .{ 8, 5 },
        .{ 10, 6 },  .{ 15, 8 },  .{ 20, 10 }, .{ 29, 12 }, .{ 30, 12 },
        .{ 31, 15 }, .{ 35, 18 }, .{ 37, 20 }, .{ 38, 20 }, .{ 40, 12 },
        .{ 80, 24 }, .{ 160, 60 }, .{ 200, 10 }, .{ 12, 80 }, .{ 90, 30 },
    };

    for (0..tab_labels.len) |tab_idx| {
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

    // 1b. Exhaustive tiny/edge sizes with Modal and CommandPalette overlays open
    t.model.modal_open = true;
    for (edge_sizes[0..10]) |sz| {
        try t.sendResize(sz[0], sz[1]);
    }
    t.model.modal_open = false;

    t.model.palette.open();
    for (edge_sizes[0..10]) |sz| {
        try t.sendResize(sz[0], sz[1]);
    }
    t.model.palette.close();

    // 2. Deterministic rapid random resize + tab switching + mouse + key fuzzing (150 steps)
    var prng = std.Random.DefaultPrng.init(0x50484F53);
    const rng = prng.random();
    t.model.tabs.active = 1;
    t.model.syncFocus();

    for (0..150) |step| {
        if (step % 25 == 0) {
            t.model.tabs.active = (step / 25) % tab_labels.len;
            t.model.syncFocus();
        }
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
    t.model.modal_open = false;
    t.model.palette.close();
    t.model.tabs.active = 0;
    t.model.syncFocus();
    try t.sendResize(90, 30);
    try std.testing.expect(t.containsText("Phosphor Widgets Showcase"));
}

test "widgets_demo: Async TaskRunner spawns, updates while UI stays responsive, and cancels cleanly" {
    var t = try phosphor.TestApp(@This()).init(std.testing.allocator, .{ .width = 110, .height = 34 });
    defer t.deinit();

    // Switch to Progress tab (6)
    try t.sendKey(.{ .char = '6' });
    try std.testing.expectEqual(@as(usize, 5), t.model.tabs.active);
    try std.testing.expect(t.containsText("Async TaskRunner"));

    // Spawn two fast background jobs via keyboard ('b' and 'd')
    try t.sendKey(.{ .char = 'b' });
    try t.sendKey(.{ .char = 'd' });
    try std.testing.expect(t.model.task_slots[0].used);
    try std.testing.expect(t.model.task_slots[1].used);
    try std.testing.expect(t.model.isAnimating());

    // Verify UI stays 100% responsive while tasks run: switch tabs and back
    try t.sendKey(.{ .char = '1' });
    try std.testing.expectEqual(@as(usize, 0), t.model.tabs.active);
    try t.sendKey(.{ .char = '6' });
    try std.testing.expectEqual(@as(usize, 5), t.model.tabs.active);

    // Cancel all active tasks and verify clean cancellation + zero leaks on deinit
    try t.sendKey(.{ .char = 'x' });
    var i: usize = 0;
    while (i < 40 and t.model.task_runner.activeCount() > 0) : (i += 1) {
        demo_task_io.io().sleep(.fromMilliseconds(5), .awake) catch {};
        try t.tick(0.016);
    }
    try std.testing.expectEqual(@as(usize, 0), t.model.task_runner.activeCount());
}

test "widgets_demo: Charts tab BoxPlot & Timeline renders and toggles orientation" {
    var t = try phosphor.TestApp(@This()).init(std.testing.allocator, .{ .width = 120, .height = 36 });
    defer t.deinit();

    // Switch to Charts tab (8) and select 4th item ("BoxPlot & Timeline")
    try t.sendKey(.{ .char = '8' });
    try std.testing.expectEqual(@as(usize, 7), t.model.tabs.active);
    t.model.chart_list.selected = 3;
    try t.render();

    try std.testing.expect(t.containsText("BoxPlot"));
    try std.testing.expect(t.containsText("Timeline"));
    try std.testing.expectEqual(chart.BoxOrientation.horizontal, t.model.chart_box_orient);

    // Toggle orientation with 'o'
    try t.sendKey(.{ .char = 'o' });
    try std.testing.expectEqual(chart.BoxOrientation.vertical, t.model.chart_box_orient);
    try std.testing.expect(t.containsText("vertical"));
}

test "widgets_demo: FX Playground runs shaders, bubbles HitMap clicks, and Modal uses ui.fx" {
    var t = try phosphor.TestApp(@This()).init(std.testing.allocator, .{ .width = 120, .height = 36 });
    defer t.deinit();

    // Switch to Graphics tab (7) and select 4th item ("FX Playground")
    try t.sendKey(.{ .char = '7' });
    t.model.gfx_list.selected = 3;
    try t.render();
    try std.testing.expect(t.containsText("FX Playground"));

    // Trigger replay & advance mid-effect, then click Ping button INSIDE ui.fx() wrapper!
    try t.sendKey(.{ .char = ' ' });
    try std.testing.expect(t.model.fx_playing);
    try std.testing.expect(t.model.isAnimating());
    try t.tick(0.45);
    const ping_bounds = phosphor.hitMap().boundsOf(&t.model.fx_ping_btn);
    try std.testing.expect(ping_bounds != null);
    if (ping_bounds) |b| {
        try t.sendMouse(.{ .x = b.x + 1, .y = b.y, .button = .left, .kind = .press });
    }
    try std.testing.expectEqual(@as(u32, 1), t.model.fx_ping_count);

    // Cycle shader with 'n'
    const prev_kind = t.model.fx_kind;
    try t.sendKey(.{ .char = 'n' });
    try std.testing.expect(t.model.fx_kind != prev_kind);

    // Open Modal and verify FX transition starts active and auto-stops after 0.28s
    try t.sendKey(.{ .char = 'm' });
    try std.testing.expect(t.model.modal_open);
    try std.testing.expect(t.model.modal_fx_elapsed < 0.20);
    try t.tick(0.10);
    try std.testing.expect(t.model.isAnimating());
    try t.tick(0.30);
    try std.testing.expect(t.model.modal_fx_elapsed >= 0.28);
}

test "widgets_demo: CRT/Bloom Post-FX toggles cleanly on 3D Multi-Renderer and PN Diode Lab" {
    var t = try phosphor.TestApp(@This()).init(std.testing.allocator, .{ .width = 110, .height = 34 });
    defer t.deinit();

    try t.sendKey(.{ .char = '7' });
    // 3D Multi-Renderer
    t.model.gfx_list.selected = 1;
    try t.render();
    try std.testing.expectEqual(phosphor.PostPreset.none, t.model.three_d.post_preset);
    try t.sendKey(.{ .char = 'p' });
    try std.testing.expectEqual(phosphor.PostPreset.phosphor_crt, t.model.three_d.post_preset);
    try std.testing.expect(t.containsText("Phosphor CRT"));

    // PN Diode Lab
    t.model.gfx_list.selected = 2;
    try t.render();
    try std.testing.expectEqual(phosphor.PostPreset.none, t.model.diode.post_preset);
    try t.sendKey(.{ .char = 'p' });
    try std.testing.expectEqual(phosphor.PostPreset.phosphor_crt, t.model.diode.post_preset);
    try std.testing.expect(t.containsText("Phosphor CRT"));
}

test "widgets_demo: Tab 1 Button Styles Gallery (Textual, Rounded, Pill, Ghost) & Sextant/Octant encoders" {
    var t = try phosphor.TestApp(@This()).init(std.testing.allocator, .{ .width = 112, .height = 34 });
    defer t.deinit();

    try std.testing.expect(t.containsText("Button Styles Gallery"));
    try std.testing.expect(t.containsText("Textual Beveled"));
    try std.testing.expect(t.containsText("Minimalist Rounded"));

    // Hover & click a Textual primary button via HitMap -> sets pressed on press, clears on release
    const pb = t.widgetBounds(&t.model.tx_primary_btn).?;
    try std.testing.expectEqual(@as(u16, 3), pb.h);
    try t.sendMouse(.{ .x = pb.x + 2, .y = pb.y + 1, .button = .none, .kind = .move });
    try std.testing.expect(t.model.tx_primary_btn.hovered);
    try t.sendMouse(.{ .x = pb.x + 2, .y = pb.y + 1, .button = .left, .kind = .press });
    try std.testing.expect(t.model.tx_primary_btn.pressed);
    try std.testing.expectEqualStrings("Primary", t.model.last_button_clicked);
    try t.sendMouse(.{ .x = pb.x + 2, .y = pb.y + 1, .button = .left, .kind = .release });
    try std.testing.expect(!t.model.tx_primary_btn.pressed);

    // Click a Minimalist Rounded button via HitMap
    const rb = t.widgetBounds(&t.model.rd_success_btn).?;
    try std.testing.expectEqual(@as(u16, 3), rb.h);
    try t.sendMouse(.{ .x = rb.x + 2, .y = rb.y + 1, .button = .left, .kind = .press });
    try std.testing.expectEqualStrings("Success", t.model.last_button_clicked);

    // Disabled Textual button ignores clicks
    const db = t.widgetBounds(&t.model.tx_disabled_btn).?;
    try t.sendMouse(.{ .x = db.x + 2, .y = db.y + 1, .button = .left, .kind = .press });
    try std.testing.expectEqualStrings("Success", t.model.last_button_clicked);

    // Verify Sextant and Octant encoders render cleanly on 3D Multi-Renderer
    try t.sendKey(.{ .char = '7' });
    t.model.gfx_list.selected = 1;
    t.model.three_d.encoder = .sextant;
    try t.render();
    try std.testing.expect(t.containsText("Sextant"));
    t.model.three_d.encoder = .octant;
    try t.render();
    try std.testing.expect(t.containsText("Octant"));
}

test "widgets_demo: Tab 7 2D Sprite Sandbox & Tab 10 Explore (TreeView, FilePicker, Card, Accordion)" {
    var t = try phosphor.TestApp(@This()).init(std.testing.allocator, .{ .width = 112, .height = 34 });
    defer t.deinit();

    // Tab 9 Editor has Zig syntax highlighting enabled
    try std.testing.expectEqual(phosphor.SyntaxLanguage.zig, t.model.editor.syntax_lang);

    // Tab 7 -> 2D Sprite Sandbox (item 4): click triggers particle burst + camera shake
    try t.sendKey(.{ .char = '7' });
    t.model.gfx_list.selected = 4;
    try t.render();
    try std.testing.expect(t.containsText("2D Sprite Sandbox"));
    const sb = t.widgetBounds(&t.model.sandbox).?;
    try t.sendMouse(.{ .x = sb.x + sb.w / 2, .y = sb.y + sb.h / 2, .button = .left, .kind = .press });
    try std.testing.expectEqual(@as(u32, 1), t.model.sandbox.burst_count);
    try std.testing.expect(t.model.sandbox.emitter.activeCount() > 0);
    try std.testing.expect(t.model.isAnimating());
    try t.tick(0.05);

    // Tab 10 -> Explore (key '0'): TreeView, Card HitMap bubbling, Accordion toggle, FilePicker toggle
    try t.sendKey(.{ .char = '0' });
    try std.testing.expectEqual(@as(usize, 9), t.model.tabs.active);
    try std.testing.expect(t.containsText("TreeView"));
    try std.testing.expect(t.containsText("Surface Card"));
    try std.testing.expect(t.containsText("Accordion"));

    // Click button INSIDE Card -> proves child HitMap bubbling
    const cb = t.widgetBounds(&t.model.explore_card_btn).?;
    try t.sendMouse(.{ .x = cb.x + 2, .y = cb.y + 1, .button = .left, .kind = .press });
    try std.testing.expectEqual(@as(u32, 1), t.model.explore_card_clicks);

    // Toggle to live FilePicker via 't'
    try t.sendKey(.{ .char = 't' });
    try std.testing.expect(t.model.explore_show_picker);
    try std.testing.expect(t.containsText("FilePicker"));
}

test "widgets_demo: 500-step full-app DST pathological tape torture (all 10 tabs, rapid resizes, mouse/key/task storms)" {
    const seed: u64 = 0xDEADBEEF_CAFEBABE;
    var prng = std.Random.DefaultPrng.init(seed);
    const rng = prng.random();

    var t = try phosphor.TestApp(@This()).init(std.testing.allocator, .{ .width = 100, .height = 32 });
    defer t.deinit();

    const tab_keys = [_]u21{ '1', '2', '3', '4', '5', '6', '7', '8', '9', '0' };
    const action_keys = [_]Key{
        .up,
        .down,
        .left,
        .right,
        .tab,
        .enter,
        .escape,
        .backspace,
        .{ .char = ' ' },
        .{ .char = 'e' },
        .{ .char = 's' },
        .{ .char = 'f' },
        .{ .char = 'p' },
        .{ .char = 't' },
        .{ .char = 'o' },
        .{ .char = 'n' },
        .{ .char = 'r' },
        .{ .char = 'm' },
        .ctrl_p,
        .{ .char = 'b' },
        .{ .char = 'x' },
    };

    var cur_w: u16 = 100;
    var cur_h: u16 = 32;
    for (0..500) |step| {
        const op = rng.intRangeLessThan(u8, 0, 10);
        if (op == 0) {
            // Rapid resize storm including degenerate 0x0..3x3 and extreme aspect ratios
            cur_w = switch (rng.intRangeLessThan(u8, 0, 8)) {
                0 => 0,
                1 => 1,
                2 => 2,
                3 => 3,
                4 => 12,
                5 => 180,
                else => rng.intRangeAtMost(u16, 4, 140),
            };
            cur_h = switch (rng.intRangeLessThan(u8, 0, 8)) {
                0 => 0,
                1 => 1,
                2 => 2,
                3 => 3,
                4 => 5,
                5 => 55,
                else => rng.intRangeAtMost(u16, 4, 48),
            };
            try t.sendResize(cur_w, cur_h);
        } else if (op == 1) {
            // Jump across all 10 tabs (and close overlays occasionally)
            t.model.modal_open = false;
            t.model.palette.close();
            try t.sendKey(.{ .char = tab_keys[rng.intRangeLessThan(usize, 0, tab_keys.len)] });
        } else if (op <= 4) {
            // Mouse storm including out-of-bounds u16 coordinates
            const oob = rng.intRangeLessThan(u8, 0, 6) == 0;
            const mx: u16 = if (oob) 65535 else if (cur_w > 0) rng.intRangeLessThan(u16, 0, cur_w) else 0;
            const my: u16 = if (oob) 65535 else if (cur_h > 0) rng.intRangeLessThan(u16, 0, cur_h) else 0;
            const kind: phosphor.MouseKind = switch (step % 5) {
                0 => .move,
                1 => .press,
                2 => .drag,
                3 => .release,
                else => .scroll,
            };
            const btn: phosphor.MouseButton = switch (kind) {
                .move => .none,
                .scroll => if (step % 2 == 0) .wheel_up else .wheel_down,
                else => .left,
            };
            try t.sendMouse(.{ .x = mx, .y = my, .button = btn, .kind = kind });
        } else if (op <= 7) {
            // Randomized key input (including modal, palette, editor, tasks, FX)
            try t.sendKey(action_keys[rng.intRangeLessThan(usize, 0, action_keys.len)]);
        } else {
            // Tick storm (normal + large dt spikes)
            const dt: f32 = if (step % 11 == 0) 0.5 else 0.033;
            try t.tick(dt);
        }
    }

    // Cancel any background tasks spawned during the storm & verify clean return to normal render
    t.model.task_runner.cancelAll();
    t.model.modal_open = false;
    t.model.palette.close();
    try t.sendResize(112, 34);
    try t.sendKey(.{ .char = '1' });
    try std.testing.expect(t.containsText("Phosphor Widgets Showcase"));
}

test "widgets_demo: Phase 2 Form Controls, ToastStack, ConfirmDialog, Markdown & Grid" {
    var t = try phosphor.TestApp(@This()).init(std.testing.allocator, .{ .width = 112, .height = 34 });
    defer t.deinit();

    // 1. Tab 1: Form controls rendered & clickable via HitMap
    try std.testing.expect(t.containsText("Form Controls"));
    const cb_before = t.model.form_checkbox.checked;
    const cb_b = t.widgetBounds(&t.model.form_checkbox).?;
    try t.sendMouse(.{ .x = cb_b.x + 1, .y = cb_b.y, .button = .left, .kind = .press });
    try std.testing.expect(t.model.form_checkbox.checked != cb_before);

    const sw_before = t.model.form_switch.checked;
    const sw_b = t.widgetBounds(&t.model.form_switch).?;
    try t.sendMouse(.{ .x = sw_b.x + 1, .y = sw_b.y, .button = .left, .kind = .press });
    try std.testing.expect(t.model.form_switch.checked != sw_before);

    // 2. Click Toast! button -> ToastStack animates and then auto-dismisses to 0% idle CPU
    const tb_b = t.widgetBounds(&t.model.toast_btn).?;
    try t.sendMouse(.{ .x = tb_b.x + 1, .y = tb_b.y, .button = .left, .kind = .press });
    try std.testing.expect(t.model.toasts.hasActive());
    try std.testing.expect(t.model.isAnimating());
    try t.tick(0.30);
    try std.testing.expect(t.containsText("Phosphor TEA"));
    // Advance past toast TTL so it cleanly dismisses
    for (0..30) |_| try t.tick(0.15);
    try std.testing.expect(!t.model.toasts.hasActive());

    // 3. Click Confirm? button -> ConfirmDialog opens, Enter confirms & pushes success toast
    const cf_b = t.widgetBounds(&t.model.confirm_btn).?;
    try t.sendMouse(.{ .x = cf_b.x + 1, .y = cf_b.y, .button = .left, .kind = .press });
    try std.testing.expect(t.model.confirm_open);
    try std.testing.expect(t.containsText("Reset Showcase State?"));
    try t.sendKey(.enter);
    try std.testing.expect(!t.model.confirm_open);
    try std.testing.expect(t.model.toasts.hasActive());

    // 4. Tab 4 (Reader): toggle Markdown mode with 'd'
    try t.sendKey(.{ .char = '4' });
    try std.testing.expect(!t.model.reader_markdown);
    try t.sendKey(.{ .char = 'd' });
    try std.testing.expect(t.model.reader_markdown);
    try std.testing.expect(t.containsText("Markdown Viewer"));
    try std.testing.expect(t.containsText("Phosphor Markdown Viewer"));

    // 5. Tab 10 (Explore): let toast finish, then verify Responsive Grid of Cards + HitMap bubbling
    for (0..25) |_| try t.tick(0.15);
    try std.testing.expect(!t.model.toasts.hasActive());
    try t.sendKey(.{ .char = '0' });
    try std.testing.expect(t.containsText("Grid Layout"));
    try std.testing.expect(t.containsText("Surface Card"));
    const ec_b = t.widgetBounds(&t.model.explore_card_btn).?;
    try t.sendMouse(.{ .x = ec_b.x + 1, .y = ec_b.y, .button = .left, .kind = .press });
    try std.testing.expectEqual(@as(u32, 1), t.model.explore_card_clicks);
}

test "widgets_demo: Phase 3 Workspace Tab (ChatView, StepList, AnsiLogView, PromptInput, PopupMenu, StatusBar)" {
    var t = try phosphor.TestApp(@This()).init(std.testing.allocator, .{ .width = 112, .height = 34 });
    defer t.deinit();

    // Jump to Tab 11 (Workspace) via 'h'
    try t.sendKey(.{ .char = 'h' });
    try std.testing.expectEqual(@as(usize, 10), t.model.tabs.active);
    try std.testing.expect(t.containsText("Planning layout"));
    try std.testing.expect(t.containsText("Consolidate Theme.apply"));
    try std.testing.expect(t.containsText("phosphor"));
    try std.testing.expect(t.containsText("455/455"));

    // Type "/" into PromptInput -> PopupMenu opens; Down/Up navigate, Enter selects, Esc closes popup
    try t.sendKey(.{ .char = '/' });
    try std.testing.expect(t.model.harness_prompt.activeTrigger() != null);
    try std.testing.expect(t.containsText("Slash Commands"));
    try std.testing.expectEqual(@as(usize, 0), t.model.harness_popup.selected);
    try t.sendKey(.down);
    try std.testing.expectEqual(@as(usize, 1), t.model.harness_popup.selected);
    try t.sendKey(.up);
    try std.testing.expectEqual(@as(usize, 0), t.model.harness_popup.selected);
    try t.sendKey(.down);
    try t.sendKey(.enter); // selects "/clear" without submitting!
    try std.testing.expect(t.model.harness_prompt.activeTrigger() == null);
    try std.testing.expect(!t.model.toasts.hasActive());

    // Open popup again with "@" and press Esc -> closes ONLY popup, keeps PromptInput focused!
    try t.sendKey(.{ .char = '@' });
    try std.testing.expect(t.containsText("Files (@mention)"));
    try t.sendKey(.escape);
    try std.testing.expect(t.model.harness_popup_dismissed);
    try std.testing.expect(t.model.harness_prompt.focused);
    try std.testing.expect(!t.containsText("Files (@mention)"));

    // Bracketed paste inside PromptInput must NOT submit on Enter!
    try t.sendKey(.paste_start);
    try t.sendKey(.{ .char = 'a' });
    try t.sendKey(.enter);
    try t.sendKey(.{ .char = 'b' });
    try t.sendKey(.paste_end);
    try std.testing.expect(!t.model.toasts.hasActive());

    // Now real Enter submits cleanly!
    try t.sendKey(.enter);
    try std.testing.expect(t.model.toasts.hasActive());
}
