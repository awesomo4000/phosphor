//! Floating & Tiling Hybrid Window Manager (`WindowManager` + `FloatingWindow`).
//!
//! Pure TEA widget with zero hidden terminal I/O:
//! - Z-ordered floating windows with rounded chrome, minimize/maximize/close buttons
//! - Titlebar dragging (with `Esc` cancel & automatic unsnap from docked/maximized state)
//! - 8-way edge & corner resizing with hover highlight and `min_w`/`min_h` clamping
//! - Viewport-edge snap zones (4 quadrants, left/right/bottom halves, top maximize —
//!   allowing open/blank workspace regions alongside snapped windows!)
//! - Window-on-window split docking: dragging a window over another window renders a
//!   translucent "split shadow" preview on the target window's left/right/top/bottom half
//!   and smoothly eases both windows into their split halves on release (~160ms ease-out)
//! - Optional per-window TrueColor frosted-glass translucency (`tint_rect` + `set_preserve_bg`)

const std = @import("std");
const Allocator = std.mem.Allocator;
const layout = @import("../layout.zig");
const render_commands = @import("../render_commands.zig");
const unicode = @import("unicode");
const thermite = @import("thermite");
const MouseEvent = thermite.terminal.MouseEvent;
const Key = thermite.terminal.Key;

const LayoutNode = layout.LayoutNode;
const LocalWidgetVTable = layout.LocalWidgetVTable;
const LayoutSize = layout.Size;
const Rect = layout.Rect;
const Sizing = layout.Sizing;
const DrawCommand = render_commands.DrawCommand;
const Style = render_commands.Style;

pub const MAX_WINDOWS = 16;

pub const DockSlot = enum {
    floating,
    left_half,
    right_half,
    top_half,
    bottom_half,
    top_left,
    top_right,
    bottom_left,
    bottom_right,
    maximized,
    split_tile,

    pub fn label(self: DockSlot) []const u8 {
        return switch (self) {
            .floating => "Floating",
            .left_half => "Left Half",
            .right_half => "Right Half",
            .top_half => "Top Half",
            .bottom_half => "Bottom Half",
            .top_left => "Top-Left Quadrant",
            .top_right => "Top-Right Quadrant",
            .bottom_left => "Bottom-Left Quadrant",
            .bottom_right => "Bottom-Right Quadrant",
            .maximized => "Maximized",
            .split_tile => "Split Tile",
        };
    }
};

pub const ResizeEdge = enum {
    none,
    n,
    s,
    e,
    w,
    ne,
    nw,
    se,
    sw,
};

pub const SplitSide = enum {
    left,
    right,
    top,
    bottom,

    pub fn label(self: SplitSide) []const u8 {
        return switch (self) {
            .left => "Split Left",
            .right => "Split Right",
            .top => "Split Top",
            .bottom => "Split Bottom",
        };
    }
};

pub const SnapTarget = union(enum) {
    viewport: DockSlot,
    window_split: struct {
        target_id: u32,
        side: SplitSide,
        partner_rect: Rect,
    },
};

pub const SnapPreview = struct {
    rect: Rect,
    target: SnapTarget,
    label: []const u8,
};

pub const FloatingWindow = struct {
    id: u32,
    title: []const u8,
    rect: Rect,
    restore_rect: Rect,
    min_w: u16 = 22,
    min_h: u16 = 6,
    z_order: u32 = 0,
    dock: DockSlot = .floating,
    closable: bool = true,
    minimized: bool = false,
    translucent: bool = false,
    backdrop_opacity: f32 = 0.62,
    backdrop_color: u32 = 0x070B12,

    // Smooth ease-out geometry animation (~160ms, 0% idle CPU once anim_t >= 1.0)
    anim_start: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    anim_target: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    anim_t: f32 = 1.0,
    anim_duration: f32 = 0.16,

    pub fn animateTo(self: *FloatingWindow, target: Rect) void {
        self.anim_start = self.rect;
        self.anim_target = target;
        self.anim_t = 0.0;
    }

    pub fn setImmediate(self: *FloatingWindow, r: Rect) void {
        self.rect = r;
        self.anim_start = r;
        self.anim_target = r;
        self.anim_t = 1.0;
    }

    pub fn isAnimating(self: *const FloatingWindow) bool {
        return self.anim_t < 1.0;
    }

    pub fn tick(self: *FloatingWindow, dt: f32) bool {
        if (self.anim_t >= 1.0) return false;
        self.anim_t = @min(1.0, self.anim_t + dt / @max(self.anim_duration, 0.01));
        const inv = 1.0 - self.anim_t;
        const ease = 1.0 - inv * inv * inv; // cubic ease-out
        self.rect = WindowManager.lerpRect(self.anim_start, self.anim_target, ease);
        if (self.anim_t >= 1.0) {
            self.rect = self.anim_target;
        }
        return true;
    }

    /// Inner content rect (inside the 1-cell rounded border).
    pub fn contentRect(self: *const FloatingWindow) Rect {
        if (self.rect.w <= 2 or self.rect.h <= 2) {
            return .{ .x = self.rect.x, .y = self.rect.y, .w = 0, .h = 0 };
        }
        return .{
            .x = self.rect.x + 1,
            .y = self.rect.y + 1,
            .w = self.rect.w - 2,
            .h = self.rect.h - 2,
        };
    }
};

pub const WindowBinding = struct {
    id: u32,
    content: *const LayoutNode,
};

pub const InteractionMode = union(enum) {
    idle,
    dragging: struct {
        win_id: u32,
        offset_x: i32,
        offset_y: i32,
        start_mouse_x: u16,
        start_mouse_y: u16,
        pre_drag_rect: Rect,
        pre_drag_dock: DockSlot,
        unsnapped: bool,
    },
    resizing: struct {
        win_id: u32,
        edge: ResizeEdge,
        start_mouse_x: u16,
        start_mouse_y: u16,
        start_rect: Rect,
    },
};

pub const Action = union(enum) {
    none,
    consumed,
    focused: u32,
    closed: u32,
    snapped: struct { win_id: u32, slot: DockSlot },
    split: struct { win_id: u32, target_id: u32, side: SplitSide },
};

