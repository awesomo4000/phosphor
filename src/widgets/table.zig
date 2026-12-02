const std = @import("std");
const Allocator = std.mem.Allocator;
const layout = @import("../layout.zig");
const render_commands = @import("../render_commands.zig");
const effect_mod = @import("../effect.zig");
const Key = @import("thermite").terminal.Key;

const LayoutNode = layout.LayoutNode;
const LocalWidgetVTable = layout.LocalWidgetVTable;
const LayoutSize = layout.Size;
const Sizing = layout.Sizing;
const DrawCommand = render_commands.DrawCommand;
const Style = render_commands.Style;
const Effect = effect_mod.Effect;

/// Width sizing policy for a table column.
pub const ColumnWidth = union(enum) {
    fixed: u16,
    percent: u8,
    grow: u16,
    min: u16,
};

/// Column specification for `Table`.
pub const Column = struct {
    header: []const u8,
    width: ColumnWidth = .{ .grow = 1 },
    header_style: ?Style = null,
    cell_style: ?Style = null,
};

/// Scrollable, selectable data table with column width distribution,
/// optional header + `─┼─` separator, per-cell word wrapping, continuous `│`
/// column dividers, keyboard navigation, and HitMap row hit-testing.
pub const Table = struct {
    columns: []const Column,
    rows: []const []const []const u8,
    selected: usize = 0,
    hovered: ?usize = null,
    scroll_offset: usize = 0,
    /// Viewport body height hint used for page_up / page_down / scroll clamping.
    page_size: usize = 10,
    /// Optional viewport width hint used by `rowAtLocalY` for wrapped multi-line rows.
    viewport_width: u16 = 0,
    focused: bool = true,
    show_header: bool = true,
    wrap_cells: bool = true,

    /// Minimalist defaults: transparent terminal background, clean accent foreground,
    /// subtle foreground lift on hover, non-bold box-drawing dividers.
    style: Style = .{},
    header_style: Style = .{ .bold = true },
    border_style: Style = .{ .dim = true },
    highlight_style: Style = .{ .fg = .{ .ansi = .light_cyan }, .bold = true },
    hover_style: Style = .{ .fg = .{ .ansi = .white } },

    pub const Options = struct {
        selected: usize = 0,
        hovered: ?usize = null,
        scroll_offset: usize = 0,
        page_size: usize = 10,
        viewport_width: u16 = 0,
        focused: bool = true,
        show_header: bool = true,
        wrap_cells: bool = true,
        style: Style = .{},
        header_style: Style = .{ .bold = true },
        border_style: Style = .{ .dim = true },
        highlight_style: Style = .{ .fg = .{ .ansi = .light_cyan }, .bold = true },
        hover_style: Style = .{ .fg = .{ .ansi = .white } },
    };

    pub const Action = union(enum) {
        none,
        selection_changed: usize,
        selected: usize,
    };

    pub fn init(columns: []const Column, rows: []const []const []const u8, opts: Options) Table {
        const clamped = if (rows.len == 0) 0 else @min(opts.selected, rows.len - 1);
        return .{
            .columns = columns,
            .rows = rows,
            .selected = clamped,
            .hovered = opts.hovered,
            .scroll_offset = opts.scroll_offset,
            .page_size = @max(opts.page_size, 1),
            .viewport_width = opts.viewport_width,
            .focused = opts.focused,
            .show_header = opts.show_header,
            .wrap_cells = opts.wrap_cells,
            .style = opts.style,
            .header_style = opts.header_style,
            .border_style = opts.border_style,
            .highlight_style = opts.highlight_style,
            .hover_style = opts.hover_style,
        };
    }

    pub fn selectedRow(self: *const Table) ?[]const []const u8 {
        if (self.rows.len == 0 or self.selected >= self.rows.len) return null;
        return self.rows[self.selected];
    }

    /// Number of vertical rows reserved by the header and `─┼─` separator rule.
    pub fn headerHeight(self: *const Table) u16 {
        return if (self.show_header and self.columns.len > 0) 2 else 0;
    }

    /// Ensure `scroll_offset` keeps `selected` inside a viewport of `visible_rows`
    /// visual lines (accounting for wrapped multi-line rows when `viewport_width > 0`),
    /// and clamps cleanly at the bottom without overscrolling past the last row.
    pub fn ensureVisible(self: *Table, visible_rows: usize) void {
        self.scroll_offset = self.resolveScrollStart(self.viewport_width, visible_rows);
    }

    /// Scroll the viewport directly by `delta` data rows (positive = down, negative = up),
    /// clamping strictly to `[0..maxScrollStart]` without moving `selected`.
    /// Ideal for smooth mouse-wheel scrolling without dead zones or selection jumping.
    pub fn scrollBy(self: *Table, delta: i32) bool {
        if (delta == 0 or self.rows.len == 0) return false;
        const max_start = self.maxScrollStart(self.viewport_width, self.page_size);
        const prev = self.scroll_offset;
        if (delta > 0) {
            const step: usize = @intCast(delta);
            self.scroll_offset = @min(self.scroll_offset +| step, max_start);
        } else {
            const step: usize = @intCast(-@as(i64, delta));
            self.scroll_offset = @min(self.scroll_offset -| step, max_start);
        }
        self.hovered = null;
        return self.scroll_offset != prev;
    }

    /// Earliest row index from which all remaining rows fit within `body_h` visual lines.
    pub fn maxScrollStart(self: *const Table, width: u16, body_h: usize) usize {
        if (self.rows.len == 0 or body_h == 0) return 0;

        const use_wrap = self.wrap_cells and width > 0 and self.columns.len > 0;
        var stack_widths: [64]u16 = undefined;
        var heap_widths: ?[]u16 = null;
        defer if (heap_widths) |hw| std.heap.page_allocator.free(hw);

        var col_widths: []u16 = &.{};
        if (use_wrap) {
            col_widths = if (self.columns.len <= stack_widths.len)
                stack_widths[0..self.columns.len]
            else blk: {
                heap_widths = std.heap.page_allocator.alloc(u16, self.columns.len) catch null;
                break :blk if (heap_widths) |hw| hw else &.{};
            };
            if (col_widths.len == self.columns.len) {
                computeColumnWidthsInto(self.columns, width, col_widths);
            }
        }

        var max_start: usize = self.rows.len - 1;
        var tail_h: usize = 0;
        var i: usize = self.rows.len;
        while (i > 0) {
            i -= 1;
            const rh: usize = if (col_widths.len == 0) 1 else rowWrappedHeight(self.rows[i], col_widths);
            if (tail_h + rh <= body_h) {
                tail_h += rh;
                max_start = i;
            } else {
                break;
            }
        }
        return max_start;
    }

    /// Clamped viewport start row (respects wheel-scrolled `scroll_offset` without snapping to `selected`).
    fn clampedScrollStart(self: *const Table, width: u16, body_h: usize) usize {
        if (self.rows.len == 0 or body_h == 0) return 0;
        return @min(self.scroll_offset, self.maxScrollStart(width, body_h));
    }

    /// Compute the exact first visible data row index for a viewport of `width` cols
    /// and `body_h` visual body lines, ensuring `self.selected` is visible and
    /// clamping at the bottom so trailing rows fill the viewport cleanly.
    fn resolveScrollStart(self: *const Table, width: u16, body_h: usize) usize {
        if (self.rows.len == 0 or body_h == 0) return 0;

        const use_wrap = self.wrap_cells and width > 0 and self.columns.len > 0;
        var stack_widths: [64]u16 = undefined;
        var heap_widths: ?[]u16 = null;
        defer if (heap_widths) |hw| std.heap.page_allocator.free(hw);

        var col_widths: []u16 = &.{};
        if (use_wrap) {
            col_widths = if (self.columns.len <= stack_widths.len)
                stack_widths[0..self.columns.len]
            else blk: {
                heap_widths = std.heap.page_allocator.alloc(u16, self.columns.len) catch null;
                break :blk if (heap_widths) |hw| hw else &.{};
            };
            if (col_widths.len == self.columns.len) {
                computeColumnWidthsInto(self.columns, width, col_widths);
            }
        }

        const measure = struct {
            fn rowH(rows: []const []const []const u8, idx: usize, cw: []const u16) usize {
                if (cw.len == 0) return 1;
                return rowWrappedHeight(rows[idx], cw);
            }
        }.rowH;

        const max_start = self.maxScrollStart(width, body_h);
        const sel = @min(self.selected, self.rows.len - 1);
        var start = @min(self.scroll_offset, max_start);
        if (sel < start) {
            start = sel;
        } else {
            var vis_h: usize = 0;
            var r: usize = start;
            while (r <= sel) : (r += 1) {
                vis_h += measure(self.rows, r, col_widths);
            }
            while (vis_h > body_h and start < sel) {
                vis_h -= measure(self.rows, start, col_widths);
                start += 1;
            }
        }

        return start;
    }

    /// Update viewport body row height (call on init/resize so scrolling matches the real pane height).
    pub fn setViewportHeight(self: *Table, rows: usize) void {
        self.page_size = @max(rows, 1);
        self.ensureVisible(self.page_size);
    }

    /// Update full viewport size (width + total height including header) for accurate
    /// wrapped-row hit-testing in `rowAtLocalY` and scroll clamping.
    pub fn setViewportSize(self: *Table, size: LayoutSize) void {
        self.viewport_width = size.w;
        const body_rows: usize = size.h -| self.headerHeight();
        self.setViewportHeight(body_rows);
    }

    /// Pure key handler for row navigation and selection.
    /// Clears `hovered` on arrow/navigation keys.
    pub fn handleKey(self: *Table, key: Key) Action {
        if (!self.focused or self.rows.len == 0) return .none;

        const prev = self.selected;
        switch (key) {
            .up => {
                self.hovered = null;
                if (self.selected > 0) self.selected -= 1;
            },
            .down => {
                self.hovered = null;
                if (self.selected + 1 < self.rows.len) self.selected += 1;
            },
            .page_up => {
                self.hovered = null;
                self.selected -|= self.page_size;
            },
            .page_down => {
                self.hovered = null;
                self.selected = @min(self.selected + self.page_size, self.rows.len - 1);
            },
            .home => {
                self.hovered = null;
                self.selected = 0;
            },
            .end => {
                self.hovered = null;
                self.selected = self.rows.len - 1;
            },
            .enter => {
                return .{ .selected = self.selected };
            },
            else => return .none,
        }

        if (self.selected != prev) {
            self.ensureVisible(self.page_size);
            return .{ .selection_changed = self.selected };
        }
        return .none;
    }

    /// TEA helper returning `Effect(Msg)` on selection change or confirmation.
    pub fn handleKeyEffect(
        self: *Table,
        comptime Msg: type,
        key: Key,
        callbacks: struct {
            on_change: ?*const fn (usize) Msg = null,
            on_select: ?*const fn (usize) Msg = null,
        },
    ) Effect(Msg) {
        return switch (self.handleKey(key)) {
            .none => .none,
            .selection_changed => |idx| if (callbacks.on_change) |f| .{ .dispatch = f(idx) } else .none,
            .selected => |idx| if (callbacks.on_select) |f| .{ .dispatch = f(idx) } else .none,
        };
    }

    /// Return the data row index at widget-local vertical coordinate `y`,
    /// or `null` if `y` hits the header, separator rule, or empty space below the rows.
    /// Uses `self.viewport_width` when set to account for wrapped multi-line cells.
    pub fn rowAtLocalY(self: *const Table, y: u16) ?usize {
        return self.rowAtLocalYForWidth(y, self.viewport_width);
    }

    /// Return the data row index at widget-local `y` for an explicit widget `width`
    /// (useful with `HitMap` bounds without mutating `viewport_width`).
    pub fn rowAtLocalYForWidth(self: *const Table, y: u16, width: u16) ?usize {
        if (self.rows.len == 0 or self.columns.len == 0) return null;

        const hdr = self.headerHeight();
        if (y < hdr) return null;

        const body_y: usize = y - hdr;
        const start = self.clampedScrollStart(width, self.page_size);

        if (width == 0 or !self.wrap_cells) {
            const idx = start + body_y;
            return if (idx < self.rows.len) idx else null;
        }

        var stack_widths: [64]u16 = undefined;
        var heap_widths: ?[]u16 = null;
        defer if (heap_widths) |hw| std.heap.page_allocator.free(hw);

        const col_widths: []u16 = if (self.columns.len <= stack_widths.len)
            stack_widths[0..self.columns.len]
        else blk: {
            heap_widths = std.heap.page_allocator.alloc(u16, self.columns.len) catch {
                const idx = start + body_y;
                return if (idx < self.rows.len) idx else null;
            };
            break :blk heap_widths.?;
        };
        computeColumnWidthsInto(self.columns, width, col_widths);

        var cur_y: usize = 0;
        var row_idx: usize = start;
        while (row_idx < self.rows.len) : (row_idx += 1) {
            const rh = rowWrappedHeight(self.rows[row_idx], col_widths);
            if (body_y < cur_y + rh) return row_idx;
            cur_y += rh;
        }
        return null;
    }

    const DividerKind = enum {
        none,
        compact, // "│" / "┼" (1 col)
        wide, // " │ " / "─┼─" (3 cols)

        fn width(self: DividerKind) u16 {
            return switch (self) {
                .none => 0,
                .compact => 1,
                .wide => 3,
            };
        }

        fn verticalGlyph(self: DividerKind) []const u8 {
            return switch (self) {
                .none => "",
                .compact => "│",
                .wide => " │ ",
            };
        }

        fn crossGlyph(self: DividerKind) []const u8 {
            return switch (self) {
                .none => "",
                .compact => "┼",
                .wide => "─┼─",
            };
        }
    };

    fn chooseDivider(col_count: usize, total_width: u16) DividerKind {
        if (col_count <= 1) return .none;
        const gaps: usize = col_count - 1;
        if (total_width >= col_count + gaps * 3) return .wide;
        if (total_width >= col_count + gaps) return .compact;
        return .none;
    }

    /// Compute column widths for `total_width` (caller owns returned slice).
    pub fn computeColumnWidths(self: *const Table, total_width: u16, allocator: Allocator) ![]u16 {
        const widths = try allocator.alloc(u16, self.columns.len);
        computeColumnWidthsInto(self.columns, total_width, widths);
        return widths;
    }

    fn computeColumnWidthsInto(columns: []const Column, total_width: u16, out: []u16) void {
        @memset(out, 0);
        if (columns.len == 0 or total_width == 0) return;

        const div = chooseDivider(columns.len, total_width);
        const total_div_w: u16 = @intCast(@min((columns.len - 1) * @as(usize, div.width()), 65535));
        const content_w: u16 = total_width -| total_div_w;
        if (content_w == 0) return;

        var used: u32 = 0;
        var total_grow_weight: u32 = 0;
        var min_count: u32 = 0;

        // Pass 1: allocate fixed, percent, and min floors
        for (columns, 0..) |col, i| {
            switch (col.width) {
                .fixed => |w| {
                    out[i] = w;
                    used += w;
                },
                .percent => |p| {
                    const clamped_p: u32 = @min(p, 100);
                    var w: u16 = @intCast((@as(u32, content_w) * clamped_p) / 100);
                    if (w == 0 and clamped_p > 0 and content_w > 0) w = 1;
                    out[i] = w;
                    used += w;
                },
                .min => |m| {
                    out[i] = m;
                    used += m;
                    min_count += 1;
                },
                .grow => |weight| {
                    total_grow_weight += @max(weight, 1);
                },
            }
        }

        // Pass 2: if initial allocations exceed content_w, shrink cleanly from right to left
        if (used > content_w) {
            var excess: u32 = used - content_w;
            var i: usize = columns.len;
            while (i > 0 and excess > 0) {
                i -= 1;
                const take: u16 = @intCast(@min(@as(u32, out[i]), excess));
                out[i] -= take;
                excess -= take;
            }
            return;
        }

        // Pass 3: distribute remaining space to .grow columns (or .min columns if no .grow)
        const remaining: u32 = @as(u32, content_w) - used;
        if (remaining == 0) return;

        if (total_grow_weight > 0) {
            var distributed: u32 = 0;
            for (columns, 0..) |col, i| {
                if (col.width == .grow) {
                    const weight: u32 = @max(col.width.grow, 1);
                    const share: u16 = @intCast((remaining * weight) / total_grow_weight);
                    out[i] +|= share;
                    distributed += share;
                }
            }
            var rem = remaining - distributed;
            for (columns, 0..) |col, i| {
                if (rem == 0) break;
                if (col.width == .grow) {
                    out[i] +|= 1;
                    rem -= 1;
                }
            }
        } else if (min_count > 0) {
            const per_min: u16 = @intCast(remaining / min_count);
            var rem = remaining % min_count;
            for (columns, 0..) |col, i| {
                if (col.width == .min) {
                    out[i] +|= per_min;
                    if (rem > 0) {
                        out[i] +|= 1;
                        rem -= 1;
                    }
                }
            }
        }
    }

    pub fn localWidget(self: *const Table) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
        };
    }

    pub fn node(self: *const Table) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn nodeSized(self: *const Table, sizing: Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn measureWidth(self: *const Table) u16 {
        if (self.columns.len == 0) return 0;
        var total: usize = (self.columns.len - 1) * 3; // " │ "
        for (self.columns, 0..) |col, c| {
            var col_w: usize = utf8ColumnCount(col.header);
            switch (col.width) {
                .fixed => |w| col_w = @max(col_w, w),
                .min => |m| col_w = @max(col_w, m),
                else => {},
            }
            for (self.rows) |row| {
                if (c < row.len) {
                    col_w = @max(col_w, utf8ColumnCount(row[c]));
                }
            }
            total += col_w;
        }
        return @intCast(@min(total, 65535));
    }

    pub fn measureHeight(self: *const Table, available_width: u16) u16 {
        if (self.columns.len == 0) return 0;
        const hdr: usize = self.headerHeight();
        if (self.rows.len == 0) return @intCast(hdr);

        if (!self.wrap_cells or available_width == 0) {
            return @intCast(@min(hdr + self.rows.len, 65535));
        }

        var stack_widths: [64]u16 = undefined;
        var heap_widths: ?[]u16 = null;
        defer if (heap_widths) |hw| std.heap.page_allocator.free(hw);

        const col_widths: []u16 = if (self.columns.len <= stack_widths.len)
            stack_widths[0..self.columns.len]
        else blk: {
            heap_widths = std.heap.page_allocator.alloc(u16, self.columns.len) catch {
                return @intCast(@min(hdr + self.rows.len, 65535));
            };
            break :blk heap_widths.?;
        };
        computeColumnWidthsInto(self.columns, available_width, col_widths);

        var total: usize = hdr;
        for (self.rows) |row| {
            total += rowWrappedHeight(row, col_widths);
        }
        return @intCast(@min(total, 65535));
    }

    fn getPreferredWidth(ptr: *anyopaque) u16 {
        const self: *const Table = @ptrCast(@alignCast(ptr));
        return self.measureWidth();
    }

    fn getPreferredHeight(ptr: *anyopaque, width: u16) u16 {
        const self: *const Table = @ptrCast(@alignCast(ptr));
        return self.measureHeight(width);
    }

    fn utf8ColumnCount(str: []const u8) usize {
        var cols: usize = 0;
        var i: usize = 0;
        while (i < str.len) {
            const cp_len = std.unicode.utf8ByteSequenceLength(str[i]) catch 1;
            if (i + cp_len > str.len) break;
            i += cp_len;
            cols += 1;
        }
        return cols;
    }

    fn utf8BytesForColumns(str: []const u8, max_cols: u16) usize {
        var cols: u16 = 0;
        var bytes: usize = 0;
        while (bytes < str.len and cols < max_cols) {
            const cp_len = std.unicode.utf8ByteSequenceLength(str[bytes]) catch 1;
            if (bytes + cp_len > str.len) break;
            bytes += cp_len;
            cols += 1;
        }
        return bytes;
    }

    fn countWrappedLinesSlice(text: []const u8, max_cols: u16) usize {
        if (max_cols == 0) return 0;
        if (text.len == 0) return 1;

        var count: usize = 0;
        var para_iter = std.mem.splitScalar(u8, text, '\n');
        while (para_iter.next()) |para| {
            if (para.len == 0) {
                count += 1;
                continue;
            }
            var rem = para;
            while (rem.len > 0) {
                const fit = utf8BytesForColumns(rem, max_cols);
                if (fit == 0) break;
                if (fit >= rem.len) {
                    count += 1;
                    break;
                }
                var cut = fit;
                if (rem[fit] != ' ') {
                    if (std.mem.lastIndexOfScalar(u8, rem[0..fit], ' ')) |sp| {
                        if (sp > 0) cut = sp;
                    }
                }
                count += 1;
                rem = rem[cut..];
                while (rem.len > 0 and rem[0] == ' ') {
                    rem = rem[1..];
                }
            }
        }
        return count;
    }

    fn rowWrappedHeight(row: []const []const u8, col_widths: []const u16) usize {
        var max_h: usize = 1;
        for (col_widths, 0..) |cw, c| {
            if (cw == 0) continue;
            const cell = if (c < row.len) row[c] else "";
            const h = countWrappedLinesSlice(cell, cw);
            if (h > max_h) max_h = h;
        }
        return max_h;
    }

    fn appendStyledText(
        commands: *std.ArrayListUnmanaged(DrawCommand),
        allocator: Allocator,
        x: u16,
        y: u16,
        text: []const u8,
        st: Style,
    ) !void {
        if (text.len == 0) return;
        try commands.append(allocator, .{ .move_cursor = .{ .x = x, .y = y } });
        const has_style = !st.isEmpty();
        if (has_style) {
            try commands.append(allocator, .{ .set_style = st });
        }
        try commands.append(allocator, .{ .draw_text = .{ .text = text } });
        if (has_style) {
            try commands.append(allocator, .reset_attributes);
        }
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const self: *const Table = @ptrCast(@alignCast(ptr));
        var commands: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer commands.deinit(allocator);

        if (size.w == 0 or size.h == 0 or self.columns.len == 0) {
            return commands.toOwnedSlice(allocator);
        }

        const col_widths = try self.computeColumnWidths(size.w, allocator);
        defer allocator.free(col_widths);

        const div = chooseDivider(self.columns.len, size.w);
        const div_w = div.width();

        var cur_y: u16 = 0;

        // 1. Optional Header + ─┼─ separator rule
        if (self.show_header) {
            // Header row at y = 0
            var cur_x: u16 = 0;
            var drew_hdr = false;
            for (self.columns, 0..) |col, c| {
                const cw = col_widths[c];
                if (cw == 0) continue;
                if (drew_hdr and div_w > 0) {
                    if (cur_x + div_w > size.w) break;
                    try appendStyledText(&commands, allocator, cur_x, cur_y, div.verticalGlyph(), self.border_style);
                    cur_x += div_w;
                }
                if (cur_x >= size.w) break;
                const avail = @min(cw, size.w - cur_x);
                const fit = utf8BytesForColumns(col.header, avail);
                const st = col.header_style orelse self.header_style;
                try appendStyledText(&commands, allocator, cur_x, cur_y, col.header[0..fit], st);
                cur_x += avail;
                drew_hdr = true;
            }
            cur_y += 1;

            // Separator rule at y = 1 (─┼─)
            if (cur_y < size.h) {
                var sep_buf: std.ArrayListUnmanaged(u8) = .empty;
                errdefer sep_buf.deinit(allocator);
                var sep_cols: u16 = 0;
                var drew_any = false;

                for (col_widths) |cw| {
                    if (cw == 0) continue;
                    if (drew_any and div_w > 0) {
                        if (sep_cols + div_w > size.w) break;
                        try sep_buf.appendSlice(allocator, div.crossGlyph());
                        sep_cols += div_w;
                    }
                    if (sep_cols >= size.w) break;
                    const avail = @min(cw, size.w - sep_cols);
                    for (0..avail) |_| {
                        try sep_buf.appendSlice(allocator, "─");
                    }
                    sep_cols += avail;
                    drew_any = true;
                }

                if (sep_buf.items.len > 0) {
                    const sep_str = try sep_buf.toOwnedSlice(allocator);
                    try appendStyledText(&commands, allocator, 0, cur_y, sep_str, self.border_style);
                } else {
                    sep_buf.deinit(allocator);
                }
                cur_y += 1;
            }
        }

        if (cur_y >= size.h or self.rows.len == 0) {
            return commands.toOwnedSlice(allocator);
        }

        // 2. Data rows with per-cell word wrapping and continuous │ column dividers
        const body_h: usize = size.h - cur_y;
        const start = self.clampedScrollStart(size.w, body_h);

        // Reusable slice of wrapped lines per column for each row
        const wrapped_cols = try allocator.alloc([]const []const u8, self.columns.len);
        defer allocator.free(wrapped_cols);

        var row_idx: usize = start;
        while (row_idx < self.rows.len and cur_y < size.h) : (row_idx += 1) {
            const row = self.rows[row_idx];
            const is_selected = row_idx == self.selected;
            const is_hovered = if (self.hovered) |h| h == row_idx else false;

            var row_h: usize = 1;
            var wrapped_count: usize = 0;
            errdefer {
                for (0..wrapped_count) |k| {
                    if (wrapped_cols[k].len > 0) allocator.free(wrapped_cols[k]);
                }
            }

            for (0..self.columns.len) |c| {
                const cw = col_widths[c];
                const cell = if (c < row.len) row[c] else "";
                if (cw == 0) {
                    wrapped_cols[c] = &.{};
                } else if (self.wrap_cells) {
                    const lines = try layout.wrapText(allocator, cell, cw);
                    wrapped_cols[c] = lines;
                    if (lines.len > row_h) row_h = lines.len;
                } else {
                    const fit = utf8BytesForColumns(cell, cw);
                    const single = try allocator.alloc([]const u8, 1);
                    single[0] = cell[0..fit];
                    wrapped_cols[c] = single;
                }
                wrapped_count = c + 1;
            }
            defer {
                for (0..self.columns.len) |k| {
                    if (wrapped_cols[k].len > 0) allocator.free(wrapped_cols[k]);
                }
            }

            for (0..row_h) |sub_line| {
                if (cur_y >= size.h) break;
                var cur_x: u16 = 0;
                var drew_any = false;

                for (self.columns, 0..) |col, c| {
                    const cw = col_widths[c];
                    if (cw == 0) continue;

                    if (drew_any and div_w > 0) {
                        if (cur_x + div_w > size.w) break;
                        // Non-bold continuous vertical divider on every wrapped line
                        try appendStyledText(&commands, allocator, cur_x, cur_y, div.verticalGlyph(), self.border_style);
                        cur_x += div_w;
                    }
                    if (cur_x >= size.w) break;

                    const avail = @min(cw, size.w - cur_x);
                    if (sub_line < wrapped_cols[c].len) {
                        const line_text = wrapped_cols[c][sub_line];
                        const fit = utf8BytesForColumns(line_text, avail);
                        const cell_st = if (is_selected)
                            self.highlight_style
                        else if (is_hovered)
                            self.hover_style
                        else
                            col.cell_style orelse self.style;
                        try appendStyledText(&commands, allocator, cur_x, cur_y, line_text[0..fit], cell_st);
                    }
                    cur_x += avail;
                    drew_any = true;
                }
                cur_y += 1;
            }
        }

        return commands.toOwnedSlice(allocator);
    }
};

