//! Stage 2 & 3 Hot Reload — Handmade-Hero-style C-ABI `.dylib` bridge for TEA apps.
//!
//! Any Phosphor TEA `Module` becomes a hot-reloadable dynamic library in 4 lines:
//! ```zig
//! const phosphor = @import("phosphor");
//! const my_app = @import("my_app.zig");
//! comptime {
//!     phosphor.HotApp(my_app).exportSymbols();
//! }
//! ```
//!
//! The host (`phosphor-hot`) owns the terminal, `thermite.Renderer`, raw mode,
//! `SIGWINCH`, and input thread — it never leaves alt screen on reload. Between
//! frames, it swaps the `.dylib` via `std.DynLib` in <1ms, preserving state via
//! ZON `Snapshot` (or `HostEvent` log replay for Stage 3 time-travel debugging).
const std = @import("std");
const Allocator = std.mem.Allocator;
const thermite = @import("thermite");
const layout_mod = @import("layout.zig");
const effect_mod = @import("effect.zig");
const subs_mod = @import("subs.zig");
const render_commands = @import("render_commands.zig");
const app_mod = @import("app.zig");
const hit_test = @import("hit_test.zig");
const session_mod = @import("session.zig");
const unicode = @import("unicode");

pub const ABI_VERSION: u32 = 2;

pub const SUB_KEYBOARD: u8 = 1 << 0;
pub const SUB_MOUSE: u8 = 1 << 1;
pub const SUB_ANIMATION: u8 = 1 << 2;
pub const SUB_RESIZE: u8 = 1 << 3;

/// C-ABI cell matching `thermite.Cell` layout.
pub const HostCell = extern struct {
    ch: u32 = ' ',
    fg: u32 = thermite.DEFAULT_COLOR,
    bg: u32 = thermite.DEFAULT_COLOR,
    attrs: u8 = 0,
    combining_len: u8 = 0,
    combining: [thermite.Cell.MAX_COMBINING]u16 = .{ 0, 0, 0, 0, 0, 0 },
};

/// C-ABI frame buffer owned by the host and filled by the guest `.dylib`.
pub const HostFrame = extern struct {
    width: u16,
    height: u16,
    cells: [*]HostCell,
    cursor_visible: bool = false,
    cursor_x: u16 = 0,
    cursor_y: u16 = 0,
};

pub const HostEventKind = enum(u8) {
    key = 0,
    mouse = 1,
    resize = 2,
    tick = 3,
};

pub const HostKeyTag = enum(u8) {
    char = 0,
    enter,
    backspace,
    delete,
    tab,
    escape,
    insert,
    up,
    down,
    left,
    right,
    home,
    end,
    page_up,
    page_down,
    f,
    ctrl_a,
    ctrl_b,
    ctrl_c,
    ctrl_d,
    ctrl_e,
    ctrl_f,
    ctrl_g,
    ctrl_h,
    ctrl_i,
    ctrl_j,
    ctrl_k,
    ctrl_l,
    ctrl_m,
    ctrl_n,
    ctrl_o,
    ctrl_p,
    ctrl_q,
    ctrl_r,
    ctrl_s,
    ctrl_t,
    ctrl_u,
    ctrl_v,
    ctrl_w,
    ctrl_x,
    ctrl_y,
    ctrl_z,
    ctrl_left,
    ctrl_right,
    ctrl_up,
    ctrl_down,
    ctrl_home,
    ctrl_end,
    alt,
    alt_enter,
    shift_enter,
    shift_tab,
    unknown,
    paste_start,
    paste_end,
};

