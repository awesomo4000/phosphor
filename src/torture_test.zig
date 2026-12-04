//! Deterministic Simulation Testing (DST) & Pathological Fuzzing Suite for Phosphor.
//!
//! Aggressively exercises every major Phosphor subsystem under `std.testing.allocator`
//! with fixed reproducible seeds, verifying:
//!   - ZERO panics / integer overflows / out-of-bounds accesses
//!   - ZERO out-of-bounds `DrawCommand` coordinates
//!   - ZERO memory leaks (and zero leaked OS threads for `TaskRunner`)
//!   - Reproducible seeded replay (failing seed & step printed on any error)

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;

const thermite = @import("thermite");
const subs_mod = @import("subs.zig");
const layout = @import("layout.zig");
const render_commands = @import("render_commands.zig");
const hit_test = @import("hit_test.zig");
const syntax = @import("syntax.zig");
const anim_mod = @import("anim.zig");
const fx_mod = @import("fx.zig");
const gradient = @import("gradient.zig");
const gfx = @import("gfx/root.zig");
const chart = @import("chart/root.zig");
const widgets = @import("widgets/root.zig");
const runtime = @import("runtime/root.zig");

const Key = thermite.terminal.Key;
const Cell = thermite.Cell;
const MouseEvent = subs_mod.MouseEvent;
const MouseButton = subs_mod.MouseButton;
const MouseKind = subs_mod.MouseKind;
const Modifiers = subs_mod.Modifiers;
const DrawCommand = render_commands.DrawCommand;
const Style = render_commands.Style;
const StyleColor = render_commands.StyleColor;
const Rect = layout.Rect;
const LayoutNode = layout.LayoutNode;
const Sizing = layout.Sizing;
const HitMap = hit_test.HitMap;

// ============================================================================
// DST Core Architecture: Seeded RNG, TapeOp, and Invariant Checkers
// ============================================================================

/// Reproducible PRNG for deterministic simulation testing.
pub const Rng = std.Random.DefaultPrng;

/// Unified deterministic simulation tape operation covering resize storms,
/// keyboard floods, mouse events, animation ticks, and pathological raw bytes.
pub const TapeOp = union(enum) {
    resize: struct { w: u16, h: u16 },
    key: Key,
    mouse: MouseEvent,
    tick: f32,
    raw_bytes: []const u8,
};

pub const SizeU16 = struct { w: u16, h: u16 };

/// Degenerate & adversarial terminal sizes to bias resize storms toward edge cases.
const DEGENERATE_SIZES = [_]SizeU16{
    .{ .w = 0, .h = 0 },
    .{ .w = 0, .h = 10 },
    .{ .w = 10, .h = 0 },
    .{ .w = 1, .h = 1 },
    .{ .w = 2, .h = 1 },
    .{ .w = 1, .h = 2 },
    .{ .w = 2, .h = 2 },
    .{ .w = 3, .h = 3 },
    .{ .w = 4, .h = 2 },
    .{ .w = 2, .h = 4 },
    .{ .w = 12, .h = 40 },
    .{ .w = 200, .h = 4 },
    .{ .w = 1, .h = 60 },
    .{ .w = 200, .h = 1 },
    .{ .w = 80, .h = 24 },
    .{ .w = 200, .h = 60 },
};

/// Generate a size heavily biased (~60%) toward degenerate sizes and sudden jumps.
pub fn randomSize(rng: *Rng) SizeU16 {
    const r = rng.random();
    if (r.uintLessThan(u8, 10) < 6) {
        return DEGENERATE_SIZES[r.uintLessThan(usize, DEGENERATE_SIZES.len)];
    }
    return .{
        .w = r.uintAtMost(u16, 200),
        .h = r.uintAtMost(u16, 60),
    };
}

/// Generate a key event spanning navigation, editing, Ctrl+A..Z, ASCII, CJK, emoji, and combining marks.
pub fn randomKey(rng: *Rng) Key {
    const r = rng.random();
    const special_keys = [_]Key{
        .enter,      .backspace, .delete,    .tab,        .shift_tab, .escape,
        .insert,     .up,        .down,      .left,       .right,     .home,
        .end,        .page_up,   .page_down, .ctrl_left,  .ctrl_right,.ctrl_up,
        .ctrl_down,  .ctrl_home, .ctrl_end,  .alt_enter,  .shift_enter,
        .ctrl_a,     .ctrl_b,    .ctrl_c,    .ctrl_d,     .ctrl_e,    .ctrl_f,
        .ctrl_g,     .ctrl_h,    .ctrl_i,    .ctrl_j,     .ctrl_k,    .ctrl_l,
        .ctrl_m,     .ctrl_n,    .ctrl_o,    .ctrl_p,     .ctrl_q,    .ctrl_r,
        .ctrl_s,     .ctrl_t,    .ctrl_u,    .ctrl_v,     .ctrl_w,    .ctrl_x,
        .ctrl_y,     .ctrl_z,
    };
    const unicode_chars = [_]u21{
        'a',    'd',    'y',    'p',    'u',    'i',    'o',    'O',    'x',    'w',    'b',    '0',    '$',    'g',    'G',
        'h',    'j',    'k',    'l',    ' ',    '\t',   '/',    ':',    '!',    '~',
        0x00E9, // é
        0x0301, // combining acute accent
        0x0308, // combining diaeresis
        0x200D, // ZWJ
        0x4E2D, // CJK 中
        0x65E5, // CJK 日
        0x1F525, // 🔥
        0x1F680, // 🚀
        0x1F9EA, // 🧪
    };

    const bucket = r.uintLessThan(u8, 10);
    if (bucket < 4) {
        return special_keys[r.uintLessThan(usize, special_keys.len)];
    } else if (bucket < 7) {
        return .{ .char = unicode_chars[r.uintLessThan(usize, unicode_chars.len)] };
    } else if (bucket < 9) {
        return .{ .char = @as(u21, 32) + r.uintLessThan(u21, 95) };
    } else {
        return .{ .alt = @as(u21, 'a') + r.uintLessThan(u21, 26) };
    }
}

/// Generate a mouse event including out-of-bounds `(65535, 65535)` and press/drag/release/scroll floods.
pub fn randomMouse(rng: *Rng, max_w: u16, max_h: u16) MouseEvent {
    const r = rng.random();
    const buttons = [_]MouseButton{ .left, .middle, .right, .wheel_up, .wheel_down, .none };
    const kinds = [_]MouseKind{ .press, .release, .drag, .move, .scroll };

    const coord_mode = r.uintLessThan(u8, 5);
    const pos: struct { x: u16, y: u16 } = switch (coord_mode) {
        0 => .{ .x = 65535, .y = 65535 },
        1 => .{ .x = 0, .y = 0 },
        2 => .{ .x = max_w, .y = max_h },
        3 => .{ .x = max_w -| 1, .y = max_h -| 1 },
        else => .{
            .x = if (max_w > 0) r.uintLessThan(u16, max_w) else 0,
            .y = if (max_h > 0) r.uintLessThan(u16, max_h) else 0,
        },
    };

    return .{
        .x = pos.x,
        .y = pos.y,
        .button = buttons[r.uintLessThan(usize, buttons.len)],
        .kind = kinds[r.uintLessThan(usize, kinds.len)],
        .mods = .{
            .shift = r.boolean(),
            .alt = r.boolean(),
            .ctrl = r.boolean(),
        },
    };
}

/// Generate a tick delta including normal values and pathological floats (NaN, +Inf, -Inf, -1.0).
pub fn randomTick(rng: *Rng) f32 {
    const r = rng.random();
    const samples = [_]f32{
        0.0,
        0.016,
        0.033,
        0.5,
        1.0,
        10.0,
        -1.0,
        -0.0,
        std.math.nan(f32),
        std.math.inf(f32),
        -std.math.inf(f32),
    };
    return samples[r.uintLessThan(usize, samples.len)];
}