// ─────────────────────────────────────────────────────────────
// Tests
// ─────────────────────────────────────────────────────────────

test "Table column width distribution (fixed, percent, min, grow)" {
    const cols = [_]Column{
        .{ .header = "ID", .width = .{ .fixed = 6 } },
        .{ .header = "Pct", .width = .{ .percent = 25 } },
        .{ .header = "Min", .width = .{ .min = 8 } },
        .{ .header = "Grow1", .width = .{ .grow = 1 } },
        .{ .header = "Grow2", .width = .{ .grow = 2 } },
    };
    const t = Table.init(&cols, &.{}, .{});

    // Total width 60, 4 wide dividers (" │ " = 3 each = 12) -> content_w = 48
    // fixed=6, percent(25% of 48)=12, min=8 -> used=26, remaining=22
    // grow(1) + grow(2) -> 22/3 = 7 rem 1 -> grow1 gets 7+1=8, grow2 gets 14
    const widths = try t.computeColumnWidths(60, std.testing.allocator);
    defer std.testing.allocator.free(widths);

    try std.testing.expectEqual(@as(u16, 6), widths[0]);
    try std.testing.expectEqual(@as(u16, 12), widths[1]);
    try std.testing.expectEqual(@as(u16, 8), widths[2]);
    try std.testing.expectEqual(@as(u16, 8), widths[3]);
    try std.testing.expectEqual(@as(u16, 14), widths[4]);

    var sum: u16 = 0;
    for (widths) |w| sum += w;
    try std.testing.expectEqual(@as(u16, 48), sum);
}

