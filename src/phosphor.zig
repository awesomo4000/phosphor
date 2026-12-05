/// Phosphor - High-performance terminal UI framework for Zig
///
/// Architecture:
///   - Phosphor: High-level TUI framework (TEA App, widgets, layout, events)
///   - Thermite: Low-level pixel rendering (RGBA buffers → Unicode blocks)

// TEA Application Framework (single unified entry point)
pub const app = @import("app.zig");
pub const App = app.App;
pub const RunOptions = app.RunOptions;
pub const Backend = app.Backend;
pub const Ui = app.Ui;
pub const Canvas = app.Canvas;
pub const CanvasOptions = app.CanvasOptions;
pub const wrap = app.wrap;
pub const wrapVoid = app.wrapVoid;
pub const wrapWith = app.wrapWith;
pub const MsgMapper = app.MsgMapper;

// Effect system (Lustre-inspired)
pub const effect = @import("effect.zig");
pub const Effect = effect.Effect;

// Subscriptions & event types
pub const subs_mod = @import("subs.zig");
pub const Subs = subs_mod.Subs;
pub const Sub = subs_mod.Sub;
pub const Size = subs_mod.Size;
pub const MouseEvent = subs_mod.MouseEvent;
pub const MouseButton = subs_mod.MouseButton;
pub const MouseKind = subs_mod.MouseKind;
pub const Modifiers = subs_mod.Modifiers;

// Core terminal UI
pub const tui = @import("tui.zig");
pub const TerminalState = @import("terminal_state.zig").TerminalState;

// Render command system (functional core)
pub const render_commands = @import("render_commands.zig");
pub const DrawCommand = render_commands.DrawCommand;
pub const Color = render_commands.Color;
pub const Style = render_commands.Style;
pub const StyleColor = render_commands.StyleColor;
pub const BoxStyle = render_commands.BoxStyle;
pub const LineStyle = render_commands.LineStyle;

// Hit testing & built-in mouse text selection + Copy Shimmer FX
pub const hit_test = @import("hit_test.zig");
pub const HitResult = hit_test.HitResult;
pub const HitMap = hit_test.HitMap;
pub const hitMap = hit_test.current;
pub const text_selection = @import("text_selection.zig");
pub const TextSelection = text_selection.TextSelection;
pub const SelectionStyle = text_selection.SelectionStyle;
pub const SelectionMode = text_selection.SelectionMode;
pub const CopyFx = text_selection.CopyFx;
pub const SelectionShaderFn = text_selection.SelectionShaderFn;
pub const CopyNotice = text_selection.CopyNotice;
pub const setSelectionStyle = text_selection.setStyle;
pub const getSelectionStyle = text_selection.getStyle;
pub const requestSelectionPreview = text_selection.requestPreview;
pub const lastCopyNotice = text_selection.lastCopyNotice;
pub const suppressTextSelection = text_selection.suppressForDrag;
pub const session = @import("session.zig");
pub const Session = session.Session;

// Deterministic testing harness
pub const test_app = @import("test_app.zig");
pub const TestApp = test_app.TestApp;

// Live reload (Stage 1: ZON state snapshot + SIGUSR1, Stage 2/3: dylib hot-reload + time-travel)
pub const live_reload = @import("live_reload.zig");
pub const hot_reload = @import("hot_reload.zig");
pub const HotApp = hot_reload.HotApp;

// Backend abstraction (imperative shell)
pub const backend = @import("backend.zig");
pub const BackendInterface = backend.Backend;
pub const Event = backend.Event;
pub const Key = backend.Key;
pub const BackendSize = backend.Size;
pub const TerminalBackend = backend.TerminalBackend;
pub const MemoryBackend = backend.MemoryBackend;
pub const ThermiteBackend = backend.ThermiteBackend;

// Queue-based runtime primitives & explicit Elm-style async TaskRunner
pub const runtime = @import("runtime/root.zig");
pub const TaskId = runtime.TaskId;
pub const TaskState = runtime.TaskState;
pub const CancelToken = runtime.CancelToken;
pub const TaskContext = runtime.TaskContext;
pub const TaskRunner = runtime.TaskRunner;