/// Curated pathological byte streams: invalid UTF-8, overlongs, NULs, truncated CSI/SGR/OSC, Zalgo.
const PATHOLOGICAL_RAW_STREAMS = [_][]const u8{
    "",
    "\x00",
    "\x00\x00\x00\x1b\x00",
    "\x80\x81\xBF\xFE\xFF", // invalid UTF-8 continuation & lead bytes
    "\xC0\xAF", // overlong '/'
    "\xE0\x80\xAF", // 3-byte overlong '/'
    "\xF0\x80\x80\xAF", // 4-byte overlong '/'
    "\xED\xA0\x80", // UTF-16 surrogate half U+D800
    "\xF4\x90\x80\x80", // out-of-range U+110000
    "\x1b",
    "\x1b[",
    "\x1b[1;",
    "\x1b[1;5",
    "\x1b[1;999999A",
    "\x1b[999~",
    "\x1b[<",
    "\x1b[<0;1;",
    "\x1b[<999999;999999;999999M",
    "\x1b[<0;65535;65535M",
    "\x1b[<0;0;0m",
    "\x1b[<;;M",
    "\x1b[<0;1;1;2;3M",
    "\x1b]0;unterminated-osc-title",
    "\x1b]52;c;SGVsbG8=\x07",
    "\x1bO",
    "\x1bO\x00",
    // Massive Zalgo combining stack (40 combining marks on 'Z')
    "Z\xCC\x80\xCC\x81\xCC\x82\xCC\x83\xCC\x84\xCC\x85\xCC\x86\xCC\x87\xCC\x88\xCC\x89" ++
        "\xCC\x8A\xCC\x8B\xCC\x8C\xCC\x8D\xCC\x8E\xCC\x8F\xCC\x90\xCC\x91\xCC\x92\xCC\x93" ++
        "\xCC\x94\xCC\x95\xCC\x96\xCC\x97\xCC\x98\xCC\x99\xCC\x9A\xCC\x9B\xCC\x9C\xCC\x9D" ++
        "\xCC\x9E\xCC\x9F\xCC\xA0\xCC\xA1\xCC\xA2\xCC\xA3\xCC\xA4\xCC\xA5\xCC\xA6\xCC\xA7",
};

/// Generate either a curated pathological byte stream or random raw bytes into `scratch`.
pub fn randomRawBytes(rng: *Rng, scratch: []u8) []const u8 {
    const r = rng.random();
    if (r.boolean()) {
        return PATHOLOGICAL_RAW_STREAMS[r.uintLessThan(usize, PATHOLOGICAL_RAW_STREAMS.len)];
    }
    const len = r.uintAtMost(usize, @min(scratch.len, 64));
    r.bytes(scratch[0..len]);
    return scratch[0..len];
}

/// Generate a random `TapeOp` using `scratch` for `.raw_bytes` payloads.
pub fn randomTapeOp(rng: *Rng, max_w: u16, max_h: u16, scratch: []u8) TapeOp {
    const r = rng.random();
    return switch (r.uintLessThan(u8, 5)) {
        0 => blk: {
            const sz = randomSize(rng);
            break :blk .{ .resize = .{ .w = sz.w, .h = sz.h } };
        },
        1 => .{ .key = randomKey(rng) },
        2 => .{ .mouse = randomMouse(rng, max_w, max_h) },
        3 => .{ .tick = randomTick(rng) },
        else => .{ .raw_bytes = randomRawBytes(rng, scratch) },
    };
}

/// Assert that every coordinate-bearing `DrawCommand` stays strictly within `bounds`.
/// Prints the seed, step, command, and bounds on failure for instant reproducer replay.
fn verifyDrawCommandsInBounds(
    cmds: []const DrawCommand,
    bounds: Rect,
    seed: u64,
    step: usize,
) !void {
    const max_x: u32 = @as(u32, bounds.x) + @as(u32, bounds.w);
    const max_y: u32 = @as(u32, bounds.y) + @as(u32, bounds.h);

    for (cmds, 0..) |cmd, idx| {
        switch (cmd) {
            .move_cursor => |p| {
                const ok = bounds.w > 0 and bounds.h > 0 and
                    p.x >= bounds.x and @as(u32, p.x) < max_x and
                    p.y >= bounds.y and @as(u32, p.y) < max_y;
                if (!ok) {
                    std.debug.print(
                        "\n[DST FAIL] seed={d} step={d} cmd[{d}] move_cursor({d},{d}) out of bounds ({d},{d} {d}x{d})\n",
                        .{ seed, step, idx, p.x, p.y, bounds.x, bounds.y, bounds.w, bounds.h },
                    );
                    return error.OutOfBoundsDrawCommand;
                }
            },
            .draw_box => |b| {
                if (b.width == 0 or b.height == 0) continue;
                const ok = bounds.w > 0 and bounds.h > 0 and
                    b.x >= bounds.x and b.y >= bounds.y and
                    (@as(u32, b.x) + @as(u32, b.width)) <= max_x and
                    (@as(u32, b.y) + @as(u32, b.height)) <= max_y;
                if (!ok) {
                    std.debug.print(
                        "\n[DST FAIL] seed={d} step={d} cmd[{d}] draw_box({d},{d} {d}x{d}) out of bounds ({d},{d} {d}x{d})\n",
                        .{ seed, step, idx, b.x, b.y, b.width, b.height, bounds.x, bounds.y, bounds.w, bounds.h },
                    );
                    return error.OutOfBoundsDrawCommand;
                }
            },
            .tint_rect => |tr| {
                if (tr.width == 0 or tr.height == 0) continue;
                const ok = bounds.w > 0 and bounds.h > 0 and
                    tr.x >= bounds.x and tr.y >= bounds.y and
                    (@as(u32, tr.x) + @as(u32, tr.width)) <= max_x and
                    (@as(u32, tr.y) + @as(u32, tr.height)) <= max_y;
                if (!ok) return error.OutOfBoundsDrawCommand;
            },
            .set_preserve_bg => {},
            .draw_line => |l| {
                if (l.length == 0) continue;
                const ok = switch (l.direction) {
                    .horizontal => bounds.w > 0 and bounds.h > 0 and
                        l.x >= bounds.x and l.y >= bounds.y and
                        @as(u32, l.y) < max_y and
                        (@as(u32, l.x) + @as(u32, l.length)) <= max_x,
                    .vertical => bounds.w > 0 and bounds.h > 0 and
                        l.x >= bounds.x and l.y >= bounds.y and
                        @as(u32, l.x) < max_x and
                        (@as(u32, l.y) + @as(u32, l.length)) <= max_y,
                };
                if (!ok) {
                    std.debug.print(
                        "\n[DST FAIL] seed={d} step={d} cmd[{d}] draw_line({d},{d} len={d} {s}) out of bounds ({d},{d} {d}x{d})\n",
                        .{ seed, step, idx, l.x, l.y, l.length, @tagName(l.direction), bounds.x, bounds.y, bounds.w, bounds.h },
                    );
                    return error.OutOfBoundsDrawCommand;
                }
            },
            .draw_text, .set_color, .set_style, .reset_attributes, .clear_screen, .clear_line, .flush, .show_cursor => {},
        }
    }
}

/// Exercise `HitMap` queries at corners, interior, and extreme `(65535, 65535)` coordinates.
fn probeHitMap(positions: []const layout.WidgetPosition, w: u16, h: u16) void {
    const hm: HitMap = .{ .positions = positions };
    _ = hm.hit(0, 0);
    _ = hm.hit(w -| 1, h -| 1);
    _ = hm.hit(w, h);
    _ = hm.hit(w / 2, h / 2);
    _ = hm.hit(65535, 65535);
    _ = hm.hit(65535, 0);
    _ = hm.hit(0, 65535);
    for (positions) |pos| {
        _ = hm.boundsOf(pos.widget_ptr);
        _ = hm.contains(pos.widget_ptr, 0, 0);
        _ = hm.contains(pos.widget_ptr, 65535, 65535);
        _ = hm.localPos(pos.widget_ptr, pos.bounds.x, pos.bounds.y);
        _ = hm.localPos(pos.widget_ptr, 65535, 65535);
    }
}

// ============================================================================
// 1. Thermite Cell & Parser Torture
// ============================================================================