test "Table renders header, ─┼─ separator, and multi-line wrapped cells with continuous │ dividers" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const cols = [_]Column{
        .{ .header = "Name", .width = .{ .fixed = 6 } },
        .{ .header = "Notes", .width = .{ .fixed = 10 } },
    };
    const r0 = [_][]const u8{ "Alpha", "Hello world from zig" };
    const r1 = [_][]const u8{ "Beta", "Short" };
    const rows = [_][]const []const u8{ &r0, &r1 };

    const t = Table.init(&cols, &rows, .{});
    // Width = 6 + 3 (" │ ") + 10 = 19
    // Row 0 wraps "Hello world from zig" at width 10 into:
    //   "Hello" (y=2), "world from" (y=3), "zig" (y=4) -> height 3!
    // Row 1 is height 1 at y=5.
    // Total height = 2 (header+sep) + 3 + 1 = 6
    try std.testing.expectEqual(@as(u16, 6), t.measureHeight(19));

    const cmds = try t.localWidget().view(.{ .w = 19, .h = 8 }, alloc);

    var saw_sep = false;
    var divider_ys: [8]bool = @splat(false);
    var saw_zig = false;
    var cur_y: u16 = 0;

    for (cmds) |cmd| {
        switch (cmd) {
            .move_cursor => |p| cur_y = p.y,
            .draw_text => |dt| {
                if (std.mem.indexOf(u8, dt.text, "─┼─") != null) saw_sep = true;
                if (std.mem.eql(u8, dt.text, " │ ") and cur_y < 8) divider_ys[cur_y] = true;
                if (std.mem.eql(u8, dt.text, "zig") and cur_y == 4) saw_zig = true;
            },
            else => {},
        }
    }

    try std.testing.expect(saw_sep);
    try std.testing.expect(saw_zig);
    // Continuous │ on header (0), all 3 wrapped lines of row 0 (2, 3, 4), and row 1 (5)
    try std.testing.expect(divider_ys[0]);
    try std.testing.expect(divider_ys[2]);
    try std.testing.expect(divider_ys[3]);
    try std.testing.expect(divider_ys[4]);
    try std.testing.expect(divider_ys[5]);
}