/// C-ABI input/system event — also directly recordable for Stage 3 Time-Travel Debugging.
pub const HostEvent = extern struct {
    kind: HostEventKind,
    // Key payload
    key_tag: HostKeyTag = .unknown,
    key_value: u32 = 0,
    // Mouse payload
    mouse_x: u16 = 0,
    mouse_y: u16 = 0,
    mouse_button: u8 = 0,
    mouse_kind: u8 = 0,
    mouse_mods: u8 = 0,
    // Resize payload
    resize_w: u32 = 0,
    resize_h: u32 = 0,
    // Tick payload
    tick_dt: f32 = 0.0,

    pub fn fromKey(k: thermite.Key) HostEvent {
        var ev = HostEvent{ .kind = .key };
        switch (k) {
            .char => |cp| {
                ev.key_tag = .char;
                ev.key_value = cp;
            },
            .f => |n| {
                ev.key_tag = .f;
                ev.key_value = n;
            },
            .unknown => |b| {
                ev.key_tag = .unknown;
                ev.key_value = b;
            },
            .enter => ev.key_tag = .enter,
            .backspace => ev.key_tag = .backspace,
            .delete => ev.key_tag = .delete,
            .tab => ev.key_tag = .tab,
            .escape => ev.key_tag = .escape,
            .insert => ev.key_tag = .insert,
            .up => ev.key_tag = .up,
            .down => ev.key_tag = .down,
            .left => ev.key_tag = .left,
            .right => ev.key_tag = .right,
            .home => ev.key_tag = .home,
            .end => ev.key_tag = .end,
            .page_up => ev.key_tag = .page_up,
            .page_down => ev.key_tag = .page_down,
            .ctrl_a => ev.key_tag = .ctrl_a,
            .ctrl_b => ev.key_tag = .ctrl_b,
            .ctrl_c => ev.key_tag = .ctrl_c,
            .ctrl_d => ev.key_tag = .ctrl_d,
            .ctrl_e => ev.key_tag = .ctrl_e,
            .ctrl_f => ev.key_tag = .ctrl_f,
            .ctrl_g => ev.key_tag = .ctrl_g,
            .ctrl_h => ev.key_tag = .ctrl_h,
            .ctrl_i => ev.key_tag = .ctrl_i,
            .ctrl_j => ev.key_tag = .ctrl_j,
            .ctrl_k => ev.key_tag = .ctrl_k,
            .ctrl_l => ev.key_tag = .ctrl_l,
            .ctrl_m => ev.key_tag = .ctrl_m,
            .ctrl_n => ev.key_tag = .ctrl_n,
            .ctrl_o => ev.key_tag = .ctrl_o,
            .ctrl_p => ev.key_tag = .ctrl_p,
            .ctrl_q => ev.key_tag = .ctrl_q,
            .ctrl_r => ev.key_tag = .ctrl_r,
            .ctrl_s => ev.key_tag = .ctrl_s,
            .ctrl_t => ev.key_tag = .ctrl_t,
            .ctrl_u => ev.key_tag = .ctrl_u,
            .ctrl_v => ev.key_tag = .ctrl_v,
            .ctrl_w => ev.key_tag = .ctrl_w,
            .ctrl_x => ev.key_tag = .ctrl_x,
            .ctrl_y => ev.key_tag = .ctrl_y,
            .ctrl_z => ev.key_tag = .ctrl_z,
            .ctrl_left => ev.key_tag = .ctrl_left,
            .ctrl_right => ev.key_tag = .ctrl_right,
            .ctrl_up => ev.key_tag = .ctrl_up,
            .ctrl_down => ev.key_tag = .ctrl_down,
            .ctrl_home => ev.key_tag = .ctrl_home,
            .ctrl_end => ev.key_tag = .ctrl_end,
            .alt => |cp| {
                ev.key_tag = .alt;
                ev.key_value = cp;
            },
            .alt_enter => ev.key_tag = .alt_enter,
            .shift_enter => ev.key_tag = .shift_enter,
            .shift_tab => ev.key_tag = .shift_tab,
            .paste_start => ev.key_tag = .paste_start,
            .paste_end => ev.key_tag = .paste_end,
        }
        return ev;
    }

    pub fn toKey(self: HostEvent) thermite.Key {
        return switch (self.key_tag) {
            .char => .{ .char = @intCast(self.key_value) },
            .f => .{ .f = @intCast(self.key_value) },
            .unknown => .{ .unknown = @intCast(self.key_value & 0xFF) },
            .enter => .enter,
            .backspace => .backspace,
            .delete => .delete,
            .tab => .tab,
            .escape => .escape,
            .insert => .insert,
            .up => .up,
            .down => .down,
            .left => .left,
            .right => .right,
            .home => .home,
            .end => .end,
            .page_up => .page_up,
            .page_down => .page_down,
            .ctrl_a => .ctrl_a,
            .ctrl_b => .ctrl_b,
            .ctrl_c => .ctrl_c,
            .ctrl_d => .ctrl_d,
            .ctrl_e => .ctrl_e,
            .ctrl_f => .ctrl_f,
            .ctrl_g => .ctrl_g,
            .ctrl_h => .ctrl_h,
            .ctrl_i => .ctrl_i,
            .ctrl_j => .ctrl_j,
            .ctrl_k => .ctrl_k,
            .ctrl_l => .ctrl_l,
            .ctrl_m => .ctrl_m,
            .ctrl_n => .ctrl_n,
            .ctrl_o => .ctrl_o,
            .ctrl_p => .ctrl_p,
            .ctrl_q => .ctrl_q,
            .ctrl_r => .ctrl_r,
            .ctrl_s => .ctrl_s,
            .ctrl_t => .ctrl_t,
            .ctrl_u => .ctrl_u,
            .ctrl_v => .ctrl_v,
            .ctrl_w => .ctrl_w,
            .ctrl_x => .ctrl_x,
            .ctrl_y => .ctrl_y,
            .ctrl_z => .ctrl_z,
            .ctrl_left => .ctrl_left,
            .ctrl_right => .ctrl_right,
            .ctrl_up => .ctrl_up,
            .ctrl_down => .ctrl_down,
            .ctrl_home => .ctrl_home,
            .ctrl_end => .ctrl_end,
            .alt => .{ .alt = @intCast(self.key_value) },
            .alt_enter => .alt_enter,
            .shift_enter => .shift_enter,
            .shift_tab => .shift_tab,
            .paste_start => .paste_start,
            .paste_end => .paste_end,
        };
    }

    pub fn fromMouse(m: thermite.MouseEvent) HostEvent {
        return .{
            .kind = .mouse,
            .mouse_x = m.x,
            .mouse_y = m.y,
            .mouse_button = @intFromEnum(m.button),
            .mouse_kind = @intFromEnum(m.kind),
            .mouse_mods = @bitCast(m.mods),
        };
    }

    pub fn toMouse(self: HostEvent) thermite.MouseEvent {
        const btn: thermite.MouseButton = if (self.mouse_button < @typeInfo(thermite.MouseButton).@"enum".field_names.len)
            @enumFromInt(self.mouse_button)
        else
            .none;
        const knd: thermite.MouseKind = if (self.mouse_kind < @typeInfo(thermite.MouseKind).@"enum".field_names.len)
            @enumFromInt(self.mouse_kind)
        else
            .move;
        return .{
            .x = self.mouse_x,
            .y = self.mouse_y,
            .button = btn,
            .kind = knd,
            .mods = @bitCast(self.mouse_mods),
        };
    }

    pub fn fromResize(w: u32, h: u32) HostEvent {
        return .{
            .kind = .resize,
            .resize_w = w,
            .resize_h = h,
        };
    }

    pub fn fromTick(dt: f32) HostEvent {
        return .{
            .kind = .tick,
            .tick_dt = dt,
        };
    }
};