test "DST 1: Thermite Cell combining-mark overflow and equality consistency" {
    var cell_a = Cell.init();
    var cell_b = Cell.init();
    try testing.expect(cell_a.isDefault());
    try testing.expect(cell_a.eql(cell_b));

    // Push 50 combining marks (including > 0xFFFF which must be safely ignored)
    for (0..50) |i| {
        const cp: u32 = if (i % 7 == 0) 0x1F525 else @as(u32, 0x0300) + @as(u32, @intCast(i % 0x70));
        cell_a.pushCombining(cp);
    }

    try testing.expectEqual(@as(u8, Cell.MAX_COMBINING), cell_a.combining_len);
    try testing.expect(!cell_a.isDefault());
    try testing.expect(!cell_a.eql(cell_b));

    // Replicating only the first MAX_COMBINING valid BMP marks must equal cell_a
    var pushed: usize = 0;
    for (0..50) |i| {
        if (pushed >= Cell.MAX_COMBINING) break;
        if (i % 7 == 0) continue;
        const cp: u32 = @as(u32, 0x0300) + @as(u32, @intCast(i % 0x70));
        cell_b.pushCombining(cp);
        pushed += 1;
    }
    try testing.expect(cell_a.eql(cell_b));

    // Clearing combining_len restores default status
    cell_a.combining_len = 0;
    try testing.expect(cell_a.isDefault());
}

test "DST 1: Thermite input parser pathological byte streams (zero crashes / zero infinite loops)" {
    const seed: u64 = 0xD570_0001_CAFE_BABE;
    var rng = Rng.init(seed);

    // Phase A: Curated pathological sequences (truncated CSI, malformed SGR mouse, NULs, invalid UTF-8, Zalgo)
    for (PATHOLOGICAL_RAW_STREAMS, 0..) |stream, case_idx| {
        _ = thermite.terminal.parseMouseSgr(stream);

        var offset: usize = 0;
        var iters: usize = 0;
        while (offset < stream.len) {
            iters += 1;
            if (iters > stream.len + 2) {
                std.debug.print("\n[DST FAIL] seed={d} curated[{d}] infinite loop in parseInputFromBytes\n", .{ seed, case_idx });
                return error.InfiniteLoop;
            }
            if (thermite.terminal.parseInputFromBytes(stream[offset..])) |res| {
                try testing.expect(res.bytes_consumed >= 1);
                try testing.expect(res.bytes_consumed <= stream.len - offset);
                offset += res.bytes_consumed;
            } else {
                // Incomplete prefix (e.g. partial SGR mouse): advance 1 byte to keep fuzzing tail
                offset += 1;
            }
        }
    }

    // Phase B: 500 seeded random byte streams (biased with ESC, '[', '<', ';', digits, '~', NUL, high bytes)
    var buf: [96]u8 = undefined;
    for (0..500) |step| {
        const r = rng.random();
        const len = r.uintAtMost(usize, buf.len);
        for (0..len) |i| {
            buf[i] = switch (r.uintLessThan(u8, 10)) {
                0 => 0x1b,
                1 => '[',
                2 => '<',
                3 => ';',
                4 => '0' + r.uintLessThan(u8, 10),
                5 => if (r.boolean()) 'M' else 'm',
                6 => '~',
                7 => 0x00,
                else => r.int(u8),
            };
        }

        const slice = buf[0..len];
        _ = thermite.terminal.parseMouseSgr(slice);

        var offset: usize = 0;
        var iters: usize = 0;
        while (offset < slice.len) {
            iters += 1;
            if (iters > slice.len + 2) {
                std.debug.print("\n[DST FAIL] seed={d} step={d} infinite loop in parser\n", .{ seed, step });
                return error.InfiniteLoop;
            }
            if (thermite.terminal.parseInputFromBytes(slice[offset..])) |res| {
                if (res.bytes_consumed == 0 or res.bytes_consumed > slice.len - offset) {
                    std.debug.print("\n[DST FAIL] seed={d} step={d} invalid bytes_consumed={d}\n", .{ seed, step, res.bytes_consumed });
                    return error.InvalidBytesConsumed;
                }
                offset += res.bytes_consumed;
            } else {
                offset += 1;
            }
        }
    }
}

// ============================================================================
// 2. Clay 2-Pass Layout + HitMap Resize Storm
// ============================================================================

test "DST 2: Clay 2-pass layout + HitMap 250-step resize storm on deeply nested tree" {
    const seed: u64 = 0xD570_0002_1337_BEEF;
    var rng = Rng.init(seed);

    // Static widget payloads for our deeply nested layout tree
    const tab_labels = [_][]const u8{ "Overview", "Metrics", "Logs", "Settings" };
    const table_cols = [_]widgets.Column{
        .{ .header = "ID", .width = .{ .fixed = 6 } },
        .{ .header = "Service", .width = .{ .grow = 2 } },
        .{ .header = "Status", .width = .{ .grow = 1 } },
    };
    const row0 = [_][]const u8{ "001", "phosphor-core", "OK" };
    const row1 = [_][]const u8{ "002", "thermite-diff", "WARN" };
    const row2 = [_][]const u8{ "003", "clay-layout-engine-very-long-name", "ERR" };
    const table_rows = [_][]const []const u8{ &row0, &row1, &row2 };

    var tabs = widgets.Tabs.init(&tab_labels, .{ .active = 1, .focused = true });
    var table = widgets.Table.init(&table_cols, &table_rows, .{ .selected = 1, .focused = true });
    var para = widgets.Paragraph.fromText(
        "Phosphor deterministic simulation testing paragraph with wrapping, CJK 中日韓, and emoji 🔥🚀 to stress line-wrapping at 0x0..200x60.",
        .{ .wrap = true, .alignment = .center },
    );

    const para_node = para.nodeSized(.{});
    var acc_sections = [_]widgets.Accordion.Section{
        .{ .title = "Section A", .summary = "active", .expanded = true, .content = &para_node, .content_height = 4 },
        .{ .title = "Section B", .summary = "collapsed", .expanded = false, .content = &para_node, .content_height = 3 },
        .{ .title = "Section C", .summary = "extra", .expanded = true, .content = &para_node, .content_height = 2 },
    };
    var accordion = widgets.Accordion.init(&acc_sections, .{ .allow_multiple = true, .focused = true });

    const table_node = table.nodeSized(.{});
    var scroll_view = widgets.ScrollView.init(&table_node, .{ .content_height = 12, .offset_y = 1 });
    const scroll_node = scroll_view.nodeSized(.{});

    var card = widgets.Card.init(&scroll_node, .{ .title = "Telemetry Card", .subtitle = "Live" });
    const card_node = card.nodeSized(.{});

    const acc_node = accordion.nodeSized(.{});
    var left_box = widgets.Box.init(&acc_node, .{ .title = "Accordion Box", .border = .rounded });
    const left_node = left_box.nodeSized(.{});

    var split = widgets.SplitPane.init(&left_node, &card_node, .{ .split_col = 28, .min_left = 4, .min_right = 4 });
    const split_node = split.nodeSized(.{});

    const tabs_node = tabs.node();
    const main_children = [_]LayoutNode{ tabs_node, split_node };
    const main_col = LayoutNode{
        .sizing = .{},
        .direction = .vertical,
        .gap = 1,
        .content = .{ .children = &main_children },
    };

    const modal_body = para.nodeSized(.{});
    var modal = widgets.Modal.init(&modal_body, .{ .title = "Confirm Action", .max_width = 36, .max_height = 10 });
    const modal_node = modal.nodeSized(.{});

    const overlay_root = LayoutNode{
        .sizing = .{},
        .main_align = .center,
        .cross_align = .center,
        .content = .{ .overlay = .{
            .base = &main_col,
            .floating = &modal_node,
            .clear_floating = true,
        } },
    };

    for (0..250) |step| {
        const sz = randomSize(&rng);
        const bounds = Rect{ .x = 0, .y = 0, .w = sz.w, .h = sz.h };

        // Toggle modal overlay on half the steps to test both base and overlay trees
        const root: *const LayoutNode = if (step % 2 == 0) &overlay_root else &main_col;

        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();

        const res = try layout.renderTreeWithPositions(root, bounds, arena.allocator());
        try verifyDrawCommandsInBounds(res.commands, bounds, seed, step);
        probeHitMap(res.widget_positions, sz.w, sz.h);
    }
}

// ============================================================================
// 3. Syntax Tokenizer Fuzzing (src/syntax.zig)
// ============================================================================