test "Table keyboard navigation, scrolling, enter, hover clear on arrow keys, and rowAtLocalY" {
    const cols = [_]Column{
        .{ .header = "Name", .width = .{ .fixed = 6 } },
        .{ .header = "Desc", .width = .{ .fixed = 10 } },
    };
    const r0 = [_][]const u8{ "R0", "One two three four" }; // wraps to 2 lines at w=10 ("One two", "three four")
    const r1 = [_][]const u8{ "R1", "Short" }; // 1 line
    const r2 = [_][]const u8{ "R2", "Short" };
    const r3 = [_][]const u8{ "R3", "Short" };
    const r4 = [_][]const u8{ "R4", "Short" };
    const rows = [_][]const []const u8{ &r0, &r1, &r2, &r3, &r4 };

    var t = Table.init(&cols, &rows, .{ .page_size = 2 });
    t.setViewportSize(.{ .w = 19, .h = 6 }); // header=2, body=4

    // Hit-testing with wrapped row 0 (lines y=2 and y=3 -> row 0, y=4 -> row 1)
    try std.testing.expectEqual(@as(?usize, null), t.rowAtLocalY(0)); // header
    try std.testing.expectEqual(@as(?usize, null), t.rowAtLocalY(1)); // separator
    try std.testing.expectEqual(@as(?usize, 0), t.rowAtLocalY(2));
    try std.testing.expectEqual(@as(?usize, 0), t.rowAtLocalY(3));
    try std.testing.expectEqual(@as(?usize, 1), t.rowAtLocalY(4));
    try std.testing.expectEqual(@as(?usize, 2), t.rowAtLocalY(5));

    // Hover is cleared on arrow keys (even at top boundary!)
    t.hovered = 2;
    try std.testing.expectEqual(Table.Action.none, t.handleKey(.up));
    try std.testing.expectEqual(@as(?usize, null), t.hovered);

    // Down / End / PageUp / Home / Enter
    t.hovered = 3;
    try std.testing.expectEqual(Table.Action{ .selection_changed = 1 }, t.handleKey(.down));
    try std.testing.expectEqual(@as(?usize, null), t.hovered);

    t.setViewportHeight(2);
    try std.testing.expectEqual(Table.Action{ .selection_changed = 4 }, t.handleKey(.end));
    try std.testing.expectEqual(@as(usize, 3), t.scroll_offset);
    try std.testing.expectEqual(Table.Action{ .selection_changed = 2 }, t.handleKey(.page_up));
    try std.testing.expectEqual(Table.Action{ .selection_changed = 0 }, t.handleKey(.home));
    try std.testing.expectEqual(@as(usize, 0), t.scroll_offset);
    try std.testing.expectEqual(Table.Action{ .selection_changed = 2 }, t.handleKey(.page_down));
    try std.testing.expectEqual(Table.Action{ .selected = 2 }, t.handleKey(.enter));
    try std.testing.expectEqualStrings("R2", t.selectedRow().?[0]);
}