// Layout system (flexbox-style)
pub const layout = @import("layout.zig");
pub const LayoutNode = layout.LayoutNode;
pub const Rect = layout.Rect;
pub const LayoutSize = layout.Size; // Widget size (w, h) - distinct from Size (terminal size)
pub const Sizing = layout.Sizing;
pub const SizingAxis = layout.SizingAxis;
pub const Padding = layout.Padding;
pub const Direction = layout.Direction;
pub const Alignment = layout.Alignment;
pub const WidgetVTable = layout.WidgetVTable;
pub const LocalWidgetVTable = layout.LocalWidgetVTable;
pub const renderTree = layout.renderTree;
pub const renderTreeWithPositions = layout.renderTreeWithPositions;
pub const clipCommands = layout.clipCommands;
pub const translateCommands = layout.translateCommands;
pub const sliceToCols = layout.sliceToCols;
pub const wrapText = layout.wrapText;
pub const RenderResult = layout.RenderResult;
pub const WidgetPosition = layout.WidgetPosition;
pub const Text = layout.Text;
pub const LocalText = layout.LocalText;
pub const Spacer = layout.Spacer;
pub const JustifiedRow = layout.JustifiedRow;

// Widgets
pub const widgets = @import("widgets/root.zig");
pub const Repl = widgets.repl.Repl;
pub const History = widgets.repl.History;
pub const LineBuffer = widgets.repl.LineBuffer;
pub const LogView = widgets.logview.LogView;
pub const KeyTester = @import("widgets/keytester/root.zig").KeyTester;
pub const Separator = widgets.Separator;
pub const Box = widgets.Box;
pub const Border = widgets.Border;
pub const BorderStyle = widgets.BorderStyle;
pub const TextInput = widgets.TextInput;
pub const TextArea = widgets.TextArea;
pub const ViMode = widgets.ViMode;
pub const Button = widgets.Button;
pub const List = widgets.List;
pub const Select = widgets.Select;
pub const Tabs = widgets.Tabs;
pub const ProgressBar = widgets.ProgressBar;
pub const Slider = widgets.Slider;
pub const Spinner = widgets.Spinner;
pub const SpinnerKind = widgets.SpinnerKind;
pub const Paragraph = widgets.Paragraph;
pub const ParagraphAlign = widgets.ParagraphAlign;
pub const Span = widgets.Span;
pub const Table = widgets.Table;
pub const Column = widgets.Column;
pub const ColumnWidth = widgets.ColumnWidth;
pub const Scrollbar = widgets.Scrollbar;
pub const ScrollView = widgets.ScrollView;
pub const Viewport = widgets.Viewport;
pub const SplitPane = widgets.SplitPane;
pub const SplitState = widgets.SplitState;
pub const Modal = widgets.Modal;
pub const KeyBinding = widgets.KeyBinding;
pub const KeyMap = widgets.KeyMap;
pub const Footer = widgets.Footer;
pub const FuzzyList = widgets.FuzzyList;
pub const fuzzyScore = widgets.fuzzyScore;
pub const Command = widgets.Command;
pub const CommandPalette = widgets.CommandPalette;
pub const TreeView = widgets.TreeView;
pub const TreeNode = widgets.TreeNode;
pub const FilePicker = widgets.FilePicker;
pub const FileEntry = widgets.FileEntry;
pub const Card = widgets.Card;
pub const Accordion = widgets.Accordion;
pub const AccordionSection = widgets.AccordionSection;
pub const Checkbox = widgets.Checkbox;
pub const Switch = widgets.Switch;
pub const RadioGroup = widgets.RadioGroup;
pub const Dropdown = widgets.Dropdown;
pub const Toast = widgets.Toast;
pub const ToastLevel = widgets.ToastLevel;
pub const ToastStack = widgets.ToastStack;
pub const ConfirmDialog = widgets.ConfirmDialog;
pub const Markdown = widgets.Markdown;
pub const Grid = widgets.Grid;
pub const ChatView = widgets.ChatView;
pub const ChatMessage = widgets.ChatMessage;
pub const ChatRole = widgets.ChatRole;
pub const ToolStatus = widgets.ToolStatus;
pub const AnsiLogView = widgets.AnsiLogView;
pub const AnsiSpan = widgets.AnsiSpan;
pub const StatusBar = widgets.StatusBar;
pub const TokenMeter = widgets.TokenMeter;
pub const PopupMenu = widgets.PopupMenu;
pub const PromptInput = widgets.PromptInput;
pub const StepList = widgets.StepList;
pub const Step = widgets.Step;
pub const StepStatus = widgets.StepStatus;
pub const WindowManager = widgets.WindowManager;
pub const FloatingWindow = widgets.FloatingWindow;
pub const WindowBinding = widgets.WindowBinding;
pub const DockSlot = widgets.DockSlot;
pub const SnapPreview = widgets.SnapPreview;
pub const SplitSide = widgets.SplitSide;
pub const TerminalPane = widgets.TerminalPane;