test "DST 3: Syntax tokenizer 500-line pathological fuzzing across all 7 languages" {
    const seed: u64 = 0xD570_0003_F00D_CAFE;
    var rng = Rng.init(seed);

    const all_langs = [_]syntax.Language{
        .plain, .zig, .rust, .python, .json, .markdown, .shell,
    };

    const tricky_snippets = [_][]const u8{
        "const x = \"unclosed string \\\" still going",
        "/* nested /* block comment /* without close",
        "\"\"\"python triple quote ''' mixed # comment",
        "### Heading with `code` and **bold** and [link](url)",
        "echo \"$HOME\" ${VAR:-default} # $(subshell) 'unclosed",
        "{\"key\": 123.45e-9, \"bad\": \"\\uDEAD\", \"arr\": [true, false, null",
        "fn main() -> Result<(), Box<dyn Error>> { let s = r###\"raw\"##; }",
        "@import(\"std\"); // \xFF\xFE\x00 invalid utf8 + nul",
    };

    var line_buf: [2048]u8 = undefined;
    var tiny_tokens: [4]syntax.Token = undefined;
    var big_tokens: [1024]syntax.Token = undefined;

    for (0..500) |step| {
        const r = rng.random();
        const line: []const u8 = blk: {
            const mode = r.uintLessThan(u8, 5);
            if (mode == 0) {
                break :blk tricky_snippets[r.uintLessThan(usize, tricky_snippets.len)];
            } else if (mode == 1) {
                // Full 2048-byte adversarial line
                for (&line_buf) |*b| {
                    b.* = switch (r.uintLessThan(u8, 8)) {
                        0 => '"',
                        1 => '\'',
                        2 => '/',
                        3 => '*',
                        4 => '\\',
                        5 => '#',
                        6 => 0x00,
                        else => r.int(u8),
                    };
                }
                break :blk line_buf[0..];
            } else {
                const len = r.uintAtMost(usize, 256);
                r.bytes(line_buf[0..len]);
                break :blk line_buf[0..len];
            }
        };

        for (all_langs) |lang| {
            // Test both tiny 4-element buffer and large 1024-element buffer
            const bufs = [_][]syntax.Token{ &tiny_tokens, &big_tokens };
            for (bufs) |out_buf| {
                const toks = syntax.tokenizeLine(lang, line, out_buf);
                if (toks.len > out_buf.len) {
                    std.debug.print("\n[DST FAIL] seed={d} step={d} lang={s} toks.len > out_buf.len\n", .{ seed, step, @tagName(lang) });
                    return error.TokenOverflow;
                }
                var prev_end: usize = 0;
                for (toks, 0..) |tok, ti| {
                    if (!(tok.start < tok.end and tok.end <= line.len and tok.start >= prev_end)) {
                        std.debug.print(
                            "\n[DST FAIL] seed={d} step={d} lang={s} tok[{d}]=({d}..{d}) prev_end={d} line.len={d}\n",
                            .{ seed, step, @tagName(lang), ti, tok.start, tok.end, prev_end, line.len },
                        );
                        return error.InvalidTokenSpan;
                    }
                    prev_end = tok.end;
                }
            }
        }
    }
}

// ============================================================================
// 4. Graphics Pipeline Torture (Surface, draw, sprite, post, obj, 7 encoders)
// ============================================================================

test "DST 4: Graphics pipeline torture (Surface, draw, sprite, particles, post, 7 encoders)" {
    const seed: u64 = 0xD570_0004_9988_7766;
    var rng = Rng.init(seed);
    const r = rng.random();

    var surface = gfx.Surface.init(testing.allocator);
    defer surface.deinit();

    var depth = gfx.DepthBuffer.init(testing.allocator);
    defer depth.deinit();

    var post_buf = gfx.PostBuffer.init(testing.allocator);
    defer post_buf.deinit();

    var emitter = gfx.ParticleEmitter.init(.{
        .gravity = 42.0,
        .drag = 0.95,
        .min_speed = 5.0,
        .max_speed = 60.0,
        .min_life = 0.1,
        .max_life = 0.8,
        .size = 2,
    });

    var cam = gfx.Camera2D{};

    const sprite_pixels = [_]gfx.Rgba{
        gfx.Rgba.rgb(255, 0, 0),   gfx.Rgba.rgba(0, 255, 0, 128),
        gfx.Rgba.rgba(0, 0, 255, 64), gfx.Rgba.transparent,
    };
    const sprite_frames = [_]gfx.Sprite{
        .{ .width = 2, .height = 2, .pixels = &sprite_pixels, .anchor_x = 0.5, .anchor_y = 0.5 },
        .{ .width = 2, .height = 2, .pixels = &sprite_pixels, .anchor_x = std.math.nan(f32), .anchor_y = std.math.inf(f32) },
        .{ .width = 0, .height = 0, .pixels = &.{}, .anchor_x = -10.0, .anchor_y = 10.0 },
    };
    const anim = gfx.SpriteAnim{ .frames = &sprite_frames, .fps = 12.0, .mode = .ping_pong };

    const all_encoders = [_]gfx.Encoder{
        .half_block, .quadrant, .sextant, .octant, .braille, .shade, .ascii,
    };
    const all_tints = [_]gfx.PostTint{ .none, .green_phosphor, .amber_phosphor, .cyan_crt };

    const grad_stops = [_]gradient.Rgb{
        gradient.Rgb.fromHex(0x000004),
        gradient.Rgb.fromHex(0xBB3754),
        gradient.Rgb.fromHex(0xFCFFA4),
    };
    const grad = gradient.Gradient{ .stops = &grad_stops };

    for (0..80) |step| {
        const w: u16 = if (step < 16) DEGENERATE_SIZES[step % DEGENERATE_SIZES.len].w % 32 else r.uintAtMost(u16, 48);
        const h: u16 = if (step < 16) DEGENERATE_SIZES[step % DEGENERATE_SIZES.len].h % 32 else r.uintAtMost(u16, 32);

        try surface.resize(w, h);
        try depth.resize(w, h);
        surface.clear(gfx.Rgba.rgba(r.int(u8), r.int(u8), r.int(u8), r.int(u8)));
        depth.clear(if (step % 5 == 0) std.math.nan(f32) else std.math.inf(f32));

        // Pathological coordinates: negative, extreme, normal
        const extreme_i32 = [_]i32{ -100000, -50, -1, 0, 1, 2, 15, 50, 100000 };
        const x0 = extreme_i32[r.uintLessThan(usize, extreme_i32.len)];
        const y0 = extreme_i32[r.uintLessThan(usize, extreme_i32.len)];
        const x1 = extreme_i32[r.uintLessThan(usize, extreme_i32.len)];
        const y1 = extreme_i32[r.uintLessThan(usize, extreme_i32.len)];
        const color = gfx.Rgba.rgba(r.int(u8), r.int(u8), r.int(u8), r.int(u8));

        surface.setPixel(x0, y0, color);
        surface.fillRect(x0, y0, x1, y1, color);
        surface.drawLine(x0, y0, x1, y1, color);
        surface.fillTriangle(
            @floatFromInt(x0),
            @floatFromInt(y0),
            @floatFromInt(x1),
            @floatFromInt(y1),
            randomTick(&rng),
            randomTick(&rng),
            color,
        );
        surface.fillTriangleZ(depth.values, @floatFromInt(x0), @floatFromInt(y0), 1.0, @floatFromInt(x1), @floatFromInt(y1), 2.0, 0.0, 0.0, randomTick(&rng), color);

        gfx.draw.blendPixel(&surface, x0, y0, color);
        gfx.draw.drawRect(&surface, x0, y0, x1, y1, color);
        gfx.draw.fillRoundedRect(&surface, x0, y0, @mod(x1, 32), @mod(y1, 32), @mod(x0, 10), color);
        gfx.draw.drawCircle(&surface, x0, y0, @mod(x1, 20), color);
        gfx.draw.fillCircle(&surface, x0, y0, @mod(x1, 20), color);
        gfx.draw.drawEllipse(&surface, x0, y0, @mod(x1, 20), @mod(y1, 20), color);
        gfx.draw.fillEllipse(&surface, x0, y0, @mod(x1, 20), @mod(y1, 20), color);
        gfx.draw.drawLineThick(&surface, x0, y0, x1, y1, @mod(x0, 6), color);
        gfx.draw.drawQuadraticBezier(&surface, randomTick(&rng), randomTick(&rng), @floatFromInt(x0), @floatFromInt(y0), @floatFromInt(x1), @floatFromInt(y1), color);

        const poly = [_]gfx.Point2D{
            .{ .x = randomTick(&rng), .y = randomTick(&rng) },
            .{ .x = @floatFromInt(x0), .y = @floatFromInt(y0) },
            .{ .x = @floatFromInt(x1), .y = @floatFromInt(y1) },
            .{ .x = 5.0, .y = 5.0 },
        };
        gfx.draw.fillPolygon(&surface, &poly, color);
        gfx.draw.drawGradientRect(&surface, x0, y0, @mod(x1, 32), @mod(y1, 32), grad, r.boolean());

        // Sprite, SpriteAnim, Camera2D, ParticleEmitter
        const dt = randomTick(&rng);
        if (anim.frameAt(dt)) |spr| {
            spr.blit(&surface, x0, y0, .{
                .flip_x = r.boolean(),
                .flip_y = r.boolean(),
                .tint = color,
                .alpha = r.int(u8),
                .scale = r.uintAtMost(u8, 4),
            });
        }
        cam.triggerShake(dt, randomTick(&rng));
        cam.tick(dt);
        _ = cam.worldToScreen(dt, randomTick(&rng), w, h);

        emitter.burst(randomTick(&rng), randomTick(&rng), r.uintAtMost(usize, 64));
        emitter.tick(dt);
        emitter.draw(&surface, if (r.boolean()) cam else null);

        // PostBuffer with NaN / Inf / negative / huge configs
        const post_cfg = gfx.PostConfig{
            .bloom = randomTick(&rng),
            .bloom_threshold = randomTick(&rng),
            .scanlines = randomTick(&rng),
            .vignette = randomTick(&rng),
            .chroma_shift = r.intRangeAtMost(i8, -12, 12),
            .phosphor_tint = all_tints[r.uintLessThan(usize, all_tints.len)],
        };
        try post_buf.apply(&surface, post_cfg);

        // All 7 encoders (including sextant & octant) on degenerate & random cell sizes
        const cell_w: u16 = if (step < 16) DEGENERATE_SIZES[step % DEGENERATE_SIZES.len].w % 16 else r.uintAtMost(u16, 20);
        const cell_h: u16 = if (step < 16) DEGENERATE_SIZES[step % DEGENERATE_SIZES.len].h % 16 else r.uintAtMost(u16, 12);
        const enc = all_encoders[step % all_encoders.len];
        const cmds = try gfx.encodeToCommands(&surface, enc, cell_w, cell_h, testing.allocator);
        defer testing.allocator.free(cmds);
        try verifyDrawCommandsInBounds(cmds, .{ .x = 0, .y = 0, .w = cell_w, .h = cell_h }, seed, step);
    }
}

