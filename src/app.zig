const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const thermite = @import("thermite");

const layout_mod = @import("layout.zig");
const hit_test = @import("hit_test.zig");
const text_selection_mod = @import("text_selection.zig");
const live_reload = @import("live_reload.zig");
const effect_mod = @import("effect.zig");
const subs_mod = @import("subs.zig");
const render_commands = @import("render_commands.zig");
const runtime_mod = @import("runtime/root.zig");
const fx_mod = @import("fx.zig");
const Separator = @import("widgets/separator.zig").Separator;
const BoxWidget = @import("widgets/box.zig").Box;
const ModalWidget = @import("widgets/modal.zig").Modal;
const ParagraphWidget = @import("widgets/paragraph.zig").Paragraph;
const SpanWidget = @import("widgets/paragraph.zig").Span;
const ScrollViewWidget = @import("widgets/scroll_view.zig").ScrollView;

// Runtime queue for threaded input
const Queue = runtime_mod.Queue;

// Re-export core types
pub const DrawCommand = render_commands.DrawCommand;
pub const LayoutNode = layout_mod.LayoutNode;
pub const Rect = layout_mod.Rect;
pub const Sizing = layout_mod.Sizing;
pub const SizingAxis = layout_mod.SizingAxis;
pub const Direction = layout_mod.Direction;
pub const Alignment = layout_mod.Alignment;
pub const renderTree = layout_mod.renderTree;
pub const renderTreeWithPositions = layout_mod.renderTreeWithPositions;
pub const RenderResult = layout_mod.RenderResult;
pub const WidgetPosition = layout_mod.WidgetPosition;

// Re-export Key, Size, Subs, Effect
pub const Key = thermite.terminal.Key;
pub const Size = subs_mod.Size;
pub const Subs = subs_mod.Subs;
pub const Effect = effect_mod.Effect;

/// Backend selection for rendering
pub const Backend = enum {
    simple,
    thermite,
    /// Thermite with threaded input (queue-based)
    thermite_threaded,
};

/// Options for App.run()
pub const RunOptions = struct {
    backend: Backend = .simple,
    /// Target frames per second. 0 = auto-pace (60 fps inside tmux/screen/zellij, 120 fps on native terminals)
    target_fps: u32 = 0,
    /// Built-in mouse click-drag (and Shift/Alt+Drag) text selection with automatic OSC 52 clipboard copy on release.
    enable_text_selection: bool = true,
};

/// Resolve effective FPS cap when `target_fps == 0` (auto-pace to avoid PTY buffer flooding).
fn effectiveTargetFps(target_fps: u32, is_multiplexer: bool) u32 {
    if (target_fps > 0) return target_fps;
    return if (is_multiplexer) 60 else 120;
}

/// Hybrid sleep + precision finish frame pacer.
/// Avoids macOS `nanosleep` ~2ms overshoot (which caps naive 60fps sleeps at ~50fps)
/// and never sleeps when a frame already exceeded its budget.
fn paceFrame(io: Io, frame_start_ns: i96, target_fps: u32) void {
    if (target_fps == 0) return;
    const period_ns: i96 = @divFloor(1_000_000_000, @as(i96, target_fps));
    const deadline_ns: i96 = frame_start_ns + period_ns;
    const sleep_margin_ns: i96 = 2_000_000; // 2ms cushion for OS timer slack
    while (true) {
        const now_ns = Io.Timestamp.now(io, .awake).nanoseconds;
        const rem = deadline_ns - now_ns;
        if (rem <= 0) break;
        if (rem > sleep_margin_ns) {
            io.sleep(.fromNanoseconds(@intCast(rem - sleep_margin_ns)), .awake) catch {};
        } else {
            std.atomic.spinLoopHint();
        }
    }
}

/// Create a function that wraps a value into a tagged union variant.
/// This enables Elm-style child-to-parent message passing.
///
/// Example:
/// ```zig
/// const Msg = union(enum) {
///     got_submit: []const u8,
///     got_change: []const u8,
///     tick: f32,
/// };
///
/// const on_submit = wrap(Msg, .got_submit);  // fn([]const u8) Msg
/// const on_tick = wrap(Msg, .tick);          // fn(f32) Msg
/// ```
pub fn wrap(comptime Msg: type, comptime tag: std.meta.Tag(Msg)) WrapFn(Msg, tag) {
    const Payload = @FieldType(Msg, @tagName(tag));
    return struct {
        fn f(payload: Payload) Msg {
            return @unionInit(Msg, @tagName(tag), payload);
        }
    }.f;
}

/// Return type for wrap() - a function from payload to message
fn WrapFn(comptime Msg: type, comptime tag: std.meta.Tag(Msg)) type {
    const Payload = @FieldType(Msg, @tagName(tag));
    return *const fn (Payload) Msg;
}

/// Create a function that transforms a value before wrapping into a tagged union.
/// Use this when you need to add extra context or transform the payload.
pub fn wrapWith(
    comptime Msg: type,
    comptime tag: std.meta.Tag(Msg),
    comptime transformer: anytype,
) WrapWithFn(@TypeOf(transformer), Msg) {
    const TransformFn = @TypeOf(transformer);
    const Input = @typeInfo(TransformFn).@"fn".param_types[0].?;

    return struct {
        fn f(input: Input) Msg {
            const payload = transformer(input);
            return @unionInit(Msg, @tagName(tag), payload);
        }
    }.f;
}

/// Return type for wrapWith()
fn WrapWithFn(comptime TransformFn: type, comptime Msg: type) type {
    const Input = @typeInfo(TransformFn).@"fn".param_types[0].?;
    return *const fn (Input) Msg;
}

/// Configuration for mapping child widget messages to parent messages.
/// Use to translate widget events to your app's Msg type.
pub fn MsgMapper(comptime ParentMsg: type, comptime ChildMsg: type) type {
    const child_info = @typeInfo(ChildMsg).@"union";

    // Build struct fields for each child message variant
    var field_types: [child_info.field_names.len]type = undefined;
    var field_attrs: [child_info.field_names.len]std.lang.Type.Struct.FieldAttributes = undefined;
    for (child_info.field_types, 0..) |FieldType, i| {
        const MapperFn = if (FieldType == void)
            ?*const fn () ParentMsg
        else
            ?*const fn (FieldType) ParentMsg;

        field_types[i] = MapperFn;
        field_attrs[i] = .{ .default_value_ptr = @ptrCast(&@as(MapperFn, null)) };
    }

    return @Struct(.auto, null, child_info.field_names, &field_types, &field_attrs);
}

/// Wrap a void variant - creates a function that takes nothing and returns the message.
/// Use for child message variants that have no payload (like .cancelled, .eof).
pub fn wrapVoid(comptime Msg: type, comptime tag: std.meta.Tag(Msg)) *const fn () Msg {
    return struct {
        fn f() Msg {
            return @unionInit(Msg, @tagName(tag), {});
        }
    }.f;
}

/// Canvas buffer for pixel rendering - generic over context type
pub fn Canvas(comptime Ctx: type) type {
    return struct {
        const Self = @This();

        pixels: []u32 = &.{},
        width: u32 = 0,
        height: u32 = 0,
        render_fn: ?*const fn (*Ctx) void = null,

        pub fn resize(self: *Self, allocator: Allocator, w: u32, h: u32) !void {
            if (self.width == w and self.height == h) return;
            if (self.pixels.len > 0) allocator.free(self.pixels);
            self.pixels = try allocator.alloc(u32, w * h);
            self.width = w;
            self.height = h;
        }

        pub fn deinit(self: *Self, allocator: Allocator) void {
            if (self.pixels.len > 0) allocator.free(self.pixels);
            self.* = .{};
        }

        /// Call the render function with context
        pub fn render(self: *Self, ctx: *Ctx) void {
            if (self.render_fn) |f| f(ctx);
        }

        pub fn clear(self: *Self, color: u32) void {
            @memset(self.pixels, color);
        }

        pub fn setPixel(self: *Self, x: i32, y: i32, color: u32) void {
            if (x < 0 or y < 0) return;
            const ux: u32 = @intCast(x);
            const uy: u32 = @intCast(y);
            if (ux >= self.width or uy >= self.height) return;
            self.pixels[uy * self.width + ux] = color;
        }

        pub fn drawLine(self: *Self, x0: i32, y0: i32, x1: i32, y1: i32, color: u32) void {
            var px0 = x0;
            var py0 = y0;
            const px1 = x1;
            const py1 = y1;

            const dx: i32 = if (px1 > px0) px1 - px0 else px0 - px1;
            const dy: i32 = if (py1 > py0) py1 - py0 else py0 - py1;
            const sx: i32 = if (px0 < px1) 1 else -1;
            const sy: i32 = if (py0 < py1) 1 else -1;
            var err = dx - dy;

            while (true) {
                self.setPixel(px0, py0, color);
                if (px0 == px1 and py0 == py1) break;
                const e2 = 2 * err;
                if (e2 > -dy) {
                    err -= dy;
                    px0 += sx;
                }
                if (e2 < dx) {
                    err += dx;
                    py0 += sy;
                }
            }
        }

        pub fn drawCircle(self: *Self, cx: i32, cy: i32, radius: i32, color: u32) void {
            var dy: i32 = -radius;
            while (dy <= radius) : (dy += 1) {
                var dx: i32 = -radius;
                while (dx <= radius) : (dx += 1) {
                    if (dx * dx + dy * dy <= radius * radius) {
                        self.setPixel(cx + dx, cy + dy, color);
                    }
                }
            }
        }

        pub fn drawRect(self: *Self, x: i32, y: i32, w: u32, h: u32, color: u32) void {
            var py: i32 = y;
            const end_y = y + @as(i32, @intCast(h));
            while (py < end_y) : (py += 1) {
                var px: i32 = x;
                const end_x = x + @as(i32, @intCast(w));
                while (px < end_x) : (px += 1) {
                    self.setPixel(px, py, color);
                }
            }
        }
    };
}

/// Canvas options generator - creates typed options struct for ui.canvas()
pub fn CanvasOptions(comptime Ctx: type) type {
    return struct {
        buffer: *Canvas(Ctx),
        ctx: *Ctx,
        overlay_text: ?[]const u8 = null, // status bar text drawn at bottom
    };
}

