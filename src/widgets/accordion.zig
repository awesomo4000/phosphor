const std = @import("std");
const Allocator = std.mem.Allocator;
const layout = @import("../layout.zig");
const render_commands = @import("../render_commands.zig");
const Key = @import("thermite").terminal.Key;

const LayoutNode = layout.LayoutNode;
const LocalWidgetVTable = layout.LocalWidgetVTable;
const LayoutSize = layout.Size;
const Rect = layout.Rect;
const Sizing = layout.Sizing;
const RenderResult = layout.RenderResult;
const WidgetPosition = layout.WidgetPosition;
const DrawCommand = render_commands.DrawCommand;
const Style = render_commands.Style;
const StyleColor = render_commands.StyleColor;

/// Collapsible multi-section container widget with keyboard navigation,
/// layout-driven `headerAtLocalY` hit-testing, subtle section dividers,
/// indented/bordered content panels, and child `HitMap` (`WidgetPosition`)
/// bubbling.
pub const Accordion = struct {
    pub const Section = struct {
        title: []const u8,
        summary: ?[]const u8 = null,
        expanded: bool = false,
        content: ?*const LayoutNode = null,
        content_height: u16 = 3,
    };

    sections: []Section,
    allow_multiple: bool = false,
    focused_index: usize = 0,
    hovered_index: ?usize = null,
    focused: bool = false,
    header_style: Style = .{ .bold = true },
    active_header_style: Style = .{ .fg = StyleColor.fromRgb(0x60, 0xA5, 0xFA), .bold = true },
    hover_header_style: Style = .{ .fg = StyleColor.fromRgb(0xE2, 0xE8, 0xF0), .bold = true },
    summary_style: Style = .{ .dim = true },
    border_style: Style = .{ .fg = StyleColor.fromRgb(0x47, 0x55, 0x69) },

    pub const Options = struct {
        allow_multiple: bool = false,
        focused_index: usize = 0,
        hovered_index: ?usize = null,
        focused: bool = false,
        header_style: Style = .{ .bold = true },
        active_header_style: Style = .{ .fg = StyleColor.fromRgb(0x60, 0xA5, 0xFA), .bold = true },
        hover_header_style: Style = .{ .fg = StyleColor.fromRgb(0xE2, 0xE8, 0xF0), .bold = true },
        summary_style: Style = .{ .dim = true },
        border_style: Style = .{ .fg = StyleColor.fromRgb(0x47, 0x55, 0x69) },
    };

    pub const Action = union(enum) {
        none,
        focus_changed: usize,
        toggled: usize,
    };

    pub fn init(sections: []Section, opts: Options) Accordion {
        const clamped_focus: usize = if (sections.len == 0) 0 else @min(opts.focused_index, sections.len - 1);
        if (!opts.allow_multiple) {
            var saw_open = false;
            for (sections) |*sec| {
                if (sec.expanded) {
                    if (saw_open) {
                        sec.expanded = false;
                    } else {
                        saw_open = true;
                    }
                }
            }
        }
        return .{
            .sections = sections,
            .allow_multiple = opts.allow_multiple,
            .focused_index = clamped_focus,
            .hovered_index = opts.hovered_index,
            .focused = opts.focused,
            .header_style = opts.header_style,
            .active_header_style = opts.active_header_style,
            .hover_header_style = opts.hover_header_style,
            .summary_style = opts.summary_style,
            .border_style = opts.border_style,
        };
    }

    /// Toggle section `idx`. When `!allow_multiple`, opening a section collapses all others.
    pub fn toggle(self: *Accordion, idx: usize) void {
        if (idx >= self.sections.len) return;
        if (self.sections[idx].expanded) {
            self.sections[idx].expanded = false;
        } else {
            self.expand(idx);
        }
    }

    /// Expand section `idx`. When `!allow_multiple`, collapses all other sections first.
    pub fn expand(self: *Accordion, idx: usize) void {
        if (idx >= self.sections.len) return;
        if (!self.allow_multiple) {
            for (self.sections) |*sec| {
                sec.expanded = false;
            }
        }
        self.sections[idx].expanded = true;
    }

    /// Collapse section `idx`.
    pub fn collapse(self: *Accordion, idx: usize) void {
        if (idx >= self.sections.len) return;
        self.sections[idx].expanded = false;
    }

    /// Expand all sections when `allow_multiple` is true; otherwise expands only
    /// `focused_index` (preserving single-open invariant).
    pub fn expandAll(self: *Accordion) void {
        if (self.sections.len == 0) return;
        if (self.allow_multiple) {
            for (self.sections) |*sec| {
                sec.expanded = true;
            }
        } else {
            const idx = @min(self.focused_index, self.sections.len - 1);
            self.expand(idx);
        }
    }

    /// Collapse every section.
    pub fn collapseAll(self: *Accordion) void {
        for (self.sections) |*sec| {
            sec.expanded = false;
        }
    }

    /// Return the local Y row of section `idx`'s header, or `null` if out of bounds.
    pub fn headerRowForSection(self: *const Accordion, idx: usize) ?u16 {
        if (idx >= self.sections.len) return null;
        var y: u16 = 0;
        for (self.sections, 0..) |sec, i| {
            if (i > 0) y +|= 1; // subtle divider line
            if (i == idx) return y;
            y +|= 1; // header row
            if (sec.expanded) {
                y +|= sec.content_height;
            }
        }
        return null;
    }

    /// Exact layout-driven mapping from local Y coordinate to section header index
    /// for `HitMap` mouse clicks. Returns `null` for divider rows, content rows,
    /// or coordinates beyond the last section.
    pub fn headerAtLocalY(self: *const Accordion, local_y: u16) ?usize {
        var y: u16 = 0;
        for (self.sections, 0..) |sec, i| {
            if (i > 0) y +|= 1; // subtle divider line
            if (local_y == y) return i;
            y +|= 1; // header row
            if (sec.expanded) {
                y +|= sec.content_height;
            }
        }
        return null;
    }

    /// Keyboard navigation:
    /// - `Up` / `Down` / `Home` / `End` moves `focused_index`
    /// - `Enter` / `Space` toggles the focused section
    /// - `Right` expands the focused section
    /// - `Left` collapses the focused section
    pub fn handleKey(self: *Accordion, key: Key) Action {
        if (!self.focused or self.sections.len == 0) return .none;
        if (self.focused_index >= self.sections.len) {
            self.focused_index = self.sections.len - 1;
        }

        switch (key) {
            .up => {
                if (self.focused_index > 0) {
                    self.focused_index -= 1;
                    return .{ .focus_changed = self.focused_index };
                }
                return .none;
            },
            .down => {
                if (self.focused_index + 1 < self.sections.len) {
                    self.focused_index += 1;
                    return .{ .focus_changed = self.focused_index };
                }
                return .none;
            },
            .home => {
                if (self.focused_index != 0) {
                    self.focused_index = 0;
                    return .{ .focus_changed = 0 };
                }
                return .none;
            },
            .end => {
                const last = self.sections.len - 1;
                if (self.focused_index != last) {
                    self.focused_index = last;
                    return .{ .focus_changed = last };
                }
                return .none;
            },
            .enter => {
                self.toggle(self.focused_index);
                return .{ .toggled = self.focused_index };
            },
            .char => |c| {
                if (c == ' ') {
                    self.toggle(self.focused_index);
                    return .{ .toggled = self.focused_index };
                }
                return .none;
            },
            .right => {
                if (!self.sections[self.focused_index].expanded) {
                    self.expand(self.focused_index);
                    return .{ .toggled = self.focused_index };
                }
                return .none;
            },
            .left => {
                if (self.sections[self.focused_index].expanded) {
                    self.collapse(self.focused_index);
                    return .{ .toggled = self.focused_index };
                }
                return .none;
            },
            else => return .none,
        }
    }

    pub fn localWidget(self: *const Accordion) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
            .renderWithPositionsFn = renderWithPositions,
        };
    }

    pub fn node(self: *const Accordion) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .fit = .{} } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn nodeSized(self: *const Accordion, sizing: Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn measureWidth(self: *const Accordion) u16 {
        var max_w: u16 = 0;
        for (self.sections) |sec| {
            // "▸ " (2 cols) + title
            var row_w: u16 = 2 +| layout.utf8ColumnCount(sec.title);
            if (sec.summary) |s| {
                if (s.len > 0) {
                    row_w +|= 3 +| layout.utf8ColumnCount(s);
                }
            }
            if (sec.expanded) {
                if (sec.content) |content_node| {
                    const cw: u16 = switch (content_node.content) {
                        .text => |t| layout.utf8ColumnCount(t),
                        .widget => |w| w.getPreferredWidth(),
                        .local_widget => |w| w.getPreferredWidth(),
                        .empty, .cursor => 0,
                        else => 0,
                    };
                    row_w = @max(row_w, 3 +| cw);
                }
            }
            max_w = @max(max_w, row_w);
        }
        return max_w;
    }

    pub fn measureHeight(self: *const Accordion, _: u16) u16 {
        if (self.sections.len == 0) return 0;
        var total: u16 = 0;
        for (self.sections, 0..) |sec, i| {
            if (i > 0) total +|= 1; // divider row
            total +|= 1; // header row
            if (sec.expanded) {
                total +|= sec.content_height;
            }
        }
        return total;
    }

    fn getPreferredWidth(ptr: *anyopaque) u16 {
        const self: *const Accordion = @ptrCast(@alignCast(ptr));
        return self.measureWidth();
    }

    fn getPreferredHeight(ptr: *anyopaque, width: u16) u16 {
        const self: *const Accordion = @ptrCast(@alignCast(ptr));
        return self.measureHeight(width);
    }

    const HLINE_CHUNK: [64 * 3]u8 = blk: {
        var buf: [64 * 3]u8 = undefined;
        for (0..64) |i| {
            buf[i * 3 + 0] = 0xE2;
            buf[i * 3 + 1] = 0x94;
            buf[i * 3 + 2] = 0x80;
        }
        break :blk buf;
    };

    const sliceToCols = layout.sliceToCols;

    const TruncatedSlice = struct {
        prefix: []const u8,
        truncated: bool,
        cols: usize,
    };

    fn truncateToCols(str: []const u8, max_cols: usize) TruncatedSlice {
        if (max_cols == 0 or str.len == 0) {
            return .{ .prefix = "", .truncated = false, .cols = 0 };
        }
        const full = sliceToCols(str, max_cols);
        if (full.slice.len == str.len) {
            return .{ .prefix = full.slice, .truncated = false, .cols = full.cols };
        }
        if (max_cols == 1) {
            return .{ .prefix = "", .truncated = true, .cols = 1 };
        }
        var prefix = sliceToCols(str, max_cols - 1);
        while (prefix.slice.len > 0 and prefix.slice[prefix.slice.len - 1] == ' ') {
            prefix.slice = prefix.slice[0 .. prefix.slice.len - 1];
            prefix.cols -|= 1;
        }
        return .{
            .prefix = prefix.slice,
            .truncated = true,
            .cols = prefix.cols + 1,
        };
    }

    fn emitTruncated(
        cmds: *std.ArrayListUnmanaged(DrawCommand),
        allocator: Allocator,
        shown: TruncatedSlice,
    ) !void {
        if (shown.prefix.len > 0) {
            try cmds.append(allocator, .{ .draw_text = .{ .text = shown.prefix } });
        }
        if (shown.truncated) {
            try cmds.append(allocator, .{ .draw_text = .{ .text = "…" } });
        }
    }

    fn emitHorizontalRule(
        cmds: *std.ArrayListUnmanaged(DrawCommand),
        allocator: Allocator,
        count: usize,
    ) !void {
        var rem = count;
        while (rem > 0) {
            const n: usize = @min(rem, 64);
            try cmds.append(allocator, .{ .draw_text = .{ .text = HLINE_CHUNK[0 .. n * 3] } });
            rem -= n;
        }
    }

    fn emitStyle(
        cmds: *std.ArrayListUnmanaged(DrawCommand),
        allocator: Allocator,
        style: Style,
    ) !void {
        if (style.isEmpty()) {
            try cmds.append(allocator, .reset_attributes);
        } else {
            try cmds.append(allocator, .{ .set_style = style });
        }
    }

    fn headerStyleFor(self: *const Accordion, idx: usize) Style {
        if (self.focused and idx == self.focused_index) return self.active_header_style;
        if (self.hovered_index) |h| {
            if (h == idx) return self.hover_header_style;
        }
        return self.header_style;
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const res = try renderWithPositions(ptr, size, allocator);
        allocator.free(res.widget_positions);
        return res.commands;
    }

    fn renderWithPositions(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) !RenderResult {
        const self: *const Accordion = @ptrCast(@alignCast(ptr));
        var cmds: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer cmds.deinit(allocator);
        var positions: std.ArrayListUnmanaged(WidgetPosition) = .empty;
        errdefer positions.deinit(allocator);

        if (size.w == 0 or size.h == 0 or self.sections.len == 0) {
            return .{
                .commands = try cmds.toOwnedSlice(allocator),
                .widget_positions = try positions.toOwnedSlice(allocator),
            };
        }

        var y: u16 = 0;

        for (self.sections, 0..) |sec, i| {
            // Subtle divider line between sections
            if (i > 0) {
                if (y >= size.h) break;
                try cmds.append(allocator, .{ .move_cursor = .{ .x = 0, .y = y } });
                try emitStyle(&cmds, allocator, self.border_style);
                try emitHorizontalRule(&cmds, allocator, size.w);
                try cmds.append(allocator, .reset_attributes);
                y +|= 1;
            }

            if (y >= size.h) break;

            // Section header row: "▾ Title   summary" or "▸ Title   summary"
            const hstyle = self.headerStyleFor(i);
            const chevron: []const u8 = if (sec.expanded) "▾" else "▸";

            try cmds.append(allocator, .{ .move_cursor = .{ .x = 0, .y = y } });
            try emitStyle(&cmds, allocator, hstyle);
            try cmds.append(allocator, .{ .draw_text = .{ .text = chevron } });

            var used_cols: usize = 1;
            if (size.w >= 2) {
                try cmds.append(allocator, .{ .draw_text = .{ .text = " " } });
                used_cols = 2;
            }

            const rem_after_prefix: usize = @as(usize, size.w) -| used_cols;
            if (rem_after_prefix > 0 and sec.title.len > 0) {
                const shown_title = truncateToCols(sec.title, rem_after_prefix);
                if (shown_title.cols > 0) {
                    try emitTruncated(&cmds, allocator, shown_title);
                    used_cols += shown_title.cols;
                }
            }

            // Optional right-aligned summary (when at least 2 columns of gap remain)
            if (sec.summary) |summary| {
                if (summary.len > 0 and @as(usize, size.w) > used_cols + 2) {
                    const max_sum_cols = @as(usize, size.w) - (used_cols + 2);
                    const shown_sum = truncateToCols(summary, max_sum_cols);
                    if (shown_sum.cols > 0) {
                        const sum_x: u16 = @intCast(@as(usize, size.w) - shown_sum.cols);
                        try cmds.append(allocator, .{ .move_cursor = .{ .x = sum_x, .y = y } });
                        try emitStyle(&cmds, allocator, self.summary_style);
                        try emitTruncated(&cmds, allocator, shown_sum);
                    }
                }
            }
            try cmds.append(allocator, .reset_attributes);
            y +|= 1;

            // Expanded content panel
            if (sec.expanded and sec.content_height > 0) {
                const avail_h: u16 = size.h -| y;
                const panel_h: u16 = @min(sec.content_height, avail_h);

                if (panel_h > 0) {
                    // Indented left vertical border bar at x = 1 (or x = 0 if width == 1)
                    const guide_x: u16 = if (size.w >= 2) 1 else 0;
                    try emitStyle(&cmds, allocator, self.border_style);
                    var row: u16 = 0;
                    while (row < panel_h) : (row += 1) {
                        try cmds.append(allocator, .{ .move_cursor = .{ .x = guide_x, .y = y + row } });
                        try cmds.append(allocator, .{ .draw_text = .{ .text = "│" } });
                    }
                    try cmds.append(allocator, .reset_attributes);

                    // Render child content inside indented rect with scissor clip + HitMap bubbling
                    if (sec.content) |content_node| {
                        const content_x: u16 = 3;
                        const content_w: u16 = size.w -| content_x;
                        if (content_w > 0) {
                            const content_rect = Rect{
                                .x = content_x,
                                .y = y,
                                .w = content_w,
                                .h = panel_h,
                            };
                            const sub = try layout.renderTreeWithPositions(content_node, content_rect, allocator);
                            defer allocator.free(sub.commands);
                            defer allocator.free(sub.widget_positions);

                            const clipped = try layout.clipCommands(sub.commands, content_rect, allocator);
                            defer allocator.free(clipped);
                            try cmds.appendSlice(allocator, clipped);

                            for (sub.widget_positions) |wp| {
                                const inter = wp.bounds.intersect(content_rect);
                                if (inter.w > 0 and inter.h > 0) {
                                    try positions.append(allocator, .{
                                        .widget_ptr = wp.widget_ptr,
                                        .bounds = inter,
                                    });
                                }
                            }
                        }
                    }
                }

                y +|= sec.content_height;
            }
        }

        return .{
            .commands = try cmds.toOwnedSlice(allocator),
            .widget_positions = try positions.toOwnedSlice(allocator),
        };
    }
};