pub const WindowManager = struct {
    windows: [MAX_WINDOWS]FloatingWindow = undefined,
    count: usize = 0,
    next_id: u32 = 1,
    next_z: u32 = 1,
    focused_id: ?u32 = null,

    mode: InteractionMode = .idle,
    snap_preview: ?SnapPreview = null,
    hover_win_id: ?u32 = null,
    hover_edge: ResizeEdge = .none,
    hover_btn: TitleBtn = .none,
    last_viewport: Rect = .{ .x = 0, .y = 0, .w = 80, .h = 24 },

    // Theme styling
    border_style: Style = .{ .fg = .{ .rgb = 0x3A4A58 } },
    focused_border_style: Style = .{ .fg = .{ .rgb = 0x33FF88 } },
    hover_edge_style: Style = .{ .fg = .{ .rgb = 0x88E8B0 } },
    title_style: Style = .{ .fg = .{ .rgb = 0xB0C0C8 } },
    focused_title_style: Style = .{ .fg = .{ .rgb = 0x33FF88 }, .bold = true },
    preview_color: u32 = 0x33FF88,
    preview_border_style: Style = .{ .fg = .{ .rgb = 0x88E8B0 }, .bold = true },
    opaque_bg: u32 = 0x0B0F14,

    // Per-frame view bindings (caller sets slice of WindowBinding before rendering)
    bindings: []const WindowBinding = &.{},

    pub const TitleBtn = enum { none, minimize, maximize, close };

    pub fn init() WindowManager {
        return .{};
    }

    pub fn addWindow(self: *WindowManager, title: []const u8, rect: Rect, opts: struct {
        min_w: u16 = 22,
        min_h: u16 = 6,
        closable: bool = true,
        translucent: bool = false,
        backdrop_opacity: f32 = 0.62,
    }) ?u32 {
        if (self.count >= MAX_WINDOWS) return null;
        const id = self.next_id;
        self.next_id += 1;
        const z = self.next_z;
        self.next_z += 1;
        self.windows[self.count] = .{
            .id = id,
            .title = title,
            .rect = rect,
            .restore_rect = rect,
            .min_w = opts.min_w,
            .min_h = opts.min_h,
            .z_order = z,
            .closable = opts.closable,
            .translucent = opts.translucent,
            .backdrop_opacity = opts.backdrop_opacity,
            .anim_start = rect,
            .anim_target = rect,
            .anim_t = 1.0,
        };
        self.count += 1;
        self.focused_id = id;
        return id;
    }

    pub fn findWindow(self: *WindowManager, id: u32) ?*FloatingWindow {
        for (self.windows[0..self.count]) |*w| {
            if (w.id == id) return w;
        }
        return null;
    }

    pub fn findWindowConst(self: *const WindowManager, id: u32) ?*const FloatingWindow {
        for (self.windows[0..self.count]) |*w| {
            if (w.id == id) return w;
        }
        return null;
    }

    pub fn focusedWindow(self: *WindowManager) ?*FloatingWindow {
        if (self.focused_id) |fid| return self.findWindow(fid);
        return null;
    }

    pub fn raise(self: *WindowManager, id: u32) void {
        if (self.findWindow(id)) |w| {
            w.z_order = self.next_z;
            self.next_z += 1;
            w.minimized = false;
            self.focused_id = id;
        }
    }

    pub fn closeWindow(self: *WindowManager, id: u32) bool {
        var idx: ?usize = null;
        for (self.windows[0..self.count], 0..) |w, i| {
            if (w.id == id) {
                idx = i;
                break;
            }
        }
        const i = idx orelse return false;
        var j = i;
        while (j + 1 < self.count) : (j += 1) {
            self.windows[j] = self.windows[j + 1];
        }
        self.count -= 1;
        if (self.focused_id == id) {
            self.focused_id = self.topmostVisibleId(null);
        }
        return true;
    }

    pub fn focusNext(self: *WindowManager) void {
        if (self.count == 0) return;
        var order: [MAX_WINDOWS]usize = undefined;
        const n = self.sortedIndices(&order);
        if (n == 0) return;
        // Raise bottom-most visible window to top for natural cycling
        for (order[0..n]) |idx| {
            if (!self.windows[idx].minimized) {
                self.raise(self.windows[idx].id);
                return;
            }
        }
        // If all minimized, restore the first
        self.raise(self.windows[order[0]].id);
    }

    pub fn toggleFocusedTranslucent(self: *WindowManager) void {
        if (self.focusedWindow()) |w| {
            w.translucent = !w.translucent;
        }
    }

    pub fn isDraggingOrResizing(self: *const WindowManager) bool {
        return self.mode != .idle;
    }

    pub fn isAnimating(self: *const WindowManager) bool {
        for (self.windows[0..self.count]) |w| {
            if (w.isAnimating()) return true;
        }
        return false;
    }

    pub fn tick(self: *WindowManager, dt: f32) bool {
        var any = false;
        for (self.windows[0..self.count]) |*w| {
            if (w.tick(dt)) any = true;
        }
        return any;
    }

    /// Snap the focused window to a viewport `DockSlot` smoothly.
    pub fn snapFocused(self: *WindowManager, slot: DockSlot) void {
        const vp = self.last_viewport;
        if (vp.w < 4 or vp.h < 4) return;
        const w = self.focusedWindow() orelse return;
        if (slot == .floating) {
            w.dock = .floating;
            w.animateTo(clampRectToViewport(w.restore_rect, vp, w.min_w, w.min_h));
            return;
        }
        if (w.dock == .floating) {
            w.restore_rect = w.rect;
        }
        w.dock = slot;
        w.animateTo(viewportSlotRect(vp, slot));
    }

    /// Cascade all visible windows cleanly across the viewport.
    pub fn cascade(self: *WindowManager) void {
        const vp = self.last_viewport;
        if (vp.w < 12 or vp.h < 8) return;
        const win_w: u16 = @max(@min(@as(u16, 48), vp.w -| 8), 24);
        const win_h: u16 = @max(@min(@as(u16, 15), vp.h -| 6), 8);
        var step: u16 = 0;
        for (self.windows[0..self.count]) |*w| {
            w.minimized = false;
            w.dock = .floating;
            const x = @min(2 + step * 5, vp.w -| win_w);
            const y = @min(1 + step * 2, vp.h -| win_h);
            const target = Rect{ .x = x, .y = y, .w = win_w, .h = win_h };
            w.restore_rect = target;
            w.animateTo(target);
            step += 1;
        }
    }

    /// Tile up to 4 visible windows into a clean 2x2 / 2x1 grid (leaving blanks if fewer).
    pub fn tileGrid(self: *WindowManager) void {
        const vp = self.last_viewport;
        if (vp.w < 12 or vp.h < 8) return;
        var vis: [MAX_WINDOWS]usize = undefined;
        var vcount: usize = 0;
        for (self.windows[0..self.count], 0..) |*w, i| {
            w.minimized = false;
            vis[vcount] = i;
            vcount += 1;
        }
        if (vcount == 0) return;
        if (vcount == 1) {
            const w = &self.windows[vis[0]];
            if (w.dock == .floating) w.restore_rect = w.rect;
            w.dock = .left_half;
            w.animateTo(viewportSlotRect(vp, .left_half));
            return;
        }
        if (vcount == 2) {
            const slots = [_]DockSlot{ .left_half, .right_half };
            for (0..2) |k| {
                const w = &self.windows[vis[k]];
                if (w.dock == .floating) w.restore_rect = w.rect;
                w.dock = slots[k];
                w.animateTo(viewportSlotRect(vp, slots[k]));
            }
            return;
        }
        const slots = [_]DockSlot{ .top_left, .top_right, .bottom_left, .bottom_right };
        for (0..@min(vcount, 4)) |k| {
            const w = &self.windows[vis[k]];
            if (w.dock == .floating) w.restore_rect = w.rect;
            w.dock = slots[k];
            w.animateTo(viewportSlotRect(vp, slots[k]));
        }
    }

    /// Handle `Esc` during a drag/resize to cancel and restore the pre-drag geometry.
    pub fn handleKey(self: *WindowManager, key: Key) bool {
        if (key == .escape) {
            switch (self.mode) {
                .dragging => |d| {
                    if (self.findWindow(d.win_id)) |w| {
                        w.dock = d.pre_drag_dock;
                        w.animateTo(d.pre_drag_rect);
                    }
                    self.mode = .idle;
                    self.snap_preview = null;
                    return true;
                },
                .resizing => |r| {
                    if (self.findWindow(r.win_id)) |w| {
                        w.animateTo(r.start_rect);
                    }
                    self.mode = .idle;
                    return true;
                },
                .idle => return false,
            }
        }
        return false;
    }

    /// Handle mouse events in **viewport-local** coordinates (`x in 0..vp.w`, `y in 0..vp.h`).
    pub fn handleMouse(self: *WindowManager, local_x: u16, local_y: u16, ev: MouseEvent) Action {
        const vp = self.last_viewport;
        if (vp.w == 0 or vp.h == 0) return .none;

        switch (self.mode) {
            .dragging => |*d| {
                if (ev.kind == .release) {
                    const win_id = d.win_id;
                    var result: Action = .consumed;
                    if (self.snap_preview) |prev| {
                        switch (prev.target) {
                            .viewport => |slot| {
                                if (self.findWindow(win_id)) |w| {
                                    if (d.pre_drag_dock == .floating) {
                                        w.restore_rect = d.pre_drag_rect;
                                    }
                                    w.dock = slot;
                                    w.animateTo(prev.rect);
                                    result = .{ .snapped = .{ .win_id = win_id, .slot = slot } };
                                }
                            },
                            .window_split => |ws| {
                                if (self.findWindow(win_id)) |w| {
                                    if (d.pre_drag_dock == .floating) {
                                        w.restore_rect = d.pre_drag_rect;
                                    }
                                    w.dock = .split_tile;
                                    w.animateTo(prev.rect);
                                }
                                if (self.findWindow(ws.target_id)) |tw| {
                                    if (tw.dock == .floating) {
                                        tw.restore_rect = tw.rect;
                                    }
                                    tw.dock = .split_tile;
                                    tw.animateTo(ws.partner_rect);
                                }
                                result = .{ .split = .{ .win_id = win_id, .target_id = ws.target_id, .side = ws.side } };
                            },
                        }
                    }
                    self.mode = .idle;
                    self.snap_preview = null;
                    return result;
                }
                if (ev.kind == .drag or ev.kind == .move) {
                    const dist_x = if (local_x >= d.start_mouse_x) local_x - d.start_mouse_x else d.start_mouse_x - local_x;
                    const dist_y = if (local_y >= d.start_mouse_y) local_y - d.start_mouse_y else d.start_mouse_y - local_y;
                    if (self.findWindow(d.win_id)) |w| {
                        // Auto-unsnap docked/maximized window once dragged >2 cells
                        if (!d.unsnapped and w.dock != .floating and (dist_x + dist_y >= 2)) {
                            const rw = @min(w.restore_rect.w, vp.w);
                            const rh = @min(w.restore_rect.h, vp.h);
                            d.offset_x = @as(i32, rw / 2);
                            d.offset_y = 0;
                            d.unsnapped = true;
                            w.dock = .floating;
                            w.rect.w = rw;
                            w.rect.h = rh;
                        }
                        const nx_i = @as(i32, local_x) - d.offset_x;
                        const ny_i = @as(i32, local_y) - d.offset_y;
                        const max_x: i32 = @intCast(vp.w -| w.rect.w);
                        const max_y: i32 = @intCast(vp.h -| w.rect.h);
                        const nx: u16 = @intCast(std.math.clamp(nx_i, 0, max_x));
                        const ny: u16 = @intCast(std.math.clamp(ny_i, 0, max_y));
                        w.setImmediate(.{ .x = nx, .y = ny, .w = w.rect.w, .h = w.rect.h });
                    }
                    self.snap_preview = self.computeSnapPreview(d.win_id, local_x, local_y, vp);
                    return .consumed;
                }
                return .consumed;
            },
            .resizing => |r| {
                if (ev.kind == .release) {
                    self.mode = .idle;
                    return .consumed;
                }
                if (ev.kind == .drag or ev.kind == .move) {
                    if (self.findWindow(r.win_id)) |w| {
                        const dx: i32 = @as(i32, local_x) - @as(i32, r.start_mouse_x);
                        const dy: i32 = @as(i32, local_y) - @as(i32, r.start_mouse_y);
                        const next = applyResize(r.start_rect, r.edge, dx, dy, w.min_w, w.min_h, vp);
                        w.dock = .floating;
                        w.restore_rect = next;
                        w.setImmediate(next);
                    }
                    return .consumed;
                }
                return .consumed;
            },
            .idle => {},
        }

        // Hover tracking when idle
        if (ev.kind == .move) {
            if (self.hitTestWindow(local_x, local_y, null)) |wid| {
                self.hover_win_id = wid;
                if (self.findWindowConst(wid)) |w| {
                    self.hover_edge = detectResizeEdge(w.rect, local_x, local_y);
                    self.hover_btn = detectTitleBtn(w, local_x, local_y);
                }
            } else {
                self.hover_win_id = null;
                self.hover_edge = .none;
                self.hover_btn = .none;
            }
            return .none;
        }

        if (ev.kind == .press and ev.button == .left) {
            const wid = self.hitTestWindow(local_x, local_y, null) orelse return .none;
            self.raise(wid);
            const w = self.findWindow(wid) orelse return .none;

            // 1. Titlebar buttons (─ minimize, □ maximize/restore, × close)
            const btn = detectTitleBtn(w, local_x, local_y);
            switch (btn) {
                .close => {
                    if (w.closable and self.closeWindow(wid)) {
                        return .{ .closed = wid };
                    }
                    return .consumed;
                },
                .maximize => {
                    if (w.dock == .maximized) {
                        w.dock = .floating;
                        w.animateTo(clampRectToViewport(w.restore_rect, vp, w.min_w, w.min_h));
                    } else {
                        if (w.dock == .floating) w.restore_rect = w.rect;
                        w.dock = .maximized;
                        w.animateTo(viewportSlotRect(vp, .maximized));
                    }
                    return .{ .snapped = .{ .win_id = wid, .slot = w.dock } };
                },
                .minimize => {
                    w.minimized = true;
                    if (self.focused_id == wid) {
                        self.focused_id = self.topmostVisibleId(wid);
                    }
                    return .consumed;
                },
                .none => {},
            }

            // 2. 8-way resize edges/corners (check bottom/left/right/corners first;
            //    top border inside titlebar drags unless on corners NW/NE!)
            const edge = detectResizeEdge(w.rect, local_x, local_y);
            if (edge != .none and edge != .n) {
                self.mode = .{ .resizing = .{
                    .win_id = wid,
                    .edge = edge,
                    .start_mouse_x = local_x,
                    .start_mouse_y = local_y,
                    .start_rect = w.rect,
                } };
                return .consumed;
            }

            // 3. Titlebar drag (top border row, excluding NW/NE resize corners & buttons)
            if (local_y == w.rect.y) {
                self.mode = .{ .dragging = .{
                    .win_id = wid,
                    .offset_x = @as(i32, local_x) - @as(i32, w.rect.x),
                    .offset_y = @as(i32, local_y) - @as(i32, w.rect.y),
                    .start_mouse_x = local_x,
                    .start_mouse_y = local_y,
                    .pre_drag_rect = w.rect,
                    .pre_drag_dock = w.dock,
                    .unsnapped = false,
                } };
                return .consumed;
            }

            // Click inside window body -> raised & focused, let caller route to child widget!
            return .{ .focused = wid };
        }

        return .none;
    }

    /// Compute the live snap/split preview target while dragging `drag_id`.
    pub fn computeSnapPreview(self: *const WindowManager, drag_id: u32, mx: u16, my: u16, vp: Rect) ?SnapPreview {
        if (vp.w < 16 or vp.h < 8) return null;

        // 1. Viewport corner & edge zones (allows empty/blank halves & quadrants!)
        const corner_w: u16 = @min(@as(u16, 7), vp.w / 6);
        const corner_h: u16 = @min(@as(u16, 3), vp.h / 5);

        const near_l = mx < corner_w;
        const near_r = mx + corner_w >= vp.w;
        const near_t = my < corner_h;
        const near_b = my + corner_h >= vp.h;

        if (near_l and near_t) {
            return .{ .rect = viewportSlotRect(vp, .top_left), .target = .{ .viewport = .top_left }, .label = DockSlot.top_left.label() };
        }
        if (near_r and near_t) {
            return .{ .rect = viewportSlotRect(vp, .top_right), .target = .{ .viewport = .top_right }, .label = DockSlot.top_right.label() };
        }
        if (near_l and near_b) {
            return .{ .rect = viewportSlotRect(vp, .bottom_left), .target = .{ .viewport = .bottom_left }, .label = DockSlot.bottom_left.label() };
        }
        if (near_r and near_b) {
            return .{ .rect = viewportSlotRect(vp, .bottom_right), .target = .{ .viewport = .bottom_right }, .label = DockSlot.bottom_right.label() };
        }
        if (mx < 3) {
            return .{ .rect = viewportSlotRect(vp, .left_half), .target = .{ .viewport = .left_half }, .label = DockSlot.left_half.label() };
        }
        if (mx + 3 >= vp.w) {
            return .{ .rect = viewportSlotRect(vp, .right_half), .target = .{ .viewport = .right_half }, .label = DockSlot.right_half.label() };
        }
        if (my < 2) {
            return .{ .rect = viewportSlotRect(vp, .maximized), .target = .{ .viewport = .maximized }, .label = DockSlot.maximized.label() };
        }
        if (my + 2 >= vp.h) {
            return .{ .rect = viewportSlotRect(vp, .bottom_half), .target = .{ .viewport = .bottom_half }, .label = DockSlot.bottom_half.label() };
        }

        // 2. Window-on-window split shadow! Hovering over another visible window splits it!
        if (self.hitTestWindow(mx, my, drag_id)) |tid| {
            if (self.findWindowConst(tid)) |tw| {
                if (tw.rect.w >= 24 and tw.rect.h >= 8) {
                    const rx: f32 = @as(f32, @floatFromInt(mx -| tw.rect.x)) / @as(f32, @floatFromInt(@max(tw.rect.w, 1)));
                    const ry: f32 = @as(f32, @floatFromInt(my -| tw.rect.y)) / @as(f32, @floatFromInt(@max(tw.rect.h, 1)));
                    const dl = rx;
                    const dr = 1.0 - rx;
                    const dt = ry;
                    const db = 1.0 - ry;
                    const min_d = @min(@min(dl, dr), @min(dt, db));
                    // Only trigger split shadow when inside the outer 38% band of the target window
                    if (min_d <= 0.38) {
                        const side: SplitSide = if (min_d == dl)
                            .left
                        else if (min_d == dr)
                            .right
                        else if (min_d == dt)
                            .top
                        else
                            .bottom;

                        const split_rects = splitRect(tw.rect, side);
                        if (split_rects.new_rect.w >= 12 and split_rects.new_rect.h >= 5) {
                            return .{
                                .rect = split_rects.new_rect,
                                .target = .{ .window_split = .{
                                    .target_id = tid,
                                    .side = side,
                                    .partner_rect = split_rects.partner_rect,
                                } },
                                .label = side.label(),
                            };
                        }
                    }
                }
            }
        }

        return null;
    }

    pub fn localWidget(self: *WindowManager) LocalWidgetVTable {
        return .{
            .ptr = @ptrCast(self),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
            .renderWithPositionsFn = renderWithPositions,
        };
    }

    pub fn node(self: *WindowManager) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    fn getPreferredWidth(_: *anyopaque) u16 {
        return 60;
    }

    fn getPreferredHeight(_: *anyopaque, _: u16) u16 {
        return 20;
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const res = try renderWithPositions(ptr, size, allocator);
        allocator.free(res.widget_positions);
        return res.commands;
    }

    fn renderWithPositions(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) !layout.RenderResult {
        const self: *WindowManager = @ptrCast(@alignCast(ptr));
        self.last_viewport = .{ .x = 0, .y = 0, .w = size.w, .h = size.h };

        var cmds: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer cmds.deinit(allocator);
        var positions: std.ArrayListUnmanaged(layout.WidgetPosition) = .empty;
        errdefer positions.deinit(allocator);

        if (size.w < 4 or size.h < 4) {
            return .{
                .commands = try cmds.toOwnedSlice(allocator),
                .widget_positions = try positions.toOwnedSlice(allocator),
            };
        }

        // Register self so HitMap gives us exact viewport origin!
        try positions.append(allocator, .{
            .widget_ptr = @ptrCast(self),
            .bounds = .{ .x = 0, .y = 0, .w = size.w, .h = size.h },
        });

        var order: [MAX_WINDOWS]usize = undefined;
        const n = self.sortedIndices(&order);

        const dragging_id: ?u32 = switch (self.mode) {
            .dragging => |d| d.win_id,
            else => null,
        };

        // 1. Render all non-dragged visible windows back-to-front by Z-order
        for (order[0..n]) |idx| {
            const w = &self.windows[idx];
            if (w.minimized) continue;
            if (dragging_id != null and w.id == dragging_id.?) continue;
            try self.renderWindow(&cmds, &positions, w, size, allocator);
        }

        // 2. Render live Snap / Split Shadow preview OVER existing windows (under dragged window!)
        if (self.snap_preview) |prev| {
            try self.renderSnapPreview(&cmds, prev, size, allocator);
        }

        // 3. Render dragged window on top so you see it floating over the snap shadow!
        if (dragging_id) |did| {
            if (self.findWindowConst(did)) |dw| {
                if (!dw.minimized) {
                    try self.renderWindow(&cmds, &positions, dw, size, allocator);
                }
            }
        }

        return .{
            .commands = try cmds.toOwnedSlice(allocator),
            .widget_positions = try positions.toOwnedSlice(allocator),
        };
    }

    fn renderWindow(
        self: *const WindowManager,
        cmds: *std.ArrayListUnmanaged(DrawCommand),
        positions: *std.ArrayListUnmanaged(layout.WidgetPosition),
        w: *const FloatingWindow,
        vp_size: LayoutSize,
        allocator: Allocator,
    ) !void {
        const vp = Rect{ .x = 0, .y = 0, .w = vp_size.w, .h = vp_size.h };
        const r = clampRectToViewport(w.rect, vp, 4, 3);
        if (r.w < 4 or r.h < 3) return;

        // Backdrop: frosted glass OR solid opaque surface
        if (w.translucent) {
            try cmds.append(allocator, .{ .tint_rect = .{
                .x = r.x,
                .y = r.y,
                .width = r.w,
                .height = r.h,
                .color = w.backdrop_color,
                .alpha = w.backdrop_opacity,
                .clear_glyphs = true,
            } });
            try cmds.append(allocator, .{ .set_preserve_bg = true });
        } else {
            try cmds.append(allocator, .{ .set_style = .{ .bg = .{ .rgb = self.opaque_bg } } });
            const spaces = try allocator.alloc(u8, r.w);
            @memset(spaces, ' ');
            var row: u16 = 0;
            while (row < r.h) : (row += 1) {
                try cmds.append(allocator, .{ .move_cursor = .{ .x = r.x, .y = r.y + row } });
                try cmds.append(allocator, .{ .draw_text = .{ .text = spaces } });
            }
            try cmds.append(allocator, .reset_attributes);
            try cmds.append(allocator, .{ .set_preserve_bg = true });
        }

        const is_focused = (self.focused_id == w.id);
        const is_hovered = (self.hover_win_id == w.id);
        const b_style = if (is_focused) self.focused_border_style else self.border_style;
        const t_style = if (is_focused) self.focused_title_style else self.title_style;

        // Top border: ╭─ Title ───────── ─ □ × ╮
        try cmds.append(allocator, .{ .move_cursor = .{ .x = r.x, .y = r.y } });
        const nw_style = if (is_hovered and self.hover_edge == .nw) self.hover_edge_style else b_style;
        try cmds.append(allocator, .{ .set_style = nw_style });
        try cmds.append(allocator, .{ .draw_text = .{ .text = "╭" } });

        const btns_w: u16 = if (r.w >= 14) (if (w.closable) @as(u16, 7) else @as(u16, 5)) else 0;
        const inner_w: u16 = r.w - 2;
        const title_avail: u16 = inner_w -| btns_w;

        var used_cols: u16 = 0;
        if (title_avail >= 4 and w.title.len > 0) {
            try cmds.append(allocator, .{ .set_style = b_style });
            try cmds.append(allocator, .{ .draw_text = .{ .text = "─ " } });
            const max_title_cols: usize = title_avail -| 3;
            const shown = sliceToCols(w.title, max_title_cols);
            try cmds.append(allocator, .{ .set_style = t_style });
            try cmds.append(allocator, .{ .draw_text = .{ .text = shown.slice } });
            try cmds.append(allocator, .{ .set_style = b_style });
            try cmds.append(allocator, .{ .draw_text = .{ .text = " " } });
            used_cols = @intCast(@min(@as(usize, inner_w), 2 + shown.cols + 1));
        }

        const fill_w: u16 = (inner_w -| btns_w) -| used_cols;
        if (fill_w > 0) {
            try cmds.append(allocator, .{ .set_style = b_style });
            try appendRepeated(cmds, allocator, "─", fill_w);
        }

        // Titlebar action buttons: " ─ □ × "
        if (btns_w > 0) {
            try cmds.append(allocator, .{ .set_style = b_style });
            try cmds.append(allocator, .{ .draw_text = .{ .text = " " } });
            try cmds.append(allocator, .{ .set_style = if (is_hovered and self.hover_btn == .minimize) self.hover_edge_style else b_style });
            try cmds.append(allocator, .{ .draw_text = .{ .text = "─" } });
            try cmds.append(allocator, .{ .set_style = b_style });
            try cmds.append(allocator, .{ .draw_text = .{ .text = " " } });
            try cmds.append(allocator, .{ .set_style = if (is_hovered and self.hover_btn == .maximize) self.hover_edge_style else b_style });
            try cmds.append(allocator, .{ .draw_text = .{ .text = if (w.dock == .maximized) "❐" else "□" } });
            if (w.closable) {
                try cmds.append(allocator, .{ .set_style = b_style });
                try cmds.append(allocator, .{ .draw_text = .{ .text = " " } });
                try cmds.append(allocator, .{ .set_style = if (is_hovered and self.hover_btn == .close) Style{ .fg = .{ .rgb = 0xFF6B6B }, .bold = true } else b_style });
                try cmds.append(allocator, .{ .draw_text = .{ .text = "×" } });
            }
            try cmds.append(allocator, .{ .set_style = b_style });
            try cmds.append(allocator, .{ .draw_text = .{ .text = " " } });
        }

        const ne_style = if (is_hovered and self.hover_edge == .ne) self.hover_edge_style else b_style;
        try cmds.append(allocator, .{ .set_style = ne_style });
        try cmds.append(allocator, .{ .draw_text = .{ .text = "╮" } });

        // Side borders
        const l_style = if (is_hovered and self.hover_edge == .w) self.hover_edge_style else b_style;
        const r_style = if (is_hovered and self.hover_edge == .e) self.hover_edge_style else b_style;
        var y: u16 = 1;
        while (y < r.h - 1) : (y += 1) {
            try cmds.append(allocator, .{ .move_cursor = .{ .x = r.x, .y = r.y + y } });
            try cmds.append(allocator, .{ .set_style = l_style });
            try cmds.append(allocator, .{ .draw_text = .{ .text = "│" } });
            try cmds.append(allocator, .{ .move_cursor = .{ .x = r.x + r.w - 1, .y = r.y + y } });
            try cmds.append(allocator, .{ .set_style = r_style });
            try cmds.append(allocator, .{ .draw_text = .{ .text = "│" } });
        }

        // Bottom border with crisp SE resize corner highlight
        try cmds.append(allocator, .{ .move_cursor = .{ .x = r.x, .y = r.y + r.h - 1 } });
        try cmds.append(allocator, .{ .set_style = if (is_hovered and self.hover_edge == .sw) self.hover_edge_style else b_style });
        try cmds.append(allocator, .{ .draw_text = .{ .text = "╰" } });
        try cmds.append(allocator, .{ .set_style = if (is_hovered and self.hover_edge == .s) self.hover_edge_style else b_style });
        try appendRepeated(cmds, allocator, "─", inner_w);
        try cmds.append(allocator, .{ .set_style = if (is_hovered and self.hover_edge == .se) self.hover_edge_style else b_style });
        try cmds.append(allocator, .{ .draw_text = .{ .text = if (is_hovered and self.hover_edge == .se) "◢" else "╯" } });
        try cmds.append(allocator, .reset_attributes);

        // Render bound child content inside `contentRect()`
        const inner = Rect{ .x = r.x + 1, .y = r.y + 1, .w = r.w - 2, .h = r.h - 2 };
        if (inner.w > 0 and inner.h > 0) {
            for (self.bindings) |b| {
                if (b.id == w.id) {
                    const sub = try layout.renderTreeWithPositions(b.content, inner, allocator);
                    defer allocator.free(sub.commands);
                    defer allocator.free(sub.widget_positions);
                    const clipped = try layout.clipCommands(sub.commands, inner, allocator);
                    defer allocator.free(clipped);
                    try cmds.appendSlice(allocator, clipped);
                    try positions.appendSlice(allocator, sub.widget_positions);
                    break;
                }
            }
        }

        try cmds.append(allocator, .{ .set_preserve_bg = false });
    }

    fn renderSnapPreview(
        self: *const WindowManager,
        cmds: *std.ArrayListUnmanaged(DrawCommand),
        prev: SnapPreview,
        vp_size: LayoutSize,
        allocator: Allocator,
    ) !void {
        const vp = Rect{ .x = 0, .y = 0, .w = vp_size.w, .h = vp_size.h };
        const r = prev.rect.intersect(vp);
        if (r.w < 4 or r.h < 3) return;

        // Glowing translucent accent shadow over the target quadrant / split half!
        try cmds.append(allocator, .{ .tint_rect = .{
            .x = r.x,
            .y = r.y,
            .width = r.w,
            .height = r.h,
            .color = self.preview_color,
            .alpha = 0.28,
            .clear_glyphs = false,
        } });
        try cmds.append(allocator, .{ .set_preserve_bg = true });
        try cmds.append(allocator, .{ .set_style = self.preview_border_style });

        // Dashed rounded preview frame: ╭╌ Label ╌╌╮
        const inner_w: u16 = r.w - 2;
        try cmds.append(allocator, .{ .move_cursor = .{ .x = r.x, .y = r.y } });
        try cmds.append(allocator, .{ .draw_text = .{ .text = "╭" } });
        if (inner_w >= 4 and prev.label.len > 0) {
            try cmds.append(allocator, .{ .draw_text = .{ .text = "╌ " } });
            const shown = sliceToCols(prev.label, inner_w -| 3);
            try cmds.append(allocator, .{ .draw_text = .{ .text = shown.slice } });
            try cmds.append(allocator, .{ .draw_text = .{ .text = " " } });
            const rem = inner_w -| @as(u16, @intCast(2 + shown.cols + 1));
            if (rem > 0) try appendRepeated(cmds, allocator, "╌", rem);
        } else {
            try appendRepeated(cmds, allocator, "╌", inner_w);
        }
        try cmds.append(allocator, .{ .draw_text = .{ .text = "╮" } });

        var y: u16 = 1;
        while (y < r.h - 1) : (y += 1) {
            try cmds.append(allocator, .{ .move_cursor = .{ .x = r.x, .y = r.y + y } });
            try cmds.append(allocator, .{ .draw_text = .{ .text = "┆" } });
            try cmds.append(allocator, .{ .move_cursor = .{ .x = r.x + r.w - 1, .y = r.y + y } });
            try cmds.append(allocator, .{ .draw_text = .{ .text = "┆" } });
        }

        try cmds.append(allocator, .{ .move_cursor = .{ .x = r.x, .y = r.y + r.h - 1 } });
        try cmds.append(allocator, .{ .draw_text = .{ .text = "╰" } });
        try appendRepeated(cmds, allocator, "╌", inner_w);
        try cmds.append(allocator, .{ .draw_text = .{ .text = "╯" } });
        try cmds.append(allocator, .reset_attributes);
        try cmds.append(allocator, .{ .set_preserve_bg = false });
    }

    // ── Geometry & Hit-Testing Helpers ──────────────────────────────────────

    fn sortedIndices(self: *const WindowManager, out: *[MAX_WINDOWS]usize) usize {
        const n = self.count;
        for (0..n) |i| out[i] = i;
        // Insertion sort by z_order ascending (n <= 16)
        var i: usize = 1;
        while (i < n) : (i += 1) {
            const key = out[i];
            var j = i;
            while (j > 0 and self.windows[out[j - 1]].z_order > self.windows[key].z_order) : (j -= 1) {
                out[j] = out[j - 1];
            }
            out[j] = key;
        }
        return n;
    }

    fn topmostVisibleId(self: *const WindowManager, exclude: ?u32) ?u32 {
        var best_id: ?u32 = null;
        var best_z: u32 = 0;
        for (self.windows[0..self.count]) |w| {
            if (w.minimized) continue;
            if (exclude != null and w.id == exclude.?) continue;
            if (best_id == null or w.z_order >= best_z) {
                best_id = w.id;
                best_z = w.z_order;
            }
        }
        return best_id;
    }

    pub fn hitTestWindow(self: *const WindowManager, x: u16, y: u16, exclude: ?u32) ?u32 {
        var best_id: ?u32 = null;
        var best_z: u32 = 0;
        for (self.windows[0..self.count]) |w| {
            if (w.minimized) continue;
            if (exclude != null and w.id == exclude.?) continue;
            if (x >= w.rect.x and x < w.rect.x +| w.rect.w and
                y >= w.rect.y and y < w.rect.y +| w.rect.h)
            {
                if (best_id == null or w.z_order >= best_z) {
                    best_id = w.id;
                    best_z = w.z_order;
                }
            }
        }
        return best_id;
    }

    fn detectResizeEdge(r: Rect, x: u16, y: u16) ResizeEdge {
        if (r.w < 4 or r.h < 3) return .none;
        const on_l = (x == r.x);
        const on_r = (x == r.x + r.w - 1);
        const on_t = (y == r.y);
        const on_b = (y == r.y + r.h - 1);
        if (on_b and on_r) return .se;
        if (on_b and on_l) return .sw;
        if (on_t and on_r) return .ne;
        if (on_t and on_l) return .nw;
        if (on_b) return .s;
        if (on_r) return .e;
        if (on_l) return .w;
        if (on_t) return .n;
        return .none;
    }

    fn detectTitleBtn(w: *const FloatingWindow, x: u16, y: u16) TitleBtn {
        if (y != w.rect.y or w.rect.w < 14) return .none;
        const right = w.rect.x + w.rect.w - 1;
        if (w.closable) {
            // "... ─ □ × ╮" -> × at right-2, □ at right-4, ─ at right-6
            if (x == right - 2) return .close;
            if (x == right - 4) return .maximize;
            if (x == right - 6) return .minimize;
        } else {
            // "... ─ □ ╮" -> □ at right-2, ─ at right-4
            if (x == right - 2) return .maximize;
            if (x == right - 4) return .minimize;
        }
        return .none;
    }

    pub fn viewportSlotRect(vp: Rect, slot: DockSlot) Rect {
        const half_w: u16 = vp.w / 2;
        const right_w: u16 = vp.w - half_w;
        const half_h: u16 = vp.h / 2;
        const bot_h: u16 = vp.h - half_h;
        return switch (slot) {
            .maximized, .floating, .split_tile => .{ .x = 0, .y = 0, .w = vp.w, .h = vp.h },
            .left_half => .{ .x = 0, .y = 0, .w = half_w, .h = vp.h },
            .right_half => .{ .x = half_w, .y = 0, .w = right_w, .h = vp.h },
            .top_half => .{ .x = 0, .y = 0, .w = vp.w, .h = half_h },
            .bottom_half => .{ .x = 0, .y = half_h, .w = vp.w, .h = bot_h },
            .top_left => .{ .x = 0, .y = 0, .w = half_w, .h = half_h },
            .top_right => .{ .x = half_w, .y = 0, .w = right_w, .h = half_h },
            .bottom_left => .{ .x = 0, .y = half_h, .w = half_w, .h = bot_h },
            .bottom_right => .{ .x = half_w, .y = half_h, .w = right_w, .h = bot_h },
        };
    }

    pub fn splitRect(base: Rect, side: SplitSide) struct { new_rect: Rect, partner_rect: Rect } {
        const half_w = base.w / 2;
        const rem_w = base.w - half_w;
        const half_h = base.h / 2;
        const rem_h = base.h - half_h;
        return switch (side) {
            .left => .{
                .new_rect = .{ .x = base.x, .y = base.y, .w = half_w, .h = base.h },
                .partner_rect = .{ .x = base.x + half_w, .y = base.y, .w = rem_w, .h = base.h },
            },
            .right => .{
                .new_rect = .{ .x = base.x + half_w, .y = base.y, .w = rem_w, .h = base.h },
                .partner_rect = .{ .x = base.x, .y = base.y, .w = half_w, .h = base.h },
            },
            .top => .{
                .new_rect = .{ .x = base.x, .y = base.y, .w = base.w, .h = half_h },
                .partner_rect = .{ .x = base.x, .y = base.y + half_h, .w = base.w, .h = rem_h },
            },
            .bottom => .{
                .new_rect = .{ .x = base.x, .y = base.y + half_h, .w = base.w, .h = rem_h },
                .partner_rect = .{ .x = base.x, .y = base.y, .w = base.w, .h = half_h },
            },
        };
    }

    fn applyResize(start: Rect, edge: ResizeEdge, dx: i32, dy: i32, min_w: u16, min_h: u16, vp: Rect) Rect {
        var x0: i32 = start.x;
        var y0: i32 = start.y;
        var x1: i32 = @as(i32, start.x) + @as(i32, start.w);
        var y1: i32 = @as(i32, start.y) + @as(i32, start.h);
        const vp_w: i32 = vp.w;
        const vp_h: i32 = vp.h;
        const mw: i32 = @min(@as(i32, min_w), vp_w);
        const mh: i32 = @min(@as(i32, min_h), vp_h);

        switch (edge) {
            .e, .ne, .se => x1 = std.math.clamp(x1 + dx, x0 + mw, vp_w),
            else => {},
        }
        switch (edge) {
            .w, .nw, .sw => x0 = std.math.clamp(x0 + dx, 0, x1 - mw),
            else => {},
        }
        switch (edge) {
            .s, .se, .sw => y1 = std.math.clamp(y1 + dy, y0 + mh, vp_h),
            else => {},
        }
        switch (edge) {
            .n, .ne, .nw => y0 = std.math.clamp(y0 + dy, 0, y1 - mh),
            else => {},
        }

        return .{
            .x = @intCast(x0),
            .y = @intCast(y0),
            .w = @intCast(@max(x1 - x0, 1)),
            .h = @intCast(@max(y1 - y0, 1)),
        };
    }

    fn clampRectToViewport(r: Rect, vp: Rect, min_w: u16, min_h: u16) Rect {
        if (vp.w == 0 or vp.h == 0) return .{ .x = 0, .y = 0, .w = 0, .h = 0 };
        const w = std.math.clamp(r.w, @min(min_w, vp.w), vp.w);
        const h = std.math.clamp(r.h, @min(min_h, vp.h), vp.h);
        const x = @min(r.x, vp.w -| w);
        const y = @min(r.y, vp.h -| h);
        return .{ .x = x, .y = y, .w = w, .h = h };
    }

    fn lerpRect(a: Rect, b: Rect, t: f32) Rect {
        const ax: f32 = @floatFromInt(a.x);
        const ay: f32 = @floatFromInt(a.y);
        const aw: f32 = @floatFromInt(a.w);
        const ah: f32 = @floatFromInt(a.h);
        const bx: f32 = @floatFromInt(b.x);
        const by: f32 = @floatFromInt(b.y);
        const bw: f32 = @floatFromInt(b.w);
        const bh: f32 = @floatFromInt(b.h);
        return .{
            .x = @intFromFloat(@round(ax + (bx - ax) * t)),
            .y = @intFromFloat(@round(ay + (by - ay) * t)),
            .w = @intFromFloat(@round(@max(1.0, aw + (bw - aw) * t))),
            .h = @intFromFloat(@round(@max(1.0, ah + (bh - ah) * t))),
        };
    }

    fn sliceToCols(text: []const u8, max_cols: usize) struct { slice: []const u8, cols: usize } {
        var i: usize = 0;
        var cols: usize = 0;
        while (i < text.len) {
            const len = std.unicode.utf8ByteSequenceLength(text[i]) catch 1;
            const end = @min(i + len, text.len);
            const cp = std.unicode.utf8Decode(text[i..end]) catch text[i];
            const cw: usize = @intCast(@max(unicode.codePointWidth(cp), 0));
            if (cols + cw > max_cols) break;
            cols += cw;
            i = end;
        }
        return .{ .slice = text[0..i], .cols = cols };
    }

    fn appendRepeated(
        cmds: *std.ArrayListUnmanaged(DrawCommand),
        allocator: Allocator,
        glyph: []const u8,
        count: u16,
    ) !void {
        if (count == 0) return;
        const buf = try allocator.alloc(u8, glyph.len * count);
        var i: usize = 0;
        while (i < count) : (i += 1) {
            @memcpy(buf[i * glyph.len ..][0..glyph.len], glyph);
        }
        try cmds.append(allocator, .{ .draw_text = .{ .text = buf } });
    }
};