test "Table degenerate sizes 0x0, 1x1, 3x3 and narrow widths without panics or leaks" {
    const cols = [_]Column{
        .{ .header = "A", .width = .{ .fixed = 4 } },
        .{ .header = "B", .width = .{ .grow = 1 } },
        .{ .header = "C", .width = .{ .percent = 40 } },
    };
    const r0 = [_][]const u8{ "LongCellValue", "UTF-8 → text", "Third" };
    const rows = [_][]const []const u8{&r0};
    const t = Table.init(&cols, &rows, .{});

    const sizes = [_]LayoutSize{
        .{ .w = 0, .h = 0 },
        .{ .w = 1, .h = 0 },
        .{ .w = 0, .h = 1 },
        .{ .w = 1, .h = 1 },
        .{ .w = 2, .h = 2 },
        .{ .w = 3, .h = 3 },
        .{ .w = 5, .h = 4 },
        .{ .w = 8, .h = 5 },
    };

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    for (sizes) |sz| {
        const cmds = try t.localWidget().view(sz, arena.allocator());
        if (sz.w == 0 or sz.h == 0) {
            try std.testing.expectEqual(@as(usize, 0), cmds.len);
        }
        for (cmds) |cmd| {
            if (cmd == .move_cursor) {
                try std.testing.expect(cmd.move_cursor.x < sz.w);
                try std.testing.expect(cmd.move_cursor.y < sz.h);
            }
        }
        // Also verify computeColumnWidths never exceeds sz.w and never leaks
        const cw = try t.computeColumnWidths(sz.w, std.testing.allocator);
        defer std.testing.allocator.free(cw);
        var sum: u32 = 0;
        for (cw) |w| sum += w;
        try std.testing.expect(sum <= sz.w);
    }
}