/// Top-level alias for `Accordion.Section`.
pub const AccordionSection = Accordion.Section;

// ─────────────────────────────────────────────────────────────
// Tests
// ─────────────────────────────────────────────────────────────

test "Accordion single-open vs allow_multiple expand/collapse/toggle" {
    var sections = [_]AccordionSection{
        .{ .title = "General", .expanded = true },
        .{ .title = "Network", .expanded = true },
        .{ .title = "Security", .expanded = false },
    };

    // Single-open mode enforces at most one expanded on init
    var acc = Accordion.init(&sections, .{ .allow_multiple = false });
    try std.testing.expect(acc.sections[0].expanded);
    try std.testing.expect(!acc.sections[1].expanded);
    try std.testing.expect(!acc.sections[2].expanded);

    // Toggling section 1 opens it and collapses section 0
    acc.toggle(1);
    try std.testing.expect(!acc.sections[0].expanded);
    try std.testing.expect(acc.sections[1].expanded);

    // Toggling section 1 again collapses it
    acc.toggle(1);
    try std.testing.expect(!acc.sections[1].expanded);

    // expandAll in single-open mode opens only focused_index
    acc.focused_index = 2;
    acc.expandAll();
    try std.testing.expect(!acc.sections[0].expanded);
    try std.testing.expect(!acc.sections[1].expanded);
    try std.testing.expect(acc.sections[2].expanded);

    // allow_multiple mode allows multiple open simultaneously
    acc.allow_multiple = true;
    acc.expand(0);
    try std.testing.expect(acc.sections[0].expanded);
    try std.testing.expect(acc.sections[2].expanded);

    acc.expandAll();
    try std.testing.expect(acc.sections[0].expanded);
    try std.testing.expect(acc.sections[1].expanded);
    try std.testing.expect(acc.sections[2].expanded);

    acc.collapseAll();
    try std.testing.expect(!acc.sections[0].expanded);
    try std.testing.expect(!acc.sections[1].expanded);
    try std.testing.expect(!acc.sections[2].expanded);
}