/// UI builder - holds frame allocator, returns LayoutNode directly
pub const Ui = struct {
    ally: Allocator,

    /// Create a vertical box layout
    pub fn vbox(self: *Ui, children: anytype) LayoutNode {
        return self.boxImpl(.vertical, children);
    }

    /// Create a horizontal box layout
    pub fn hbox(self: *Ui, children: anytype) LayoutNode {
        return self.boxImpl(.horizontal, children);
    }

    fn boxImpl(self: *Ui, direction: Direction, children: anytype) LayoutNode {
        const ChildType = @TypeOf(children);
        const child_info = @typeInfo(ChildType);

        if (child_info == .@"struct" and child_info.@"struct".is_tuple) {
            // Tuple of LayoutNodes
            const field_names = child_info.@"struct".field_names;
            const nodes = self.ally.alloc(LayoutNode, field_names.len) catch @panic("OOM");
            inline for (field_names, 0..) |name, i| {
                nodes[i] = @field(children, name);
            }
            return .{ .direction = direction, .content = .{ .children = nodes } };
        } else {
            // Slice of LayoutNodes
            const nodes = self.ally.dupe(LayoutNode, children) catch @panic("OOM");
            return .{ .direction = direction, .content = .{ .children = nodes } };
        }
    }

    /// Create a spacer that grows to fill available space
    pub fn spacer(_: *Ui) LayoutNode {
        return layout_mod.Spacer.node();
    }

    /// Create a text layout node
    pub fn text(_: *Ui, str: []const u8) LayoutNode {
        return LayoutNode.text(str);
    }

    /// Create a formatted text layout node (allocated in frame arena)
    pub fn textFmt(self: *Ui, comptime fmt: []const u8, args: anytype) LayoutNode {
        const str = std.fmt.allocPrint(self.ally, fmt, args) catch @panic("OOM");
        return LayoutNode.text(str);
    }

    /// Alias for text()
    pub fn ltext(self: *Ui, str: []const u8) LayoutNode {
        return self.text(str);
    }

    /// Create a justified row with left and right text.
    /// Right text has priority - if space is limited, left text is truncated first.
    /// Useful for headers like "Title ... 80x24" where the size should always be visible.
    pub fn justified(self: *Ui, left: []const u8, right: []const u8) LayoutNode {
        const justified_row = self.ally.create(layout_mod.JustifiedRow) catch @panic("OOM");
        justified_row.* = layout_mod.JustifiedRow.init(left, right);
        return justified_row.node();
    }

    /// Create a horizontal separator line (fills available width)
    pub fn separator(_: *Ui) LayoutNode {
        return Separator.node();
    }

    /// Create a layout node from any widget with localWidget() method.
    /// Uses fit sizing for height (asks widget for preferred height).
    pub fn widget(_: *Ui, w: anytype) LayoutNode {
        var node = LayoutNode.localWidget(w.localWidget());
        node.sizing.h = .{ .fit = .{} }; // Ask widget for preferred height
        return node;
    }

    /// Create a widget node with explicit sizing
    pub fn widgetSized(_: *Ui, w: anytype, sizing: Sizing) LayoutNode {
        return LayoutNode.localWidgetSized(w.localWidget(), sizing);
    }

    /// Create a widget that grows to fill available space
    pub fn widgetGrow(_: *Ui, w: anytype) LayoutNode {
        var node = LayoutNode.localWidget(w.localWidget());
        node.sizing.h = .{ .grow = .{} };
        return node;
    }

    /// Create a widget with fixed height
    pub fn widgetFixed(_: *Ui, w: anytype, height: u16) LayoutNode {
        var node = LayoutNode.localWidget(w.localWidget());
        node.sizing.h = .{ .fixed = height };
        return node;
    }

    /// Create a widget that grows proportionally with the given weight (works in both hbox and vbox)
    pub fn widgetWeight(_: *Ui, w: anytype, weight: u16) LayoutNode {
        var node = LayoutNode.localWidget(w.localWidget());
        node.sizing.w = .{ .grow = .{ .weight = weight } };
        node.sizing.h = .{ .grow = .{ .weight = weight } };
        return node;
    }

    /// Create a widget sized to a percentage (0..100) of its parent
    pub fn widgetPercent(_: *Ui, w: anytype, pct: u8) LayoutNode {
        var node = LayoutNode.localWidget(w.localWidget());
        node.sizing.w = .{ .percent = pct };
        node.sizing.h = .{ .percent = pct };
        return node;
    }

    /// Render `floating` on top of `base` (clearing the floating region so `base` does not bleed through)
    pub fn overlay(self: *Ui, base: LayoutNode, floating: LayoutNode) LayoutNode {
        const base_ptr = self.ally.create(LayoutNode) catch @panic("OOM");
        base_ptr.* = base;
        const floating_ptr = self.ally.create(LayoutNode) catch @panic("OOM");
        floating_ptr.* = floating;
        return LayoutNode.overlay(base_ptr, floating_ptr);
    }

    /// Render `floating` on top of `base` without clearing the full floating bounding box.
    /// Ideal for full-screen transparent overlay containers (such as `ToastStack` or
    /// `ConfirmDialog`) that draw and clear only their own floating card rectangles.
    pub fn overlayTransparent(self: *Ui, base: LayoutNode, floating: LayoutNode) LayoutNode {
        const base_ptr = self.ally.create(LayoutNode) catch @panic("OOM");
        base_ptr.* = base;
        const floating_ptr = self.ally.create(LayoutNode) catch @panic("OOM");
        floating_ptr.* = floating;
        var node = LayoutNode.overlay(base_ptr, floating_ptr);
        node.content.overlay.clear_floating = false;
        return node;
    }

    /// Center `child` both horizontally and vertically inside available space
    pub fn center(self: *Ui, child: LayoutNode) LayoutNode {
        const nodes = self.ally.alloc(LayoutNode, 1) catch @panic("OOM");
        nodes[0] = child;
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } },
            .main_align = .center,
            .cross_align = .center,
            .content = .{ .children = nodes },
        };
    }

    /// Scissor-clip `child`'s draw commands and widget hit bounds to its resolved rect
    pub fn clip(self: *Ui, child: LayoutNode) LayoutNode {
        const child_ptr = self.ally.create(LayoutNode) catch @panic("OOM");
        child_ptr.* = child;
        return LayoutNode.clip(child_ptr);
    }

    /// Wrap `child` in a bordered `Box` (allocates both in the frame arena — zero boilerplate).
    pub fn box(self: *Ui, child: LayoutNode, opts: BoxWidget.Options) LayoutNode {
        const inner = self.ally.create(LayoutNode) catch @panic("OOM");
        inner.* = child;
        const b = self.ally.create(BoxWidget) catch @panic("OOM");
        b.* = BoxWidget.init(inner, opts);
        return b.node();
    }

    /// Wrap `child` in a bordered `Box` with explicit `Sizing`.
    pub fn boxSized(self: *Ui, child: LayoutNode, sizing: Sizing, opts: BoxWidget.Options) LayoutNode {
        const inner = self.ally.create(LayoutNode) catch @panic("OOM");
        inner.* = child;
        const b = self.ally.create(BoxWidget) catch @panic("OOM");
        b.* = BoxWidget.init(inner, opts);
        return b.nodeSized(sizing);
    }

    /// Create a horizontal `SplitPane` (left | right) sharing a single draggable divider.
    pub fn splitH(self: *Ui, left: LayoutNode, right: LayoutNode, state: *const @import("widgets/split_pane.zig").SplitState, opts: @import("widgets/split_pane.zig").SplitPane.Options) LayoutNode {
        const sp_mod = @import("widgets/split_pane.zig");
        const l = self.ally.create(LayoutNode) catch @panic("OOM");
        l.* = left;
        const r = self.ally.create(LayoutNode) catch @panic("OOM");
        r.* = right;
        const sp = self.ally.create(sp_mod.SplitPane) catch @panic("OOM");
        var o = opts;
        o.orientation = .horizontal;
        sp.* = sp_mod.SplitPane.initWithState(l, r, state, o);
        return sp.node();
    }

    /// Create a vertical `SplitPane` (top / bottom) sharing a single draggable divider.
    pub fn splitV(self: *Ui, top: LayoutNode, bottom: LayoutNode, state: *const @import("widgets/split_pane.zig").SplitState, opts: @import("widgets/split_pane.zig").SplitPane.Options) LayoutNode {
        const sp_mod = @import("widgets/split_pane.zig");
        const t = self.ally.create(LayoutNode) catch @panic("OOM");
        t.* = top;
        const b = self.ally.create(LayoutNode) catch @panic("OOM");
        b.* = bottom;
        const sp = self.ally.create(sp_mod.SplitPane) catch @panic("OOM");
        var o = opts;
        o.orientation = .vertical;
        sp.* = sp_mod.SplitPane.initWithState(t, b, state, o);
        return sp.node();
    }

    /// Wrap `child` in a centered `Modal` overlay dialog (use with `ui.overlay(base, ui.modal(...))`).
    pub fn modal(self: *Ui, child: LayoutNode, opts: ModalWidget.Options) LayoutNode {
        const inner = self.ally.create(LayoutNode) catch @panic("OOM");
        inner.* = child;
        const m = self.ally.create(ModalWidget) catch @panic("OOM");
        m.* = ModalWidget.init(inner, opts);
        return m.node();
    }

    /// Render a styled `Paragraph` from `spans` (duped into the frame arena so stack slices are safe).
    pub fn paragraph(self: *Ui, spans: []const SpanWidget, opts: ParagraphWidget.Options) LayoutNode {
        const owned_spans = self.ally.dupe(SpanWidget, spans) catch @panic("OOM");
        const p = self.ally.create(ParagraphWidget) catch @panic("OOM");
        p.* = ParagraphWidget.init(owned_spans, opts);
        return p.node();
    }

    /// Bind `child` into a persistent `ScrollView` and return its `LayoutNode`.
    pub fn scrollView(self: *Ui, sv: *ScrollViewWidget, child: LayoutNode) LayoutNode {
        const inner = self.ally.create(LayoutNode) catch @panic("OOM");
        inner.* = child;
        sv.child = inner;
        return sv.node();
    }

    /// Wrap any `LayoutNode` subtree with a composable `phosphor.fx.Fx` cell shader.
    /// Child `HitMap` bounds continue to bubble cleanly through the wrapper.
    pub fn fx(self: *Ui, child: LayoutNode, effect: fx_mod.Fx) LayoutNode {
        return fx_mod.FxNode.wrap(self.ally, child, effect) catch @panic("OOM");
    }

    /// Create a pixel canvas layout node
    pub fn canvas(
        _: *Ui,
        comptime Ctx: type,
        opts: CanvasOptions(Ctx),
    ) LayoutNode {
        return LayoutNode.canvas(.{
            .pixels = &opts.buffer.pixels,
            .width = &opts.buffer.width,
            .height = &opts.buffer.height,
            .render_fn = if (opts.buffer.render_fn) |f| @ptrCast(f) else null,
            .render_ctx = opts.ctx,
            .overlay_text = opts.overlay_text,
        });
    }
};