test "Table headerless mode and layout HitMap integration" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const cols = [_]Column{
        .{ .header = "Key", .width = .{ .fixed = 5 } },
        .{ .header = "Val", .width = .{ .grow = 1 } },
    };
    const r0 = [_][]const u8{ "k1", "value one" };
    const r1 = [_][]const u8{ "k2", "value two" };
    const rows = [_][]const []const u8{ &r0, &r1 };

    const t = Table.init(&cols, &rows, .{ .show_header = false, .selected = 1 });
    try std.testing.expectEqual(@as(u16, 0), t.headerHeight());
    try std.testing.expectEqual(@as(?usize, 0), t.rowAtLocalYForWidth(0, 20));
    try std.testing.expectEqual(@as(?usize, 1), t.rowAtLocalYForWidth(1, 20));
    try std.testing.expectEqual(@as(?usize, null), t.rowAtLocalYForWidth(2, 20));

    const root = t.node();
    const res = try layout.renderTreeWithPositions(&root, .{ .x = 2, .y = 3, .w = 20, .h = 5 }, arena.allocator());
    try std.testing.expectEqual(@as(usize, 1), res.widget_positions.len);
    try std.testing.expectEqual(@as(u16, 2), res.widget_positions[0].bounds.x);
    try std.testing.expectEqual(@as(u16, 3), res.widget_positions[0].bounds.y);
}