test "Accordion headerAtLocalY matches rendered layout exactly" {
    var sections = [_]AccordionSection{
        .{ .title = "One", .expanded = true, .content_height = 3 },
        .{ .title = "Two", .expanded = false, .content_height = 2 },
        .{ .title = "Three", .expanded = true, .content_height = 4 },
    };
    const acc = Accordion.init(&sections, .{ .allow_multiple = true });

    // Layout:
    // y=0: header 0 ("One")
    // y=1..3: content 0 (3 rows)
    // y=4: divider
    // y=5: header 1 ("Two")
    // y=6: divider
    // y=7: header 2 ("Three")
    // y=8..11: content 2 (4 rows)
    // Total preferred height = 12
    try std.testing.expectEqual(@as(u16, 12), acc.measureHeight(40));

    try std.testing.expectEqual(@as(?usize, 0), acc.headerAtLocalY(0));
    try std.testing.expectEqual(@as(?usize, null), acc.headerAtLocalY(1));
    try std.testing.expectEqual(@as(?usize, null), acc.headerAtLocalY(2));
    try std.testing.expectEqual(@as(?usize, null), acc.headerAtLocalY(3));
    try std.testing.expectEqual(@as(?usize, null), acc.headerAtLocalY(4));
    try std.testing.expectEqual(@as(?usize, 1), acc.headerAtLocalY(5));
    try std.testing.expectEqual(@as(?usize, null), acc.headerAtLocalY(6));
    try std.testing.expectEqual(@as(?usize, 2), acc.headerAtLocalY(7));
    try std.testing.expectEqual(@as(?usize, null), acc.headerAtLocalY(8));
    try std.testing.expectEqual(@as(?usize, null), acc.headerAtLocalY(12));

    try std.testing.expectEqual(@as(?u16, 0), acc.headerRowForSection(0));
    try std.testing.expectEqual(@as(?u16, 5), acc.headerRowForSection(1));
    try std.testing.expectEqual(@as(?u16, 7), acc.headerRowForSection(2));
    try std.testing.expectEqual(@as(?u16, null), acc.headerRowForSection(3));
}