/// App factory - takes a module type, returns runnable app
pub fn App(comptime Module: type) type {
    // Infer Model from init() return type
    const InitFn = @TypeOf(Module.init);
    const init_info = @typeInfo(InitFn).@"fn";
    const init_params = init_info.param_types;
    const init_takes_allocator = init_params.len > 0 and init_params[0].? == Allocator;
    const Model = init_info.return_type.?;

    // Infer Msg from update() second param
    const UpdateFn = @TypeOf(Module.update);
    const update_info = @typeInfo(UpdateFn).@"fn";
    const update_params = update_info.param_types;
    const Msg = update_params[1].?;

    return struct {
        /// Run the app with options
        pub fn run(init: std.process.Init, options: RunOptions) !void {
            const allocator = init.gpa;
            const io = init.io;

            var model = if (init_takes_allocator)
                Module.init(allocator)
            else
                Module.init();

            // Stage 1 live reload: hydrate model from ZON snapshot if PHOSPHOR_STATE_FILE is set
            live_reload.maybeLoadSnapshot(Module, &model, io, allocator, init.environ_map);

            defer if (@hasDecl(Model, "deinit")) {
                // Check if deinit takes allocator
                const DeinitFn = @TypeOf(Model.deinit);
                const deinit_params = @typeInfo(DeinitFn).@"fn".param_types;
                if (deinit_params.len > 1 and deinit_params[1].? == Allocator) {
                    model.deinit(allocator);
                } else {
                    model.deinit();
                }
            };

            return switch (options.backend) {
                .simple => runSimple(allocator, io, &model, options),
                .thermite => runThermite(allocator, io, init.environ_map, &model, options),
                .thermite_threaded => runThermiteThreaded(allocator, io, init.environ_map, &model, options),
            };
        }

        /// Run with simple backend (half-block rendering)
        fn runSimple(allocator: Allocator, io: Io, model: *Model, options: RunOptions) !void {
            // Frame arena for view nodes
            var frame_arena = std.heap.ArenaAllocator.init(allocator);
            defer frame_arena.deinit();

            // Terminal setup
            var term = try Terminal.init(io);
            defer term.deinit();

            // Screen buffer for rendering
            var screen = try ScreenBuffer.init(allocator, term.width, term.height);
            defer screen.deinit(allocator);

            // UI builder using frame arena
            var ui = Ui{ .ally = frame_arena.allocator() };

            // Timing (nanosecond precision for smooth >100 FPS dt)
            var last_frame_ns = Io.Timestamp.now(io, .awake).nanoseconds;

            // Send initial resize if subscribed
            const initial_subs: Subs(Msg) = Module.subs(model);
            if (initial_subs.resize) |wrap_resize| {
                const msg = wrap_resize(.{ .w = term.width, .h = term.height });
                if (shouldQuit(Module.update(model, msg, allocator), model, allocator)) return;
            }

            // Build initial view
            var root: LayoutNode = Module.view(model, &ui);

            // Event loop
            while (true) {
                const subs: Subs(Msg) = Module.subs(model);
                const is_animating = subs.animation_frame != null;

                // Block if not animating - saves CPU
                if (!is_animating) {
                    term.waitForEvent(io);
                }

                // Check for terminal resize (SIGWINCH)
                if (term.checkResize()) |resize_event| {
                    screen.resize(allocator, resize_event.resize.w, resize_event.resize.h) catch {};
                    if (subs.resize) |wrap_resize| {
                        const msg = wrap_resize(.{ .w = resize_event.resize.w, .h = resize_event.resize.h });
                        if (shouldQuit(Module.update(model, msg, allocator), model, allocator)) return;
                    }
                }

                // Process all pending input events
                while (term.pollEvent()) |event| {
                    switch (event) {
                        .key => |key| {
                            if (subs.keyboard) |wrap_key| {
                                if (shouldQuit(Module.update(model, wrap_key(key), allocator), model, allocator)) return;
                            }
                        },
                        .resize => |s| {
                            if (subs.resize) |wrap_resize| {
                                if (shouldQuit(Module.update(model, wrap_resize(.{ .w = s.w, .h = s.h }), allocator), model, allocator)) return;
                            }
                        },
                    }
                }

                // Update timing (always, to avoid jumps after pause)
                const now_ns = Io.Timestamp.now(io, .awake).nanoseconds;
                const dt: f32 = @floatCast(@as(f64, @floatFromInt(now_ns - last_frame_ns)) / 1_000_000_000.0);
                last_frame_ns = now_ns;

                // Send tick if animating
                if (subs.animation_frame) |wrap_tick| {
                    if (shouldQuit(Module.update(model, wrap_tick(dt), allocator), model, allocator)) return;
                }

                // Reset frame arena, rebuild view
                _ = frame_arena.reset(.retain_capacity);
                ui.ally = frame_arena.allocator();

                root = Module.view(model, &ui);

                // Clear screen buffer and render
                screen.clear();
                renderToScreen(&screen, &root, term.width, term.height);

                // Present
                try term.present(&screen);

                // Frame pacing (hybrid precision pacer; avoids macOS nanosleep overshoot)
                if (is_animating) {
                    paceFrame(io, now_ns, if (options.target_fps > 0) options.target_fps else 120);
                }
            }
        }

        /// Run with thermite backend (optimized 2x2 block rendering)
        fn runThermite(allocator: Allocator, io: Io, env: *const std.process.Environ.Map, model: *Model, options: RunOptions) !void {
            // Frame arena for view nodes
            var frame_arena = std.heap.ArenaAllocator.init(allocator);
            defer frame_arena.deinit();

            // Initialize thermite renderer
            const renderer = try thermite.Renderer.init(allocator, io, env);
            defer renderer.deinit();

            // Install signal handlers (SIGINT cleanup + SIGWINCH resize + SIGCONT)
            thermite.terminal.installSignalHandlers(renderer.getTerminalFd());

            // UI builder using frame arena
            var ui = Ui{ .ally = frame_arena.allocator() };

            // Timing (nanosecond precision for smooth >100 FPS dt)
            var last_frame_ns = Io.Timestamp.now(io, .awake).nanoseconds;

            // Build initial view to detect type (layout vs canvas)
            var root: LayoutNode = Module.view(model, &ui);

            // Dynamic is_layout tracking: layout uses cell dims, canvas uses pixel dims (2x2)
            var is_layout = findCanvasRef(&root) == null;
            const initial_width: u32 = if (is_layout) renderer.term_width else renderer.term_width * 2;
            const initial_height: u32 = if (is_layout) renderer.term_height else renderer.term_height * 2;

            // Effects list - reused each frame
            var effects: std.ArrayList(Effect(Msg)) = .empty;
            defer effects.deinit(allocator);
            // Persistent widget positions buffer (survives frame_arena.reset() so hitMap() is safe inside view())
            var saved_positions: std.ArrayList(layout_mod.WidgetPosition) = .empty;
            defer {
                hit_test.setCurrentPositions(&.{});
                saved_positions.deinit(allocator);
            }

            const initial_subs: Subs(Msg) = Module.subs(model);
            if (initial_subs.resize) |wrap_resize| {
                const msg = wrap_resize(.{ .w = initial_width, .h = initial_height });
                effects.append(allocator, Module.update(model, msg, allocator)) catch {};
                var init_after_paint: ?Effect(Msg).AfterPaint = null;
                if (processEffects(&effects, model, allocator, &init_after_paint)) return;
            }

            // Rebuild view with correct dimensions
            _ = frame_arena.reset(.retain_capacity);
            ui.ally = frame_arena.allocator();
            root = Module.view(model, &ui);
            is_layout = findCanvasRef(&root) == null;

            const term_fd = renderer.getTerminalFd();
            var demux = InputDemux.init(allocator);
            defer demux.deinit();

            var selection: text_selection_mod.TextSelection = .{};

            // Event loop
            while (true) {
                effects.clearRetainingCapacity();
                var after_paint: ?Effect(Msg).AfterPaint = null;

                const subs: Subs(Msg) = Module.subs(model);
                const is_animating = subs.animation_frame != null;

                // Input handling
                if (subs.paste != null or demux.isPasting()) {
                    var dispatch = struct {
                        model: *Model,
                        allocator: Allocator,
                        subs: Subs(Msg),
                        effects: *std.ArrayList(Effect(Msg)),

                        fn handle(self: *@This(), ev: InputDemux.Event) void {
                            switch (ev) {
                                .key => |key| {
                                    if (self.subs.keyboard) |wrap_key| {
                                        self.effects.append(self.allocator, Module.update(self.model, wrap_key(key), self.allocator)) catch {};
                                    }
                                },
                                .mouse => |mouse_ev| {
                                    if (self.subs.mouse) |wrap_mouse| {
                                        self.effects.append(self.allocator, Module.update(self.model, wrap_mouse(mouse_ev), self.allocator)) catch {};
                                    }
                                },
                                .paste => |payload| {
                                    if (self.subs.paste) |wrap_paste| {
                                        self.effects.append(self.allocator, Module.update(self.model, wrap_paste(payload), self.allocator)) catch {};
                                    }
                                },
                            }
                        }
                    }{
                        .model = model,
                        .allocator = allocator,
                        .subs = subs,
                        .effects = &effects,
                    };

                    var read_buf: [4096]u8 = undefined;
                    if (is_animating) {
                        const n = readNonblocking(term_fd, &read_buf);
                        if (n > 0) {
                            demux.feed(read_buf[0..n], subs.paste != null, &dispatch) catch {};
                        } else if (demux.hasPendingPrefix()) {
                            demux.flushPending(&dispatch) catch {};
                        }
                    } else {
                        const timeout_ms: i32 = if (demux.hasPendingPrefix()) 5 else 100;
                        switch (thermite.terminal.pollInput(term_fd, timeout_ms) catch .timeout) {
                            .ready => {
                                const n = readNonblocking(term_fd, &read_buf);
                                if (n > 0) {
                                    demux.feed(read_buf[0..n], subs.paste != null, &dispatch) catch {};
                                } else if (demux.hasPendingPrefix()) {
                                    demux.flushPending(&dispatch) catch {};
                                }
                            },
                            .timeout => {
                                if (demux.hasPendingPrefix()) {
                                    demux.flushPending(&dispatch) catch {};
                                }
                            },
                            .resize => {},
                        }
                    }
                } else if (is_animating) {
                    // Non-blocking key check when animating
                    if (thermite.terminal.readKeyEvent(io, term_fd)) |key| {
                        if (subs.keyboard) |wrap_key| {
                            effects.append(allocator, Module.update(model, wrap_key(key), allocator)) catch {};
                        }
                    }
                } else {
                    // Blocking poll when not animating
                    switch (thermite.terminal.pollInput(term_fd, 100) catch .timeout) {
                        .ready => {
                            if (thermite.terminal.readKeyEvent(io, term_fd)) |key| {
                                if (subs.keyboard) |wrap_key| {
                                    effects.append(allocator, Module.update(model, wrap_key(key), allocator)) catch {};
                                }
                            }
                        },
                        .resize, .timeout => {},
                    }
                }

                // Check if resumed from SIGSTOP/SIGTSTP - restore terminal state
                if (thermite.terminal.checkContinue()) {
                    thermite.terminal.enterRawMode(io, renderer.ttyfd) catch {};
                    renderer.forceFullRedraw();
                }

                // Check for terminal resize - use ioctl to get actual size, not just signal
                // This handles coalesced SIGWINCH signals during slow resizing
                const actual_size = thermite.terminal.getCurrentSize(renderer.ttyfd);
                const size_changed = if (actual_size) |actual|
                    actual.width != renderer.term_width or actual.height != renderer.term_height
                else
                    renderer.checkResize() != null;

                if (size_changed) {
                    if (actual_size) |actual| {
                        renderer.resize(actual.width, actual.height) catch {};
                    }
                    // Send resize with appropriate dimensions based on view type
                    if (subs.resize) |wrap_resize| {
                        const new_width: u32 = if (is_layout) renderer.term_width else renderer.term_width * 2;
                        const new_height: u32 = if (is_layout) renderer.term_height else renderer.term_height * 2;
                        const msg = wrap_resize(.{ .w = new_width, .h = new_height });
                        effects.append(allocator, Module.update(model, msg, allocator)) catch {};
                    }
                }

                // Update timing
                const now_ns = Io.Timestamp.now(io, .awake).nanoseconds;
                const dt: f32 = @floatCast(@as(f64, @floatFromInt(now_ns - last_frame_ns)) / 1_000_000_000.0);
                last_frame_ns = now_ns;

                // Send tick if animating
                if (subs.animation_frame) |wrap_tick| {
                    effects.append(allocator, Module.update(model, wrap_tick(dt), allocator)) catch {};
                }

                // Process all effects centrally
                if (processEffects(&effects, model, allocator, &after_paint)) {
                    return; // quit
                }

                // Reset frame arena, rebuild view
                _ = frame_arena.reset(.retain_capacity);
                ui.ally = frame_arena.allocator();

                root = Module.view(model, &ui);
                is_layout = findCanvasRef(&root) == null;

                // Render based on node type
                if (findCanvasRef(&root)) |ref| {
                    // Canvas: render pixels
                    if (ref.render_fn) |render_fn| {
                        render_fn(ref.render_ctx);
                    }
                    try renderer.setPixels(ref.pixels.*, ref.width.*, ref.height.*);
                    try renderer.presentOptimized();

                    if (ref.overlay_text) |text| {
                        drawOverlayText(io, renderer.ttyfd, renderer.term_width, renderer.term_height, text);
                    }
                } else {
                    // Layout: render text via draw commands
                    // Clear back buffer first to remove stale content
                    renderer.clearBackBuffer();

                    const bounds = Rect{
                        .x = 0,
                        .y = 0,
                        .w = @intCast(renderer.term_width),
                        .h = @intCast(renderer.term_height),
                    };

                    // Use renderTreeWithPositions to track widget locations
                    // This enables Effect.after.set_cursor to resolve absolute positions
                    const render_result = try renderTreeWithPositions(&root, bounds, frame_arena.allocator());
                    saved_positions.clearRetainingCapacity();
                    saved_positions.appendSlice(allocator, render_result.widget_positions) catch {};
                    hit_test.setCurrentPositions(saved_positions.items);
                    executeDrawCommands(renderer, render_result.commands);
                    if (options.enable_text_selection) {
                        selection.applyHighlight(renderer.back_plane);
                    }

                    // Skip output if terminal size changed during layout/drawing
                    // Query actual size right before output to catch late resizes
                    if (thermite.terminal.getCurrentSize(renderer.ttyfd)) |current| {
                        if (current.width != renderer.term_width or current.height != renderer.term_height) {
                            continue; // Size changed, let next frame handle it
                        }
                    }

                    const desired_cursor = resolveCursorTarget(after_paint, render_result.commands, render_result.widget_positions);
                    try renderer.renderDifferentialWithCursor(desired_cursor);
                }

                // Frame pacing (hybrid precision pacer: 60fps in tmux/mux, 120fps native, or explicit target_fps)
                if (is_animating) {
                    paceFrame(io, now_ns, effectiveTargetFps(options.target_fps, renderer.caps.is_multiplexer));
                }
            }
        }

        /// Run with thermite backend + threaded input (queue-based)
        fn runThermiteThreaded(allocator: Allocator, io: Io, env: *const std.process.Environ.Map, model: *Model, options: RunOptions) !void {
            // Frame arena for view nodes
            var frame_arena = std.heap.ArenaAllocator.init(allocator);
            defer frame_arena.deinit();

            // Initialize thermite renderer
            const renderer = try thermite.Renderer.init(allocator, io, env);
            defer renderer.deinit();

            // Install signal handlers (SIGINT cleanup + SIGWINCH resize + SIGCONT)
            thermite.terminal.installSignalHandlers(renderer.getTerminalFd());

            // Raw byte queue for threaded input (demultiplexed on main thread into keys, mouse, and pastes)
            var queue = Queue(u8).init(allocator, io);
            defer queue.deinit();

            var demux = InputDemux.init(allocator);
            defer demux.deinit();

            var selection: text_selection_mod.TextSelection = .{};

            // Track dynamic SGR 1006 mouse mode state
            var mouse_enabled = false;
            defer if (mouse_enabled) {
                thermite.terminal.disableMouse(io, renderer.ttyfd) catch {};
            };

            // Shared state for input thread
            var running = std.atomic.Value(bool).init(true);
            const term_fd = renderer.getTerminalFd();

            // Start input thread - uses blocking read so it won't interfere with writes
            const input_thread = try std.Thread.spawn(.{}, inputThreadFn, .{
                &queue,
                &running,
                term_fd,
            });
            defer {
                running.store(false, .release);
                // Wake the blocking read by sending DSR - terminal responds, unblocking read
                thermite.terminal.wakeReader(io, term_fd);
                input_thread.join();
            }

            // UI builder using frame arena
            var ui = Ui{ .ally = frame_arena.allocator() };

            // Timing (nanosecond precision for smooth >100 FPS dt)
            var last_frame_ns = Io.Timestamp.now(io, .awake).nanoseconds;

            // Build initial view to detect type (layout vs canvas)
            var root: LayoutNode = Module.view(model, &ui);

            // Dynamic is_layout tracking
            var is_layout = findCanvasRef(&root) == null;
            const initial_width: u32 = if (is_layout) renderer.term_width else renderer.term_width * 2;
            const initial_height: u32 = if (is_layout) renderer.term_height else renderer.term_height * 2;

            // Effects list - reused each frame
            var effects: std.ArrayList(Effect(Msg)) = .empty;
            defer effects.deinit(allocator);
            // Persistent widget positions buffer (survives frame_arena.reset() so hitMap() is safe inside view())
            var saved_positions: std.ArrayList(layout_mod.WidgetPosition) = .empty;
            defer {
                hit_test.setCurrentPositions(&.{});
                saved_positions.deinit(allocator);
            }

            // Send initial resize if subscribed
            var after_paint: ?Effect(Msg).AfterPaint = null;
            const initial_subs: Subs(Msg) = Module.subs(model);
            if (initial_subs.resize) |wrap_resize| {
                const msg = wrap_resize(.{ .w = initial_width, .h = initial_height });
                effects.append(allocator, Module.update(model, msg, allocator)) catch {};
                if (processEffects(&effects, model, allocator, &after_paint)) return;
            }

            // Rebuild view with correct dimensions
            _ = frame_arena.reset(.retain_capacity);
            ui.ally = frame_arena.allocator();
            root = Module.view(model, &ui);
            is_layout = findCanvasRef(&root) == null;

            var last_scroll_ms: i64 = 0;
            const SCROLL_MIN_INTERVAL_MS: i64 = 75;
            var needs_render: bool = true;

            // Event loop
            while (running.load(.acquire)) {
                // Clear effects for this frame
                effects.clearRetainingCapacity();
                after_paint = null;

                const subs: Subs(Msg) = Module.subs(model);

                // Toggle SGR 1006 mouse tracking dynamically based on subs.mouse
                const want_mouse = subs.mouse != null;
                if (want_mouse and !mouse_enabled) {
                    thermite.terminal.enableMouse(io, renderer.ttyfd) catch {};
                    mouse_enabled = true;
                } else if (!want_mouse and mouse_enabled) {
                    thermite.terminal.disableMouse(io, renderer.ttyfd) catch {};
                    mouse_enabled = false;
                }

                // 1. Collect effects from queued keyboard, mouse, and bracketed-paste events
                // Coalesce consecutive mouse move/drag events AND trackpad scroll bursts
                // so 2-finger trackpad gestures feel smooth instead of twitchy/jumpy.
                const raw_bytes = queue.drainAlloc(allocator) catch &.{};
                defer if (raw_bytes.len > 0) allocator.free(raw_bytes);

                var dispatch = struct {
                    model: *Model,
                    allocator: Allocator,
                    subs: Subs(Msg),
                    effects: *std.ArrayList(Effect(Msg)),
                    selection: *text_selection_mod.TextSelection,
                    enable_selection: bool,
                    renderer: *thermite.Renderer,
                    io: Io,
                    pending_motion: ?thermite.MouseEvent = null,
                    scroll_net: i32 = 0,
                    last_scroll_ev: ?thermite.MouseEvent = null,
                    dispatched_any: bool = false,

                    fn copySelection(self: *@This()) void {
                        const text = self.selection.extractTextAlloc(self.renderer.front_plane, self.allocator) catch return;
                        defer self.allocator.free(text);
                        if (text.len > 0) {
                            thermite.terminal.copyToClipboard(self.io, self.renderer.ttyfd, self.allocator, text) catch {};
                            self.selection.triggerCopyShimmer(text.len);
                        }
                    }

                    fn deliverMouse(self: *@This(), m: thermite.MouseEvent) void {
                        if (self.enable_selection) {
                            const before = self.selection.onMouseBeforeApp(m);
                            if (before.copy_ready) self.copySelection();
                            if (before.consumed) return;
                        }
                        if (self.subs.mouse) |wrap_mouse| {
                            self.effects.append(self.allocator, Module.update(self.model, wrap_mouse(m), self.allocator)) catch {};
                        }
                        if (self.enable_selection) {
                            const after = self.selection.onMouseAfterApp(m);
                            if (after.copy_ready) self.copySelection();
                        }
                    }

                    fn flushMotion(self: *@This()) void {
                        if (self.pending_motion) |m| {
                            self.pending_motion = null;
                            self.deliverMouse(m);
                        }
                    }

                    fn handle(self: *@This(), ev: InputDemux.Event) void {
                        self.dispatched_any = true;
                        switch (ev) {
                            .mouse => |mouse_ev| {
                                if (mouse_ev.kind == .move or mouse_ev.kind == .drag) {
                                    if (self.pending_motion) |prev| {
                                        if (prev.kind != mouse_ev.kind) self.flushMotion();
                                    }
                                    self.pending_motion = mouse_ev;
                                    return;
                                }
                                if (mouse_ev.kind == .scroll) {
                                    self.flushMotion();
                                    if (mouse_ev.button == .wheel_up) {
                                        self.scroll_net += 1;
                                        self.last_scroll_ev = mouse_ev;
                                    } else if (mouse_ev.button == .wheel_down) {
                                        self.scroll_net -= 1;
                                        self.last_scroll_ev = mouse_ev;
                                    }
                                    return;
                                }
                                self.flushMotion();
                                self.deliverMouse(mouse_ev);
                            },
                            .key => |key| {
                                self.flushMotion();
                                if (self.enable_selection) {
                                    _ = self.selection.clear();
                                }
                                if (self.subs.keyboard) |wrap_key| {
                                    self.effects.append(self.allocator, Module.update(self.model, wrap_key(key), self.allocator)) catch {};
                                }
                            },
                            .paste => |payload| {
                                self.flushMotion();
                                if (self.enable_selection) {
                                    _ = self.selection.clear();
                                }
                                if (self.subs.paste) |wrap_paste| {
                                    self.effects.append(self.allocator, Module.update(self.model, wrap_paste(payload), self.allocator)) catch {};
                                }
                            },
                        }
                    }
                }{
                    .model = model,
                    .allocator = allocator,
                    .subs = subs,
                    .effects = &effects,
                    .selection = &selection,
                    .enable_selection = options.enable_text_selection,
                    .renderer = renderer,
                    .io = io,
                };

                if (raw_bytes.len > 0) {
                    demux.feed(raw_bytes, subs.paste != null, &dispatch) catch {};
                } else if (demux.hasPendingPrefix()) {
                    demux.flushPending(&dispatch) catch {};
                }
                dispatch.flushMotion();
                if (dispatch.dispatched_any) needs_render = true;

                // Emit at most one net-direction scroll step per cadence window (~75ms)
                if (dispatch.scroll_net != 0) {
                    if (dispatch.last_scroll_ev) |base_ev| {
                        const scroll_now = milliTimestamp(io);
                        if (scroll_now - last_scroll_ms >= SCROLL_MIN_INTERVAL_MS) {
                            last_scroll_ms = scroll_now;
                            var coalesced = base_ev;
                            coalesced.button = if (dispatch.scroll_net > 0) .wheel_up else .wheel_down;
                            if (subs.mouse) |wrap_mouse| {
                                effects.append(allocator, Module.update(model, wrap_mouse(coalesced), allocator)) catch {};
                            }
                        }
                    }
                }

                // Check if resumed from SIGSTOP/SIGTSTP - restore terminal state
                if (thermite.terminal.checkContinue()) {
                    thermite.terminal.enterRawMode(io, renderer.ttyfd) catch {};
                    if (mouse_enabled) {
                        thermite.terminal.enableMouse(io, renderer.ttyfd) catch {};
                    }
                    renderer.forceFullRedraw();
                    needs_render = true;
                }

                // Stage 1 live reload: SIGUSR1 -> save ZON snapshot and exit cleanly for respawn
                if (thermite.terminal.checkReload()) {
                    live_reload.maybeSaveSnapshot(Module, model, io, allocator, env);
                    return;
                }

                // 2. Collect effect from resize if needed
                const actual_size = thermite.terminal.getCurrentSize(renderer.ttyfd);
                const size_changed = if (actual_size) |actual|
                    actual.width != renderer.term_width or actual.height != renderer.term_height
                else
                    renderer.checkResize() != null;

                if (size_changed) {
                    needs_render = true;
                    if (actual_size) |actual| {
                        renderer.resize(actual.width, actual.height) catch {};
                    }
                    if (subs.resize) |wrap_resize| {
                        const new_width: u32 = if (is_layout) renderer.term_width else renderer.term_width * 2;
                        const new_height: u32 = if (is_layout) renderer.term_height else renderer.term_height * 2;
                        const msg = wrap_resize(.{ .w = new_width, .h = new_height });
                        effects.append(allocator, Module.update(model, msg, allocator)) catch {};
                    }
                }

                // Update timing
                const now_ns = Io.Timestamp.now(io, .awake).nanoseconds;
                const dt: f32 = @floatCast(@as(f64, @floatFromInt(now_ns - last_frame_ns)) / 1_000_000_000.0);
                last_frame_ns = now_ns;

                // 3. Advance Copy Shimmer FX & collect effect from tick if animating
                if (options.enable_text_selection and selection.tick(dt)) {
                    needs_render = true;
                }
                if (subs.animation_frame) |wrap_tick| {
                    effects.append(allocator, Module.update(model, wrap_tick(dt), allocator)) catch {};
                    needs_render = true;
                }

                // 4. Process ALL effects centrally
                if (processEffects(&effects, model, allocator, &after_paint)) {
                    return; // quit
                }

                // If nothing changed and we are not animating, sleep until input arrives (zero idle renders / 0% CPU)
                if (!needs_render) {
                    const wait_ms: u32 = if (demux.hasPendingPrefix()) 5 else 25;
                    _ = queue.waitForData(wait_ms);
                    last_frame_ns = Io.Timestamp.now(io, .awake).nanoseconds;
                    continue;
                }
                needs_render = false;

                // Reset frame arena, rebuild view
                _ = frame_arena.reset(.retain_capacity);
                ui.ally = frame_arena.allocator();
                root = Module.view(model, &ui);
                is_layout = findCanvasRef(&root) == null;

                // Render
                if (findCanvasRef(&root)) |ref| {
                    if (ref.render_fn) |render_fn| {
                        render_fn(ref.render_ctx);
                    }
                    try renderer.setPixels(ref.pixels.*, ref.width.*, ref.height.*);
                    try renderer.presentOptimized();

                    if (ref.overlay_text) |text| {
                        drawOverlayText(io, renderer.ttyfd, renderer.term_width, renderer.term_height, text);
                    }
                } else {
                    renderer.clearBackBuffer();

                    const bounds = Rect{
                        .x = 0,
                        .y = 0,
                        .w = @intCast(renderer.term_width),
                        .h = @intCast(renderer.term_height),
                    };

                    const render_result = try renderTreeWithPositions(&root, bounds, frame_arena.allocator());
                    saved_positions.clearRetainingCapacity();
                    saved_positions.appendSlice(allocator, render_result.widget_positions) catch {};
                    hit_test.setCurrentPositions(saved_positions.items);
                    executeDrawCommands(renderer, render_result.commands);
                    if (options.enable_text_selection) {
                        selection.applyHighlight(renderer.back_plane);
                    }

                    // Skip output if terminal size changed during layout/drawing
                    if (thermite.terminal.getCurrentSize(renderer.ttyfd)) |current| {
                        if (current.width != renderer.term_width or current.height != renderer.term_height) {
                            continue;
                        }
                    }

                    const desired_cursor = resolveCursorTarget(after_paint, render_result.commands, render_result.widget_positions);
                    try renderer.renderDifferentialWithCursor(desired_cursor);
                }

                // Frame pacing (hybrid precision pacer: 60fps in tmux/mux, 120fps native, or explicit target_fps)
                const is_animating = Module.subs(model).animation_frame != null or (options.enable_text_selection and selection.isAnimating());
                if (is_animating) {
                    paceFrame(io, now_ns, effectiveTargetFps(options.target_fps, renderer.caps.is_multiplexer));
                } else {
                    // Event-driven idle: wait for next input event (or 25ms for signal/resize checks)
                    const wait_ms: u32 = if (demux.hasPendingPrefix()) 5 else 25;
                    _ = queue.waitForData(wait_ms);
                    last_frame_ns = Io.Timestamp.now(io, .awake).nanoseconds;
                }
            }
        }

        /// Input thread function - reads raw terminal bytes and pushes them to the queue
        /// for main-thread demultiplexing (keys, SGR mouse, and bracketed pastes).
        /// Uses blocking read for efficiency. Thread is woken via Device
        /// Status Report when it's time to shut down.
        fn inputThreadFn(
            queue: *Queue(u8),
            running: *std.atomic.Value(bool),
            term_fd: i32,
        ) void {
            // Use blocking read like libvaxis - no poll() at all
            var buf: [4096]u8 = undefined;
            while (running.load(.acquire)) {
                // Blocking read - sleeps until input arrives
                const n = std.posix.read(term_fd, &buf) catch |err| {
                    if (err == error.Interrupted) continue; // Signal, retry
                    break; // Other error, exit
                };
                if (n == 0) continue; // No data (shouldn't happen with blocking read)

                // Check running - we might have been woken by DSR for shutdown
                if (!running.load(.acquire)) break;

                queue.pushSlice(buf[0..n]);
            }
        }

        /// Find first canvas in layout tree
        fn findCanvasRef(node: *const LayoutNode) ?LayoutNode.Content.CanvasRef {
            switch (node.content) {
                .canvas => |ref| return ref,
                .children => |children| {
                    for (children) |*child| {
                        if (findCanvasRef(child)) |ref| return ref;
                    }
                },
                .styled => |s| return findCanvasRef(s.child),
                .overlay => |ov| return findCanvasRef(ov.base) orelse findCanvasRef(ov.floating),
                .clip => |c| return findCanvasRef(c),
                else => {},
            }
            return null;
        }

        /// Execute draw commands on thermite renderer's back buffer
        fn executeDrawCommands(renderer: *thermite.Renderer, commands: []const DrawCommand) void {
            const rc = @import("render_commands.zig");
            var cur_x: u32 = 0;
            var cur_y: u32 = 0;
            var cur_fg: u32 = thermite.DEFAULT_COLOR;
            var cur_bg: u32 = thermite.DEFAULT_COLOR;
            var cur_attrs: thermite.Cell.Attrs = .{};
            var preserve_bg: bool = false;

            for (commands) |cmd| {
                switch (cmd) {
                    .move_cursor => |pos| {
                        cur_x = pos.x;
                        cur_y = pos.y;
                    },
                    .draw_text => |text| {
                        // Decode UTF-8 to get codepoints
                        var i: usize = 0;
                        while (i < text.text.len) {
                            const byte = text.text[i];
                            const codepoint_len = std.unicode.utf8ByteSequenceLength(byte) catch 1;
                            const codepoint = if (i + codepoint_len <= text.text.len)
                                std.unicode.utf8Decode(text.text[i..][0..codepoint_len]) catch byte
                            else
                                byte;

                            if (thermite.Cell.isCombiningMark(codepoint)) {
                                if (cur_x > 0 and cur_x - 1 < renderer.term_width and cur_y < renderer.term_height) {
                                    if (renderer.back_plane.getCell(cur_x - 1, cur_y)) |prev| {
                                        var updated = prev.*;
                                        updated.pushCombining(codepoint);
                                        renderer.back_plane.setCell(cur_x - 1, cur_y, updated);
                                    }
                                }
                            } else if (cur_x < renderer.term_width and cur_y < renderer.term_height) {
                                const out_bg = if (preserve_bg and cur_bg == thermite.DEFAULT_COLOR)
                                    if (renderer.back_plane.getCell(cur_x, cur_y)) |existing| existing.bg else cur_bg
                                else
                                    cur_bg;
                                renderer.back_plane.setCell(cur_x, cur_y, .{
                                    .ch = codepoint,
                                    .fg = cur_fg,
                                    .bg = out_bg,
                                    .attrs = cur_attrs,
                                });
                                cur_x += 1;
                            }
                            i += codepoint_len;
                        }
                    },
                    .tint_rect => |tr| {
                        const x_end: u32 = @min(@as(u32, tr.x) + tr.width, renderer.term_width);
                        const y_end: u32 = @min(@as(u32, tr.y) + tr.height, renderer.term_height);
                        var ry: u32 = tr.y;
                        while (ry < y_end) : (ry += 1) {
                            var rx: u32 = tr.x;
                            while (rx < x_end) : (rx += 1) {
                                if (renderer.back_plane.getCell(rx, ry)) |cell| {
                                    if (tr.clear_glyphs) {
                                        const eff = rc.cellEffectiveRgb(cell.ch, cell.fg, cell.bg, tr.color);
                                        const blended = rc.blendRgb(eff, tr.color, tr.alpha);
                                        renderer.back_plane.setCell(rx, ry, .{
                                            .ch = ' ',
                                            .fg = thermite.DEFAULT_COLOR,
                                            .bg = blended,
                                            .attrs = .{},
                                        });
                                    } else {
                                        var updated = cell.*;
                                        if (updated.fg != thermite.DEFAULT_COLOR) {
                                            updated.fg = rc.blendRgb(updated.fg, tr.color, tr.alpha);
                                        }
                                        if (updated.bg != thermite.DEFAULT_COLOR) {
                                            updated.bg = rc.blendRgb(updated.bg, tr.color, tr.alpha);
                                        }
                                        renderer.back_plane.setCell(rx, ry, updated);
                                    }
                                }
                            }
                        }
                    },
                    .set_preserve_bg => |v| {
                        preserve_bg = v;
                    },
                    .clear_screen => {
                        renderer.clearBackBuffer();
                        cur_x = 0;
                        cur_y = 0;
                    },
                    .clear_line => {
                        var x = cur_x;
                        while (x < renderer.term_width) : (x += 1) {
                            renderer.back_plane.setCell(x, cur_y, thermite.Cell.init());
                        }
                    },
                    .set_color => |color| {
                        const StyleColor = @import("render_commands.zig").StyleColor;
                        if (color.fg) |fg| cur_fg = (StyleColor{ .ansi = fg }).toU32();
                        if (color.bg) |bg| cur_bg = (StyleColor{ .ansi = bg }).toU32();
                    },
                    .set_style => |style| {
                        if (style.fg) |fg| cur_fg = fg.toU32();
                        if (style.bg) |bg| cur_bg = bg.toU32();
                        cur_attrs = .{
                            .bold = style.bold,
                            .dim = style.dim,
                            .italic = style.italic,
                            .underline = style.underline,
                            .reverse = style.reverse,
                        };
                    },
                    .reset_attributes => {
                        cur_fg = thermite.DEFAULT_COLOR;
                        cur_bg = thermite.DEFAULT_COLOR;
                        cur_attrs = .{};
                    },
                    // show_cursor and flush are handled after renderDifferential
                    .show_cursor, .flush => {},
                    else => {},
                }
            }
        }

        /// Centralized effect processor
        /// Processes all effects, handling .dispatch by queuing more effects
        /// Returns true if app should quit
        fn processEffects(
            effects: *std.ArrayList(Effect(Msg)),
            model: *Model,
            allocator: Allocator,
            after_paint: *?Effect(Msg).AfterPaint,
        ) bool {
            var i: usize = 0;
            while (i < effects.items.len) : (i += 1) {
                switch (effects.items[i]) {
                    .none => {},
                    .quit => return true,
                    .dispatch => |msg| {
                        // Process dispatched message, append resulting effect
                        const new_effect = Module.update(model, msg, allocator);
                        effects.append(allocator, new_effect) catch {};
                    },
                    .after => |ap| {
                        // Collect for post-paint execution
                        after_paint.* = ap;
                    },
                    .batch => |batch| {
                        // Flatten batch into effect list
                        for (batch) |e| {
                            effects.append(allocator, e) catch {};
                        }
                    },
                }
            }
            return false;
        }

        /// Helper for simple runtime that processes a single Effect
        fn shouldQuit(effect: Effect(Msg), model: *Model, allocator: Allocator) bool {
            var effects: std.ArrayList(Effect(Msg)) = .empty;
            defer effects.deinit(allocator);
            effects.append(allocator, effect) catch return false;
            var after_paint: ?Effect(Msg).AfterPaint = null;
            return processEffects(&effects, model, allocator, &after_paint);
        }

        /// Resolve the desired terminal cursor target for this frame from after-paint effects
        /// or draw commands. Returns null when the cursor should be hidden.
        fn resolveCursorTarget(
            after_paint: ?Effect(Msg).AfterPaint,
            commands: []const DrawCommand,
            widget_positions: []const WidgetPosition,
        ) ?thermite.Renderer.CursorTarget {
            if (after_paint) |ap| {
                switch (ap) {
                    .set_cursor => |c| {
                        var abs_x: u16 = c.x;
                        var abs_y: u16 = c.y;
                        for (widget_positions) |wp| {
                            if (wp.widget_ptr == c.widget) {
                                abs_x = wp.bounds.x + c.x;
                                abs_y = wp.bounds.y + c.y;
                                break;
                            }
                        }
                        return .{ .x = abs_x, .y = abs_y };
                    },
                    .hide_cursor => return null,
                    .show_cursor => {
                        if (findCursorInCommands(commands)) |cursor| {
                            return .{ .x = cursor.x, .y = cursor.y };
                        }
                        return .{ .x = 0, .y = 0 };
                    },
                }
            }
            if (findCursorInCommands(commands)) |cursor| {
                return .{ .x = cursor.x, .y = cursor.y };
            }
            return null;
        }

        const CursorPos = struct { x: u16, y: u16 };

        /// Find cursor position from draw commands (look for show_cursor preceded by move_cursor)
        fn findCursorInCommands(commands: []const DrawCommand) ?CursorPos {
            var last_pos: ?CursorPos = null;
            for (commands) |cmd| {
                switch (cmd) {
                    .move_cursor => |pos| {
                        last_pos = .{ .x = pos.x, .y = pos.y };
                    },
                    .show_cursor => {
                        return last_pos;
                    },
                    else => {},
                }
            }
            return null;
        }

        /// Draw overlay text at bottom of terminal (status bar)
        fn drawOverlayText(io: Io, fd: i32, term_width: u32, term_height: u32, text: []const u8) void {
            if (term_width < 10 or term_height < 3) return;

            var buf: [32]u8 = undefined;
            // Move to bottom row, white on black
            const prefix = std.fmt.bufPrint(&buf, "\x1b[{};1H\x1b[97;40m", .{term_height}) catch return;
            thermite.terminal.writeAll(io, fd, prefix) catch {};

            // Write text (truncated to terminal width)
            const write_len = @min(text.len, term_width);
            thermite.terminal.writeAll(io, fd, text[0..write_len]) catch {};

            // Fill rest of line with spaces
            if (term_width > write_len) {
                var spaces: [256]u8 = undefined;
                const fill_len = @min(term_width - write_len, 256);
                @memset(spaces[0..fill_len], ' ');
                thermite.terminal.writeAll(io, fd, spaces[0..fill_len]) catch {};
            }

            // Reset colors
            thermite.terminal.writeAll(io, fd, "\x1b[0m") catch {};
        }

        fn renderToScreen(screen: *ScreenBuffer, root: *const LayoutNode, width: u32, height: u32) void {
            renderSimpleNode(screen, root, 0, 0, width, height);
        }

        fn renderSimpleNode(screen: *ScreenBuffer, node: *const LayoutNode, x: u32, y: u32, w: u32, h: u32) void {
            switch (node.content) {
                .canvas => |ref| {
                    if (ref.render_fn) |render_fn| {
                        render_fn(ref.render_ctx);
                    }
                    screen.blitCanvasRef(ref, x, y, w, h);
                },
                .text => |str| {
                    screen.drawText(str, x, y);
                },
                .children => |children| {
                    if (children.len == 0) return;
                    if (node.direction == .vertical) {
                        const child_h = h / @as(u32, @intCast(children.len));
                        for (children, 0..) |*child, i| {
                            renderSimpleNode(screen, child, x, y + @as(u32, @intCast(i)) * child_h, w, child_h);
                        }
                    } else {
                        const child_w = w / @as(u32, @intCast(children.len));
                        for (children, 0..) |*child, i| {
                            renderSimpleNode(screen, child, x + @as(u32, @intCast(i)) * child_w, y, child_w, h);
                        }
                    }
                },
                .styled => |s| {
                    renderSimpleNode(screen, s.child, x, y, w, h);
                },
                .overlay => |ov| {
                    renderSimpleNode(screen, ov.base, x, y, w, h);
                    renderSimpleNode(screen, ov.floating, x, y, w, h);
                },
                .clip => |c| {
                    renderSimpleNode(screen, c, x, y, w, h);
                },
                .widget, .local_widget, .empty, .cursor => {},
            }
        }
    };
}

