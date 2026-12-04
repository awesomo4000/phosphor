//! Shared TEA runtime core (`Session(Module)`) used by both standalone `App`
//! and hot-reloadable `HotApp`, guaranteeing zero behavioral drift between
//! production binaries and `phosphor-hot` live reload sessions.
//!
//! Centralizes:
//!   - `Model` lifecycle (`init` / `deinit`, with or without `Allocator`)
//!   - `Effect(Msg)` draining (`quit`, `dispatch`, `after`, `batch`)
//!   - Frame arena + `HitMap` position tracking (`renderTreeWithPositions`)
//!   - Pane-confined `TextSelection`, Copy Shimmer FX & OSC 52 clipboard trigger

const std = @import("std");
const Allocator = std.mem.Allocator;
const thermite = @import("thermite");
const layout_mod = @import("layout.zig");
const effect_mod = @import("effect.zig");
const subs_mod = @import("subs.zig");
const hit_test = @import("hit_test.zig");
const text_selection_mod = @import("text_selection.zig");
const app_mod = @import("app.zig");

const LayoutNode = layout_mod.LayoutNode;
const Rect = layout_mod.Rect;
const RenderResult = layout_mod.RenderResult;
const WidgetPosition = layout_mod.WidgetPosition;
const Key = thermite.terminal.Key;
const MouseEvent = subs_mod.MouseEvent;
const Size = subs_mod.Size;
const TextSelection = text_selection_mod.TextSelection;