test "DST 4: ObjMesh.parse 200 fuzzed malformed .obj snippets (zero panics / zero leaks)" {
    const seed: u64 = 0xD570_0004_0B1E_C700;
    var rng = Rng.init(seed);
    const r = rng.random();

    const curated_objs = [_][]const u8{
        "",
        "# comment only\n",
        "v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n",
        "v NaN Inf -Inf\nv 1e38 -1e38 0\nf /// 99999/-99999 0/0/0\n",
        "v 0 0 0\nv 0 0 0\nv 0 0 0\nf -1 -2 -3 -999999\n",
        "v 1 2\nvt NaN\nf 1/1/1 2//2 3/999999/3\n",
        "v 0 0 0\nv 1 0 0\nv 1 1 0\nv 0 1 0\nf 1/1 2/2 3/3 4/4\n",
        "v 1e38 1e38 1e38\nv -1e38 -1e38 -1e38\nv 0 0 0\nf 1 2 3\n",
        "f 1 2 3\nf -1 -1 -1\nf -2147483648 65536 65537 65538\n",
    };

    for (curated_objs) |src| {
        if (gfx.ObjMesh.parse(testing.allocator, src)) |mesh_val| {
            var mesh = mesh_val;
            mesh.deinit(testing.allocator);
        } else |_| {}
    }

    var buf: [512]u8 = undefined;
    const tokens = [_][]const u8{
        "v ",      "vt ",     "vn ",     "f ",      "0 ",      "1 ",
        "-1 ",     "99999 ",  "-99999 ", "NaN ",    "Inf ",    "-Inf ",
        "1e38 ",   "/",       "//",      "///",     "\n",      " ",
        "# ",      "abc ",    "1/2/3 ",  "-99999/0 ",
    };

    for (0..200) |_| {
        var len: usize = 0;
        const n_toks = r.uintAtMost(usize, 40);
        for (0..n_toks) |_| {
            const tok = tokens[r.uintLessThan(usize, tokens.len)];
            if (len + tok.len > buf.len) break;
            @memcpy(buf[len .. len + tok.len], tok);
            len += tok.len;
        }
        if (gfx.ObjMesh.parse(testing.allocator, buf[0..len])) |mesh_val| {
            var mesh = mesh_val;
            mesh.deinit(testing.allocator);
        } else |_| {}
    }
}

// ============================================================================
// 5. Widget FX (src/fx.zig) & Charts Torture
// ============================================================================

fn dummyCustomShader(cell: *fx_mod.Cell, ctx: fx_mod.ShaderContext) void {
    if (ctx.x % 2 == 0) {
        cell.bold = true;
        cell.pushMark(0x0301);
    }
}

test "DST 5: Widget FX all kinds across pathological elapsed/duration & degenerate sizes" {
    const seed: u64 = 0xD570_0005_F1F2_F3F4;

    const all_kinds = [_]fx_mod.EffectKind{
        .none,   .fade_in,  .fade_out, .coalesce, .dissolve,
        .decrypt,.sweep_in, .glitch,   .pulse,    .zalgo,
        .custom,
    };
    const elapsed_vals = [_]f32{
        std.math.nan(f32),
        std.math.inf(f32),
        -std.math.inf(f32),
        -1.0,
        0.0,
        0.5,
        1.0,
        999.0,
    };
    const duration_vals = [_]f32{ 0.0, -1.0, std.math.nan(f32), 0.35 };
    const sizes = [_]struct { w: u16, h: u16 }{
        .{ .w = 0, .h = 0 },
        .{ .w = 1, .h = 1 },
        .{ .w = 2, .h = 1 },
        .{ .w = 1, .h = 2 },
        .{ .w = 3, .h = 3 },
        .{ .w = 24, .h = 6 },
    };

    var para = widgets.Paragraph.fromText("FX Torture: Hello Zalgo 🔥 中", .{ .wrap = true });
    const child = para.nodeSized(.{});

    var step: usize = 0;
    for (all_kinds) |kind| {
        for (elapsed_vals) |el| {
            const dur = duration_vals[step % duration_vals.len];
            var effect = fx_mod.Fx{
                .kind = kind,
                .duration_s = dur,
                .elapsed_s = el,
                .seed = seed +% step,
                .custom_fn = if (kind == .custom) dummyCustomShader else null,
            };
            _ = effect.progress();
            _ = effect.isActive();

            const fx_node = fx_mod.FxNode.init(child, effect);
            const node = fx_node.nodeSized(.{});

            for (sizes) |sz| {
                const bounds = Rect{ .x = 0, .y = 0, .w = sz.w, .h = sz.h };
                var arena = std.heap.ArenaAllocator.init(testing.allocator);
                defer arena.deinit();

                const res = try layout.renderTreeWithPositions(&node, bounds, arena.allocator());
                try verifyDrawCommandsInBounds(res.commands, bounds, seed, step);
                step += 1;
            }
        }
    }
}