/// Monotonic milliseconds for frame timing
fn milliTimestamp(io: Io) i64 {
    return Io.Timestamp.now(io, .awake).toMilliseconds();
}

/// Non-blocking read of up to `buf.len` bytes from a terminal fd.
fn readNonblocking(fd: i32, buf: []u8) usize {
    const posix = std.posix;
    const rc = posix.system.fcntl(fd, posix.F.GETFL, @as(usize, 0));
    if (posix.errno(rc) != .SUCCESS) return 0;
    const old_flags: usize = @intCast(rc);
    const nonblock: usize = 1 << @bitOffsetOf(posix.O, "NONBLOCK");
    if (posix.errno(posix.system.fcntl(fd, posix.F.SETFL, old_flags | nonblock)) != .SUCCESS) return 0;
    defer _ = posix.system.fcntl(fd, posix.F.SETFL, old_flags);
    return posix.read(fd, buf) catch 0;
}

/// Demultiplexes raw terminal input bytes into typed events (keys, SGR mouse,
/// and—when `paste_enabled` is true—coalesced bracketed paste payloads).
const InputDemux = struct {
    allocator: Allocator,
    paste_buf: thermite.terminal.PasteBuffer,
    normal_buf: std.ArrayListUnmanaged(u8) = .empty,

    pub const Event = union(enum) {
        key: Key,
        mouse: thermite.MouseEvent,
        /// Slice into `paste_buf`'s internal storage; valid for the duration of the callback.
        paste: []const u8,
    };

    pub fn init(allocator: Allocator) InputDemux {
        return .{
            .allocator = allocator,
            .paste_buf = thermite.terminal.PasteBuffer.init(allocator),
        };
    }

    pub fn deinit(self: *InputDemux) void {
        self.paste_buf.deinit();
        self.normal_buf.deinit(self.allocator);
    }

    pub fn isPasting(self: *const InputDemux) bool {
        return self.paste_buf.isPasting();
    }

    pub fn hasPendingPrefix(self: *const InputDemux) bool {
        return !self.paste_buf.isPasting() and self.paste_buf.pending_len > 0;
    }

    /// Feed raw terminal bytes. Invokes `handler.handle(ev)` for each decoded event
    /// in stream order. When `paste_enabled` is false (and no paste is currently in
    /// progress), bracketed paste markers pass through as `.key = .paste_start`/`.paste_end`.
    pub fn feed(self: *InputDemux, bytes: []const u8, paste_enabled: bool, handler: anytype) !void {
        if (paste_enabled or self.paste_buf.isPasting()) {
            var off: usize = 0;
            while (off < bytes.len) {
                const step = (try self.paste_buf.feedStep(bytes[off..])) orelse break;
                off += step.bytes_consumed;
                switch (step.chunk) {
                    .normal => |s| try self.normal_buf.appendSlice(self.allocator, s),
                    .paste => |payload| {
                        self.drainNormal(handler);
                        handler.handle(.{ .paste = payload });
                    },
                }
            }
            self.drainNormal(handler);
        } else {
            if (self.paste_buf.pending_len > 0) {
                if (try self.paste_buf.flush()) |chunk| {
                    switch (chunk) {
                        .normal => |s| try self.normal_buf.appendSlice(self.allocator, s),
                        .paste => {},
                    }
                }
            }
            try self.normal_buf.appendSlice(self.allocator, bytes);
            self.drainNormal(handler);
        }
    }

    /// Flush a pending non-paste escape prefix (e.g., a lone Escape keypress after a short timeout).
    pub fn flushPending(self: *InputDemux, handler: anytype) !void {
        if (self.hasPendingPrefix()) {
            if (try self.paste_buf.flush()) |chunk| {
                switch (chunk) {
                    .normal => |s| try self.normal_buf.appendSlice(self.allocator, s),
                    .paste => |payload| {
                        self.drainNormal(handler);
                        handler.handle(.{ .paste = payload });
                    },
                }
            }
        }
        self.drainNormal(handler);
    }

    fn drainNormal(self: *InputDemux, handler: anytype) void {
        var i: usize = 0;
        const data = self.normal_buf.items;
        while (i < data.len) {
            if (thermite.terminal.parseInputFromBytes(data[i..])) |result| {
                switch (result.event) {
                    .key => |k| handler.handle(.{ .key = k }),
                    .mouse => |m| handler.handle(.{ .mouse = m }),
                }
                i += result.bytes_consumed;
            } else {
                // Incomplete SGR mouse sequence — keep remaining bytes for the next feed.
                break;
            }
        }
        if (i > 0) {
            const rem = data.len - i;
            if (rem > 0) {
                std.mem.copyForwards(u8, self.normal_buf.items[0..rem], self.normal_buf.items[i..]);
            }
            self.normal_buf.items.len = rem;
        }
    }
};

