//! Static zero-allocation datasets for the Phosphor widgets showcase demo.
const phosphor = @import("phosphor");

const KeyBinding = phosphor.KeyBinding;
const Command = phosphor.Command;
const Column = phosphor.Column;
const TimelineSpan = phosphor.TimelineSpan;
const TreeNode = phosphor.TreeNode;

pub const tab_labels = [_][]const u8{
    "Inputs",
    "Themes",
    "Table",
    "Reader",
    "Finder",
    "Progress",
    "Graphics",
    "Charts",
    "Editor",
    "Explore",
    "Workspace",
    "Windows",
};

pub const gfx_demo_names = [_][]const u8{
    "Fractal Zoomer",
    "3D Multi-Renderer",
    "PN Diode Lab",
    "FX Playground",
    "2D Sprite Sandbox",
};

pub const chart_demo_names = [_][]const u8{
    "Live Telemetry Plot",
    "Sparklines & Bars",
    "Heatmap & Candles",
    "BoxPlot & Timeline",
};

// ─────────────────────────────────────────────────────────────────────────────
// BoxPlot & Timeline sample datasets (Tab 8 — Charts)
// ─────────────────────────────────────────────────────────────────────────────

pub const box_api_samples = [_]f64{ 8.2, 9.5, 10.1, 11.4, 12.0, 12.8, 13.5, 14.2, 15.6, 16.4, 18.0, 29.5 };
pub const box_auth_samples = [_]f64{ 4.1, 4.8, 5.2, 5.5, 6.0, 6.3, 6.8, 7.1, 7.9, 8.4, 13.8 };
pub const box_search_samples = [_]f64{ 14.0, 16.5, 18.2, 19.8, 21.0, 22.4, 24.1, 26.0, 28.5, 31.2, 44.0 };
pub const box_db_samples = [_]f64{ 10.5, 11.8, 13.0, 14.6, 15.2, 16.9, 18.4, 20.1, 22.0, 36.2 };

pub const timeline_lanes = [_][]const u8{ "Ingress", "Auth", "VectorDB", "Render" };
pub const timeline_spans = [_]TimelineSpan{
    .{ .lane = 0, .start = 0.0, .end = 4.2, .label = "TLS+HTTP", .color = .{ .rgb = 0x55CCFF } },
    .{ .lane = 1, .start = 4.0, .end = 11.5, .label = "JWT Verify", .color = .{ .rgb = 0xFFCC44 } },
    .{ .lane = 2, .start = 11.2, .end = 28.4, .label = "HNSW Search", .color = .{ .rgb = 0xFF6688 } },
    .{ .lane = 2, .start = 28.8, .end = 36.5, .label = "Rerank", .color = .{ .rgb = 0xBB88FF } },
    .{ .lane = 3, .start = 36.2, .end = 44.8, .label = "Clay+Diff", .color = .{ .rgb = 0x33FF88 } },
    .{ .lane = 0, .start = 44.5, .end = 48.0, .label = "Flush", .color = .{ .rgb = 0x55CCFF } },
};

// ─────────────────────────────────────────────────────────────────────────────
// Explore Tab TreeView default nodes (Tab 10 — Explore)
// ─────────────────────────────────────────────────────────────────────────────

pub const default_tree_nodes = [_]TreeNode{
    .{ .label = "phosphor", .depth = 0, .is_branch = true, .expanded = true, .tag = "Zig 0.17" },
    .{ .label = "src", .depth = 1, .is_branch = true, .expanded = true, .tag = "core" },
    .{ .label = "app.zig", .depth = 2, .is_branch = false, .tag = "TEA loop" },
    .{ .label = "fx.zig", .depth = 2, .is_branch = false, .tag = "shaders" },
    .{ .label = "syntax.zig", .depth = 2, .is_branch = false, .tag = "7 langs" },
    .{ .label = "widgets", .depth = 2, .is_branch = true, .expanded = true, .tag = "22 widgets" },
    .{ .label = "button.zig", .depth = 3, .is_branch = false, .tag = "5 kinds" },
    .{ .label = "card.zig", .depth = 3, .is_branch = false, .tag = "container" },
    .{ .label = "accordion.zig", .depth = 3, .is_branch = false, .tag = "sections" },
    .{ .label = "tree.zig", .depth = 3, .is_branch = false, .tag = "guides" },
    .{ .label = "file_picker.zig", .depth = 3, .is_branch = false, .tag = "Io.Dir" },
    .{ .label = "gfx", .depth = 2, .is_branch = true, .expanded = false, .tag = "2D + 3D" },
    .{ .label = "draw.zig", .depth = 3, .is_branch = false, .tag = "shapes" },
    .{ .label = "sprite.zig", .depth = 3, .is_branch = false, .tag = "game kit" },
    .{ .label = "obj.zig", .depth = 3, .is_branch = false, .tag = "Blender" },
    .{ .label = "examples", .depth = 1, .is_branch = true, .expanded = false, .tag = "demos" },
    .{ .label = "widgets_demo.zig", .depth = 2, .is_branch = false, .tag = "showcase" },
};

// ─────────────────────────────────────────────────────────────────────────────
// Keybindings, Command Palette, Table, and Finder datasets
// ─────────────────────────────────────────────────────────────────────────────