test "Table wrapped multi-line rows scroll into view and clamp at bottom" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const cols = [_]Column{
        .{ .header = "Name", .width = .{ .fixed = 6 } },
        .{ .header = "Description", .width = .{ .grow = 1 } },
    };
    const r0 = [_][]const u8{ "Row0", "alpha beta gamma delta" };
    const r1 = [_][]const u8{ "Row1", "alpha beta gamma delta" };
    const r2 = [_][]const u8{ "Row2", "alpha beta gamma delta" };
    const r3 = [_][]const u8{ "Row3", "alpha beta gamma delta" };
    const r4 = [_][]const u8{ "Row4", "alpha beta gamma delta" };
    const r5 = [_][]const u8{ "Row5", "alpha beta gamma delta" };
    const rows = [_][]const []const u8{ &r0, &r1, &r2, &r3, &r4, &r5 };

    // Width 21 -> Name(6) + " │ "(3) + Description(12) -> each row wraps to 2 lines (12 total lines)
    // Height 8 -> 2 header lines + 6 body lines -> fits 3 wrapped rows at a time!
    var t = Table.init(&cols, &rows, .{ .wrap_cells = true });
    t.setViewportSize(.{ .w = 21, .h = 8 });
    try std.testing.expectEqual(@as(usize, 0), t.scroll_offset);

    // Move down to row 3 (4th row -> exceeds 6 body lines) -> must scroll!
    for (0..3) |_| _ = t.handleKey(.down);
    try std.testing.expectEqual(@as(usize, 3), t.selected);
    try std.testing.expect(t.scroll_offset > 0);

    // Move to bottom row 5 -> scroll_offset should show rows 3..5 (3 rows x 2 lines = 6 lines)
    _ = t.handleKey(.end);
    try std.testing.expectEqual(@as(usize, 5), t.selected);
    try std.testing.expectEqual(@as(usize, 3), t.scroll_offset);

    // Trying to scroll down further at the bottom stays pinned at bottom
    _ = t.handleKey(.down);
    _ = t.handleKey(.down);
    try std.testing.expectEqual(@as(usize, 5), t.selected);
    try std.testing.expectEqual(@as(usize, 3), t.scroll_offset);
}