// ============================================
// Terminal abstraction (minimal for simple backend)
// ============================================

// Global state for signal handler
var g_resize_pending: bool = false;
var g_terminal_fd: ?std.posix.fd_t = null;

const Terminal = struct {
    io: Io,
    fd: std.posix.fd_t,
    width: u32,
    height: u32,
    original_termios: ?std.posix.termios,

    pub const Event = union(enum) {
        key: Key,
        resize: struct { w: u32, h: u32 },
    };

    pub fn init(io: Io) !Terminal {
        // Open /dev/tty directly for terminal control
        const fd = try thermite.terminal.openTty(io);

        // Store fd for signal handler
        g_terminal_fd = fd;

        // Get terminal size
        const size = thermite.terminal.getCurrentSize(fd);
        const width: u32 = if (size) |sz| sz.width else 80;
        const height: u32 = if (size) |sz| sz.height else 24;

        // Enter raw mode
        const original = try std.posix.tcgetattr(fd);
        var raw = original;
        raw.lflag.ECHO = false;
        raw.lflag.ICANON = false;
        raw.lflag.ISIG = false;
        raw.cc[@intFromEnum(std.posix.V.MIN)] = 0;
        raw.cc[@intFromEnum(std.posix.V.TIME)] = 0;
        try std.posix.tcsetattr(fd, .FLUSH, raw);

        // Install SIGWINCH handler for resize
        const act = std.posix.Sigaction{
            .handler = .{ .handler = handleSigwinch },
            .mask = std.posix.sigemptyset(),
            .flags = 0,
        };
        std.posix.sigaction(std.posix.SIG.WINCH, &act, null);

        // Enter alt screen, hide cursor
        try thermite.terminal.writeAll(io, fd, "\x1b[?1049h\x1b[?25l");

        return .{
            .io = io,
            .fd = fd,
            .width = width,
            .height = height,
            .original_termios = original,
        };
    }

    fn handleSigwinch(_: std.posix.SIG) callconv(.c) void {
        g_resize_pending = true;
    }

    pub fn deinit(self: *const Terminal) void {
        // Clear global state
        g_terminal_fd = null;

        // Restore terminal
        thermite.terminal.writeAll(self.io, self.fd, "\x1b[?25h\x1b[?1049l") catch {};
        if (self.original_termios) |orig| {
            std.posix.tcsetattr(self.fd, .FLUSH, orig) catch {};
        }
        thermite.terminal.closeTty(self.io, self.fd);
    }

    /// Check for and consume resize event, returns new size if resized
    pub fn checkResize(self: *Terminal) ?Event {
        if (!g_resize_pending) return null;
        g_resize_pending = false;

        // Query new size
        const size = thermite.terminal.getCurrentSize(self.fd);
        const new_width: u32 = if (size) |sz| sz.width else 80;
        const new_height: u32 = if (size) |sz| sz.height else 24;

        if (new_width != self.width or new_height != self.height) {
            self.width = new_width;
            self.height = new_height;
            return .{ .resize = .{ .w = new_width, .h = new_height } };
        }
        return null;
    }

    pub fn waitForEvent(self: *const Terminal, io: Io) void {
        _ = self;
        io.sleep(.fromMilliseconds(50), .awake) catch {};
    }

    pub fn pollEvent(self: *const Terminal) ?Event {
        var buf: [1]u8 = undefined;
        const n = std.posix.read(self.fd, &buf) catch return null;
        if (n == 0) return null;
        // Convert byte to Key (simple backend - no escape sequence parsing)
        const key: Key = switch (buf[0]) {
            1 => .ctrl_a,
            3 => .ctrl_c,
            4 => .ctrl_d,
            5 => .ctrl_e,
            11 => .ctrl_k,
            12 => .ctrl_l,
            15 => .ctrl_o,
            21 => .ctrl_u,
            23 => .ctrl_w,
            9 => .tab,
            10, 13 => .enter,
            27 => .escape,
            127 => .backspace,
            else => if (buf[0] >= 32 and buf[0] < 127) .{ .char = buf[0] } else .{ .unknown = buf[0] },
        };
        return .{ .key = key };
    }

    pub fn present(self: *const Terminal, screen: *ScreenBuffer) !void {
        try thermite.terminal.writeAll(self.io, self.fd, screen.buffer[0..screen.len]);
    }
};