test "Accordion handleKey supports Up/Down/Enter/Space/Right/Left" {
    var sections = [_]AccordionSection{
        .{ .title = "Alpha", .expanded = false },
        .{ .title = "Beta", .expanded = false },
        .{ .title = "Gamma", .expanded = false },
    };
    var acc = Accordion.init(&sections, .{ .focused = false });

    // Unfocused ignores keys
    try std.testing.expectEqual(Accordion.Action.none, acc.handleKey(.down));

    acc.focused = true;
    try std.testing.expectEqual(Accordion.Action{ .focus_changed = 1 }, acc.handleKey(.down));
    try std.testing.expectEqual(@as(usize, 1), acc.focused_index);

    // Enter toggles focused section open
    try std.testing.expectEqual(Accordion.Action{ .toggled = 1 }, acc.handleKey(.enter));
    try std.testing.expect(acc.sections[1].expanded);

    // Space toggles it closed
    try std.testing.expectEqual(Accordion.Action{ .toggled = 1 }, acc.handleKey(.{ .char = ' ' }));
    try std.testing.expect(!acc.sections[1].expanded);

    // Right expands, second Right is no-op
    try std.testing.expectEqual(Accordion.Action{ .toggled = 1 }, acc.handleKey(.right));
    try std.testing.expect(acc.sections[1].expanded);
    try std.testing.expectEqual(Accordion.Action.none, acc.handleKey(.right));

    // Left collapses, second Left is no-op
    try std.testing.expectEqual(Accordion.Action{ .toggled = 1 }, acc.handleKey(.left));
    try std.testing.expect(!acc.sections[1].expanded);
    try std.testing.expectEqual(Accordion.Action.none, acc.handleKey(.left));

    // Up moves back to 0, further Up is no-op
    try std.testing.expectEqual(Accordion.Action{ .focus_changed = 0 }, acc.handleKey(.up));
    try std.testing.expectEqual(Accordion.Action.none, acc.handleKey(.up));
}