/// C-ABI vtable exported by every hot-reloadable Phosphor `.dylib`.
pub const HostVTable = extern struct {
    abi_version: u32 = ABI_VERSION,
    model_layout_hash: u64,
    init: *const fn () callconv(.c) ?*anyopaque,
    deinit: *const fn (state: *anyopaque) callconv(.c) void,
    on_event: *const fn (state: *anyopaque, ev: *const HostEvent) callconv(.c) u8,
    render: *const fn (state: *anyopaque, frame: *HostFrame) callconv(.c) void,
    subs_flags: *const fn (state: *anyopaque) callconv(.c) u8,
    save_zon: *const fn (state: *anyopaque, out_buf: [*]u8, out_cap: usize) callconv(.c) usize,
    load_zon: *const fn (state: *anyopaque, data: [*]const u8, len: usize) callconv(.c) bool,
};

pub const ApiFn = *const fn () callconv(.c) *const HostVTable;

/// Comptime structural hash of `Model` so host can detect struct layout changes.
pub fn modelLayoutHash(comptime Model: type) u64 {
    comptime {
        @setEvalBranchQuota(100_000);
        var h: u64 = 0xcbf29ce484222325;
        const mix = struct {
            fn f(acc: u64, bytes: []const u8) u64 {
                var v = acc;
                for (bytes) |b| {
                    v ^= b;
                    v *%= 0x100000001b3;
                }
                return v;
            }
        }.f;
        h = mix(h, std.mem.asBytes(&@as(u64, @sizeOf(Model))));
        h = mix(h, std.mem.asBytes(&@as(u64, @alignOf(Model))));
        const info = @typeInfo(Model);
        if (info == .@"struct") {
            for (info.@"struct".field_names, info.@"struct".field_types) |name, FT| {
                h = mix(h, name);
                h = mix(h, @typeName(FT));
            }
        }
        return h;
    }
}