// ============================================
// Screen buffer
// ============================================

const ScreenBuffer = struct {
    buffer: []u8,
    len: usize,
    width: u32,
    height: u32,

    pub fn init(allocator: Allocator, width: u32, height: u32) !ScreenBuffer {
        // Each cell needs ~45 bytes for full RGB color escape sequences
        const size = width * height * 50;
        const buffer = try allocator.alloc(u8, size);
        return .{
            .buffer = buffer,
            .len = 0,
            .width = width,
            .height = height,
        };
    }

    pub fn deinit(self: *ScreenBuffer, allocator: Allocator) void {
        allocator.free(self.buffer);
    }

    pub fn resize(self: *ScreenBuffer, allocator: Allocator, width: u32, height: u32) !void {
        if (self.width == width and self.height == height) return;
        allocator.free(self.buffer);
        const size = width * height * 50;
        self.buffer = try allocator.alloc(u8, size);
        self.width = width;
        self.height = height;
        self.len = 0;
    }

    pub fn clear(self: *ScreenBuffer) void {
        self.len = 0;
        // Hide cursor, clear screen, home cursor
        self.append("\x1b[?25l\x1b[2J\x1b[H");
    }

    pub fn append(self: *ScreenBuffer, str: []const u8) void {
        if (self.len + str.len > self.buffer.len) return;
        @memcpy(self.buffer[self.len..][0..str.len], str);
        self.len += str.len;
    }

    pub fn drawText(self: *ScreenBuffer, str: []const u8, x: u32, y: u32) void {
        // Move cursor and write text
        var buf: [32]u8 = undefined;
        const pos = std.fmt.bufPrint(&buf, "\x1b[{};{}H", .{ y + 1, x + 1 }) catch return;
        self.append(pos);
        self.append(str);
    }

    /// Blit a type-erased canvas reference to screen
    pub fn blitCanvasRef(self: *ScreenBuffer, ref: LayoutNode.Content.CanvasRef, x: u32, y: u32, w: u32, h: u32) void {
        _ = w;
        const pixels = ref.pixels.*;
        const canvas_width = ref.width.*;
        const canvas_height = ref.height.*;

        // Render canvas pixels using half-block characters
        // Each character cell represents 2 vertical pixels
        var row: u32 = 0;
        while (row < h and row * 2 + 1 < canvas_height) : (row += 1) {
            var buf: [32]u8 = undefined;
            const pos = std.fmt.bufPrint(&buf, "\x1b[{};{}H", .{ y + row + 1, x + 1 }) catch continue;
            self.append(pos);

            var col: u32 = 0;
            while (col < canvas_width) : (col += 1) {
                const top_idx = row * 2 * canvas_width + col;
                const bot_idx = (row * 2 + 1) * canvas_width + col;

                const top = if (top_idx < pixels.len) pixels[top_idx] else 0;
                const bot = if (bot_idx < pixels.len) pixels[bot_idx] else 0;

                // Extract RGB (assuming RGBA format)
                const tr = (top >> 24) & 0xFF;
                const tg = (top >> 16) & 0xFF;
                const tb = (top >> 8) & 0xFF;
                const br = (bot >> 24) & 0xFF;
                const bg = (bot >> 16) & 0xFF;
                const bb = (bot >> 8) & 0xFF;

                // Set colors and write half-block
                var color_buf: [64]u8 = undefined;
                const color_str = std.fmt.bufPrint(&color_buf, "\x1b[38;2;{};{};{};48;2;{};{};{}m▀", .{ tr, tg, tb, br, bg, bb }) catch continue;
                self.append(color_str);
            }
        }
        self.append("\x1b[0m");
    }
};