test "Accordion renders chevrons, summaries, dividers, and bubbles expanded child HitMap positions" {
    const alloc = std.testing.allocator;

    var inner_btn = layout.LocalText.init("Apply");
    const child_node = LayoutNode.localWidget(inner_btn.localWidget());

    var sections = [_]AccordionSection{
        .{ .title = "First", .summary = "collapsed", .expanded = false, .content_height = 2 },
        .{ .title = "Second", .summary = "active", .expanded = true, .content = &child_node, .content_height = 3 },
    };
    const acc = Accordion.init(&sections, .{ .focused = true, .focused_index = 1 });

    const root = acc.node();
    // Place accordion at screen (4, 2), size 30x10:
    // y=0 (screen y=2): header 0 ("▸ First ... collapsed")
    // y=1 (screen y=3): divider
    // y=2 (screen y=4): header 1 ("▾ Second ... active")
    // y=3..5 (screen y=5..7): content 1, x = 4 + 3 = 7, w = 30 - 3 = 27, h = 3
    const res = try layout.renderTreeWithPositions(&root, .{ .x = 4, .y = 2, .w = 30, .h = 10 }, alloc);
    defer alloc.free(res.commands);
    defer alloc.free(res.widget_positions);

    var saw_collapsed_chevron = false;
    var saw_expanded_chevron = false;
    var saw_summary = false;
    var saw_guide = false;
    for (res.commands) |cmd| {
        if (cmd == .draw_text) {
            const t = cmd.draw_text.text;
            if (std.mem.eql(u8, t, "▸")) saw_collapsed_chevron = true;
            if (std.mem.eql(u8, t, "▾")) saw_expanded_chevron = true;
            if (std.mem.eql(u8, t, "active")) saw_summary = true;
            if (std.mem.eql(u8, t, "│")) saw_guide = true;
        }
    }
    try std.testing.expect(saw_collapsed_chevron);
    try std.testing.expect(saw_expanded_chevron);
    try std.testing.expect(saw_summary);
    try std.testing.expect(saw_guide);

    var found_child = false;
    for (res.widget_positions) |wp| {
        if (wp.widget_ptr == @as(*anyopaque, @ptrCast(&inner_btn))) {
            try std.testing.expectEqual(Rect{ .x = 7, .y = 5, .w = 27, .h = 3 }, wp.bounds);
            found_child = true;
        }
    }
    try std.testing.expect(found_child);
}