pub fn Session(comptime Module: type) type {
    const init_info = @typeInfo(@TypeOf(Module.init)).@"fn";
    const init_takes_allocator = init_info.param_types.len > 0 and init_info.param_types[0].? == Allocator;
    const Model = init_info.return_type.?;

    const update_info = @typeInfo(@TypeOf(Module.update)).@"fn";
    const Msg = update_info.param_types[1].?;

    return struct {
        const Self = @This();

        gpa: Allocator,
        frame_arena: std.heap.ArenaAllocator,
        model: Model,
        effects: std.ArrayList(effect_mod.Effect(Msg)) = .empty,
        saved_positions: std.ArrayList(WidgetPosition) = .empty,
        after_paint: ?effect_mod.Effect(Msg).AfterPaint = null,
        selection: TextSelection = .{},
        enable_text_selection: bool = true,

        pub fn init(gpa: Allocator, enable_text_selection: bool) Self {
            const model = if (init_takes_allocator)
                Module.init(gpa)
            else
                Module.init();
            return .{
                .gpa = gpa,
                .frame_arena = std.heap.ArenaAllocator.init(gpa),
                .model = model,
                .enable_text_selection = enable_text_selection,
            };
        }

        pub fn deinit(self: *Self) void {
            if (@hasDecl(Model, "deinit")) {
                const DeinitFn = @TypeOf(Model.deinit);
                const params = @typeInfo(DeinitFn).@"fn".param_types;
                if (params.len > 1 and params[1].? == Allocator) {
                    self.model.deinit(self.gpa);
                } else {
                    self.model.deinit();
                }
            }
            hit_test.setCurrentPositions(&.{});
            self.saved_positions.deinit(self.gpa);
            self.effects.deinit(self.gpa);
            self.frame_arena.deinit();
        }

        pub fn subs(self: *Self) subs_mod.Subs(Msg) {
            return Module.subs(&self.model);
        }

        /// True when either the app requests animation frames or the copy shimmer FX is active.
        pub fn isAnimating(self: *Self) bool {
            return self.subs().animation_frame != null or self.selection.isAnimating();
        }

        /// Drain all queued `Effect(Msg)` entries. Returns `true` on `.quit`.
        pub fn drainEffects(self: *Self) bool {
            var i: usize = 0;
            while (i < self.effects.items.len) : (i += 1) {
                switch (self.effects.items[i]) {
                    .none => {},
                    .quit => {
                        self.effects.clearRetainingCapacity();
                        return true;
                    },
                    .dispatch => |next_msg| {
                        self.effects.append(self.gpa, Module.update(&self.model, next_msg, self.gpa)) catch {};
                    },
                    .after => |ap| {
                        self.after_paint = ap;
                    },
                    .batch => |batch| {
                        for (batch) |e| {
                            self.effects.append(self.gpa, e) catch {};
                        }
                    },
                }
            }
            self.effects.clearRetainingCapacity();
            return false;
        }

        fn runMsg(self: *Self, msg: Msg) bool {
            self.effects.clearRetainingCapacity();
            self.after_paint = null;
            self.effects.append(self.gpa, Module.update(&self.model, msg, self.gpa)) catch return false;
            return self.drainEffects();
        }

        /// Dispatch a keyboard event. Clears any active selection highlight. Returns `true` on quit.
        pub fn dispatchKey(self: *Self, key: Key) bool {
            if (self.enable_text_selection) {
                _ = self.selection.clear();
            }
            const wrap_key = self.subs().keyboard orelse return false;
            return self.runMsg(wrap_key(key));
        }

        /// Dispatch a coalesced bracketed paste payload. Returns `true` on quit.
        pub fn dispatchPaste(self: *Self, payload: []const u8) bool {
            if (self.enable_text_selection) {
                _ = self.selection.clear();
            }
            const wrap_paste = self.subs().paste orelse return false;
            return self.runMsg(wrap_paste(payload));
        }

        /// Dispatch a terminal resize event. Returns `true` on quit.
        pub fn dispatchResize(self: *Self, size: Size) bool {
            const wrap_resize = self.subs().resize orelse return false;
            return self.runMsg(wrap_resize(size));
        }

        /// Advance Copy Shimmer FX & copy notice timers, plus the app's `animation_frame` sub.
        /// Returns `true` on quit.
        pub fn dispatchTick(self: *Self, dt: f32) bool {
            if (self.enable_text_selection) {
                _ = self.selection.tick(dt);
            }
            const wrap_tick = self.subs().animation_frame orelse return false;
            return self.runMsg(wrap_tick(dt));
        }

        pub const MouseDispatchResult = struct {
            quit: bool = false,
            copy_ready: bool = false,
        };

        /// Dispatch a mouse event through `TextSelection` + `Module.update()`.
        /// When `copy_ready` is true, the caller extracts the selected text from its
        /// front buffer, copies via OSC 52, and calls `session.selection.triggerCopyShimmer(bytes)`.
        pub fn dispatchMouse(self: *Self, ev: MouseEvent) MouseDispatchResult {
            var res: MouseDispatchResult = .{};
            if (self.enable_text_selection) {
                const before = self.selection.onMouseBeforeApp(ev);
                if (before.copy_ready) res.copy_ready = true;
                if (before.consumed) return res;
            }
            if (self.subs().mouse) |wrap_mouse| {
                if (self.runMsg(wrap_mouse(ev))) {
                    res.quit = true;
                    return res;
                }
            }
            if (self.enable_text_selection) {
                const after = self.selection.onMouseAfterApp(ev);
                if (after.copy_ready) res.copy_ready = true;
            }
            return res;
        }

        /// Build the view tree in `frame_arena`, resolve Clay layout + `HitMap` positions,
        /// and update threadlocal `hit_test.current()`.
        pub fn renderLayout(self: *Self, bounds: Rect) !RenderResult {
            _ = self.frame_arena.reset(.retain_capacity);
            const arena = self.frame_arena.allocator();
            var ui = app_mod.Ui{ .ally = arena };
            const root: LayoutNode = Module.view(&self.model, &ui);
            const result = try layout_mod.renderTreeWithPositions(&root, bounds, arena);
            self.saved_positions.clearRetainingCapacity();
            self.saved_positions.appendSlice(self.gpa, result.widget_positions) catch {};
            hit_test.setCurrentPositions(self.saved_positions.items);
            return result;
        }
    };
}