// ============================================
// Tests
// ============================================

test "wrap and wrapVoid create message constructors" {
    const Msg = union(enum) {
        key: Key,
        resize: Size,
        quit,
    };

    const onKey = wrap(Msg, .key);
    const onResize = wrap(Msg, .resize);
    const onQuit = wrapVoid(Msg, .quit);

    try std.testing.expectEqual(Msg{ .key = .enter }, onKey(.enter));
    try std.testing.expectEqual(Msg{ .resize = .{ .w = 80, .h = 24 } }, onResize(.{ .w = 80, .h = 24 }));
    try std.testing.expectEqual(Msg.quit, onQuit());
}

test "Ui builders return LayoutNode directly" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    var ui = Ui{ .ally = arena.allocator() };

    const tree = ui.vbox(.{
        ui.text("Header"),
        ui.separator(),
        ui.spacer(),
        ui.justified("Left", "Right"),
    });

    try std.testing.expectEqual(Direction.vertical, tree.direction);
    try std.testing.expectEqual(@as(usize, 4), tree.content.children.len);
    try std.testing.expectEqualStrings("Header", tree.content.children[0].content.text);
}

test "Ui canvas returns LayoutNode with canvas variant" {
    const DummyCtx = struct {
        canvas: Canvas(@This()) = .{},
    };
    var ctx = DummyCtx{};

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    var ui = Ui{ .ally = arena.allocator() };
    const node = ui.canvas(DummyCtx, .{
        .buffer = &ctx.canvas,
        .ctx = &ctx,
        .overlay_text = "status",
    });

    try std.testing.expect(node.content == .canvas);
    try std.testing.expectEqualStrings("status", node.content.canvas.overlay_text.?);
}