test "Accordion handles degenerate sizes 0x0..3x3 and empty sections cleanly with zero leaks" {
    const alloc = std.testing.allocator;

    // Empty sections
    var empty_sections = [_]AccordionSection{};
    var empty_acc = Accordion.init(&empty_sections, .{ .focused = true });
    try std.testing.expectEqual(@as(?usize, null), empty_acc.headerAtLocalY(0));
    try std.testing.expectEqual(Accordion.Action.none, empty_acc.handleKey(.enter));
    try std.testing.expectEqual(@as(u16, 0), empty_acc.measureHeight(20));
    {
        const res = try empty_acc.localWidget().renderWithPositionsFn.?(empty_acc.localWidget().ptr, .{ .w = 20, .h = 10 }, alloc);
        defer alloc.free(res.commands);
        defer alloc.free(res.widget_positions);
        try std.testing.expectEqual(@as(usize, 0), res.commands.len);
    }

    // Populated sections at tiny / degenerate sizes
    const content = LayoutNode.text("Details inside accordion");
    var sections = [_]AccordionSection{
        .{ .title = "Section One", .summary = "meta", .expanded = true, .content = &content, .content_height = 2 },
        .{ .title = "Section Two", .summary = "info", .expanded = false, .content_height = 2 },
    };
    const acc = Accordion.init(&sections, .{ .focused = true });

    const sizes = [_]LayoutSize{
        .{ .w = 0, .h = 0 },
        .{ .w = 0, .h = 5 },
        .{ .w = 5, .h = 0 },
        .{ .w = 1, .h = 1 },
        .{ .w = 2, .h = 2 },
        .{ .w = 3, .h = 3 },
        .{ .w = 4, .h = 4 },
        .{ .w = 12, .h = 6 },
    };

    for (sizes) |sz| {
        const res = try acc.localWidget().renderWithPositionsFn.?(acc.localWidget().ptr, sz, alloc);
        defer alloc.free(res.commands);
        defer alloc.free(res.widget_positions);

        if (sz.w == 0 or sz.h == 0) {
            try std.testing.expectEqual(@as(usize, 0), res.commands.len);
        } else {
            try std.testing.expect(res.commands.len > 0);
        }
    }
}