/// Guest wrapper that turns any Phosphor TEA `Module` into a `.dylib` exporting `phosphor_hot_api`.
/// Delegates all TEA lifecycle, effect draining, `HitMap`, and `TextSelection` + Copy Shimmer FX
/// directly to the shared `Session(Module)` core so standalone `App` and `HotApp` never drift.
pub fn HotApp(comptime Module: type) type {
    const init_info = @typeInfo(@TypeOf(Module.init)).@"fn";
    const Model = init_info.return_type.?;
    const Sess = session_mod.Session(Module);

    const State = struct {
        session: Sess,
        last_cells: std.ArrayList(HostCell) = .empty,
        last_w: u16 = 0,
        last_h: u16 = 0,
    };

    return struct {
        const Self = @This();

        const vtable: HostVTable = .{
            .abi_version = ABI_VERSION,
            .model_layout_hash = modelLayoutHash(Model),
            .init = initImpl,
            .deinit = deinitImpl,
            .on_event = onEventImpl,
            .render = renderImpl,
            .subs_flags = subsFlagsImpl,
            .save_zon = saveZonImpl,
            .load_zon = loadZonImpl,
        };

        pub fn exportSymbols() void {
            @export(&getApi, .{ .name = "phosphor_hot_api" });
        }

        fn getApi() callconv(.c) *const HostVTable {
            return &vtable;
        }

        fn initImpl() callconv(.c) ?*anyopaque {
            const gpa = std.heap.smp_allocator;
            const st = gpa.create(State) catch return null;
            st.* = .{
                .session = Sess.init(gpa, true),
            };
            return @ptrCast(st);
        }

        fn deinitImpl(ptr: *anyopaque) callconv(.c) void {
            const st: *State = @ptrCast(@alignCast(ptr));
            const gpa = st.session.gpa;
            st.last_cells.deinit(gpa);
            st.session.deinit();
            gpa.destroy(st);
        }

        fn subsFlagsImpl(ptr: *anyopaque) callconv(.c) u8 {
            const st: *State = @ptrCast(@alignCast(ptr));
            const s = st.session.subs();
            var flags: u8 = 0;
            if (s.keyboard != null) flags |= SUB_KEYBOARD;
            if (s.mouse != null) flags |= SUB_MOUSE;
            if (st.session.isAnimating()) flags |= SUB_ANIMATION;
            if (s.resize != null) flags |= SUB_RESIZE;
            return flags;
        }

        fn copyHotSelection(st: *State) void {
            if (st.last_cells.items.len == 0 or st.last_w == 0 or st.last_h == 0) return;
            const gpa = st.session.gpa;
            const text = st.session.selection.extractCellsAlloc(st.last_cells.items, st.last_w, st.last_h, gpa) catch return;
            defer gpa.free(text);
            if (text.len == 0) return;
            const osc = thermite.terminal.encodeOsc52Alloc(gpa, text) catch return;
            defer gpa.free(osc);
            _ = std.posix.system.write(std.posix.STDOUT_FILENO, osc.ptr, osc.len);
            st.session.selection.triggerCopyShimmer(text.len);
        }

        fn onEventImpl(ptr: *anyopaque, ev: *const HostEvent) callconv(.c) u8 {
            const st: *State = @ptrCast(@alignCast(ptr));
            switch (ev.kind) {
                .key => if (st.session.dispatchKey(ev.toKey())) return 1,
                .mouse => {
                    const res = st.session.dispatchMouse(ev.toMouse());
                    if (res.copy_ready) copyHotSelection(st);
                    if (res.quit) return 1;
                },
                .resize => if (st.session.dispatchResize(.{ .w = ev.resize_w, .h = ev.resize_h })) return 1,
                .tick => if (st.session.dispatchTick(ev.tick_dt)) return 1,
            }
            return 0;
        }

        fn renderImpl(ptr: *anyopaque, frame: *HostFrame) callconv(.c) void {
            const st: *State = @ptrCast(@alignCast(ptr));

            const total: usize = @as(usize, frame.width) * @as(usize, frame.height);
            for (0..total) |idx| {
                frame.cells[idx] = .{};
            }
            frame.cursor_visible = false;
            frame.cursor_x = 0;
            frame.cursor_y = 0;

            const bounds = layout_mod.Rect{
                .x = 0,
                .y = 0,
                .w = frame.width,
                .h = frame.height,
            };

            const result = st.session.renderLayout(bounds) catch return;
            executeDrawCommandsToFrame(frame, result.commands);

            // Snapshot clean rendered cells before applying selection/shimmer FX overlay
            const gpa = st.session.gpa;
            st.last_cells.clearRetainingCapacity();
            st.last_cells.appendSlice(gpa, frame.cells[0..total]) catch {};
            st.last_w = frame.width;
            st.last_h = frame.height;
            st.session.selection.applyHighlightCells(frame.cells[0..total], frame.width, frame.height);

            // Resolve after_paint cursor override if present
            if (st.session.after_paint) |ap| {
                switch (ap) {
                    .set_cursor => |c| {
                        var abs_x = c.x;
                        var abs_y = c.y;
                        for (result.widget_positions) |wp| {
                            if (wp.widget_ptr == c.widget) {
                                abs_x = wp.bounds.x + c.x;
                                abs_y = wp.bounds.y + c.y;
                                break;
                            }
                        }
                        frame.cursor_visible = true;
                        frame.cursor_x = abs_x;
                        frame.cursor_y = abs_y;
                    },
                    .hide_cursor => frame.cursor_visible = false,
                    .show_cursor => frame.cursor_visible = true,
                }
            }
        }

        fn saveZonImpl(ptr: *anyopaque, out_buf: [*]u8, out_cap: usize) callconv(.c) usize {
            if (!@hasDecl(Module, "Snapshot") or !@hasDecl(Module, "saveSnapshot")) return 0;
            const st: *State = @ptrCast(@alignCast(ptr));
            const snap = Module.saveSnapshot(&st.session.model);

            var out: std.Io.Writer.Allocating = .init(st.session.gpa);
            defer out.deinit();
            std.zon.stringify.serialize(snap, .{ .whitespace = false }, &out.writer) catch return 0;

            const bytes = out.written();
            if (bytes.len > out_cap) return 0;
            @memcpy(out_buf[0..bytes.len], bytes);
            return bytes.len;
        }

        fn loadZonImpl(ptr: *anyopaque, data: [*]const u8, len: usize) callconv(.c) bool {
            if (!@hasDecl(Module, "Snapshot") or !@hasDecl(Module, "loadSnapshot")) return false;
            if (len == 0) return false;
            const st: *State = @ptrCast(@alignCast(ptr));

            var arena_state = std.heap.ArenaAllocator.init(st.session.gpa);
            defer arena_state.deinit();
            const arena = arena_state.allocator();

            const source = arena.dupeSentinel(u8, data[0..len], 0) catch return false;
            var diagnostics: std.zon.parse.Diagnostics = undefined;
            const snap = std.zon.parse.fromSlice(Module.Snapshot, .{
                .gpa = st.session.gpa,
                .arena = arena,
                .source = source,
                .diagnostics = &diagnostics,
                .ignore_unknown_fields = true,
            }) catch return false;

            Module.loadSnapshot(&st.session.model, snap);
            return true;
        }
    };
}