test "Ui builders: overlay, center, clip, widgetWeight, widgetPercent" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    var ui = Ui{ .ally = arena.allocator() };
    const w1 = layout_mod.LocalText.init("A");
    const w2 = layout_mod.LocalText.init("B");

    const weighted = ui.hbox(.{
        ui.widgetWeight(&w1, 1),
        ui.widgetWeight(&w2, 2),
    });
    const w_res = try renderTreeWithPositions(&weighted, .{ .x = 0, .y = 0, .w = 30, .h = 5 }, arena.allocator());
    try std.testing.expectEqual(@as(usize, 2), w_res.widget_positions.len);
    try std.testing.expectEqual(@as(u16, 10), w_res.widget_positions[0].bounds.w);
    try std.testing.expectEqual(@as(u16, 20), w_res.widget_positions[1].bounds.w);

    const pct_modal = ui.widgetPercent(&w2, 50);
    const tree = ui.clip(ui.overlay(ui.widgetGrow(&w1), ui.center(pct_modal)));
    const ov_res = try renderTreeWithPositions(&tree, .{ .x = 0, .y = 0, .w = 40, .h = 20 }, arena.allocator());
    try std.testing.expectEqual(@as(usize, 2), ov_res.widget_positions.len);
    // Base is full 40x20, floating centered 50%x50% is (10, 5, 20, 10) and comes LAST
    try std.testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 40, .h = 20 }, ov_res.widget_positions[0].bounds);
    try std.testing.expectEqual(Rect{ .x = 10, .y = 5, .w = 20, .h = 10 }, ov_res.widget_positions[1].bounds);
}

test "Ui container builders (box, modal, paragraph, scrollView) and TestApp.Ui identity" {
    try std.testing.expect(Ui == @import("test_app.zig").Ui);

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    var ui = Ui{ .ally = arena.allocator() };
    const lbl = layout_mod.LocalText.init("Inner");

    const boxed = ui.box(ui.widget(&lbl), .{ .title = "Demo", .border = .rounded });
    const box_res = try renderTreeWithPositions(&boxed, .{ .x = 0, .y = 0, .w = 20, .h = 6 }, arena.allocator());
    try std.testing.expect(box_res.commands.len > 0);
    try std.testing.expect(box_res.widget_positions.len >= 1);

    const spans = [_]SpanWidget{
        .{ .text = "Hello " },
        .{ .text = "Phosphor", .style = .{ .bold = true } },
    };
    const para_node = ui.paragraph(&spans, .{ .wrap = true });
    const modal_node = ui.modal(para_node, .{ .title = "Notice", .max_width = 30, .max_height = 8 });
    const m_res = try renderTreeWithPositions(&modal_node, .{ .x = 0, .y = 0, .w = 40, .h = 14 }, arena.allocator());
    try std.testing.expect(m_res.commands.len > 0);
}

test "InputDemux: coalesces bracketed paste when paste subscription is active" {
    const testing = std.testing;
    const PASTE_START = thermite.terminal.PASTE_START;
    const PASTE_END = thermite.terminal.PASTE_END;

    const Recorder = struct {
        allocator: Allocator,
        keys: std.ArrayListUnmanaged(Key) = .empty,
        mice: std.ArrayListUnmanaged(thermite.MouseEvent) = .empty,
        pastes: std.ArrayListUnmanaged([]u8) = .empty,

        fn deinit(self: *@This()) void {
            for (self.pastes.items) |p| self.allocator.free(p);
            self.pastes.deinit(self.allocator);
            self.keys.deinit(self.allocator);
            self.mice.deinit(self.allocator);
        }

        fn handle(self: *@This(), ev: InputDemux.Event) void {
            switch (ev) {
                .key => |k| self.keys.append(self.allocator, k) catch {},
                .mouse => |m| self.mice.append(self.allocator, m) catch {},
                .paste => |p| {
                    const duped = self.allocator.dupe(u8, p) catch return;
                    self.pastes.append(self.allocator, duped) catch self.allocator.free(duped);
                },
            }
        }
    };

    var demux = InputDemux.init(testing.allocator);
    defer demux.deinit();

    var rec = Recorder{ .allocator = testing.allocator };
    defer rec.deinit();

    // Mixed stream: key, arrow key, bracketed paste, SGR mouse press, key
    const stream = "a\x1b[A" ++ PASTE_START ++ "hello\nworld" ++ PASTE_END ++ "\x1b[<0;10;5Mb";
    try demux.feed(stream, true, &rec);

    try testing.expectEqual(@as(usize, 3), rec.keys.items.len);
    try testing.expectEqual(Key{ .char = 'a' }, rec.keys.items[0]);
    try testing.expectEqual(Key.up, rec.keys.items[1]);
    try testing.expectEqual(Key{ .char = 'b' }, rec.keys.items[2]);

    try testing.expectEqual(@as(usize, 1), rec.mice.items.len);
    try testing.expectEqual(@as(u16, 9), rec.mice.items[0].x);
    try testing.expectEqual(@as(u16, 4), rec.mice.items[0].y);

    try testing.expectEqual(@as(usize, 1), rec.pastes.items.len);
    try testing.expectEqualStrings("hello\nworld", rec.pastes.items[0]);

    // Byte-by-byte fragmented feed of the exact same stream
    var rec2 = Recorder{ .allocator = testing.allocator };
    defer rec2.deinit();
    for (stream) |byte| {
        const one = [_]u8{byte};
        try demux.feed(&one, true, &rec2);
    }
    try testing.expectEqual(@as(usize, 3), rec2.keys.items.len);
    try testing.expectEqual(Key.up, rec2.keys.items[1]);
    try testing.expectEqual(@as(usize, 1), rec2.mice.items.len);
    try testing.expectEqual(@as(usize, 1), rec2.pastes.items.len);
    try testing.expectEqualStrings("hello\nworld", rec2.pastes.items[0]);

    // Lone Escape key flushed via flushPending
    var rec3 = Recorder{ .allocator = testing.allocator };
    defer rec3.deinit();
    try demux.feed("\x1b", true, &rec3);
    try testing.expect(demux.hasPendingPrefix());
    try testing.expectEqual(@as(usize, 0), rec3.keys.items.len);
    try demux.flushPending(&rec3);
    try testing.expect(!demux.hasPendingPrefix());
    try testing.expectEqual(@as(usize, 1), rec3.keys.items.len);
    try testing.expectEqual(Key.escape, rec3.keys.items[0]);
}

test "InputDemux: preserves paste_start/paste_end keys when paste subscription is inactive" {
    const testing = std.testing;
    const PASTE_START = thermite.terminal.PASTE_START;
    const PASTE_END = thermite.terminal.PASTE_END;

    const Recorder = struct {
        allocator: Allocator,
        keys: std.ArrayListUnmanaged(Key) = .empty,
        paste_count: usize = 0,

        fn deinit(self: *@This()) void {
            self.keys.deinit(self.allocator);
        }

        fn handle(self: *@This(), ev: InputDemux.Event) void {
            switch (ev) {
                .key => |k| self.keys.append(self.allocator, k) catch {},
                .mouse => {},
                .paste => self.paste_count += 1,
            }
        }
    };

    var demux = InputDemux.init(testing.allocator);
    defer demux.deinit();

    var rec = Recorder{ .allocator = testing.allocator };
    defer rec.deinit();

    try demux.feed(PASTE_START ++ "xy" ++ PASTE_END, false, &rec);

    try testing.expectEqual(@as(usize, 0), rec.paste_count);
    try testing.expectEqual(@as(usize, 4), rec.keys.items.len);
    try testing.expectEqual(Key.paste_start, rec.keys.items[0]);
    try testing.expectEqual(Key{ .char = 'x' }, rec.keys.items[1]);
    try testing.expectEqual(Key{ .char = 'y' }, rec.keys.items[2]);
    try testing.expectEqual(Key.paste_end, rec.keys.items[3]);
}