pub const key_bindings = [_]KeyBinding{
    .{ .key = "Ctrl+P", .desc = "commands", .group = "General" },
    .{ .key = "1-9", .desc = "tabs", .group = "Navigation" },
    .{ .key = "Shift+Tab", .desc = "next tab", .group = "Navigation" },
    .{ .key = "Tab", .desc = "focus", .group = "Navigation" },
    .{ .key = "m", .desc = "modal", .group = "General" },
    .{ .key = "[ / ]", .desc = "split", .group = "Themes" },
    .{ .key = "a", .desc = "align", .group = "Reader" },
    .{ .key = "e/c/s/l", .desc = "gfx/chart", .group = "Graphics" },
    .{ .key = "Space", .desc = "play/pause", .group = "Progress" },
    .{ .key = "?", .desc = "help", .group = "General" },
    .{ .key = "q", .desc = "quit", .group = "General" },
};

pub const palette_commands = [_]Command{
    .{ .id = "inputs", .label = "Go to Inputs Tab", .hint = "1" },
    .{ .id = "themes", .label = "Go to Themes Tab", .hint = "2" },
    .{ .id = "table", .label = "Go to Table Tab", .hint = "3" },
    .{ .id = "reader", .label = "Go to Reader Tab (Paragraph + ScrollView)", .hint = "4" },
    .{ .id = "finder", .label = "Go to Finder Tab (FuzzyList)", .hint = "5" },
    .{ .id = "progress", .label = "Go to Progress Tab (Spinners & Meters)", .hint = "6" },
    .{ .id = "graphics", .label = "Go to Graphics Tab (Fractal & 3D)", .hint = "7" },
    .{ .id = "charts", .label = "Go to Charts Tab (Plots, Bars, Heatmap, Candles)", .hint = "8" },
    .{ .id = "editor", .label = "Go to Editor Tab (Multi-line Vi TextArea)", .hint = "9" },
    .{ .id = "open_modal", .label = "Open Modal Dialog", .hint = "m" },
    .{ .id = "cycle_align", .label = "Cycle Reader Paragraph Alignment", .hint = "a" },
    .{ .id = "next_theme", .label = "Next Theme", .hint = "↓" },
    .{ .id = "boost", .label = "Boost Meter Speed +10%", .hint = "=" },
    .{ .id = "reset", .label = "Reset Demo State", .hint = "Reset" },
    .{ .id = "toggle_help", .label = "Toggle Expanded Keybindings", .hint = "?" },
    .{ .id = "quit", .label = "Quit Showcase", .hint = "q" },
};

pub const table_columns = [_]Column{
    .{ .header = "Widget", .width = .{ .fixed = 16 } },
    .{ .header = "Tier", .width = .{ .fixed = 6 } },
    .{ .header = "Capabilities & Layout Notes", .width = .{ .grow = 2 } },
    .{ .header = "Status", .width = .{ .percent = 18 } },
};

pub const table_rows = [_][]const []const u8{
    &.{ "SplitPane", "T1", "Shared rounded single-line border, draggable non-bold │ divider with subtle hover lift", "Ready" },
    &.{ "Table", "T1", "Fixed/percent/grow/min columns, per-cell word wrapping, scroll clamping, HitMap row clicks", "Ready" },
    &.{ "Paragraph", "T1", "Inline styled Spans preserved across word-wrapped lines, left/center/right alignment, Clay Pass 2 reflow", "Ready" },
    &.{ "ScrollView", "T1", "Generic scrollable container with scissor clipping, integrated Scrollbar, and child HitMap bubbling", "Ready" },
    &.{ "Scrollbar", "T1", "Minimalist vertical or horizontal proportional thumb driven by (total, visible, offset)", "Ready" },
    &.{ "Modal", "T1", "Centered rounded overlay dialog with backdrop clear, Esc dismiss, and child HitMap bubbling", "Ready" },
    &.{ "FuzzyList", "T2", "Case-insensitive subsequence matcher with word-boundary bonuses and accent match highlighting", "Ready" },
    &.{ "CommandPalette", "T2", "Ctrl+P searchable command overlay composing Modal and FuzzyList with keyboard hints", "Ready" },
    &.{ "KeyMap & Footer", "T2", "Declarative keybindings rendering compact one-line or expanded grouped footer bars", "Ready" },
    &.{ "TextInput", "T1", "Horizontal scrolling viewport, UTF-8 display-width cursor tracking, Ctrl+A/E/U/K/W, and paste()", "Ready" },
    &.{ "Tabs & List", "T1", "Layout-driven mouse hover/click, natural wheel scrolling, and arrow-key hover clearing", "Ready" },
    &.{ "Progress & Spin", "T1", "Clamped 0..100% progress bar and deterministic frame-ticked braille spinner", "Ready" },
};

pub const finder_items = [_][]const u8{
    "SplitPane — shared rounded border & draggable divider",
    "Table — column constraints & multi-line wrapped cells",
    "Paragraph — rich inline Spans & Clay Pass 2 reflow",
    "ScrollView — generic viewport with integrated Scrollbar",
    "Scrollbar — minimalist proportional vertical/horizontal track",
    "Modal — centered overlay dialog with backdrop clear",
    "FuzzyList — subsequence fuzzy scorer & match highlighting",
    "CommandPalette — Ctrl+P quick-action overlay",
    "KeyMap & Footer — compact and expanded keybinding bar",
    "TextInput — horizontal scrolling, UTF-8 cursor & paste",
    "Button — minimalist focus & hover states",
    "List — scrollable selection with HitMap row routing",
    "Tabs — clean tab bar with mouse hover & click",
    "ProgressBar — sleek 0..100% charge indicator",
    "Spinner — deterministic braille animation",
    "Box — single, double, and rounded container borders",
    "Clay 2-Pass Layout — width pass, height reflow, overlay & clip",
    "Thermite Renderer — atomic cursor & SGR 1006 mouse tracking",
};