test "DST 5: Charts (Plot, BoxPlot, Timeline, Heatmap, Candlestick) pathological datasets & resizes" {
    const seed: u64 = 0xD570_0005_C4A2_7500;
    var rng = Rng.init(seed);

    const nan = std.math.nan(f64);
    const inf = std.math.inf(f64);
    const ninf = -std.math.inf(f64);

    const ds_empty = [_]f64{};
    const ds_single = [_]f64{42.0};
    const ds_const = [_]f64{ 7.0, 7.0, 7.0, 7.0, 7.0 };
    const ds_all_nan = [_]f64{ nan, nan, nan, nan };
    const ds_infs = [_]f64{ ninf, inf, nan, 0.0, inf };
    const ds_huge = [_]f64{ -1e300, 0.0, 1e300, -1e150, 1e150 };
    const datasets = [_][]const f64{
        &ds_empty, &ds_single, &ds_const, &ds_all_nan, &ds_infs, &ds_huge,
    };

    const all_encoders = [_]gfx.Encoder{
        .half_block, .quadrant, .sextant, .octant, .braille, .shade, .ascii,
    };

    var step: usize = 0;
    for (datasets, 0..) |ys, di| {
        const layers = [_]chart.PlotLayer{
            .{ .line = .{ .series = .{ .name = "L", .ys = ys, .color = gradient.Rgb.fromHex(0x38E8FF) } } },
            .{ .area = .{ .series = .{ .name = "A", .ys = ys, .color = gradient.Rgb.fromHex(0x7CFC6E) } } },
            .{ .scatter = .{ .series = .{ .name = "S", .ys = ys, .color = gradient.Rgb.fromHex(0xFF5FA2) } } },
            .{ .rule_y = .{ .value = if (di == 3) nan else 7.0, .color = gradient.Rgb.fromHex(0xFFE066), .label = "ref" } },
            .{ .rule_x = .{ .value = if (di == 4) inf else 1.0, .color = gradient.Rgb.fromHex(0xFFE066), .label = "x" } },
        };

        var plot = chart.Plot.init(testing.allocator, .{
            .encoder = all_encoders[di % all_encoders.len],
            .title = "Torture Plot",
            .layers = &layers,
            .x_domain = if (di == 3) .{ nan, inf } else null,
            .y_domain = if (di == 4) .{ inf, ninf } else null,
        });
        defer plot.deinit();

        const groups = [_]chart.BoxGroup{
            .{ .label = "G1", .values = ys },
            .{ .label = "G2", .values = ys },
        };
        const box_h = chart.BoxPlot.init(.{ .groups = &groups, .title = "BoxH", .orientation = .horizontal });
        const box_v = chart.BoxPlot.init(.{ .groups = &groups, .title = "BoxV", .orientation = .vertical });

        const lanes = [_][]const u8{ "CPU", "GPU", "IO" };
        const spans = [_]chart.TimelineSpan{
            .{ .lane = 0, .start = nan, .end = inf, .label = "bad" },
            .{ .lane = 1, .start = 10.0, .end = 5.0, .label = "inverted" },
            .{ .lane = 2, .start = -1e100, .end = 1e100, .label = "huge" },
            .{ .lane = 99, .start = 0.0, .end = 1.0, .label = "oob-lane" },
        };
        const timeline = chart.Timeline.init(.{
            .lanes = if (di == 0) &.{} else &lanes,
            .spans = if (di == 0) &.{} else &spans,
            .title = "Trace",
        });

        const hm_modes = [_]chart.HeatmapCellMode{ .half_block, .full, .shade };
        const heatmap = chart.Heatmap.init(.{
            .values = ys,
            .rows = if (ys.len == 0) 0 else 2,
            .cols = if (ys.len == 0) 0 else @max(@as(usize, 1), ys.len / 2),
            .cell_mode = hm_modes[di % hm_modes.len],
        });

        const candles = [_]chart.Candle{
            .{ .open = nan, .high = nan, .low = nan, .close = nan, .label = "N" },
            .{ .open = inf, .high = ninf, .low = inf, .close = ninf, .label = "I" },
            .{ .open = 10.0, .high = 10.0, .low = 10.0, .close = 10.0, .label = "D" },
            .{ .open = -1e200, .high = 1e200, .low = -1e200, .close = 1e200, .label = "H" },
        };
        const candlestick = chart.Candlestick.init(.{
            .candles = if (di == 0) &.{} else &candles,
            .body_style = if (di % 2 == 0) .heavy_line else .block,
        });

        const chart_nodes = [_]LayoutNode{
            plot.nodeSized(.{}),
            box_h.nodeSized(.{}),
            box_v.nodeSized(.{}),
            timeline.nodeSized(.{}),
            heatmap.nodeSized(.{}),
            candlestick.nodeSized(.{}),
        };

        for (0..8) |_| {
            const sz = randomSize(&rng);
            const bounds = Rect{ .x = 0, .y = 0, .w = sz.w, .h = sz.h };

            for (&chart_nodes) |*cn| {
                var arena = std.heap.ArenaAllocator.init(testing.allocator);
                defer arena.deinit();

                const res = try layout.renderTreeWithPositions(cn, bounds, arena.allocator());
                try verifyDrawCommandsInBounds(res.commands, bounds, seed, step);
                step += 1;
            }

            // Exercise Plot hitTest, zoomX, panX with extreme/NaN inputs
            _ = plot.hitTest(0, 0);
            _ = plot.hitTest(65535, 65535);
            _ = chart.Plot.zoomX(.{ 0.0, 10.0 }, nan, 0.5, .{ 0.0, 10.0 });
            _ = chart.Plot.panX(.{ 0.0, 10.0 }, 10000, sz.w, .{ 0.0, 10.0 });
            plot.nextEncoder();
        }
    }
}

// ============================================================================
// 6. Stateful Interactive Widgets & TaskRunner Torture
// ============================================================================