test "Accordion narrow-width truncates long title and summary with ellipsis (UTF-8 safe, zero leaks)" {
    const alloc = std.testing.allocator;

    var sections = [_]AccordionSection{
        .{ .title = "Very Long Section Heading Name", .summary = "12 active alerts", .expanded = false },
        .{ .title = "Short", .summary = "extraordinarily verbose summary", .expanded = false },
        .{ .title = "日本語セクション見出し", .summary = "詳細ステータス", .expanded = false },
    };
    const acc = Accordion.init(&sections, .{ .focused = true });

    // Width 16: section 0 truncates title, section 1 truncates summary, section 2 truncates UTF-8 title
    const res = try acc.localWidget().renderWithPositionsFn.?(acc.localWidget().ptr, .{ .w = 16, .h = 6 }, alloc);
    defer alloc.free(res.commands);
    defer alloc.free(res.widget_positions);

    var ellipsis_count: usize = 0;
    for (res.commands) |cmd| {
        if (cmd == .draw_text) {
            try std.testing.expect(std.unicode.utf8ValidateSlice(cmd.draw_text.text));
            if (std.mem.eql(u8, cmd.draw_text.text, "…")) {
                ellipsis_count += 1;
            }
        }
    }
    try std.testing.expect(ellipsis_count >= 2);

    // Extreme narrow width (w=3): "▸ …" without panicking
    const res_tiny = try acc.localWidget().renderWithPositionsFn.?(acc.localWidget().ptr, .{ .w = 3, .h = 3 }, alloc);
    defer alloc.free(res_tiny.commands);
    defer alloc.free(res_tiny.widget_positions);

    var saw_tiny_ellipsis = false;
    for (res_tiny.commands) |cmd| {
        if (cmd == .draw_text) {
            try std.testing.expect(std.unicode.utf8ValidateSlice(cmd.draw_text.text));
            if (std.mem.eql(u8, cmd.draw_text.text, "…")) {
                saw_tiny_ellipsis = true;
            }
        }
    }
    try std.testing.expect(saw_tiny_ellipsis);
}