fn executeDrawCommandsToFrame(frame: *HostFrame, commands: []const render_commands.DrawCommand) void {
    var cur_x: u16 = 0;
    var cur_y: u16 = 0;
    var cur_fg: u32 = thermite.DEFAULT_COLOR;
    var cur_bg: u32 = thermite.DEFAULT_COLOR;
    var cur_attrs: thermite.Cell.Attrs = .{};
    var preserve_bg: bool = false;
    const w: usize = frame.width;
    const h: usize = frame.height;

    for (commands) |cmd| {
        switch (cmd) {
            .move_cursor => |pos| {
                cur_x = pos.x;
                cur_y = pos.y;
            },
            .draw_text => |text| {
                var i: usize = 0;
                while (i < text.text.len) {
                    const byte = text.text[i];
                    const cp_len = std.unicode.utf8ByteSequenceLength(byte) catch 1;
                    const cp: u21 = if (i + cp_len <= text.text.len)
                        std.unicode.utf8Decode(text.text[i..][0..cp_len]) catch byte
                    else
                        byte;
                    if (thermite.Cell.isCombiningMark(cp)) {
                        if (cur_x > 0 and cur_x - 1 < w and cur_y < h) {
                            const prev_cell = &frame.cells[@as(usize, cur_y) * w + @as(usize, cur_x - 1)];
                            if (cp <= 0xFFFF and prev_cell.combining_len < thermite.Cell.MAX_COMBINING) {
                                prev_cell.combining[prev_cell.combining_len] = @intCast(cp);
                                prev_cell.combining_len += 1;
                            }
                        }
                    } else if (cur_x < w and cur_y < h) {
                        const cell_idx = @as(usize, cur_y) * w + @as(usize, cur_x);
                        const out_bg = if (preserve_bg and cur_bg == thermite.DEFAULT_COLOR)
                            frame.cells[cell_idx].bg
                        else
                            cur_bg;
                        frame.cells[cell_idx] = .{
                            .ch = cp,
                            .fg = cur_fg,
                            .bg = out_bg,
                            .attrs = @bitCast(cur_attrs),
                        };
                        const col_w: u16 = @intCast(@max(unicode.codePointWidth(cp), 1));
                        cur_x +|= col_w;
                    }
                    i += @min(cp_len, text.text.len - i);
                }
            },
            .tint_rect => |tr| {
                const x_end: usize = @min(@as(usize, tr.x) + tr.width, w);
                const y_end: usize = @min(@as(usize, tr.y) + tr.height, h);
                var ry: usize = tr.y;
                while (ry < y_end) : (ry += 1) {
                    var rx: usize = tr.x;
                    while (rx < x_end) : (rx += 1) {
                        const cell = &frame.cells[ry * w + rx];
                        if (tr.clear_glyphs) {
                            const eff = render_commands.cellEffectiveRgb(cell.ch, cell.fg, cell.bg, tr.color);
                            cell.* = .{
                                .ch = ' ',
                                .fg = thermite.DEFAULT_COLOR,
                                .bg = render_commands.blendRgb(eff, tr.color, tr.alpha),
                                .attrs = 0,
                            };
                        } else {
                            if (cell.fg != thermite.DEFAULT_COLOR) {
                                cell.fg = render_commands.blendRgb(cell.fg, tr.color, tr.alpha);
                            }
                            if (cell.bg != thermite.DEFAULT_COLOR) {
                                cell.bg = render_commands.blendRgb(cell.bg, tr.color, tr.alpha);
                            }
                        }
                    }
                }
            },
            .set_preserve_bg => |v| {
                preserve_bg = v;
            },
            .set_color => |color| {
                if (color.fg) |fg| cur_fg = (render_commands.StyleColor{ .ansi = fg }).toU32();
                if (color.bg) |bg| cur_bg = (render_commands.StyleColor{ .ansi = bg }).toU32();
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
            .show_cursor => |vis| {
                frame.cursor_visible = vis.visible;
                if (vis.visible) {
                    frame.cursor_x = cur_x;
                    frame.cursor_y = cur_y;
                }
            },
            .clear_screen => {
                for (0..w * h) |idx| frame.cells[idx] = .{};
                cur_x = 0;
                cur_y = 0;
            },
            .clear_line => {
                if (cur_y < h) {
                    var x: usize = cur_x;
                    while (x < w) : (x += 1) {
                        frame.cells[@as(usize, cur_y) * w + x] = .{};
                    }
                }
            },
            else => {},
        }
    }
}

// ─────────────────────────────────────────────────────────────
// Tests
// ─────────────────────────────────────────────────────────────

test "hot_reload: HostEvent key & mouse round-trip" {
    const k1: thermite.Key = .{ .char = 'λ' };
    try std.testing.expectEqual(k1, HostEvent.fromKey(k1).toKey());

    const k2: thermite.Key = .{ .f = 9 };
    try std.testing.expectEqual(k2, HostEvent.fromKey(k2).toKey());

    const m: thermite.MouseEvent = .{
        .x = 42,
        .y = 17,
        .button = .left,
        .kind = .drag,
        .mods = .{ .shift = true, .ctrl = true },
    };
    try std.testing.expectEqual(m, HostEvent.fromMouse(m).toMouse());
}