// ─────────────────────────────────────────────────────────────
// Unit Tests
// ─────────────────────────────────────────────────────────────

test "WindowManager: Z-order, titlebar drag, Esc cancel, and 8-way resize" {
    var wm = WindowManager.init();
    wm.last_viewport = .{ .x = 0, .y = 0, .w = 100, .h = 40 };

    const id1 = wm.addWindow("Win 1", .{ .x = 4, .y = 4, .w = 30, .h = 12 }, .{}).?;
    const id2 = wm.addWindow("Win 2", .{ .x = 12, .y = 6, .w = 30, .h = 12 }, .{}).?;
    try std.testing.expectEqual(@as(?u32, id2), wm.focused_id);

    // Clicking Win 1 outside Win 2 raises Win 1 to top
    const act = wm.handleMouse(6, 5, .{ .x = 6, .y = 5, .button = .left, .kind = .press });
    try std.testing.expectEqual(Action{ .focused = id1 }, act);
    try std.testing.expectEqual(@as(?u32, id1), wm.focused_id);

    // Drag Win 1 by titlebar, then press Esc -> cancels and eases back to original rect
    _ = wm.handleMouse(10, 4, .{ .x = 10, .y = 4, .button = .left, .kind = .press });
    _ = wm.handleMouse(25, 10, .{ .x = 25, .y = 10, .button = .left, .kind = .drag });
    try std.testing.expectEqual(@as(u16, 19), wm.findWindow(id1).?.rect.x);
    try std.testing.expect(wm.handleKey(.escape));
    try std.testing.expect(!wm.isDraggingOrResizing());
    _ = wm.tick(0.25);
    try std.testing.expectEqual(@as(u16, 4), wm.findWindow(id1).?.rect.x);

    // Resize Win 1 from SE corner (x=33, y=15) -> +10 cols, +4 rows
    _ = wm.handleMouse(33, 15, .{ .x = 33, .y = 15, .button = .left, .kind = .press });
    _ = wm.handleMouse(43, 19, .{ .x = 43, .y = 19, .button = .left, .kind = .drag });
    _ = wm.handleMouse(43, 19, .{ .x = 43, .y = 19, .button = .left, .kind = .release });
    try std.testing.expectEqual(@as(u16, 40), wm.findWindow(id1).?.rect.w);
    try std.testing.expectEqual(@as(u16, 16), wm.findWindow(id1).?.rect.h);
}