// Lightweight zero-allocation syntax highlighter & first-class Theme presets
pub const syntax = @import("syntax.zig");
pub const SyntaxLanguage = syntax.Language;
pub const SyntaxTheme = syntax.SyntaxTheme;
pub const theme = @import("theme.zig");
pub const Theme = theme.Theme;

// Pure Elm-style animation, widget cell-shaders, RGB gradients, and embedded pixel graphics
pub const anim = @import("anim.zig");
pub const ColorTween = anim.ColorTween;
pub const Keyframe = anim.Keyframe;
pub const Keyframes = anim.Keyframes;
pub const fx = @import("fx.zig");
pub const Fx = fx.Fx;
pub const FxNode = fx.FxNode;
pub const gradient = @import("gradient.zig");
pub const Rgb = gradient.Rgb;
pub const Gradient = gradient.Gradient;
pub const Palette = gradient.Palette;
pub const gfx = @import("gfx/root.zig");
pub const Rgba = gfx.Rgba;
pub const Surface = gfx.Surface;
pub const DepthBuffer = gfx.DepthBuffer;
pub const Encoder = gfx.Encoder;
pub const DitherMode = gfx.DitherMode;
pub const PostConfig = gfx.PostConfig;
pub const PostBuffer = gfx.PostBuffer;
pub const PostPreset = gfx.PostPreset;
pub const PostTint = gfx.PostTint;
pub const ObjMesh = gfx.ObjMesh;
pub const Sprite = gfx.Sprite;
pub const SpriteAnim = gfx.SpriteAnim;
pub const ParticleEmitter = gfx.ParticleEmitter;
pub const EmitterConfig = gfx.EmitterConfig;
pub const Camera2D = gfx.Camera2D;
pub const PixelView = gfx.PixelView;
pub const FractalZoomer = gfx.FractalZoomer;
pub const FractalKind = gfx.FractalKind;
pub const FractalColorMode = gfx.FractalColorMode;
pub const FractalLandmark = gfx.FractalLandmark;
pub const ThreeDRenderer = gfx.ThreeDRenderer;
pub const MeshKind = gfx.MeshKind;
pub const ShadingMode = gfx.ShadingMode;
pub const DiodeSim = gfx.DiodeSim;

// Charting library (cell charts + sub-cell pixel plots)
pub const chart = @import("chart/root.zig");
pub const Sparkline = chart.Sparkline;
pub const BarChart = chart.BarChart;
pub const Histogram = chart.Histogram;
pub const Heatmap = chart.Heatmap;
pub const Candlestick = chart.Candlestick;
pub const BoxPlot = chart.BoxPlot;
pub const BoxGroup = chart.BoxGroup;
pub const Timeline = chart.Timeline;
pub const TimelineSpan = chart.TimelineSpan;
pub const Plot = chart.Plot;

// Terminal capabilities & ergonomic helpers (re-exported from thermite)
const thermite_mod = @import("thermite");
pub const capabilities = thermite_mod.capabilities;
pub const Capabilities = thermite_mod.Capabilities;
pub const detectCapabilities = capabilities.detectFromEnv;
pub const writeOsc52 = thermite_mod.terminal.writeOsc52;
pub const encodeOsc52Alloc = thermite_mod.terminal.encodeOsc52Alloc;
pub const copyToClipboard = thermite_mod.terminal.copyToClipboard;
pub const writeOsc8 = thermite_mod.terminal.writeOsc8;
pub const formatOsc8Alloc = thermite_mod.terminal.formatOsc8Alloc;
pub const enableKittyKeyboard = thermite_mod.terminal.enableKittyKeyboard;
pub const disableKittyKeyboard = thermite_mod.terminal.disableKittyKeyboard;

// Unicode text utilities (display width calculation)
pub const unicode = @import("unicode");

/// Returns the display width of a string in terminal columns.
/// Handles grapheme clusters correctly (emoji ZWJ sequences, combining marks, CJK, etc.).
pub const unicodeWidth = unicode.strWidth;

// Debug utilities
pub const startup_timer = @import("startup_timer");

// Version info
pub const version = "0.1.0";

test {
    // Pull in tests from submodules
    @import("std").testing.refAllDecls(@This());
    _ = app;
    _ = subs_mod;
    _ = effect;
    _ = layout;
    _ = runtime;
    _ = hit_test;
    _ = text_selection;
    _ = test_app;
    _ = live_reload;
    _ = hot_reload;
    _ = render_commands;
    _ = widgets;
    _ = syntax;
    _ = theme;
    _ = anim;
    _ = fx;
    _ = gradient;
    _ = gfx;
    _ = chart;
    _ = @import("torture_test.zig");
}