test "DST 6: Stateful interactive widgets 300-step TapeOp storm (zero panics / zero leaks)" {
    const seed: u64 = 0xD570_0006_57A7_EF01;
    var rng = Rng.init(seed);
    const r = rng.random();

    var text_input = widgets.TextInput.init(testing.allocator, .{
        .placeholder = "Type here...",
        .focused = true,
    });
    defer text_input.deinit();

    var text_area = try widgets.TextArea.init(testing.allocator, .{
        .vi_enabled = true,
        .focused = true,
        .show_line_numbers = true,
        .syntax_lang = .zig,
    });
    defer text_area.deinit();
    try text_area.setText("line one\nline two 中日韓 🔥\nline three");

    const cols = [_]widgets.Column{
        .{ .header = "K", .width = .{ .fixed = 6 } },
        .{ .header = "Value", .width = .{ .grow = 1 } },
    };
    const r0 = [_][]const u8{ "a", "alpha" };
    const r1 = [_][]const u8{ "b", "beta 🔥" };
    const r2 = [_][]const u8{ "c", "gamma 中" };
    const rows = [_][]const []const u8{ &r0, &r1, &r2 };
    var table = widgets.Table.init(&cols, &rows, .{ .focused = true });

    var tree_nodes = [_]widgets.TreeNode{
        .{ .label = "root", .depth = 0, .is_branch = true, .expanded = true },
        .{ .label = "child-1", .depth = 1, .is_branch = true, .expanded = false },
        .{ .label = "leaf-1", .depth = 2, .is_branch = false },
        .{ .label = "child-2", .depth = 1, .is_branch = false },
    };
    var tree = widgets.TreeView.init(&tree_nodes, .{ .focused = true });

    var para = widgets.Paragraph.fromText("Accordion content", .{ .wrap = true });
    const p_node = para.nodeSized(.{});
    var acc_secs = [_]widgets.Accordion.Section{
        .{ .title = "S1", .expanded = true, .content = &p_node, .content_height = 2 },
        .{ .title = "S2", .expanded = false, .content = &p_node, .content_height = 2 },
    };
    var accordion = widgets.Accordion.init(&acc_secs, .{ .focused = true });

    var slider = widgets.Slider.init(.{ .min = -10.0, .max = 10.0, .value = 0.0, .step = 0.5, .focused = true });
    var button = widgets.Button.init("Submit 🔥", .{ .focused = true });

    const btn_node = button.node();
    var card = widgets.Card.init(&btn_node, .{ .title = "Action Card" });

    var cur_w: u16 = 80;
    var cur_h: u16 = 24;
    var raw_scratch: [64]u8 = undefined;

    for (0..300) |step| {
        const op = randomTapeOp(&rng, cur_w, cur_h, &raw_scratch);

        switch (op) {
            .resize => |sz| {
                cur_w = sz.w;
                cur_h = sz.h;
                table.setViewportSize(.{ .w = cur_w, .h = cur_h });
                tree.setViewportHeight(cur_h);
            },
            .key => |k| {
                // Periodically toggle Vi mode and fire Vi sequences (dd, yy, p, u, Ctrl+R)
                if (step % 17 == 0) text_area.toggleViMode();
                _ = try text_area.handleKey(k);
                _ = try text_input.handleKey(k);
                _ = table.handleKey(k);
                _ = tree.handleKey(k);
                _ = accordion.handleKey(k);
                _ = slider.handleKey(k);
                _ = button.handleKey(k);
            },
            .mouse => |m| {
                text_area.clickAt(m.x, m.y);
                if (m.kind == .scroll) {
                    const delta: i32 = if (m.button == .wheel_up) -3 else 3;
                    text_area.scrollBy(delta);
                    _ = table.scrollBy(delta);
                }
                _ = table.rowAtLocalY(m.y);
                if (tree.rowAtLocalY(m.y)) |idx| _ = tree.toggleNode(idx);
                if (accordion.headerAtLocalY(m.y)) |idx| accordion.toggle(idx);
                slider.setFromLocalX(m.x, cur_w);
                _ = button.handleClick();
            },
            .tick => |dt| {
                // Hammer Slider with NaN / Inf / negative / extreme floats
                slider.setValue(@as(f64, dt));
                slider.nudge(@as(f64, dt));
                if (r.uintLessThan(u8, 6) == 0) {
                    _ = try text_area.undo();
                } else if (r.uintLessThan(u8, 6) == 1) {
                    _ = try text_area.redo();
                } else if (r.uintLessThan(u8, 6) == 2) {
                    accordion.expandAll();
                } else if (r.uintLessThan(u8, 6) == 3) {
                    accordion.collapseAll();
                }
            },
            .raw_bytes => |bytes| {
                _ = try text_input.paste(bytes);
            },
        }

        // Render every stateful widget at the current (possibly degenerate) size and verify bounds
        const bounds = Rect{ .x = 0, .y = 0, .w = cur_w, .h = cur_h };
        const widget_nodes = [_]LayoutNode{
            text_input.node(),
            text_area.nodeSized(.{}),
            table.nodeSized(.{}),
            tree.nodeSized(.{}),
            accordion.nodeSized(.{}),
            slider.node(),
            button.node(),
            card.nodeSized(.{}),
        };

        for (&widget_nodes) |*wn| {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();

            const res = try layout.renderTreeWithPositions(wn, bounds, arena.allocator());
            try verifyDrawCommandsInBounds(res.commands, bounds, seed, step);
            probeHitMap(res.widget_positions, cur_w, cur_h);
        }
    }

    // Verify TextArea getTextAlloc succeeds cleanly without leaks
    const final_text = try text_area.getTextAlloc(testing.allocator);
    testing.allocator.free(final_text);
}

const StormMsg = union(enum) {
    tick: runtime.TaskId,
    finished: runtime.TaskId,
};

fn stormWorker(ctx: *const runtime.TaskContext(StormMsg), mode: u8) !void {
    ctx.emit(.{ .tick = ctx.id });
    if (mode == 0) {
        // Quick cooperative sleep (cancels fast)
        _ = ctx.sleepCheckCancel(15);
    } else if (mode == 1) {
        // Immediate error path
        return error.SimulatedFailure;
    } else {
        // Burst emit then exit
        var i: usize = 0;
        while (i < 4 and !ctx.isCancelled()) : (i += 1) {
            ctx.emit(.{ .tick = ctx.id });
        }
    }
    if (!ctx.isCancelled()) {
        ctx.emit(.{ .finished = ctx.id });
    }
}

test "DST 6: TaskRunner rapid spawn + immediate cancel storm (zero leaked threads / zero leaked bytes)" {
    const seed: u64 = 0xD570_0006_7A5C_5700;
    var rng = Rng.init(seed);
    const r = rng.random();

    var runner = runtime.TaskRunner(StormMsg).init(testing.allocator, testing.io);
    defer runner.deinit();

    var ids: [32]runtime.TaskId = undefined;
    var msg_buf: [64]StormMsg = undefined;

    for (0..32) |i| {
        const mode: u8 = @intCast(i % 3);
        ids[i] = try runner.spawn("storm-task", mode, stormWorker);

        // Immediately cancel ~60% of spawned tasks to race pending->running->cancelling
        if (r.uintLessThan(u8, 10) < 6) {
            _ = runner.cancel(ids[i]);
        }
        if (i % 5 == 0) {
            _ = runner.drainMessages(&msg_buf);
            _ = runner.reapFinished();
        }
    }

    // Cancel any remaining active tasks and drain; deinit() joins all threads & checks 0 leaks
    runner.cancelAll();
    _ = runner.drainMessages(&msg_buf);
    _ = runner.reapFinished();
}

test "DST 7: Phase 2 widgets (Checkbox, Switch, RadioGroup, Dropdown, ToastStack, ConfirmDialog, Markdown, Grid) + ColorTween/Keyframes storm" {
    const seed: u64 = 0xD570_0007_FA5E_2002;
    var rng = Rng.init(seed);
    const r = rng.random();

    const radio_opts = [_][]const u8{ "Fast", "Balanced", "Ultra 🚀", "日本語" };
    const drop_opts = [_][]const u8{ "Octant (2x4)", "Sextant (2x3)", "HalfBlock", "" };

    var cb = widgets.Checkbox.init("Enable CRT", .{ .checked = true, .focused = true });
    var sw = widgets.Switch.init("60 FPS", .{ .checked = false, .focused = true });
    var rg = widgets.RadioGroup.init(&radio_opts, .{ .selected = 1, .focused = true });
    var dd = widgets.Dropdown.init(&drop_opts, .{ .selected = 0, .open = true, .focused = true });
    var toasts = widgets.ToastStack.init(.{});
    var confirm = widgets.ConfirmDialog.init("Proceed?", "Destructive DST action.", .{});

    const md_payload =
        "# Heading 🚀\n\n" ++
        "Inline **bold**, *italic*, `code`, and broken **unclosed\n\n" ++
        "> Blockquote with 日本語\n\n" ++
        "- Bullet 1\n- Bullet 2\n\n" ++
        "```zig\nconst x: u32 = 42;\n```\n\n" ++
        "```unclosed\nfn orphan() {}\n";
    var md = widgets.Markdown.init(md_payload, .{});

    var card_inner_btn = widgets.Button.init("Grid Btn", .{});
    const card_inner = card_inner_btn.node();
    var card1 = widgets.Card.init(&card_inner, .{ .title = "Card 1", .badge = "OK" });
    var card2 = widgets.Card.init(&card_inner, .{ .title = "Card 2", .subtitle = "Wide" });
    var card3 = widgets.Card.init(&card_inner, .{ .title = "Card 3" });
    const grid_items = [_]LayoutNode{ card1.node(), card2.node(), card3.node() };
    var grid = widgets.Grid.init(&grid_items, .{ .min_col_width = 18, .col_gap = 1, .row_gap = 1, .row_height = 6 });

    // Exercise ColorTween & Keyframes with normal, negative, NaN, and Inf inputs
    const ct = anim_mod.ColorTween{
        .from = 0x102030,
        .to = 0xF0783C,
        .duration_s = 0.5,
        .easing = .in_out_cubic,
    };
    const kf = anim_mod.Keyframes(3){
        .stops = .{
            .{ .time_s = 0.0, .value = 0.0, .easing = .linear },
            .{ .time_s = 0.5, .value = 100.0, .easing = .out_back },
            .{ .time_s = 1.0, .value = 25.0, .easing = .in_out_quad },
        },
    };
    _ = ct.valueAt(std.math.nan(f32));
    _ = ct.valueAt(std.math.inf(f32));
    _ = ct.valueAt(-1.0);
    _ = ct.valueAt(0.25);
    _ = kf.valueAt(std.math.nan(f32));
    _ = kf.valueAt(-5.0);
    _ = kf.valueAt(0.25);
    _ = kf.valueAt(5.0);

    // Push overflow + NaN dt into ToastStack
    for (0..12) |i| {
        const lvl: widgets.ToastLevel = switch (i % 4) {
            0 => .info,
            1 => .success,
            2 => .warning,
            else => .danger,
        };
        toasts.push(lvl, "Storm payload message", 1.5);
    }
    toasts.tick(std.math.nan(f32));
    toasts.tick(-0.5);

    const keys = [_]Key{ .up, .down, .left, .right, .enter, .escape, .{ .char = ' ' }, .tab };
    for (0..120) |step| {
        const w: u16 = switch (r.uintLessThan(u8, 6)) {
            0 => 0,
            1 => 1,
            2 => 2,
            3 => 3,
            4 => 140,
            else => r.intRangeAtMost(u16, 4, 100),
        };
        const h: u16 = switch (r.uintLessThan(u8, 6)) {
            0 => 0,
            1 => 1,
            2 => 2,
            3 => 3,
            4 => 45,
            else => r.intRangeAtMost(u16, 4, 36),
        };
        const bounds = Rect{ .x = 0, .y = 0, .w = w, .h = h };

        const k = keys[r.uintLessThan(usize, keys.len)];
        _ = cb.handleKey(k);
        _ = sw.handleKey(k);
        _ = rg.handleKey(k);
        _ = dd.handleKey(k);
        _ = confirm.handleKey(k);
        toasts.tick(0.05);
        if (step % 15 == 0) {
            toasts.push(.info, "Ping re-push", 1.0);
        }

        const nodes = [_]LayoutNode{
            cb.node(),
            sw.node(),
            rg.node(),
            dd.node(),
            toasts.node(),
            confirm.node(),
            md.node(),
            grid.node(),
        };
        for (&nodes) |*n| {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const res = try layout.renderTreeWithPositions(n, bounds, arena.allocator());
            try verifyDrawCommandsInBounds(res.commands, bounds, seed, step);
            probeHitMap(res.widget_positions, w, h);
        }
    }
}