test "WindowManager: viewport snap zones + window-on-window split shadow + smooth ease" {
    var wm = WindowManager.init();
    wm.last_viewport = .{ .x = 0, .y = 0, .w = 100, .h = 40 };

    const id1 = wm.addWindow("Shell", .{ .x = 10, .y = 5, .w = 36, .h = 14 }, .{}).?;
    const id2 = wm.addWindow("Notes", .{ .x = 50, .y = 10, .w = 36, .h = 14 }, .{}).?;

    // Drag Shell to left edge -> previews Left Half (leaving right half blank!)
    _ = wm.handleMouse(18, 5, .{ .x = 18, .y = 5, .button = .left, .kind = .press });
    _ = wm.handleMouse(1, 20, .{ .x = 1, .y = 20, .button = .left, .kind = .drag });
    try std.testing.expect(wm.snap_preview != null);
    try std.testing.expectEqual(@as(u16, 50), wm.snap_preview.?.rect.w);
    try std.testing.expectEqual(@as(u16, 40), wm.snap_preview.?.rect.h);
    const snap_act = wm.handleMouse(1, 20, .{ .x = 1, .y = 20, .button = .left, .kind = .release });
    try std.testing.expectEqual(Action{ .snapped = .{ .win_id = id1, .slot = .left_half } }, snap_act);
    _ = wm.tick(0.25);
    try std.testing.expectEqual(@as(u16, 0), wm.findWindow(id1).?.rect.x);
    try std.testing.expectEqual(@as(u16, 50), wm.findWindow(id1).?.rect.w);

    // Drag Notes over bottom band of Shell -> triggers Split Bottom shadow on Shell!
    _ = wm.handleMouse(60, 10, .{ .x = 60, .y = 10, .button = .left, .kind = .press });
    _ = wm.handleMouse(25, 34, .{ .x = 25, .y = 34, .button = .left, .kind = .drag });
    try std.testing.expect(wm.snap_preview != null);
    try std.testing.expectEqualStrings("Split Bottom", wm.snap_preview.?.label);
    const split_act = wm.handleMouse(25, 34, .{ .x = 25, .y = 34, .button = .left, .kind = .release });
    try std.testing.expectEqual(Action{ .split = .{ .win_id = id2, .target_id = id1, .side = .bottom } }, split_act);
    _ = wm.tick(0.25);
    // Shell shrank to top half (0..20), Notes snapped to bottom half (20..40)!
    try std.testing.expectEqual(@as(u16, 20), wm.findWindow(id1).?.rect.h);
    try std.testing.expectEqual(@as(u16, 20), wm.findWindow(id2).?.rect.y);
    try std.testing.expectEqual(@as(u16, 20), wm.findWindow(id2).?.rect.h);
}