test "DST 8: Phase 3 AI Harness Kit (ChatView, AnsiLogView, StatusBar, TokenMeter, PopupMenu, PromptInput, PasteBuffer) storm" {
    const seed: u64 = 0xD570_0008_A14A_22E5;
    var rng = Rng.init(seed);
    const r = rng.random();

    // 1. Pathological Bracketed PasteBuffer fuzzing (1-byte splits, unterminated ESC[200~, embedded ESC, UTF-8)
    var pbuf = thermite.terminal.PasteBuffer.init(testing.allocator);
    defer pbuf.deinit();
    const paste_payloads = [_][]const u8{
        "\x1b[200~hello\r\nworld 🚀\x1b[201~",
        "\x1b[200~unterminated paste with \x1b[31mANSI\x1b[0m and \x00 NUL",
        "\x1b[200~\x1b[201~",
        "normal\x1b[200~mid\nline\x1b[201~tail",
    };
    for (paste_payloads) |payload| {
        for (payload) |byte| {
            const chunk = [1]u8{byte};
            var off: usize = 0;
            while (off < chunk.len) : (off += 1) {
                _ = try pbuf.feedStep(chunk[off..]);
            }
        }
        _ = try pbuf.flush();
    }

    // 2. ChatView with heterogeneous messages + NaN elapsed_s + CJK/emoji
    var chat_msgs = [_]widgets.ChatMessage{
        .{ .role = .user, .text = "Refactor allocator hygiene 🚀 日本語" },
        .{ .role = .thinking, .title = "Analyzing", .text = "Checking borrows...", .collapsed = false, .elapsed_s = std.math.nan(f32) },
        .{ .role = .tool, .title = "zig build test", .text = "455/455 passed", .tool_status = .running, .elapsed_s = 1.4, .spinner_frame = 2 },
        .{ .role = .assistant, .text = "# Done\n\n```zig\nconst x: u32 = 42;\n```\n" },
        .{ .role = .system, .text = "Context compacted." },
    };
    var chat = widgets.ChatView.init(&chat_msgs, .{ .sticky_bottom = true });

    // 3. AnsiLogView ring-buffer + malformed ANSI SGR/OSC/CSI storm
    var log_view = widgets.AnsiLogView.init(testing.allocator, .{ .max_lines = 16 });
    defer log_view.deinit();
    const ansi_chunks = [_][]const u8{
        "\x1b[1;32m[PASS]\x1b[0m test_one\r\n",
        "\x1b[38;5;208m[WARN]\x1b[0m 256-color\n",
        "\x1b[38;2;51;255;136m[RGB]\x1b[0m truecolor 🚀\n",
        "\x1b]0;osc title\x07after osc\rprogress 50%\rprogress 100%\n",
        "\x1b[999999;999;m\x1b[truncated",
        "bad-utf8:\xff\xfe\xfd\n",
    };
    for (0..24) |i| {
        try log_view.appendChunk(ansi_chunks[i % ansi_chunks.len]);
    }

    // 4. StatusBar + TokenMeter + PopupMenu + PromptInput
    const left_segs = [_]widgets.StatusBar.Segment{
        .{ .text = "gemini-4-neon", .badge = true, .priority = 3 },
        .{ .text = "main", .priority = 2 },
    };
    const right_segs = [_]widgets.StatusBar.Segment{
        .{ .text = "0.04$", .priority = 1 },
    };
    var status_bar = widgets.StatusBar.init(.{
        .left = &left_segs,
        .right = &right_segs,
        .streaming_label = "Streaming",
        .token_meter = .{ .used_tokens = 152_000, .max_tokens = 200_000 },
    });
    const popup_items = [_]widgets.PopupMenu.Item{
        .{ .label = "/compact", .detail = "Summarize context", .tag = "cmd" },
        .{ .label = "/clear", .detail = "Reset chat", .tag = "cmd" },
        .{ .label = "@src/phosphor.zig", .detail = "Core exports", .tag = "file" },
    };
    var popup = widgets.PopupMenu.init(&popup_items, .{ .query = "c", .title = "Commands" });

    var prompt = try widgets.PromptInput.init(testing.allocator, .{ .min_rows = 1, .max_rows = 5 });
    defer prompt.deinit();
    try prompt.handlePaste("line 1\r\nline 2\rline 3 🚀");
    try prompt.pushHistory("previous prompt");
    _ = try prompt.handleKey(.paste_start);
    _ = try prompt.handleKey(.enter); // must NOT submit inside paste!
    _ = try prompt.handleKey(.paste_end);

    const keys = [_]Key{ .up, .down, .left, .right, .enter, .escape, .tab, .{ .char = '/' }, .{ .char = 'c' }, .backspace };
    for (0..100) |step| {
        const w: u16 = switch (r.uintLessThan(u8, 6)) {
            0 => 0,
            1 => 1,
            2 => 2,
            3 => 3,
            4 => 140,
            else => r.intRangeAtMost(u16, 4, 100),
        };
        const h: u16 = switch (r.uintLessThan(u8, 6)) {
            0 => 0,
            1 => 1,
            2 => 2,
            3 => 3,
            4 => 40,
            else => r.intRangeAtMost(u16, 4, 30),
        };
        const bounds = Rect{ .x = 0, .y = 0, .w = w, .h = h };

        const k = keys[r.uintLessThan(usize, keys.len)];
        _ = chat.handleKey(k);
        _ = log_view.handleKey(k);
        _ = popup.handleKey(k);
        _ = try prompt.handleKey(k);
        _ = prompt.activeTrigger();
        if (step % 10 == 0) {
            chat_msgs[1].collapsed = !chat_msgs[1].collapsed;
            chat.onContentGrown(@max(w, 1));
            status_bar.spinner_frame +%= 1;
        }

        const nodes = [_]LayoutNode{
            chat.node(),
            log_view.node(),
            status_bar.node(),
            popup.node(),
            prompt.node(),
        };
        for (&nodes) |*n| {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const res = try layout.renderTreeWithPositions(n, bounds, arena.allocator());
            try verifyDrawCommandsInBounds(res.commands, bounds, seed, step);
            probeHitMap(res.widget_positions, w, h);
        }
    }
}
